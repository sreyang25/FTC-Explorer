import Foundation

nonisolated struct ScoreFit {
  struct Row {
    let own, opponents: [Int]
    let points: Int
  }
  var mean: Double
  var effects: [Int: Double]

  // Coordinate descent on squared error plus a ridge penalty. Positive keys
  // encode offense and negative keys encode the opposing defense.
  init?(_ rows: [Row], penalty: Double = 6) {
    guard !rows.isEmpty else { return nil }
    mean = Double(rows.reduce(0) { $0 + $1.points }) / Double(rows.count)
    effects = [:]
    var residual = rows.map { Double($0.points) - mean }
    var columns = [Int: [Int]]()
    for (i, row) in rows.enumerated() {
      for key in row.own + row.opponents.map({ -$0 }) { columns[key, default: []].append(i) }
    }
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
  }
  func estimate(_ own: [Int], _ opponents: [Int]) -> Double {
    max(
      0,
      mean * Double(own.count) / 2
        + (own + opponents.map { -$0 }).reduce(0) { $0 + effects[$1, default: 0] })
  }
}

nonisolated struct PredictorScores {
  let red, blue: Int
  let components: [(name: String, red: Int, blue: Int)]
  static func calculate(_ games: [PredictorGame], red: [Int], blue: [Int], components: Bool = true)
    -> Self?
  {
    func fit(_ key: String?) -> ScoreFit? {
      var rows = [ScoreFit.Row]()
      for g in games {
        for side in [true, false] {
          let fields = side ? g.redFields : g.blueFields
          let total = side ? g.redPoints : g.bluePoints
          let value: Int?
          if key == "earned" {
            value = fields["awardedFouls"].map { total - $0 }
          } else {
            value = key.flatMap { fields[$0] } ?? (key == nil ? total : nil)
          }
          if let value {
            rows.append(
              .init(own: side ? g.red : g.blue, opponents: side ? g.blue : g.red, points: value))
          }
        }
      }
      return ScoreFit(rows)
    }
    guard let final = fit(nil) else { return nil }
    let earned = fit("earned")
    let fouls = fit("awardedFouls")
    func score(_ a: [Int], _ b: [Int]) -> Int {
      let value: Double
      if let earned, let fouls {
        value = earned.estimate(a, b) + fouls.estimate(a, b)
      } else {
        value = final.estimate(a, b)
      }
      return Int(value.rounded())
    }
    let r = score(red, blue)
    let b = score(blue, red)
    guard components, let season = games.first?.season else {
      return Self(red: r, blue: b, components: [])
    }
    var categories = [(String, String, ScoreFit)]()
    for (key, label) in EventRatings.componentFields(season: season) {
      if let fitted = fit(key) { categories.append((key, label, fitted)) }
    }
    func allocate(_ values: [Double], total: Int) -> [Int] {
      let sum = values.reduce(0, +)
      guard sum > 0 else { return values.indices.map { $0 == values.count - 1 ? total : 0 } }
      let scaled = values.map { $0 * Double(total) / sum }
      var ints = scaled.map(Int.init)
      let order = scaled.indices.sorted {
        scaled[$0] - Double(ints[$0]) > scaled[$1] - Double(ints[$1])
      }
      for i in order.prefix(total - ints.reduce(0, +)) { ints[i] += 1 }
      return ints
    }
    func breakdown(_ a: [Int], _ opponent: [Int], _ total: Int) -> [(String, Int)] {
      let phases = categories.filter { ["autoPoints", "teleopPoints"].contains($0.0) }
      var values = phases.map { $0.2.estimate(a, opponent) }
      if let fouls { values.append(fouls.estimate(a, opponent)) }
      values.append(max(0, Double(total) - values.reduce(0, +)))
      let amounts = allocate(values, total: total)
      var rows = [(String, Int)]()
      for (i, phase) in phases.enumerated() {
        rows.append((phase.1, amounts[i]))
        let children = categories.filter {
          $0.0 != phase.0 && $0.0.hasPrefix(phase.0 == "autoPoints" ? "auto" : "teleop")
        }
        let estimates = children.map { $0.2.estimate(a, opponent) }
        let rounded = allocate(
          estimates + [max(0, values[i] - estimates.reduce(0, +))], total: amounts[i])
        for (j, child) in children.enumerated() { rows.append((child.1, rounded[j])) }
        rows.append((phase.1 + " unallocated", rounded.last!))
      }
      if fouls != nil { rows.append(("Awarded foul points", amounts[phases.count])) }
      rows.append(("Unallocated", amounts.last!))
      return rows
    }
    let rows = zip(breakdown(red, blue, r), breakdown(blue, red, b)).map {
      ($0.0.0, $0.0.1, $0.1.1)
    }
    return Self(red: r, blue: b, components: rows)
  }
}
