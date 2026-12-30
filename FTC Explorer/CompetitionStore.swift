import Foundation
import Observation

nonisolated struct ObservedResponse<Value: Sendable>: Sendable {
    let value: Value
    let observed: Date
}

// A cancelled caller stops waiting immediately. A shared request stays alive
// until its last consumer leaves.
@MainActor
private final class ResponseCache<Value: Sendable> {
    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<ObservedResponse<Value>, Error>]
    }

    private var saved: [String: (expires: ContinuousClock.Instant, response: ObservedResponse<Value>)] = [:]
    private var pending: [String: Flight] = [:]

    func cached(_ key: String) -> ObservedResponse<Value>? {
        guard let entry = saved[key], entry.expires > .now else { return nil }
        return entry.response
    }

    func get(_ key: String, seconds: Int = 120, cacheWhen: @escaping (Value) -> Bool = { _ in true },
             load: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try await observed(key, seconds: seconds, cacheWhen: cacheWhen, load: load).value
    }

    func observed(_ key: String, seconds: Int = 120, cacheWhen: @escaping (Value) -> Bool = { _ in true },
                  load: @escaping @MainActor () async throws -> Value) async throws -> ObservedResponse<Value> {
        try Task.checkCancellation()
        if let response = cached(key) { return response }
        let waiter = UUID()
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if pending[key] != nil {
                    pending[key]?.waiters[waiter] = continuation
                    return
                }
                let id = UUID()
                let task = Task {
                    let result: Result<ObservedResponse<Value>, Error>
                    do {
                        let value = try await load()
                        result = .success(.init(value: value, observed: .now))
                    } catch {
                        result = .failure(error)
                    }
                    guard let flight = pending[key], flight.id == id else { return }
                    pending[key] = nil
                    if case .success(let response) = result, cacheWhen(response.value) {
                        saved = saved.filter { $0.value.expires > .now }
                        if saved.count >= 40, let oldest = saved.min(by: { $0.value.expires < $1.value.expires }) {
                            saved[oldest.key] = nil
                        }
                        saved[key] = (.now.advanced(by: .seconds(seconds)), response)
                    }
                    for continuation in flight.waiters.values { continuation.resume(with: result) }
                }
                pending[key] = Flight(id: id, task: task, waiters: [waiter: continuation])
            }
        } onCancel: {
            Task { @MainActor in
                guard let continuation = self.pending[key]?.waiters.removeValue(forKey: waiter) else { return }
                continuation.resume(throwing: CancellationError())
                if let flight = self.pending[key], flight.waiters.isEmpty {
                    self.pending[key] = nil
                    flight.task.cancel()
                }
            }
        }
        try Task.checkCancellation()
        return response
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
    private let published = ResponseCache<RankingPage>()
    private let seasons = ResponseCache<[Int]>()

    // Retain selection checkpoints during this app session for strict as-of
    // views and backtesting. The ordinary response cache still owns fetching.
    private var selectionHistory: [String: [SelectionCheckpoint]] = [:]

    func recordSelection(_ result: PredictorEventLoad, season: Int) {
        guard let collection = result.collection else { return }
        let key = "\(season)/\(result.code)"
        if selectionHistory[key]?.last?.games == collection.games { return }
        if selectionHistory[key] == nil, selectionHistory.count >= 100,
           let oldest = selectionHistory.min(by: {
               ($0.value.last?.observed ?? .distantPast) < ($1.value.last?.observed ?? .distantPast)
           })?.key {
            selectionHistory[oldest] = nil
        }
        selectionHistory[key, default: []].append(
            SelectionCheckpoint(event: result.code, observed: .now, games: collection.games)
        )
        if let count = selectionHistory[key]?.count, count > 48 {
            selectionHistory[key]?.removeFirst(count - 48)
        }
    }

    func selectionCheckpoints(season: Int, codes: Set<String>) -> [SelectionCheckpoint] {
        codes.flatMap { selectionHistory["\(season)/\($0)"] ?? [] }
    }

    private let publicAllocations = ResponseCache<StrategyEventData.Allocation?>()

    func cachedPublicAllocation(_ event: String, season: Int) async throws -> StrategyEventData.Allocation? {
        try await publicAllocations.get("\(season)/\(event.uppercased())", seconds: 600) {
            try await self.publicAllocation(event, season: season)
        }
    }

    private let selectionAllocations = ResponseCache<FTCAdvancementAllocation?>()
    private let awardCache = ResponseCache<FTCAwards?>()

    func eventAwards(_ event: String, season: Int) async throws -> ObservedResponse<FTCAwards?> {
        try await awardCache.observed("\(season)/\(event.uppercased())") { [service] in
            try await service.selectionFeed("awards", event: event, season: season)
        }
    }

    private let selectionPoints = ResponseCache<[FTCAdvancementPoints]?>()
    private let selectionSources = ResponseCache<[FTCAdvancementSource]?>()
    private let selectionRosters = ResponseCache<FTCStrategyRoster?>()
    private let publishedDrafts = ResponseCache<PublishedDraftModel?>()
    private let lineups = ResponseCache<FTCOfficialAlliances?>()

    func officialAlliances(_ event: String, season: Int) async throws -> ObservedResponse<FTCOfficialAlliances?> {
        try await lineups.observed("\(season)/\(event.uppercased())") { [service] in
            try await service.selectionFeed("alliances", event: event, season: season)
        }
    }

    func outreachSnapshot(teams: [Int], start: String, final: Bool, cutoff: Date) async throws -> Outreach.Snapshot? {
        try await service.outreachSnapshot(teams: teams, start: start, final: final, cutoff: cutoff)
    }

    func draftPreferences(event: FTCEvent, season: Int, captains: Int?, cutoff: Date) async throws -> DraftLearning.Model? {
        guard let captains, let start = event.dateStart, let level = DraftFeatures.level(event) else { return nil }
        let day = String(start.prefix(10))
        guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let key = "\(season)/\(level)/\(captains)/\(day)/\(cutoff.timeIntervalSince1970)"
        let snapshot = try await publishedDrafts.get(key, seconds: 600) { [service] in
            try await service.draftSnapshot(season: season, level: level, captains: captains, before: day, cutoff: cutoff)
        }
        guard let snapshot, snapshot.eligible(season: season, level: level, captains: captains, before: day, cutoff: cutoff)
        else { return nil }
        return snapshot.model
    }

    private let selectionInvitations = ResponseCache<FTCAllianceInvitations?>()

    func advancementAllocation(_ event: String, season: Int) async throws -> ObservedResponse<FTCAdvancementAllocation?> {
        try await selectionAllocations.observed("\(season)/\(event.uppercased())") { [service] in
            try await service.selectionFeed("advancement", event: event, season: season)
        }
    }

    func advancementPoints(_ event: String, season: Int) async throws -> ObservedResponse<[FTCAdvancementPoints]?> {
        try await selectionPoints.observed("\(season)/\(event.uppercased())") { [service] in
            try await service.selectionFeed("advancementPoints", event: event, season: season)
        }
    }

    func advancementSources(_ event: String, season: Int) async throws -> ObservedResponse<[FTCAdvancementSource]?> {
        try await selectionSources.observed("\(season)/\(event.uppercased())") { [service] in
            try await service.selectionFeed("advancementSource", event: event, season: season)
        }
    }

    func advancementRoster(_ event: String, season: Int, page: Int) async throws -> ObservedResponse<FTCStrategyRoster?> {
        try await selectionRosters.observed("\(season)/\(event.uppercased())/\(page)", seconds: 600) { [service] in
            try await service.selectionFeed("eventTeams", event: event, season: season, page: page)
        }
    }

    func allianceInvitations(_ event: String, season: Int) async throws -> ObservedResponse<FTCAllianceInvitations?> {
        try await selectionInvitations.observed("\(season)/\(event.uppercased())") { [service] in
            try await service.selectionFeed("allianceSelection", event: event, season: season)
        }
    }

    private let directory = ResponseCache<TeamPage>()
    func teamPage(_ page: Int, season: Int?) async throws -> TeamPage {
        try await directory.get("\(season ?? 0)/\(page)", seconds: 600) { [service] in
            let response = try await service.fetchTeams(page: page, season: season)
            guard response.pageCurrent == page, season == nil || response.season == season else {
                throw FTCCompetitionError.invalidResponse
            }
            return response
        }
    }

    func rankingSeasons() async throws -> [Int] {
        try await seasons.get("published", seconds: 300) { [service] in
            try await service.fetchRankingSeasons()
        }
    }

    func leaderboard(season: Int?, metric: RankingMetric) async throws -> RankingPage {
        try await published.get("\(season ?? 0)/\(metric.rawValue)", seconds: 120) { [service] in
            let page = try await service.fetchRankingPage(season: season, metric: metric)
            await page.saveCopy(requestedSeason: season)
            return page
        }
    }

    func events(season: Int?, team: Int? = nil) async throws -> FTCEventList {
        try await observedEvents(season: season, team: team).value
    }

    func observedEvents(season: Int?, team: Int?) async throws -> ObservedResponse<FTCEventList> {
        let response = try await listings.observed("\(season ?? 0)/\(team ?? 0)", seconds: 600) { [service] in
            let list = try await service.fetchEvents(season: season, teamNumber: team)
            guard season == nil || season == list.season else { throw FTCCompetitionError.invalidResponse }
            return list
        }
        if season == nil { currentSeason = response.value.season }
        return response
    }

    func team(_ number: Int, season: Int) async throws -> Team {
        try await teams.get("\(season)/\(number)", seconds: 600) { [service] in
            try await service.fetchTeam(number: number, season: season)
        }
    }

    func matches(_ code: String, season: Int) async throws -> [FTCMatch] {
        try await observedMatches(code, season: season).value.matches
    }

    func observedMatches(_ event: String, season: Int) async throws -> ObservedResponse<FTCMatchResults> {
        let code = event.uppercased()
        return try await results.observed("\(season)/\(code)") { [service] in
            let response = try await service.fetchMatches(eventCode: code, season: season)
            guard response.season == season, response.eventCode.caseInsensitiveCompare(code) == .orderedSame else {
                throw FTCCompetitionError.invalidResponse
            }
            return response
        }
    }

    func schedule(_ code: String, season: Int, level: TournamentLevel) async throws -> [FTCMatch] {
        try await observedSchedule(code, season: season, level: level).value.schedule
    }

    func observedSchedule(_ event: String, season: Int, level: TournamentLevel) async throws
        -> ObservedResponse<FTCEventSchedule> {
        let code = event.uppercased()
        return try await schedules.observed("\(season)/\(code)/\(level.rawValue)") { [service] in
            let response = try await service.fetchSchedule(eventCode: code, level: level, season: season)
            guard response.season == season, response.level == level, response.eventCode.uppercased() == code else {
                throw FTCCompetitionError.invalidResponse
            }
            return response
        }
    }

    func rankings(_ code: String, season: Int) async throws -> [FTCRanking] {
        try await observedRankings(code, season: season).value.rankings
    }

    func observedRankings(_ code: String, season: Int) async throws -> ObservedResponse<FTCEventRankings> {
        let code = code.uppercased()
        return try await standings.observed("\(season)/\(code)") { [service] in
            let response = try await service.fetchRankings(eventCode: code, season: season)
            guard response.season == season, response.eventCode.uppercased() == code else {
                throw FTCCompetitionError.invalidResponse
            }
            return response
        }
    }

    func cachedRankings(_ code: String, season: Int, before cutoff: Date) -> [FTCRanking] {
        guard let response = standings.cached("\(season)/\(code.uppercased())"),
              response.observed < cutoff else { return [] }
        return response.value.rankings
    }

    func scores(_ code: String, season: Int, level: TournamentLevel) async throws -> FTCScoreDetails {
        try await observedScores(code, season: season, level: level).value
    }

    func observedScores(_ event: String, season: Int, level: TournamentLevel) async throws
        -> ObservedResponse<FTCScoreDetails> {
        let code = event.uppercased()
        return try await breakdowns.observed("\(season)/\(code)/\(level.rawValue)") { [service] in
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
        return try await histories.get("\(list.season)/\(team)", seconds: 60, cacheWhen: { !$0.partial }) {
            try await self.loadHistory(team: team, list: list)
        }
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
