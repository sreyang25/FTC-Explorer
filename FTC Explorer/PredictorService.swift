import Foundation

nonisolated struct MatchPrediction: Sendable {
  let forecast: PredictorForecast
  let season: Int
  let cutoff: Date
  let listedEvents, loadedEvents, missingDetails: Int
  let exclusions: [PredictorExclusion: Int]
  let cachedQualAverage: [Int: Double]

  @concurrent static func calculate(
    games: [PredictorGame], request: PredictionRequest, listed: Int, loaded: Int,
    missingDetails: Int, exclusions: [PredictorExclusion: Int], averages: [Int: Double]
  ) async throws -> Self {
    let forecast = try PredictorEngine.forecast(games, request: request)
    return .init(forecast: forecast, season: request.season, cutoff: request.cutoff,
      listedEvents: listed, loadedEvents: loaded, missingDetails: missingDetails,
      exclusions: exclusions, cachedQualAverage: averages)
  }
}

extension CompetitionStore {
  func prediction(red: [Int], blue: [Int], season: Int?) async throws -> MatchPrediction {
    let year: Int
    if let season { year = season }
    else if let currentSeason { year = currentSeason }
    else { year = try await events(season: nil).season }
    guard PredictionRequest(season: year, red: red, blue: blue, cutoff: .now).balanced else {
      throw FTCCompetitionError.invalidRequest
    }
    var listings = [String: FTCEvent]()
    var attendance = [PredictorAttendance]()
    // At most four team listings in flight, sharing the existing season cache.
    try await withThrowingTaskGroup(of: (Int, ObservedResponse<FTCEventList>).self) { tasks in
      for team in red + blue {
        tasks.addTask { (team, try await self.observedEvents(season: year, team: team)) }
      }
      for try await (team, response) in tasks {
        for event in response.value.events where !event.upcoming {
          let code = event.code.uppercased()
          listings[code] = event
          attendance.append(.init(season: year, team: team, event: code, observed: response.observed))
        }
      }
    }
    try Task.checkCancellation()

    var history = [PredictorGame]()
    var exclusions = [PredictorExclusion: Int]()
    var loaded = Set<String>()
    var missing = 0
    var firstFailure: Error?
    // Two events at a time. Each event needs at most two score feeds.
    let ordered = listings.values.sorted { $0.code < $1.code }
    for index in stride(from: 0, to: ordered.count, by: 2) {
      try Task.checkCancellation()
      try await withThrowingTaskGroup(of: PredictorEventLoad.self) { tasks in
        for event in ordered[index..<min(index + 2, ordered.count)] {
          tasks.addTask { try await self.loadPredictorEvent(event, year: year) }
        }
        for try await result in tasks {
          if let collection = result.collection {
            loaded.insert(result.code)
            history.append(contentsOf: collection.games)
            exclusions.merge(collection.exclusions, uniquingKeysWith: +)
          }
          if firstFailure == nil { firstFailure = result.failure }
          missing += result.missingDetails
        }
      }
    }
    if loaded.isEmpty, let firstFailure { throw firstFailure }

    let cutoff = Date.now
    var averages = [Int: Double]()
    for code in loaded.sorted() {
      for row in cachedRankings(code, season: year, before: cutoff) {
        if let team = row.teamNumber, (red + blue).contains(team), let average = row.qualAverage {
          averages[team] = max(averages[team] ?? average, average)
        }
      }
    }
    return try await MatchPrediction.calculate(games: history,
      request: .init(season: year, red: red, blue: blue, cutoff: cutoff, attendance: attendance),
      listed: listings.count, loaded: loaded.count, missingDetails: missing,
      exclusions: exclusions, averages: averages)
  }

  func loadPredictorEvent(
    _ event: FTCEvent, year: Int, qualificationsOnly: Bool = false
  ) async throws -> PredictorEventLoad {
    let code = event.code.uppercased()
    let rows: ObservedResponse<FTCMatchResults>
    do {
      rows = try await observedMatches(code, season: year)
    } catch {
      try Task.checkCancellation()
      return .init(code: code, collection: nil, missingDetails: 0, failure: error)
    }
    let tiedPlayoff = !qualificationsOnly && rows.value.matches.contains {
      $0.level == .playoff && $0.complete && $0.scoreRedFinal == $0.scoreBlueFinal
        && $0.redWins != true && $0.blueWins != true
    }
    let schedule = tiedPlayoff ? try? await observedSchedule(code, season: year, level: .playoff) : nil
    try Task.checkCancellation()
    let matches = qualificationsOnly ? rows.value.matches.filter { $0.level == .qualification } : rows.value.matches
    let levels = Set(matches.filter(\.complete).compactMap(\.level))
    let feeds = try await withThrowingTaskGroup(of: ObservedResponse<FTCScoreDetails>?.self) { tasks in
      for level in levels {
        tasks.addTask {
          do { return try await self.observedScores(code, season: year, level: level) }
          catch { try Task.checkCancellation(); return nil }
        }
      }
      var feeds = [(FTCScoreDetails, Date?)]()
      for try await feed in tasks {
        if let feed, !feed.value.matchScores.isEmpty { feeds.append((feed.value, feed.observed)) }
      }
      return feeds
    }
    try Task.checkCancellation()
    return .init(code: code,
      collection: .collect(season: year, event: event, matches: matches,
        observed: rows.observed, details: feeds, playoffSchedule: schedule.map { ($0.value, $0.observed) }),
      missingDetails: levels.count - feeds.count, failure: nil, matches: rows.value.matches)
  }
}

nonisolated struct PredictorEventLoad: Sendable {
  let code: String
  let collection: PredictorCollection?
  let missingDetails: Int
  let failure: Error?
  var matches: [FTCMatch] = []
}
