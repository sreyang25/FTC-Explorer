import Foundation

nonisolated struct PredictorAttendance: Sendable {
  let season, team: Int
  let event: String
  let observed: Date
}

nonisolated struct PredictionRequest: Sendable {
  let season: Int
  let red, blue: [Int]
  let cutoff: Date
  var mode = PredictorAvailability.strict
  var target: PredictorMatchID?
  var attendance: [PredictorAttendance] = []

  var balanced: Bool {
    red.count == blue.count && (1...2).contains(red.count)
      && Set(red + blue).count == red.count * 2 && (red + blue).allSatisfy { $0 > 0 }
  }
}

nonisolated struct OutcomeProbabilities: Equatable, Sendable {
  enum Favorite: Equatable, Sendable {
    case alliance(Alliance), draw, even
  }

  // Order matches the sign of Red minus Blue.
  let values: [Double]

  init(blue: Double, draw: Double, red: Double) {
    let weights = [blue, draw, red].map { max(0, $0) }
    let total = weights.reduce(0, +)
    values = total > 0 && total.isFinite ? weights.map { $0 / total } : [0, 1, 0]
  }

  var percentages: [Int] {
    PredictorRounding.allocate(values.map { $0 * 100 }, total: 100)
  }

  var favorite: Favorite {
    let blue = values[0], draw = values[1], red = values[2]
    if draw >= max(red, blue) { return .draw }
    if abs(red - blue) < 0.01 { return .even }
    return .alliance(red > blue ? .red : .blue)
  }

  func scoreLeaderConflict(expectedMargin: Int) -> (skill: Alliance, score: Alliance)? {
    guard case .alliance(let favorite) = favorite, expectedMargin != 0 else { return nil }
    let leader: Alliance = expectedMargin > 0 ? .red : .blue
    return favorite == leader ? nil : (favorite, leader)
  }

  func disagrees(with other: Self, threshold: Double) -> Bool {
    [0, 2].contains { abs(values[$0] - other.values[$0]) >= threshold }
  }
}

nonisolated enum PredictorRounding {
  static func allocate(_ values: [Double], total: Int) -> [Int] {
    var integers = values.map { Int($0.rounded(.down)) }
    let fractions = values.indices.sorted {
      let first = values[$0] - Double(integers[$0])
      let second = values[$1] - Double(integers[$1])
      return first == second ? $0 < $1 : first > second
    }
    for index in fractions.prefix(max(0, total - integers.reduce(0, +))) {
      integers[index] += 1
    }
    return integers
  }
}

nonisolated struct ScoreMarginDistribution: Equatable, Sendable {
  static let minimumSampleCount = 12
  let masses: [Int: Double]
  let sampleCount: Int

  init?(expected: Double, errors: [Double], minimum: Int = minimumSampleCount, floor: Double = -.infinity) {
    guard errors.count >= max(1, minimum), expected.isFinite,
      errors.allSatisfy(\.isFinite) else { return nil }
    let center = errors.reduce(0, +) / Double(errors.count)
    var masses = [Int: Double]()
    for error in errors {
      let margin = max(floor, expected + (error - center))
      let lower = Int(margin.rounded(.down))
      let upperWeight = margin - Double(lower)
      masses[lower, default: 0] += (1 - upperWeight) / Double(errors.count)
      if upperWeight > 0 { masses[lower + 1, default: 0] += upperWeight / Double(errors.count) }
    }
    self.masses = masses
    sampleCount = errors.count
  }

  var probabilities: OutcomeProbabilities {
    let keys = masses.keys.sorted()
    return .init(blue: keys.filter { $0 < 0 }.reduce(0) { $0 + masses[$1, default: 0] },
      draw: masses[0, default: 0],
      red: keys.filter { $0 > 0 }.reduce(0) { $0 + masses[$1, default: 0] })
  }

  var mean: Double { masses.keys.sorted().reduce(0) { $0 + Double($1) * masses[$1, default: 0] } }

  var central80: ClosedRange<Int> { quantile(0.1)...quantile(0.9) }

  private func quantile(_ probability: Double) -> Int {
    let keys = masses.keys.sorted()
    var cumulative = 0.0
    for key in keys {
      cumulative += masses[key, default: 0]
      if cumulative + 1e-12 >= probability { return key }
    }
    return keys.last ?? 0
  }
}

nonisolated struct PredictorForecast: Sendable {
  let skills: [SkillCandidate: SkillForecast]
  let scores: PredictorScores?
  let distribution: ScoreMarginDistribution?
  let experience, surrogates: [Int: Int]
  let events: Set<String>
  let matches, breakdownMatches, unknownOutcome, unavailableHistory, residualCount: Int
  let marginErrors: [Double]
  let opr: [Double]?
  let historicalMean: Double?
  let frequencies: OutcomeProbabilities?
}

nonisolated enum PredictorEngine {
  static let disagreementThreshold = 0.25
  static let defaultPenalty = 6.0
  static let provisionalModel = SkillCandidate.classic

  static func history(_ rows: [PredictorGame], request: PredictionRequest) -> [PredictorGame] {
    let games = visibleHistory(rows, season: request.season, cutoff: request.cutoff,
      mode: request.mode, target: request.target)
    let selected = Set(request.red + request.blue)
    let attended = games.filter { game in game.players.contains { selected.contains($0.team) } }
    let listed = request.attendance.filter {
      $0.season == request.season && selected.contains($0.team) && $0.observed < request.cutoff
    }
    var coverage = Set(attended.map(\.event)).union(listed.map(\.event))
    if let event = request.target?.event { coverage.insert(event) }
    return games.filter { coverage.contains($0.event) }
  }

  static func visibleHistory(
    _ rows: [PredictorGame], season: Int, cutoff: Date,
    mode: PredictorAvailability = .strict, target: PredictorMatchID? = nil
  ) -> [PredictorGame] {
    let eligible = rows.filter {
      $0.season == season && $0.id != target
        && $0.timing.available(in: mode).map { $0 < cutoff } == true
    }
    var games = [PredictorGame]()
    for versions in Dictionary(grouping: eligible, by: \.id).values {
      let candidates: [PredictorGame]
      if mode == .strict {
        let latest = versions.compactMap(\.timing.observed).max()
        candidates = versions.filter { $0.timing.observed == latest }
      } else {
        let earliest = versions.compactMap(\.timing.observed).min()
        candidates = versions.filter { $0.timing.observed == earliest }
      }
      let visible = candidates.map { $0.visible(before: cutoff) }
      if let first = visible.first, visible.allSatisfy({ $0 == first }) { games.append(first) }
    }
    return games.sorted(by: PredictorGame.ordered)
  }

  static func forecast(
    _ rows: [PredictorGame], request: PredictionRequest,
    models: [SkillCandidate] = [provisionalModel], penalty: Double = defaultPenalty,
    penaltyEffectiveFrom: Date? = nil, components: Bool = true, residuals: Bool = true,
    baselines: Bool = false
  ) throws -> PredictorForecast {
    guard request.balanced else { throw FTCCompetitionError.invalidRequest }
    try Task.checkCancellation()
    let games = history(rows, request: request)
    let red = request.red.sorted(), blue = request.blue.sorted()
    var experience = [Int: Int]()
    var surrogates = [Int: Int]()
    for game in games {
      for player in game.players {
        experience[player.team, default: 0] += 1
        if player.surrogate { surrogates[player.team, default: 0] += 1 }
      }
    }
    let accessibleOutcome = games.filter { $0.result != nil }
    let outcomeTeams = Set(accessibleOutcome.flatMap { $0.red + $0.blue })
    let hasScoreHistory = (request.red + request.blue).allSatisfy { experience[$0] != nil }
    let hasOutcomeHistory = (request.red + request.blue).allSatisfy { outcomeTeams.contains($0) }
    var skills = [SkillCandidate: SkillForecast]()
    if hasOutcomeHistory {
      for model in models {
        try Task.checkCancellation()
        skills[model] = PredictorSkill.forecast(accessibleOutcome, red: red, blue: blue,
          at: request.cutoff.timeIntervalSince1970, model: model)
      }
    }
    func applicablePenalty(at cutoff: Date) -> Double {
      if let freeze = penaltyEffectiveFrom, cutoff < freeze { return defaultPenalty }
      return penalty
    }
    let scores = hasScoreHistory
      ? PredictorScores.calculate(games, red: red, blue: blue,
          components: components, penalty: applicablePenalty(at: request.cutoff))
      : nil

    var errors = [Double]()
    if residuals, request.red.count == 2, scores != nil {
      let coveredEvents = Set(games.map(\.event))
      let restricted = rows.filter {
        $0.season == request.season && $0.id != request.target && coveredEvents.contains($0.event)
          && $0.timing.available(in: request.mode).map { $0 < request.cutoff } == true
      }
      let samples = try scoreResiduals(games, prior: { game, start in
        history(restricted, request: .init(season: request.season, red: game.red,
          blue: game.blue, cutoff: start, mode: request.mode, target: game.id))
      }, predict: { prior, game, start in
        PredictorScores.calculate(prior, red: game.red, blue: game.blue,
          components: false, penalty: applicablePenalty(at: start))
      })
      errors = samples.map { $0.margin(red: red, blue: blue) }
    }
    let counts = (-1...1).map { outcome in
      Double(1 + accessibleOutcome.filter { $0.result == outcome }.count)
    }
    return PredictorForecast(skills: skills, scores: scores,
      distribution: scores.flatMap { ScoreMarginDistribution(expected: Double($0.margin), errors: errors) },
      experience: experience, surrogates: surrogates, events: Set(games.map(\.event)),
      matches: games.count,
      breakdownMatches: games.filter { !$0.redComponents.isEmpty && !$0.blueComponents.isEmpty }.count,
      unknownOutcome: games.count - accessibleOutcome.count,
      unavailableHistory: Set(rows.filter { $0.season == request.season && $0.id != request.target }.map(\.id))
        .subtracting(games.map(\.id)).count,
      residualCount: errors.count, marginErrors: errors,
      opr: baselines ? opr(games, red: red, blue: blue) : nil,
      historicalMean: games.isEmpty ? nil : games.reduce(0.0) {
        $0 + Double($1.redPoints) + Double($1.bluePoints)
      } / Double(2 * games.count),
      frequencies: accessibleOutcome.isEmpty ? nil : .init(blue: counts[0], draw: counts[1], red: counts[2]))
  }

  struct ScoreResidual: Sendable {
    let game: PredictorGame
    let red, blue: Double

    func margin(red requestedRed: [Int], blue requestedBlue: [Int]) -> Double {
      // Match the historical and requested lineup orientations before transferring skew.
      let historicalRedFirst = game.red.lexicographicallyPrecedes(game.blue)
      let requestedRedFirst = requestedRed.lexicographicallyPrecedes(requestedBlue)
      return historicalRedFirst == requestedRedFirst ? red - blue : blue - red
    }
  }

  static func scoreResiduals(
    _ games: [PredictorGame], prior: (PredictorGame, Date) -> [PredictorGame],
    predict: ([PredictorGame], PredictorGame, Date) -> PredictorScores?
  ) throws -> [ScoreResidual] {
    var samples = [ScoreResidual]()
    for game in games.suffix(48) {
      try Task.checkCancellation()
      guard let start = game.timing.start else { continue }
      let earlier = prior(game, start)
      let veterans = Set(earlier.flatMap { $0.red + $0.blue })
      guard earlier.count >= 8, (game.red + game.blue).allSatisfy({ veterans.contains($0) }),
        let prediction = predict(earlier, game, start) else { continue }
      samples.append(.init(game: game, red: Double(game.redPoints - prediction.red),
        blue: Double(game.bluePoints - prediction.blue)))
    }
    return samples
  }

  private static func opr(_ games: [PredictorGame], red: [Int], blue: [Int]) -> [Double]? {
    var estimates = [Int: Double]()
    var counts = [Int: Int]()
    let events = Dictionary(grouping: games.filter { !$0.playoff }, by: \.event)
    for code in events.keys.sorted() {
      guard let event = events[code] else { continue }
      let lineups = event.flatMap { [$0.red, $0.blue] }
      let points = event.flatMap { [Double($0.redPoints), Double($0.bluePoints)] }
      let teams = Set(lineups.joined()).sorted()
      guard lineups.count >= teams.count else { continue }
      let matrix = teams.flatMap { team in lineups.map { $0.contains(team) ? 1.0 : 0.0 } }
      guard let fit = RatingLeastSquares.solve(matrix: matrix, rows: lineups.count,
        columns: teams.count, observations: points, targets: 1)?.first else { continue }
      for (index, team) in teams.enumerated() {
        let n = lineups.filter { $0.contains(team) }.count
        estimates[team, default: 0] += Double(n) * fit[index]
        counts[team, default: 0] += n
      }
    }
    guard (red + blue).allSatisfy({ counts[$0] != nil }) else { return nil }
    return [red, blue].map { side in
      side.reduce(0) { $0 + estimates[$1, default: 0] / Double(counts[$1, default: 1]) }
    }
  }
}
