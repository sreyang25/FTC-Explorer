import Foundation

nonisolated struct ScoreLineupPair: Hashable, Sendable {
  let first, second: Int

  init?(_ teams: [Int]) {
    guard teams.count == 2, teams[0] != teams[1] else { return nil }
    first = min(teams[0], teams[1])
    second = max(teams[0], teams[1])
  }
}

nonisolated struct ScoreFit: Sendable {
  struct Row {
    let own, opponents: [Int]
    let points: Int
  }
  var mean: Double
  var effects: [Int: Double]
  private var support: [Int: Int] = [:]
  private var partners: [Int: Set<Int>] = [:]
  private(set) var pairEffects: [ScoreLineupPair: Double] = [:]

  // Coordinate descent on squared error plus a ridge penalty. Positive keys
  // encode offense and negative keys encode the opposing defense.
  init?(_ rows: [Row], penalty: Double = 6, interactions: Bool = false) {
    guard !rows.isEmpty else { return nil }
    mean = Double(rows.reduce(0) { $0 + $1.points }) / Double(rows.count)
    effects = [:]
    var residual = rows.map { Double($0.points) - mean }
    var columns = [Int: [Int]]()
    for (i, row) in rows.enumerated() {
      for key in row.own + row.opponents.map({ -$0 }) { columns[key, default: []].append(i) }
    }
    support = columns.mapValues(\.count)
    let keys = columns.keys.sorted()
    for _ in 0..<60 {
      var maxStep = 0.0
      let shift = residual.reduce(0, +) / Double(rows.count)
      mean += shift
      for i in residual.indices { residual[i] -= shift }
      for key in keys {
        let indices = columns[key]!
        let old = effects[key, default: 0]
        let step =
          (indices.reduce(0) { $0 + residual[$1] } - penalty * old)
          / (Double(indices.count) + penalty)
        effects[key] = old + step
        for i in indices { residual[i] -= step }
        maxStep = max(maxStep, abs(step))
      }
      if maxStep < 1e-5 { break }
    }
    guard interactions else { return }
    var pairRows: [ScoreLineupPair: [Int]] = [:]
    for (index, row) in rows.enumerated() {
      guard let pair = ScoreLineupPair(row.own) else { continue }
      partners[pair.first, default: []].insert(pair.second)
      partners[pair.second, default: []].insert(pair.first)
      pairRows[pair, default: []].append(index)
    }
    for (pair, indices) in pairRows {
      guard indices.count >= 3,
        partners[pair.first, default: []].count >= 3,
        partners[pair.second, default: []].count >= 3,
        Set(indices.flatMap { rows[$0].opponents }).count >= 4 else { continue }
      pairEffects[pair] = indices.reduce(0.0) { $0 + residual[$1] }
        / (Double(indices.count) + 2 * penalty)
    }
  }

  func supports(_ own: [Int], _ opponents: [Int]) -> Bool {
    own.allSatisfy { support[$0, default: 0] >= 3 && partners[$0, default: []].count >= 2 }
      && opponents.allSatisfy { support[-$0, default: 0] >= 3 }
  }

  func pairAdjustment(_ own: [Int]) -> Double? {
    ScoreLineupPair(own).flatMap { pairEffects[$0] }
  }

  func estimate(_ own: [Int], _ opponents: [Int]) -> Double {
    max(
      0,
      mean * Double(own.count) / 2
        + (own + opponents.map { -$0 }).reduce(0) { $0 + effects[$1, default: 0] }
        + (pairAdjustment(own) ?? 0))
  }
}

nonisolated struct PredictorScores: Equatable, Sendable {
  enum Method: String, Sendable {
    case final = "Final-score model"
    case foulSplit = "Earned points and awarded fouls"
  }

  struct Component: Equatable, Sendable {
    let name: String
    let red, blue: Int?
    let nested: Bool
  }

  let red, blue: Int
  let method: Method
  let components: [Component]
  var margin: Int { red - blue }

  static func calculate(
    _ games: [PredictorGame], red: [Int], blue: [Int], components: Bool = true, penalty: Double = 6
  ) -> Self? {
    Model(games, components: components, penalty: penalty)?.forecast(red: red, blue: blue, components: components)
  }

  struct Model: Sendable {
    struct Field: Sendable {
      let key, label: String
      let model: ScoreFit?
    }

    let headline: ScoreFit
    let fouls: ScoreFit?
    let fields: [Field]
    let restricted: Bool

    init?(
      _ games: [PredictorGame], components: Bool = true, penalty: Double = 6,
      restricted: Bool = false
    ) {
      guard let season = games.first?.season else { return nil }
      func fit(_ value: (PredictorGame, Bool) -> Int?) -> ScoreFit? {
        let rows = games.flatMap { game in
          [true, false].compactMap { side -> ScoreFit.Row? in
            guard let points = value(game, side) else { return nil }
            return .init(own: side ? game.red : game.blue, opponents: side ? game.blue : game.red,
              points: points)
          }
        }
        guard !restricted || rows.count >= 12 else { return nil }
        return ScoreFit(rows, penalty: penalty, interactions: restricted)
      }

      let split = games.allSatisfy { $0.redFoulsAwarded != nil && $0.blueFoulsAwarded != nil }
      fouls = split ? fit { $1 ? $0.redFoulsAwarded : $0.blueFoulsAwarded } : nil
      guard let headline = fit({ game, side in
        let final = side ? game.redPoints : game.bluePoints
        let awarded = side ? game.redFoulsAwarded : game.blueFoulsAwarded
        return split ? final - (awarded ?? 0) : final
      }) else { return nil }
      self.headline = headline
      self.restricted = restricted
      let officialFields = EventRatings.componentFields(season: season)
      let availableFields = restricted && officialFields.isEmpty
        ? [("autoPoints", "Autonomous total"), ("teleopPoints", "TeleOp total")] : officialFields
      fields = components ? availableFields.map { key, label in
        Field(key: key, label: label, model: fit { game, side in
          let details = (side ? game.redComponents : game.blueComponents)[key]
          guard restricted, key == "autoPoints" else { return details }
          return details ?? (side ? game.redAuto : game.blueAuto)
        })
      } : []
    }

    func expected(_ own: [Int], versus opponent: [Int]) -> Int? {
      guard !restricted || (headline.supports(own, opponent)
        && (fouls?.supports(own, opponent) ?? true)) else { return nil }
      return Int((headline.estimate(own, opponent) + (fouls?.estimate(own, opponent) ?? 0)).rounded())
    }

    func forecast(red: [Int], blue: [Int], components: Bool = true) -> PredictorScores? {
      guard let r = expected(red, versus: blue), let b = expected(blue, versus: red) else { return nil }
      let method: Method = fouls == nil ? .final : .foulSplit
      guard components else { return .init(red: r, blue: b, method: method, components: []) }
      let rows = zip(breakdown(red, versus: blue, total: r), breakdown(blue, versus: red, total: b)).map {
        Component(name: $0.0.0, red: $0.0.1, blue: $0.1.1, nested: $0.0.2)
      }
      return .init(red: r, blue: b, method: method, components: rows)
    }

    func breakdown(_ own: [Int], versus opponent: [Int], total: Int) -> [(String, Int?, Bool)] {
      func estimate(_ model: ScoreFit?) -> Double? {
        guard let model, !restricted || model.supports(own, opponent) else { return nil }
        return model.estimate(own, opponent)
      }
      let phases = fields.filter { ["autoPoints", "teleopPoints"].contains($0.key) }

      func hierarchy(_ estimates: [Double?], total: Int) -> [Int?] {
        let sum = estimates.compactMap { $0 }.reduce(0, +)
        let scale = sum > Double(total) ? Double(total) / sum : 1
        let values = estimates.map { ($0 ?? 0) * scale }
        let allocated = PredictorRounding.allocate(
          values + [max(0, Double(total) - values.reduce(0, +))], total: total)
        return estimates.indices.map { estimates[$0] == nil ? nil : allocated[$0] }
          + [allocated.last]
      }

      let phaseEstimates = phases.map { estimate($0.model) }
      let estimates = phaseEstimates + [estimate(fouls)]
      let totals = hierarchy(estimates, total: total)
      var rows = [(String, Int?, Bool)]()
      for (index, phase) in phases.enumerated() {
        rows.append((phase.label, totals[index], false))
        let prefix = phase.key == "autoPoints" ? "auto" : "teleop"
        let children = fields.filter { $0.key != phase.key && $0.key.hasPrefix(prefix) }
        let estimates = children.map { estimate($0.model) }
        let amounts = totals[index].map { hierarchy(estimates, total: $0) }
        for (childIndex, child) in children.enumerated() {
          rows.append((child.label, amounts?[childIndex], true))
        }
        if let amounts { rows.append((phase.label.replacingOccurrences(of: " total", with: "") + " unallocated",
          amounts.last ?? nil, true)) }
      }
      if fouls != nil { rows.append(("Awarded foul points", totals[phases.count], false)) }
      rows.append(("Unallocated", totals.last ?? nil, false))
      return rows
    }
  }
}
