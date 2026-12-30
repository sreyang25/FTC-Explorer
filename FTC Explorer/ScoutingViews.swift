import SwiftUI

struct ScoutQueue: View {
    @Environment(CompanionStore.self) private var hub
    let snapshot: EventSnapshot
    private var saved: [ScoutObservation] {
        let reports = hub.notebook.reports.values.filter { row in
            !row.withdrawn && row.season == snapshot.season && row.event == snapshot.event.code
        }
        let shared = hub.notebook.shared.filter { row in
            row.season == snapshot.season && row.event == snapshot.event.code
                && hub.notebook.reports[row.id] == nil
        }
        return (Array(reports) + shared).sorted { $0.at > $1.at }
    }
    var body: some View {
        @Bindable var hub = hub
        let current = hub.library[snapshot.id] ?? snapshot
        let tasks = hub.tasks(current)
        List {
            Stepper("Available scouts · \(hub.notebook.scouts)", value: $hub.notebook.scouts, in: 1...12)
                .onChange(of: hub.notebook.scouts) { hub.save() }
            Section {
                ForEach(tasks.indices, id: \.self) { i in
                    let task = tasks[i]
                    NavigationLink {
                        if let game = task.watch {
                            ScoutEntry(snapshot: current, game: game, robot: task.team)
                        } else {
                            IntelligenceView(robot: task.team, season: snapshot.season)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(task.instruction).font(.headline)
                            Text("Check starting position and autonomous outcome.").font(.subheadline)
                        }
                    }.glassRow()
                }
                if tasks.isEmpty { Text("No outstanding assignments. Choose any match below to scout a robot.") }
            } header: {
                Text("Assignments")
            } footer: {
                Text(
                    "Reserves your matches and two before each one. Watch one robot at a time. Pit interviews are leads only."
                )
            }
            NavigationLink("Scout any match") { MatchSchedule(snapshot: current, mine: false) }
            Section("Saved reports") {
                ForEach(saved) { row in
                    if let game = current.games.first(where: { $0.matchKey == row.match }) {
                        let status = hub.notebook.statuses[row.id] ?? "Workspace"
                        NavigationLink("#\(String(row.team)) · \(game.shortTitle) · \(status)") {
                            if hub.notebook.reports[row.id] != nil {
                                ScoutEntry(snapshot: current, game: game, robot: row.team, existing: row)
                            } else {
                                IntelligenceView(robot: row.team, season: snapshot.season)
                            }
                        }
                    }
                }
            }
        }.competitionList().navigationTitle("Scout")
    }
}

struct ScoutEntry: View {
    @Environment(CompanionStore.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @AppStorage("communityEnabled") private var contribute = true
    @AppStorage("contributionNoticeSeen") private var seen = false
    let snapshot: EventSnapshot
    let game: FTCMatch
    let robot: Int
    @State private var row: ScoutObservation
    @State private var confirm = false
    @State private var error: String?
    @State private var remove = false
    init(snapshot: EventSnapshot, game: FTCMatch, robot: Int, existing: ScoutObservation? = nil) {
        self.snapshot = snapshot
        self.game = game
        self.robot = robot
        _row = State(
            initialValue: existing
                ?? ScoutObservation(
                    season: snapshot.season, event: snapshot.event.code,
                    match: game.matchKey, team: robot))
    }
    var body: some View {
        List {
            Text("\(snapshot.event.code) · \(game.shortTitle) · \(game.sideOf(robot)?.rawValue ?? "Unknown")")
            ForEach(RobotCapability.allCases, id: \.self) { field in
                VStack(alignment: .leading, spacing: 8) {
                    Text(field.title).font(.subheadline.bold())
                    Picker(
                        field.title,
                        selection: Binding(
                            get: { row.facts[field.rawValue] ?? "" },
                            set: { row.facts[field.rawValue] = $0.isEmpty ? nil : $0 })
                    ) {
                        Text("?").tag("")
                        ForEach(field.values(snapshot.season), id: \.self) { Text($0).tag($0) }
                    }.pickerStyle(.segmented)
                }.glassRow()
            }
            Section {
                TextField("Private notes on this device", text: $row.note, axis: .vertical)
                if contribute { Toggle("Contribute structured observations", isOn: $row.share) }
                if let error { Text(error).foregroundStyle(.red) }
                if hub.notebook.reports[row.id] != nil {
                    Button("Delete and withdraw report", role: .destructive) { remove = true }
                }
            } footer: {
                Text(
                    "? means unknown. Record only what you saw in this match. Structured observations sync with your connected workspace. Personal notes stay here."
                )
            }
        }.competitionList()
            .navigationTitle("Scout #\(String(robot))")
            .safeAreaInset(edge: .bottom) {
                Button("Save observation") {
                    if !seen && contribute && row.share && !row.facts.isEmpty { confirm = true } else { commit() }
                }.buttonStyle(.glassProminent).controlSize(.large).disabled(
                    row.facts.isEmpty && row.note.isEmpty || hub.team == 0
                )
                .padding(.bottom)
            }
            .alert("Contribute to robot intelligence", isPresented: $confirm) {
                Button("Save & contribute") {
                    seen = true
                    commit()
                }
                Button("Turn off contributions") {
                    seen = true
                    contribute = false
                    commit()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "By default, robot observations and match IDs are checked on the server. Verified or corroborated facts appear publicly without scout identities. You can turn this off in Team or withdraw reports later. Notes stay private."
                )
            }
            .confirmationDialog("Withdraw this report?", isPresented: $remove) {
                Button("Withdraw", role: .destructive) {
                    row.withdrawn = true
                    row.note = ""
                    row.facts = [:]
                    hub.commit(row)
                    dismiss()
                }
            }
    }
    private func commit() {
        guard row.valid(in: hub.library[snapshot.id] ?? snapshot) else {
            error = "Check the lineup. This robot wasn’t listed on the field."
            return
        }
        if row.facts.isEmpty { row.share = false }
        hub.commit(row)
        if let problem = hub.storageError { error = problem } else { dismiss() }
    }
}

struct IntelligenceView: View {
    @Environment(CompanionStore.self) private var hub
    let robot: Int
    let season: Int
    var body: some View {
        let local = hub.notebook.all.filter { $0.team == robot && $0.season == season }
        let publicRows = hub.community.filter { $0.team == robot && $0.season == season }.sorted {
            $0.played > $1.played
        }
        let summary = hub.summary(robot, season: season)
        List {
            Section {
                if summary.isEmpty {
                    ContentUnavailableView(
                        "No observations yet", systemImage: "scope",
                        description: Text("Ask about starting position, backup auto and recent changes."))
                }
                ForEach(summary, id: \.self) { Text($0).glassRow() }
            } header: {
                Text("Observed outcomes · \(String(season))")
            } footer: {
                Text(
                    "Includes team observations. Each match counts once per category. Conflicting reports are omitted. Unknowns never count as failures."
                )
            }
            Section("Community evidence") {
                ForEach(publicRows) { fact in
                    VStack(alignment: .leading) {
                        Text(
                            "\(RobotCapability(rawValue: fact.capability)?.title ?? fact.capability) · \(fact.value)"
                        ).bold()
                        Text(
                            "\(fact.status) · \(fact.sources) sources · \(fact.event) \(fact.match) · \(fact.played.prefix(10))"
                        ).font(.caption)
                    }.glassRow()
                }
                if publicRows.isEmpty { Text("No published evidence saved.") }
            }
            Section("Private & workspace evidence") {
                ForEach(local) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(row.event) · \(row.match) · \(hub.notebook.statuses[row.id] ?? "Workspace")").font(
                            .caption)
                        Text(
                            row.facts.keys.sorted().map { "\($0) · \(row.facts[$0] ?? "")" }.joined(
                                separator: "\n"))
                        if !row.note.isEmpty { Text(row.note).italic() }
                        if hub.notebook.reports[row.id] != nil,
                            let s = hub.library["\(season)/\(row.event.uppercased())"],
                            let game = s.games.first(where: { $0.matchKey == row.match })
                        {
                            NavigationLink("Edit or withdraw") {
                                ScoutEntry(snapshot: s, game: game, robot: robot, existing: row)
                            }
                        }
                    }.glassRow()
                }
            }
            if let s = hub.active, s.season == season {
                NavigationLink("Review match footage") { FilmLibrary(snapshot: s, filter: String(robot)) }
            }
        }.competitionList().navigationTitle("Robot #\(String(robot))")
            .task { await hub.fetchCommunity(season: season, teams: [robot]) }
    }
}

struct StrategyBriefView: View {
    @Environment(CompanionStore.self) private var hub
    let snapshot: EventSnapshot
    let match: FTCMatch
    @State private var delta = 0
    @State private var opponent = 0
    private var live: EventSnapshot { hub.library[snapshot.id] ?? snapshot }
    private var game: FTCMatch { live.games.first { $0.matchKey == match.matchKey } ?? match }
    private var partner: Int? { game.partners(hub.team).first }
    private var questions: [String] {
        var result = ["Which starting position and fallback routine will each robot use?"]
        if let partner {
            let facts = hub.summary(partner, season: snapshot.season)
            if !facts.contains(where: { $0.hasPrefix(RobotCapability.auto.title) }) {
                result.append("Confirm #\(String(partner))’s auto in the pits. No observed outcome is saved.")
            }
        }
        return result
    }
    @ViewBuilder private func gamePlan(brief: MatchBrief?, side: Alliance) -> some View {
        if let partner, !game.complete {
            Section("Game plan") {
                if let ours = live.autoRatings?[hub.team], let ally = live.autoRatings?[partner] {
                    let stronger = ally > ours ? partner : hub.team
                    NavigationLink {
                        MatchSchedule(snapshot: live, mine: false)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Discuss giving #\(String(stronger)) first choice of autonomous route.").font(
                                .headline)
                            Text(
                                "Estimated auto contribution from event qualifications · our robot \(ours.formatted(.number.precision(.fractionLength(1)))) vs partner \(ally.formatted(.number.precision(.fractionLength(1)))). Confirm both routines."
                            ).font(.caption)
                        }
                    }
                }
                let notes = hub.summary(partner, season: live.season)
                if let park = notes.first(where: {
                    $0.hasPrefix(RobotCapability.park.title) && $0.contains("Failed")
                }) {
                    NavigationLink {
                        IntelligenceView(robot: partner, season: live.season)
                    } label: {
                        VStack(alignment: .leading) {
                            Text("Agree on a fallback parking plan.").bold()
                            Text(park).font(.caption)
                        }
                    }
                }
                if let red = brief?.red, let blue = brief?.blue {
                    let gap = side == .red ? blue - red : red - blue
                    Text(
                        gap >= 0
                            ? "Try a +\(gap+1) point scenario below to take the lead over the projected score."
                            : "Test losing \(-gap) points below. That erases the projected lead."
                    )
                    .font(.subheadline)
                }
                ForEach(game.members(side.opponent).compactMap(\.teamNumber), id: \.self) { rival in
                    let facts = hub.summary(rival, season: live.season)
                    if let defense = facts.first(where: {
                        $0.hasPrefix(RobotCapability.defense.title) && $0.contains("Yes")
                    }) {
                        NavigationLink {
                            IntelligenceView(robot: rival, season: live.season)
                        } label: {
                            VStack(alignment: .leading) {
                                Text("Plan an alternate cycle route if #\(String(rival)) plays defense.").bold()
                                Text(defense).font(.caption)
                            }
                        }
                    }
                }
            }
        }
    }
    var body: some View {
        let brief = live.brief(game)
        let side = game.sideOf(hub.team) ?? .red
        List {
            Section {
                ForEach(Alliance.allCases, id: \.self) { color in
                    LabeledContent(color.rawValue, value: game.numbers(color)).foregroundStyle(color.color).bold()
                }
                if game.complete {
                    LabeledContent(
                        "Final · Red vs Blue", value: "\(game.scoreRedFinal ?? 0) – \(game.scoreBlueFinal ?? 0)")
                } else if let brief {
                    if let odds = brief.odds {
                        Text("TrueSkill · Red \(odds[2])% · Draw \(odds[1])% · Blue \(odds[0])%").bold()
                    }
                    if let r = brief.red, let b = brief.blue { Text("Projected score · \(r) – \(b)") }
                    Text("\(brief.matches) prior matches · \(brief.at.formatted())").font(.caption)
                } else {
                    Text("No saved forecast for this lineup. Confirm plans with your partner.")
                }
                NavigationLink("FIRST match details") {
                    MatchDetailView(event: snapshot.event, season: snapshot.season, match: game)
                }
            }
            gamePlan(brief: brief, side: side)
            if let partner {
                Section("Partner conversation") {
                    ForEach(questions, id: \.self) { Text($0) }
                    NavigationLink("Check #\(String(partner))’s evidence") {
                        IntelligenceView(robot: partner, season: snapshot.season)
                    }
                    ShareLink(
                        item: (["\(snapshot.event.code) · \(game.shortTitle) · \(game.numbers(side))"] + questions)
                            .joined(separator: "\n")
                    ) {
                        Label("Share partner briefing", systemImage: "square.and.arrow.up")
                    }
                }
            }
            NavigationLink {
                StrategyField(snapshot: snapshot, game: game)
            } label: {
                Label("Plan autonomous routes", systemImage: "sportscourt")
            }.glassRow()
            ForEach(game.roster, id: \.self) { robot in
                Section("#\(String(robot)) · \(game.sideOf(robot)?.rawValue ?? "")") {
                    NavigationLink {
                        IntelligenceView(robot: robot, season: snapshot.season)
                    } label: {
                        let facts = hub.summary(robot, season: snapshot.season)
                        if facts.isEmpty {
                            Text("Unknown capabilities · View evidence")
                        } else {
                            Text(facts.joined(separator: "\n")).font(.subheadline)
                        }
                    }
                    if hub.team > 0 {
                        NavigationLink {
                            ScoutEntry(snapshot: live, game: game, robot: robot)
                        } label: {
                            Label("Scout #\(String(robot))", systemImage: "binoculars")
                        }
                    }
                }
            }
            if let r = game.scoreRedFinal ?? brief?.red, let b = game.scoreBlueFinal ?? brief?.blue {
                Section("What if? · Adjust points") {
                    Stepper("\(side.rawValue) change · \(delta)", value: $delta, in: -100...100)
                    Stepper("\(side.opponent.rawValue) change · \(opponent)", value: $opponent, in: -100...100)
                    let own = max(0, (side == .red ? r : b) + delta)
                    let other = max(0, (side == .red ? b : r) + opponent)
                    Text("\(side.rawValue) \(own) – \(other) \(side.opponent.rawValue)").font(.title2.bold())
                    Text(
                        "Fixed-score scenario. Adjust for a different auto, endgame or interruption. Win probabilities stay unchanged."
                    ).font(.caption)
                }
            }
            NavigationLink("Match footage") { FilmLibrary(snapshot: snapshot, filter: game.shortTitle) }
        }.competitionList().navigationTitle(game.shortTitle)
            .toolbar {
                AskButton(
                    context: ScoutContext(
                        teams: game.roster, season: snapshot.season, event: snapshot.event.code, match: game))
            }
    }
}
