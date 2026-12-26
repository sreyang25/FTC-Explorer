import Foundation

nonisolated struct MatchPrediction: Sendable {
  let forecast: SkillForecast
  let scores: PredictorScores?
  let experience: [Int: Int]
  let loaded, events, matches, excluded, missingDetails: Int
  let season: Int
  let marginErrors: [Double]
  static let candidate = SkillCandidate.classic

  @concurrent static func calculate(
    games: [PredictorGame], red: [Int], blue: [Int], season: Int,
    loaded: Int, events: Int, excluded: Int, missingDetails: Int
  ) async throws -> Self {
    let now = Date.now.timeIntervalSince1970
    let history = PredictorGame.prefix(games, season: season, before: now)
    try Task.checkCancellation()
    let forecast = PredictorSkill.forecast(history, red: red, blue: blue, at: now, model: candidate)
    let scores = PredictorScores.calculate(history, red: red, blue: blue)
    // Walk forward using only results in the current event union that
    // had become available. Cap the calibration sample for on-device use.
    var marginErrors = [Double]()
    if red.count == 2 {
      for game in history.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }).suffix(48) {
        try Task.checkCancellation()
        let prefix = PredictorGame.prefix(history, season: season, before: game.start)
        guard prefix.count >= 8,
          (game.red + game.blue).allSatisfy({ t in
            prefix.contains { $0.red.contains(t) || $0.blue.contains(t) }
          }),
          let earlier = PredictorScores.calculate(
            prefix, red: game.red, blue: game.blue, components: false)
        else { continue }
        marginErrors.append(
          Double((game.redPoints - game.bluePoints) - (earlier.red - earlier.blue)))
      }
    }
    var experience = [Int: Int]()
    for g in history { for t in g.red + g.blue { experience[t, default: 0] += 1 } }
    return Self(
      forecast: forecast, scores: scores, experience: experience, loaded: loaded, events: events,
      matches: history.count, excluded: excluded, missingDetails: missingDetails, season: season,
      marginErrors: marginErrors)
  }
}

extension CompetitionStore {
  func prediction(red: [Int], blue: [Int], season: Int?) async throws -> MatchPrediction {
    guard red.count == blue.count, (1...2).contains(red.count),
      Set(red + blue).count == red.count * 2
    else { throw FTCCompetitionError.invalidResponse }
    var listings = [String: FTCEvent]()
    var year = season
    for team in red + blue {
      let response = try await events(season: year, team: team)
      year = response.season
      for event in response.events where !event.upcoming {
        listings[event.code.uppercased()] = event
      }
    }
    guard let year else { throw FTCCompetitionError.invalidResponse }
    var history = [PredictorGame]()
    var loaded = 0
    var excluded = 0
    var missing = 0
    for event in listings.values.sorted(by: { $0.code < $1.code }) {
      try Task.checkCancellation()
      guard let rows = try? await matches(event.code, season: year) else { continue }
      loaded += 1
      var detail = [FTCScoreDetails]()
      for level in [TournamentLevel.qualification, .playoff]
      where rows.contains(where: { $0.complete && $0.level == level })
        && EventRatings.supportsComponents(season: year)
      {
        if let data = try? await scores(event.code, season: year, level: level) {
          detail.append(data)
        } else {
          missing += 1
        }
      }
      let games = PredictorGame.collect(season: year, event: event, matches: rows, details: detail)
      history += games
      excluded += rows.filter(\.complete).count - games.count
    }
    try Task.checkCancellation()
    if loaded == 0 && !listings.isEmpty { throw FTCCompetitionError.invalidResponse }
    return try await MatchPrediction.calculate(
      games: history, red: red, blue: blue, season: year,
      loaded: loaded, events: listings.count, excluded: excluded, missingDetails: missing)
  }
}
