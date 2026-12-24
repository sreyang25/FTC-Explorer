import Foundation
import Observation

// Share in-flight tasks between tabs. A failed request never enters the cache.
@MainActor
private final class ResponseCache<Value: Sendable> {
    private var saved: [String: (expires: ContinuousClock.Instant, value: Value)] = [:]
    private var pending: [String: Task<Value, Error>] = [:]

    func get(_ key: String, seconds: Int = 120,
             load: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        if let entry = saved[key], entry.expires > .now { return entry.value }
        if let task = pending[key] { return try await task.value }
        let task = Task { try await load() }
        pending[key] = task
        defer { pending[key] = nil }
        let value = try await task.value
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
            try await service.fetchMatches(eventCode: code, season: season)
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
            try await service.fetchScores(eventCode: code, level: level, season: season)
        }
    }

    func history(team: Int, season: Int?) async throws -> TeamSeason {
        let list = try await events(season: season, team: team)
        var competitions: [TeamCompetition] = []
        var seen = Set<String>()
        // At most two requests at once. Upcoming events have no results to summarize.
        for event in list.events.sorted(by: { ($0.dateStart ?? "") > ($1.dateStart ?? "") })
            where seen.insert(event.code).inserted {
            try Task.checkCancellation()
            var rows: [FTCMatch]? = []
            var ranks: [FTCRanking]? = []
            if !event.upcoming {
                async let games = try? matches(event.code, season: list.season)
                async let table = try? rankings(event.code, season: list.season)
                (rows, ranks) = await (games, table)
            }
            let played = (rows ?? []).compactMap { TeamAppearance($0, team: team) }
            competitions.append(TeamCompetition(
                event: event, ranking: ranks?.first { $0.teamNumber == team },
                matches: played.reversed(), resultsFailed: rows == nil, rankingsFailed: ranks == nil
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
