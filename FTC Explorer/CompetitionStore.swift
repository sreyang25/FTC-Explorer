import Foundation
import Observation

// Share in-flight tasks between tabs. A failed request never enters the cache.
@MainActor
private final class ResponseCache<Value: Sendable> {
    private var saved: [String: (expires: ContinuousClock.Instant, value: Value)] = [:]
    private var pending: [String: Task<Value, Error>] = [:]

    func get(_ key: String, seconds: Int = 120,
             cacheWhen: (Value) -> Bool = { _ in true },
             load: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        if let entry = saved[key], entry.expires > .now { return entry.value }
        if let task = pending[key] { return try await task.value }
        let task = Task { try await load() }
        pending[key] = task
        defer { pending[key] = nil }
        let value = try await task.value
        guard cacheWhen(value) else { return value }
        saved = saved.filter { $0.value.expires > .now }
        if saved.count >= 40, let oldest = saved.min(by: { $0.value.expires < $1.value.expires }) {
            saved[oldest.key] = nil
        }
        saved[key] = (.now.advanced(by: .seconds(seconds)), value)
        return value
    }
}

@Observable @MainActor
final class CompetitionStore {
    static let shared = CompetitionStore()
    private(set) var currentSeason: Int?
    private let service = FTCAPIService(client: supabase)
    private let listings = ResponseCache<FTCEventList>()
    private let results = ResponseCache<FTCMatchResults>()
    private let schedules = ResponseCache<FTCEventSchedule>()
    private let standings = ResponseCache<FTCEventRankings>()
    private let breakdowns = ResponseCache<FTCScoreDetails>()
    private let teams = ResponseCache<Team>()
    private let histories = ResponseCache<TeamSeason>()
    private let scoutStats = ResponseCache<ScoutQuickStats>()
    private var cachedEventRatingSamples: [Int: [String: EventRatingSamples]] = [:]
    private(set) var ratingCacheRevision = 0

    func scoutQuickStats(team: Int, season: Int) async throws -> ScoutQuickStats {
        try await scoutStats.get("\(season)/\(team)", seconds: 600) {
            try await ScoutQuickStats.fetch(team: team, season: season)
        }
    }

    func events(season: Int?, team: Int? = nil) async throws -> FTCEventList {
        let response = try await listings.get("\(season ?? 0)/\(team ?? 0)", seconds: 600) { [service] in
            try await service.fetchEvents(season: season, teamNumber: team)
        }
        if season == nil { currentSeason = response.season }
        return response
    }

    func team(_ number: Int, season: Int) async throws -> Team {
        try await teams.get("\(season)/\(number)", seconds: 600) { [service] in
            try await service.fetchTeam(number: number, season: season)
        }
    }

    func matches(_ code: String, season: Int) async throws -> [FTCMatch] {
        try await results.get("\(season)/\(code)") { [service] in
            let response = try await service.fetchMatches(eventCode: code, season: season)
            guard response.season == season, response.eventCode.caseInsensitiveCompare(code) == .orderedSame else {
                throw FTCCompetitionError.invalidResponse
            }
            return response
        }.matches
    }

    func schedule(_ code: String, season: Int, level: TournamentLevel) async throws -> [FTCMatch] {
        try await schedules.get("\(season)/\(code)/\(level.rawValue)") { [service] in
            try await service.fetchSchedule(eventCode: code, level: level, season: season)
        }.schedule
    }

    func rankings(_ code: String, season: Int) async throws -> [FTCRanking] {
        try await standings.get("\(season)/\(code)") { [service] in
            try await service.fetchRankings(eventCode: code, season: season)
        }.rankings
    }

    func scores(_ code: String, season: Int, level: TournamentLevel) async throws -> FTCScoreDetails {
        try await breakdowns.get("\(season)/\(code)/\(level.rawValue)") { [service] in
            let response = try await service.fetchScores(eventCode: code, level: level, season: season)
            guard response.season == season, response.level == level,
                  response.eventCode.caseInsensitiveCompare(code) == .orderedSame else {
                throw FTCCompetitionError.invalidResponse
            }
            return response
        }
    }

    func history(team: Int, season: Int?) async throws -> TeamSeason {
        let list = try await events(season: season, team: team)
        let value = try await histories.get("\(list.season)/\(team)", seconds: 60, cacheWhen: { !$0.partial }) {
            try await self.loadHistory(team: team, list: list)
        }
        cacheRatings(from: value)
        return value
    }

    func worldRatingSnapshot(season: Int) -> WorldPercentiles? {
        _ = ratingCacheRevision
        guard let events = cachedEventRatingSamples[season], !events.isEmpty else { return nil }
        var accumulator = WorldRatingAccumulator()
        for samples in events.values { accumulator.include(samples) }
        return accumulator.finishByBestEvent(season: season, checkedEvents: events.count)
    }

    private func cacheRatings(from history: TeamSeason) {
        var seasonSamples = cachedEventRatingSamples[history.season] ?? [:]
        var changed = false
        for event in history.competitions {
            guard let ratings = event.ratings else { continue }
            var samples: EventRatingSamples = [
                .opr: ratings.allianceOPRs,
                .dpr: ratings.allianceDPRs
            ]
            for (key, values) in ratings.componentOPRs { samples[.component(key)] = values }
            seasonSamples[event.event.code.uppercased()] = samples
            changed = true
        }
        guard changed else { return }
        cachedEventRatingSamples[history.season] = seasonSamples
        ratingCacheRevision += 1
    }

    private func loadHistory(team: Int, list: FTCEventList) async throws -> TeamSeason {
        var competitions: [TeamCompetition] = []
        var seen = Set<String>()
        // At most two requests at once. Upcoming events have no results to summarize.
        for event in list.events.sorted(by: { ($0.dateStart ?? "") > ($1.dateStart ?? "") })
            where seen.insert(event.code).inserted {
            try Task.checkCancellation()
            let upcoming = event.upcoming
            var rows: [FTCMatch]? = []
            var ranks: [FTCRanking]? = []
            if !upcoming {
                async let games = try? matches(event.code, season: list.season)
                async let table = try? rankings(event.code, season: list.season)
                (rows, ranks) = await (games, table)
            }
            let played = (rows ?? []).compactMap { TeamAppearance($0, team: team) }
            var ratings: EventRatings?
            var analyticsFailed = false
            if !upcoming, let rows {
                let season = list.season
                let code = event.code
                let hasQualificationResults = rows.contains { $0.level == .qualification && $0.complete }
                let needsBreakdown = hasQualificationResults && EventRatings.supportsComponents(season: season)
                async let qualificationSchedule = try? schedule(code, season: season, level: .qualification)
                async let qualificationScores = needsBreakdown
                    ? try? scores(code, season: season, level: .qualification) : nil
                let (publishedSchedule, breakdown) = await (qualificationSchedule, qualificationScores)
                analyticsFailed = publishedSchedule == nil || (needsBreakdown && breakdown == nil)
                try Task.checkCancellation()
                ratings = await EventRatings.calculate(team: team, season: season, eventCode: code,
                                                       matches: rows, schedule: publishedSchedule, breakdown: breakdown)
            }
            competitions.append(TeamCompetition(
                event: event, ranking: ranks?.first { $0.teamNumber == team },
                matches: played.reversed(), resultsFailed: rows == nil, rankingsFailed: ranks == nil,
                ratings: ratings, analyticsFailed: analyticsFailed
            ))
        }
        return TeamSeason(season: list.season, competitions: competitions)
    }
}

@Observable @MainActor
final class CompetitionLoad<Value> {
    private(set) var value: Value?
    private(set) var error: String?
    private var generation = 0
    private var activeKey: String?
    var retry = 0

    func run(key: String = "", _ load: () async throws -> Value) async {
        generation += 1
        let request = generation
        error = nil
        // Keep the list and scroll position intact when returning from a detail screen.
        if activeKey != key { value = nil }
        activeKey = key
        do {
            let result = try await load()
            guard request == generation, !Task.isCancelled else { return }
            value = result
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            value = nil
            self.error = error.localizedDescription
        }
    }
}
