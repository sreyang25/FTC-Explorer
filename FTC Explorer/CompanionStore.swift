import Foundation
import Supabase
import SwiftData
import UserNotifications

@Model final class CompanionRecord {
    @Attribute(.unique) var key: String
    @Attribute(.externalStorage) var data: Data
    init(key: String, data: Data) {
        self.key = key
        self.data = data
    }
}

nonisolated struct TeamWorkspace: Codable {
    let id: UUID
    let team: Int
    let owner: Bool
    let code: String?
    let verified: Bool
}

nonisolated struct PracticeRun: Codable, Identifiable {
    var id = UUID()
    var at = Date.now
    var routine = ""
    var attempts = 10
    var successes = 0
    var seconds = ""
    var notes = ""
}

nonisolated struct FilmClip: Codable, Identifiable {
    var id = UUID()
    let team: Int
    let match, title, url: String
    let start, end: Int
}

nonisolated struct FieldPlan: Codable {
    var routes: [Int: [CGPoint]] = [:]
    var delays: [Int: Int] = [:]
    var confirmed = Set<Int>()
}

nonisolated struct TeamNotebook: Codable {
    var workspace: TeamWorkspace?
    var reports: [UUID: ScoutObservation] = [:]
    var pending = Set<UUID>()
    var statuses: [UUID: String] = [:]
    var shared: [ScoutObservation] = []
    var passport = ""
    var role = "Drive coach"
    var scouts = 1
    var pins: [String: Set<Int>] = [:]
    var excluded: [String: Set<Int>] = [:]
    var picks: [String: [Int]] = [:]
    var plans: [String: FieldPlan] = [:]
    var practice: [PracticeRun] = []
    var clips: [String: [FilmClip]] = [:]
    var checklist: [String: Bool] = [:]
    var all: [ScoutObservation] {
        let local = reports.values.filter { !$0.withdrawn && statuses[$0.id] != "Rejected" }
        return (Array(local) + shared.filter { reports[$0.id] == nil && !$0.withdrawn }).sorted { $0.at > $1.at }
    }
}

@Observable @MainActor final class CompanionStore {
    static let shared = CompanionStore()
    private var container: ModelContainer?
    private var records: [String: CompanionRecord] = [:]
    private var unreadable = Set<String>()
    private(set) var team = 0
    var library = [String: EventSnapshot]()
    var selected = ""
    var notebook = TeamNotebook()
    var community: [RobotIntelligence] = []
    var suggestions: [FTCEvent] = []
    var year = 0
    var loading = false
    var syncing = false
    var message: String?
    var syncMessage: String?
    var storageError: String?
    var active: EventSnapshot? { library[selected] }
    var contributing: Bool {
        get { UserDefaults.standard.object(forKey: "communityEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "communityEnabled") }
    }
    init() {
        do {
            let db = try ModelContainer(for: CompanionRecord.self)
            container = db
            for item in try db.mainContext.fetch(FetchDescriptor<CompanionRecord>()) { records[item.key] = item }
            for (key, entry) in records where key.hasPrefix("event/") {
                if let snapshot = try? JSONDecoder().decode(EventSnapshot.self, from: entry.data) {
                    library[snapshot.id] = snapshot
                } else {
                    storageError = "A saved event needs to be downloaded again."
                }
            }
            community = (try? read("community")) ?? []
            switchTeam(UserDefaults.standard.integer(forKey: "scoutingTeam"))
        } catch { storageError = "Couldn’t open saved competition data. \(error.localizedDescription)" }
    }
    private func read<T: Decodable>(_ key: String) throws -> T? {
        try records[key].map { try JSONDecoder().decode(T.self, from: $0.data) }
    }
    private func write<T: Encodable>(_ value: T, _ key: String) {
        guard let context = container?.mainContext else { return }
        do {
            let data = try JSONEncoder().encode(value)
            if let record = records[key] {
                record.data = data
            } else {
                let record = CompanionRecord(key: key, data: data)
                records[key] = record
                context.insert(record)
            }
            try context.save()
        } catch { storageError = "Changes haven’t been saved. \(error.localizedDescription)" }
    }
    func save() { if team > 0 && !unreadable.contains("team/\(team)") { write(notebook, "team/\(team)") } }
    func select(_ id: String) {
        selected = id
        UserDefaults.standard.set(id, forKey: "activeEvent/\(team)")
    }
    func switchTeam(_ number: Int) {
        team = number
        selected = UserDefaults.standard.string(forKey: "activeEvent/\(number)") ?? ""
        notebook = TeamNotebook()
        suggestions = []
        message = nil
        syncMessage = nil
        do { notebook = try read("team/\(number)") ?? TeamNotebook() } catch {
            unreadable.insert("team/\(number)")
            storageError = "Notebook could not be decoded. \(error.localizedDescription)"
        }
    }
    func discover() async {
        let number = team
        guard number > 0 else { return }
        do {
            let list = try await CompetitionStore.shared.events(season: nil, team: number)
            guard number == team else { return }
            year = list.season
            let today = Date.now.formatted(.iso8601.year().month().day())
            suggestions = list.events.sorted {
                let a = $0.dateEnd ?? $0.dateStart ?? ""
                let b = $1.dateEnd ?? $1.dateStart ?? ""
                if (a < today) != (b < today) { return a >= today }
                return a < today ? a > b : a < b
            }
            if let current = active {
                await download(current.event, season: current.season)
            } else if let first = suggestions.first {
                await download(first, season: year)
            }
        } catch { if team == number { message = "Event list unavailable. Saved events still work offline." } }
    }
    func refresh() async {
        if let s = active { await download(s.event, season: s.season) } else { await discover() }
    }
    private func store(_ s: EventSnapshot) {
        library[s.id] = s
        write(s, "event/" + s.id)
    }
    func download(_ event: FTCEvent, season: Int) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        message = nil
        let number = team
        let api = CompetitionStore.shared
        let code = event.code
        var snapshot = EventSnapshot(event: event, season: season)
        let old = library[snapshot.id]
        snapshot = old ?? snapshot
        async let results = try? api.observedMatches(code, season: season)
        async let quals = try? api.observedSchedule(code, season: season, level: .qualification)
        async let playoffs = try? api.observedSchedule(code, season: season, level: .playoff)
        async let standings = try? api.observedRankings(code, season: season)
        async let teams = try? api.advancementRoster(code, season: season, page: 1)
        async let alliances = try? api.officialAlliances(code, season: season)
        let (r, q, p, f, t, a) = await (results, quals, playoffs, standings, teams, alliances)
        guard !Task.isCancelled, team == number else { return }
        guard r != nil || q != nil || p != nil || f != nil || t?.value != nil else {
            message = "Couldn’t refresh \(code). Any saved copy is unchanged."
            return
        }
        snapshot.issues = []
        if let r {
            snapshot.results = r.value.matches
            snapshot.times["Results"] = r.observed
        } else {
            snapshot.issues.append("Results")
        }
        if let q {
            snapshot.fixtures = q.value.schedule
            snapshot.times["Qualifications"] = q.observed
        } else {
            snapshot.issues.append("Qualifications")
        }
        if let p {
            snapshot.playoffs = p.value.schedule
            snapshot.times["Playoffs"] = p.observed
        } else {
            snapshot.issues.append("Playoffs")
        }
        if let f {
            snapshot.ranks = f.value.rankings
            snapshot.times["Standings"] = f.observed
        } else {
            snapshot.issues.append("Standings")
        }
        if let members = t?.value?.teams {
            snapshot.roster = members.map(\.teamNumber)
            if let count = t?.value?.pageTotal, count > 1 {
                for page in 2...count {
                    if let extra = try? await api.advancementRoster(code, season: season, page: page).value?.teams
                    {
                        snapshot.roster += extra.map(\.teamNumber)
                    } else {
                        snapshot.issues.append("Roster")
                        break
                    }
                }
            }
        }
        if let rows = a?.value?.alliances {
            snapshot.selected = rows.flatMap { row in
                ["captain", "round1"].compactMap { key -> Int? in
                    if case .number(let n) = row[key] { return Int(exactly: n) }
                    return nil
                }
            }
        }
        guard team == number, !Task.isCancelled else { return }
        snapshot.updated = .now
        snapshot.reconcile()
        if old?.games != snapshot.games { snapshot.outlooks = nil }
        if old?.results != snapshot.results { snapshot.fits = [:] }
        store(snapshot)
        select(snapshot.id)
        if let old, UserDefaults.standard.bool(forKey: "hqAlerts") {
            await notifyChanges(old, snapshot)
        }
        let roster = snapshot.field
        async let communityUpdate: Void = fetchCommunity(season: season, teams: roster)
        if let slots = try? await api.advancementAllocation(code, season: season).value?.slots {
            snapshot.allocation = slots
        }
        for level in Set(snapshot.games.filter(\.complete).compactMap(\.level)) {
            if let feed = try? await api.observedScores(code, season: season, level: level) {
                var feeds = snapshot.scoreFeeds ?? [:]
                feeds[level.rawValue] = feed.value
                snapshot.scoreFeeds = feeds
                snapshot.times["Scores · " + level.rawValue] = feed.observed
            }
        }
        if let leaders = try? await api.leaderboard(season: season, metric: .np) {
            let field = Set(snapshot.field)
            var ratings = [Int: Double]()
            for entry in leaders.rows where field.contains(entry.team) { ratings[entry.team] = entry.value }
            snapshot.teamStrength = ratings
        }
        let ratings = await EventRatings.worldwideSamples(
            season: season, eventCode: code, matches: snapshot.results,
            breakdown: snapshot.scoreFeeds?["qual"])
        snapshot.autoRatings = DraftFeatures.estimates(ratings, .component("autoPoints"))
        snapshot.offense = DraftFeatures.estimates(ratings, .opr)
        await communityUpdate
        guard !Task.isCancelled, team == number else { return }
        store(snapshot)
        if snapshot.field.contains(number), !snapshot.results.isEmpty,
            let input = try? await api.selectionSnapshot(event: event, season: season, includePrior: false),
            let analysis = try? await AllianceSelection.prepare(
                input.checkpoints, season: season, event: code,
                cutoff: input.loadedAt, snapshotDate: input.loadedAt)
        {
            var fits = [Int: Double]()
            for item in analysis.ranking(anchor: number, candidates: snapshot.field) { fits[item.id] = item.score }
            snapshot.fits[number] = fits
            store(snapshot)
        }
        for game in snapshot.ours(number) where !game.complete && game.roster.count == 4 {
            guard number == team, !Task.isCancelled, selected == snapshot.id else { break }
            let red = game.members(.red).compactMap(\.teamNumber)
            let blue = game.members(.blue).compactMap(\.teamNumber)
            guard let result = try? await api.prediction(red: red, blue: blue, season: season) else { continue }
            let forecast = result.forecast
            snapshot.briefs[game.matchKey] = MatchBrief(
                red: forecast.scores?.red, blue: forecast.scores?.blue,
                odds: forecast.skills[PredictorEngine.provisionalModel]?.outcomes.percentages,
                matches: forecast.matches, at: result.cutoff, lineup: MatchBrief.lineup(game))
            store(snapshot)
        }
        guard !Task.isCancelled, number == team else { return }
        var outlooks = snapshot.outlooks ?? [:]
        outlooks[number] = await EventOutlook.prepare(snapshot, team: number)
        snapshot.outlooks = outlooks
        store(snapshot)
    }

    private func notifyChanges(_ old: EventSnapshot, _ new: EventSnapshot) async {
        var changes = [String]()
        if old.next(team) != new.next(team) { changes.append("Next match changed") }
        if new.results != old.results { changes.append("Updated results") }
        if let rank = new.ranks.first(where: { $0.teamNumber == team })?.rank,
            old.ranks.first(where: { $0.teamNumber == team })?.rank != rank
        {
            changes.append("Rank \(rank)")
        }
        guard !changes.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = new.event.title
        content.body = changes.joined(separator: " · ")
        try? await UNUserNotificationCenter.current().add(
            .init(identifier: new.id, content: content, trigger: nil))
    }
    func summary(_ robot: Int, season: Int) -> [String] {
        RobotIntelligence.summary(team: robot, season: season, reports: notebook.all, community: community)
    }
    func tasks(_ s: EventSnapshot) -> [ScoutAssignment] {
        var known = Set(
            notebook.all.filter {
                $0.event == s.event.code && $0.season == s.season && $0.facts["start"] != nil
                    && $0.facts["auto"] != nil
            }.map(\.team))
        let current = community.filter { $0.season == s.season && $0.event == s.event.code }
        for (robot, rows) in Dictionary(grouping: current, by: \.team)
        where Set(rows.map(\.capability)).isSuperset(of: ["start", "auto"]) {
            known.insert(robot)
        }
        return s.assignments(team: team, known: known, scouts: notebook.scouts, picks: notebook.pins[s.id] ?? [])
    }
    func commit(_ report: ScoutObservation) {
        var row = report
        row.revision = (notebook.reports[row.id]?.revision ?? 0) + 1
        row.share = row.share && contributing
        notebook.reports[row.id] = row
        if row.withdrawn || !row.share {
            community.removeAll { $0.key == row.key && $0.status == "Corroborated" }
            write(community, "community")
        }
        let needsSync =
            notebook.workspace != nil || (row.share && !row.withdrawn)
            || ((notebook.statuses[row.id] ?? "Private") != "Private")
        if needsSync {
            notebook.pending.insert(row.id)
            notebook.statuses[row.id] = "Waiting to sync"
        } else {
            notebook.pending.remove(row.id)
            notebook.statuses[row.id] = "Private"
        }
        save()
        Task { await sync() }
    }
    func fetchCommunity(season: Int, teams: [Int]) async {
        guard !teams.isEmpty else { return }
        do {
            let rows: [RobotIntelligence] = try await supabase.rpc(
                "scout_intelligence",
                params: CommunityQuery(year: season, robots: teams)
            ).execute().value
            community.removeAll { $0.season == season && teams.contains($0.team) }
            community += rows
            write(community, "community")
        } catch { syncMessage = "Community refresh unavailable. Showing saved evidence." }
    }
    private func authenticate() async throws {
        if supabase.auth.currentSession == nil { _ = try await supabase.auth.signInAnonymously() }
    }
    func workspace(action: String, code: String = "") async {
        guard team > 0, !syncing else { return }
        let number = team
        syncing = true
        defer { syncing = false }
        do {
            try await authenticate()
            let w: TeamWorkspace = try await supabase.rpc(
                "scout_workspace",
                params: WorkspaceCommand(action: action, number: number, invite: code)
            ).execute().value
            guard team == number, w.team == number else { return }
            notebook.workspace = w
            save()
            syncMessage = "Workspace connected."
        } catch {
            syncMessage = "Couldn’t connect. Check the invitation and team number. \(error.localizedDescription)"
        }
    }
    func sync() async {
        guard team > 0, !syncing else { return }
        if notebook.workspace == nil {
            for id in notebook.pending {
                guard let row = notebook.reports[id], !row.withdrawn, row.revision == 1,
                    !row.share || !contributing
                else { continue }
                notebook.pending.remove(id)
                notebook.statuses[id] = "Private"
            }
            save()
        }
        guard notebook.workspace != nil || !notebook.pending.isEmpty else { return }
        let number = team
        syncing = true
        defer { syncing = false }
        do {
            try await authenticate()
            guard team == number else { return }
            let workspace = notebook.workspace?.id
            for id in notebook.pending.sorted(by: {
                (notebook.reports[$0]?.withdrawn == true ? 0 : 1)
                    < (notebook.reports[$1]?.withdrawn == true ? 0 : 1)
            }) {
                guard team == number, let row = notebook.reports[id] else { return }
                // Explicit allowlist. Personal notes, app configuration and practice data never cross this boundary.
                let payload = Contribution(
                    id: id, workspace: workspace, season: row.season, event: row.event,
                    match: row.match, team: row.team,
                    facts: workspace != nil || (row.share && contributing) ? row.facts : [:],
                    revision: row.revision,
                    publish: row.share && contributing, withdrawn: row.withdrawn)
                guard
                    let response: SyncReceipt = try? await supabase.functions.invoke(
                        "scout-submit", options: .init(body: payload))
                else {
                    if team == number { syncMessage = "Upload unavailable. Retrying automatically." }
                    continue
                }
                guard team == number else { return }
                if notebook.reports[id]?.revision == row.revision {
                    if !response.retry { notebook.pending.remove(id) }
                    notebook.statuses[id] = response.status
                    save()
                }
            }
            guard team == number else { return }
            if let workspace {
                let rows: [SharedReport] = try await supabase.rpc("scout_reports", params: ["space": workspace])
                    .execute().value
                guard team == number else { return }
                notebook.shared = rows.map { $0.report }
                save()
            }
            syncMessage = notebook.pending.isEmpty ? "Synced" : "Waiting for upload or official results"
            if let s = active { await fetchCommunity(season: s.season, teams: s.field) }
        } catch {
            if number == team {
                syncMessage = "Offline or service unavailable. Saved changes will retry automatically."
            }
        }
    }
}

private nonisolated struct CommunityQuery: Encodable {
    let year: Int
    let robots: [Int]
}
private nonisolated struct WorkspaceCommand: Encodable {
    let action: String
    let number: Int
    let invite: String
}
private nonisolated struct SyncReceipt: Decodable {
    let status: String
    let retry: Bool
}
private nonisolated struct Contribution: Encodable {
    let id: UUID
    let workspace: UUID?
    let season: Int
    let event, match: String
    let team: Int
    let facts: [String: String]
    let revision: Int
    let publish, withdrawn: Bool
}
private nonisolated struct SharedReport: Decodable {
    let id: UUID
    let season, team: Int
    let event, match: String
    let facts: [String: String]
    let epoch: Double
    var report: ScoutObservation {
        ScoutObservation(
            id: id, season: season, event: event, match: match, team: team,
            at: Date(timeIntervalSince1970: epoch), facts: facts, share: false)
    }
}

extension CompanionStore {
    func answer(_ question: String, context: ScoutContext) -> ScoutTurn? {
        guard let s = active, team > 0, context.event == nil || context.event == s.event.code,
            context.season == nil || context.season == s.season
        else { return nil }
        let q = question.lowercased()
        let explicit = q.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.first {
            s.field.contains($0)
        }
        let robot = explicit ?? (q.contains("partner") ? s.next(team)?.partners(team).first : context.teams.first)
        var facts: [ScoutEvidence] = []
        if q.contains("who should we scout") || q.contains("scout first") || q.contains("scouting assignments") {
            facts = tasks(s).prefix(3).map { task in
                .init(
                    .calculated, s.season, s.event.code,
                    [task.instruction, "Check start position and autonomous outcome."],
                    task.watch.map { .match(s.event, $0) } ?? .team(task.team))
            }
        } else if q.contains("footage") || q.contains("clips") || q.contains("autonomous runs") {
            for clip in notebook.clips[s.id] ?? [] where robot == nil || robot == clip.team {
                if q.contains("successful")
                    && !clip.title.lowercased().split(whereSeparator: { !$0.isLetter }).contains(where: {
                        $0 == "success" || $0 == "successful"
                    })
                {
                    continue
                }
                if q.contains("autonomous") && !clip.title.localizedStandardContains("auto") { continue }
                guard let match = s.games.first(where: { $0.matchKey == clip.match }) else { continue }
                facts.append(
                    .init(
                        .footage, s.season, s.event.code,
                        [
                            "Private bookmark · #\(clip.team) \(match.shortTitle) · \(clip.title) · \(clip.start)–\(clip.end)s",
                            "Review the clip to confirm the tag.",
                        ], .clip(s.event.code, clip.id)))
                if facts.count == 5 { break }
            }
        } else if q.contains("lose our next") || q.contains("win our next") || q.contains("what needs to happen") {
            if let outlook = s.outlooks?[team], let game = s.next(team), game.matchKey == outlook.next {
                var lines = [String]()
                if let win = outlook.win {
                    lines.append("Win \(game.shortTitle) · projected \(EventOutlook.label(win))")
                }
                if let loss = outlook.loss {
                    lines.append("Lose \(game.shortTitle) · projected \(EventOutlook.label(loss))")
                }
                lines += outlook.implications
                lines.append(
                    "Central 80% across 256 scenarios. Zero bonus RP, 50/50 when forecasts are missing. Ties remain unresolved."
                )
                facts = [.init(.forecast, s.season, s.event.code, lines, .scenarios(s.event.code))]
            }
        } else if q.contains("expected to win") || q.contains("upsets") {
            facts = s.upsets(team).map { game, line in
                .init(
                    .calculated, s.season, s.event.code,
                    [line, "Review the scoring breakdown and footage to determine the cause."],
                    .match(s.event, game))
            }
        } else if q.contains("upgrade") || q.contains("improve before") {
            for extra in [5, 10, 15] {
                let wins = ImprovementScenario(extraPoints: extra).flipped(s.ours(team), team: team)
                facts.append(
                    .init(
                        .calculated, s.season, s.event.code,
                        [
                            "+\(extra) alliance points would flip \(wins.count) recorded losses with other scores fixed. "
                                + wins.map(\.shortTitle).joined(separator: ", ")
                        ], .event(s.event)))
            }
        } else if q.contains("before alliance selection") || q.contains("who should we talk to") {
            let excluded = Set(s.selected).union(notebook.excluded[s.id] ?? []).union(notebook.picks[s.id] ?? [])
            for (candidate, score) in (s.fits[team] ?? [:]).sorted(by: { $0.value > $1.value })
            where !excluded.contains(candidate) {
                facts.append(
                    .init(
                        .calculated, s.season, s.event.code,
                        [
                            "#\(candidate) · fit index \(Int(score.rounded()))/100. Confirm preferred roles and routes."
                        ], .team(candidate)))
                if facts.count == 3 { break }
            }
        } else if let robot, q.contains("observed") || q.contains("confirmed") || q.contains("robot intelligence")
        {
            let lines = summary(robot, season: s.season)
            if !lines.isEmpty {
                facts = [
                    .init(
                        .scouting, s.season, "Team #\(robot)",
                        [
                            "Observed matches, including private reports. Check Robot intelligence for verification status."
                        ] + lines, .intelligence(robot))
                ]
            }
        } else {
            return nil
        }
        var turn = ScoutTurn(question: question)
        turn.sources = facts
        turn.answer =
            facts.isEmpty
            ? "No matching evidence saved for \(s.event.code)."
            : facts.enumerated().map { i, f in f.details.joined(separator: " ") + " [\(i+1)]" }.joined(
                separator: "\n\n")
        return turn
    }
}
