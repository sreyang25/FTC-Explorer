import Foundation
import FoundationModels

nonisolated struct Fixture: Decodable, Sendable {
    let season: Int
    let event: FTCEvent
    let matches: [FTCMatch]
    let details: [FTCScoreDetails]
}
// These checks replace only the transport. The app's store, ratings,
// prediction, identity resolution and chat code run unchanged.
nonisolated let supabase = 0
nonisolated struct FTCAPIService: Sendable {
    let client: Int
    static let sample = try! JSONDecoder().decode(
        [Fixture].self,
        from: Data(
            contentsOf:
                URL(fileURLWithPath: CommandLine.arguments[1]))
    ).first { $0.event.code == "USCANOSJQ" }!
    static let schedule = try! JSONDecoder().decode(
        [FTCMatch].self,
        from: Data(
            """
            [{"tournamentLevel":"QUALIFICATION","matchNumber":31},
             {"tournamentLevel":"QUALIFICATION","matchNumber":32}]
            """.utf8))
    func fetchEvents(season: Int?, teamNumber: Int?) async throws -> FTCEventList {
        .init(season: 2026, events: [Self.sample.event])
    }
    func fetchTeam(number: Int, season: Int?) async throws -> Team {
        try JSONDecoder().decode(
            Team.self, from: Data("{\"teamNumber\":\(number),\"nameShort\":\"Scout \(number)\"}".utf8))
    }
    func fetchTeams(page: Int, season: Int?) async throws -> TeamPage {
        let teams = try await [fetchTeam(number: 12635, season: season), fetchTeam(number: 31579, season: season)]
        return .init(
            success: true, season: 2026, teams: teams, teamCountTotal: 2, teamCountPage: 2, pageCurrent: 1, pageTotal: 1
        )
    }
    func fetchMatches(eventCode: String, season: Int?) async throws -> FTCMatchResults {
        .init(season: 2026, eventCode: eventCode, level: nil, matches: Self.sample.matches)
    }
    func fetchRankings(eventCode: String, season: Int?) async throws -> FTCEventRankings {
        .init(season: 2026, eventCode: eventCode, rankings: [])
    }
    func fetchSchedule(eventCode: String, level: TournamentLevel, season: Int?) async throws -> FTCEventSchedule {
        .init(season: 2026, eventCode: eventCode, level: level, schedule: Self.schedule.filter { $0.level == level })
    }
    func fetchScores(eventCode: String, level: TournamentLevel, season: Int?) async throws -> FTCScoreDetails {
        Self.sample.details.first { $0.level == level }!
    }
    func fetchRankingPage(season: Int?, metric: RankingMetric) async throws -> RankingPage {
        if season == 2023 { try await Task.sleep(for: .seconds(2)) }
        if season == 2022 || season == 2021 { throw LeaderboardError.unpublished }
        return .init(
            season: season ?? 2026, metric: metric, published: 123, events: 1,
            rows: [
                .init(
                    rank: 1, team: 12635, name: nil, value: 78.4, matches: 5, observations: 50, event: "USCANOSJQ",
                    percentile: 100)
            ])
    }
    func fetchRankingSeasons() async throws -> [Int] { [2026] }
    func draftSnapshot(season: Int, level: String, captains: Int, before: String, cutoff: Date) async throws
        -> PublishedDraftModel?
    { nil }
    func outreachSnapshot(teams: [Int], start: String, final: Bool, cutoff: Date) async throws -> Outreach.Snapshot? {
        nil
    }
    func selectionFeed<Value: Decodable & Sendable>(_ name: String, event: String, season: Int, page: Int? = nil)
        async throws -> Value?
    { nil }
}
extension RankingPage {
    func saveCopy(requestedSeason: Int?) async {}

    static func saved(season: Int?, metric: RankingMetric) async -> Self? {
        guard season == 2022 else { return nil }
        return .init(season: 2022, metric: metric, published: 123, events: 1, rows: [
            .init(rank: 1, team: 12635, name: nil, value: 76.5, matches: 5, observations: 50,
                  event: "USCANOSJQ", percentile: 100)
        ])
    }
}

@main struct AskChecks {
    @MainActor static func main() async throws {
        let fixture = FTCAPIService.sample
        var event = EventSnapshot(event:fixture.event,season:fixture.season)
        event.results = fixture.matches
        event.reconcile()
        let received = Date(timeIntervalSince1970: 1_800_000_000)
        event.updated = received
        event.times["Results"] = received
        event.times["Scores · qual"] = received
        event.scoreFeeds = Dictionary(uniqueKeysWithValues: fixture.details.map { ($0.level.rawValue,$0) })
        let offline = event.savedSelection()
        precondition(offline.teams.count == 20 && offline.savedStrategy?.standingsConflict == true)
        let model = try await AllianceSelection.prepare(offline.checkpoints,season:fixture.season,
            event:fixture.event.code,cutoff:offline.loadedAt,snapshotDate:offline.loadedAt)
        precondition(model.matches == 25 && model.breakdownMatches == 25)
        let early = try await AllianceSelection.prepare(offline.checkpoints,season:fixture.season,
            event:fixture.event.code,cutoff:received.addingTimeInterval(-1),snapshotDate:offline.loadedAt)
        precondition(early.matches == 0)
        print("PASS offline selection · 25 qualifications with original result and score cutoff")
        let request = ScoutRequest(
            tools: [.matches], teams: ["Team #12635"], season: 2026,
            event: "USCANOSJQ", match: 1, playoff: false)
        let question = "Team 12635 Q1 USCANOSJQ 2026"
        let decoded = try ScoutRequest(request.generatedContent)
        precondition(decoded.tools == [.matches] && decoded.match == 1)
        let tools = ScoutTools()
        var chat = ScoutConversation()
        let (context, sources) = try await tools.lookup(request, question: question, chat: chat, myTeam: 0) { _ in }
        precondition(sources.count == 1 && context.match?.scoreRedFinal == 82 && context.match?.scoreBlueFinal == 56)
        precondition(sources[0].summary.contains("Autonomous total 23"))
        precondition(ScoutModel.supported("Red scored 82 points.", indices: [1], sources: sources))
        precondition(!ScoutModel.supported("Red scored 83 points.", indices: [1], sources: sources))
        precondition(!ScoutModel.supported("Red scored 82%.", indices: [1], sources: sources))
        precondition(!ScoutModel.supported("Red scored 82 points.", indices: [2], sources: sources))
        precondition(!ScoutModel.supported("A claim", indices: [1], sources: []))

        chat.context = context
        chat.turns.append(ScoutTurn(question: question, sources: sources))
        chat.turns.append(ScoutTurn(question: "Which one?", answer: "Which result do you mean?"))
        func followUp(_ plan: ScoutRequest, _ text: String) async throws -> (ScoutContext, [ScoutEvidence]) {
            try await tools.lookup(plan, question: text, chat: chat, myTeam: 0) { _ in }
        }
        let (focus, previous) = try await followUp(.init(tools: [.previous], teams: [], source: 1), "The first")
        precondition(focus.teams == [12635] && previous.first?.id == sources.first?.id)
        let (_, more) = try await followUp(.init(tools: [.matches], teams: []), "Their opponents?")
        precondition(more[0].summary == sources[0].summary)
        let (_, recent) = try await followUp(
            .init(tools: [.matches], teams: [], listMatches: true), "Their recent matches?")
        precondition(recent.count == 5)
        let schedule = FTCAPIService.schedule
        let next = ScoutContext(season: 2026, event: "USCANOSJQ", match: schedule[1])
        let games = try await tools.matches(
            .init(tools: [.schedule], teams: []), context: next,
            event: FTCAPIService.sample.event, season: 2026, scheduled: true)
        precondition(games.count == 1 && games[0].context.match == schedule[1])
        let teams = ["12635", "31579"]
        let (_, stats) = try await followUp(.init(tools: [.performance], teams: teams), "Compare 12635 with 31579")
        precondition(stats.count == 2 && stats[0].summary.contains("8–0–1") && stats[1].summary.contains("5–4–1"))
        let (_, prediction) = try await followUp(.init(tools: [.prediction], teams: teams), "12635 vs 31579")
        precondition(prediction[0].kind == .forecast && prediction[0].summary.contains("Projected score"))
        let (_, ranked) = try await followUp(.init(tools: [.worldRanking], teams: [], metrics: [.autonomous]), "Auto?")
        precondition(ranked[0].title.contains("Autonomous"))
        let (_, name) = try await followUp(.init(tools: [.team], teams: ["Scout 12635"]), "Scout 12635")
        precondition(name.first?.title.contains("12635") == true)
        for bad in [
            ScoutRequest(tools: [.team], teams: ["Scout"]), ScoutRequest(tools: [.previous], teams: [], source: 0),
            ScoutRequest(tools: [.team], teams: ["77777"]), ScoutRequest(tools: [.matches], teams: [], match: 999),
            ScoutRequest(tools: [.team], teams: [], season: 2035),
        ] {
            do {
                _ = try await followUp(bad, "Scout")
                fatalError("Expected a clarification")
            } catch is ScoutClarification {}
        }
        let history = ScoutHistory(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
        let assistant = ScoutAssistant(history: history)
        assistant.open(context)
        assistant.submit(question, myTeam: 0, lookup: request)
        assistant.stop()
        try await Task.sleep(for: .milliseconds(100))
        precondition(assistant.chat.turns.isEmpty && assistant.pending == nil)
        assistant.submit(question, myTeam: 0, lookup: request)
        while assistant.pending != nil { try await Task.sleep(for: .milliseconds(20)) }
        let restored = try history.load()
        precondition(restored[0].turns[0].sources.first?.id == assistant.chat.turns[0].sources.first?.id)
        assistant.delete(restored[0].id)
        let left = try history.load()
        precondition(left.isEmpty && assistant.chat.turns.isEmpty)
        if assistant.unavailable != nil {
            assistant.submit("12635 31579 24409 22994 1234", myTeam: 0)
            precondition(assistant.error != nil && assistant.pending == nil)
            assistant.submit("#12635, 31579", myTeam: 0)
            while assistant.pending != nil { try await Task.sleep(for: .milliseconds(20)) }
            precondition(assistant.chat.turns.last?.sources.count == 2)
        }
        try await responseChecks(history: history)
        print(
            "PASS Ask lookups, score details, citations, follow-ups, comparison, schedule, prediction, cancellation and history"
        )
        print("Language model availability:", SystemLanguageModel.default.availability)
    }

    @MainActor static func responseChecks(history: ScoutHistory) async throws {
        let question = "Which ftc team is best nOPR"
        let unavailable = ScoutAssistant.Model(availability: { "Model is unavailable" }, plan: { _, _, _ in
            fatalError("The leaderboard shortcut should not invoke the model")
        })
        let assistant = ScoutAssistant(history: history, model: unavailable)
        assistant.submit(question, myTeam: 0)
        try await settle(assistant)
        let result = assistant.chat.turns.last
        precondition(result?.answer.contains("#12635 ranks first") == true)
        precondition(result?.answer.contains("78.4") == true && result?.answer.contains("2026–2027") == true)
        guard case .rankings(.np) = result?.sources.first?.destination else { fatalError("Expected a rankings link") }
        precondition(ScoutTools.WorldLeader("Which FTC team is best nOPR at my tournament?") == nil)
        precondition(ScoutTools.WorldLeader("Who has the highest autonomous OPR worldwide?")?.metric == .auto)

        assistant.submit("Which team has the highest NP OPR in 2022?", myTeam: 0)
        try await settle(assistant)
        precondition(assistant.chat.turns.last?.answer.contains("Saved rankings published") == true)
        precondition(assistant.chat.turns.last?.answer.contains("76.5") == true)
        let count = assistant.chat.turns.count
        assistant.submit("Who has highest nOPR in 2021?", myTeam: 0)
        try await settle(assistant)
        precondition(assistant.canRetry && assistant.chat.turns.count == count)

        let stalled = ScoutAssistant.Model(availability: { nil }, plan: { _, _, _ in
            await withCheckedContinuation { continuation in
                // The provider finishes after its caller has already been cancelled.
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    continuation.resume(returning: ScoutRequest(tools: [.terminology], teams: []))
                }
            }
        }, explain: { _, _, _ in fatalError("Cancelled plan should not be summarized") })
        let limited = ScoutAssistant(history: history, model: stalled,
                                     limits: .init(planning: .milliseconds(50), lookup: .milliseconds(250)))
        limited.submit("What does OPR measure?", myTeam: 0)
        try await settle(limited)
        precondition(limited.canRetry && limited.draft == "What does OPR measure?" && limited.status == nil)
        limited.retry()
        limited.stop()
        precondition(limited.draft == "What does OPR measure?")
        limited.submit(question, myTeam: 0)
        try await settle(limited)
        try await Task.sleep(for: .milliseconds(400))
        precondition(limited.error == nil && limited.chat.turns.count == 1)
        precondition(limited.chat.turns[0].question == question)
        limited.submit("Who has highest nOPR in 2023?", myTeam: 0)
        try await settle(limited)
        precondition(limited.canRetry && limited.error?.contains("rankings took too long") == true)

        let slowSummary = ScoutAssistant.Model(availability: { nil }, plan: { _, _, _ in
            ScoutRequest(tools: [.terminology], teams: [])
        }, explain: { _, _, _ in
            try await Task.sleep(for: .seconds(2))
            return ("Late answer", nil)
        })
        let withEvidence = ScoutAssistant(history: history, model: slowSummary,
                                          limits: .init(summary: .milliseconds(50)))
        withEvidence.submit("Explain OPR", myTeam: 0)
        try await settle(withEvidence)
        precondition(withEvidence.canRetry && withEvidence.chat.turns.last?.sources.count == 1)
        withEvidence.retry()
        try await settle(withEvidence)
        precondition(withEvidence.chat.turns.count == 1 && withEvidence.chat.turns[0].answer.isEmpty)
        print("PASS direct leaderboard, cached result, lookup deadline, stalled plan, Stop, retry, and retained evidence")
    }

    @MainActor static func settle(_ assistant: ScoutAssistant) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while assistant.pending != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(assistant.pending == nil, "Ask stayed busy")
    }
}
