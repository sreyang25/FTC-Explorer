import SwiftUI
import UserNotifications

struct DownloadEventButton: View {
    @Environment(CompanionStore.self) private var hub
    let event: FTCEvent
    let season: Int
    var body: some View {
        VStack(alignment: .leading) {
            Button {
                Task { await hub.download(event, season: season) }
            } label: {
                Label(
                    hub.loading ? "Refreshing competition…" : "Download & open in Home",
                    systemImage: "arrow.down.circle")
            }.disabled(hub.loading)
            if let error = hub.message { Text(error).font(.caption) }
            if hub.active?.event.code == event.code, hub.active?.season == season {
                Text("Active on Home · Saved on this device").font(.caption)
            }
        }.glassRow()
    }
}

struct CompetitionHome: View {
    @Environment(CompanionStore.self) private var hub
    @Environment(ScoutAssistant.self) private var assistant
    @AppStorage("scoutingTeam") private var number = 0
    @State private var choose = false
    var body: some View {
        NavigationStack {
            List {
                if let error = hub.storageError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                if number == 0 {
                    Section {
                        VStack(alignment: .leading, spacing: 15) {
                            Image(systemName: "flag.checkered.2.crossed").font(.largeTitle)
                            Text("Get ready for your next match").font(.title.bold())
                            Text("Choose your team to find events, meet your partners and build a scouting plan.")
                            Button("Choose my team") { choose = true }.buttonStyle(.glassProminent)
                        }.padding(.vertical).glassRow()
                        Button("Browse teams and rankings") { assistant.tab = .explore }
                    }
                }
                if let snapshot = hub.active {
                    HomeEvent(snapshot: snapshot)
                }
                if hub.loading { ProgressView("Saving competition data and forecasts…") }
                if let message = hub.message { Text(message).foregroundStyle(.secondary) }
                if !hub.suggestions.isEmpty {
                    Section("My events") {
                        ForEach(hub.suggestions, id: \.code) { event in
                            Button {
                                Task { await hub.download(event, season: hub.year) }
                            } label: {
                                EventLabel(event: event)
                            }.disabled(hub.loading).glassRow()
                        }
                    }
                }
                if !hub.library.isEmpty {
                    Section("Offline library") {
                        ForEach(hub.library.values.sorted { $0.updated > $1.updated }) { item in
                            Button {
                                hub.select(item.id)
                            } label: {
                                Label(
                                    "\(item.event.code) · \(String(item.season))",
                                    systemImage: item.id == hub.selected
                                        ? "checkmark.circle.fill" : "arrow.down.circle")
                            }
                        }
                    }
                }
                NavigationLink {
                    EventsView()
                } label: {
                    Label("Find a competition", systemImage: "calendar")
                }
                Link(
                    "FIRST event data",
                    destination: URL(string: "https://ftc-events.firstinspires.org/services/API")!)
            }
            .competitionList()
            .navigationTitle("Competition HQ")
            .refreshable { await hub.refresh() }
            .toolbar {
                ToolbarItem { Button(number > 0 ? "#\(String(number))" : "My team") { choose = true } }
            }
            .sheet(isPresented: $choose) {
                PredictorDirectory(season: nil, used: []) {
                    number = $0.id
                    choose = false
                }
            }
        }
    }
}

private struct HomeEvent: View {
    @Environment(CompanionStore.self) private var hub
    let snapshot: EventSnapshot
    private var next: FTCMatch? { snapshot.next(hub.team) }
    private var rank: Int? { snapshot.ranks.first { $0.teamNumber == hub.team }?.rank }
    private var phase: String {
        if let next { return next.level == .playoff ? "Playoffs" : "Qualifications" }
        if snapshot.games.isEmpty { return "Preparation" }
        if snapshot.remaining.isEmpty && snapshot.playoffs.isEmpty
            && snapshot.games.allSatisfy({ $0.level != .playoff })
        {
            return "Review & selection"
        }
        return snapshot.remaining.isEmpty ? "Event review" : "Event overview"
    }
    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(phase.uppercased()).tracking(1).font(.caption.bold())
                    Spacer()
                    if let rank { Text("Rank \(rank)").font(.headline) }
                }
                Text(snapshot.event.title).font(.title2.bold())
                if let game = next {
                    Text("\(game.shortTitle) · \(game.sideOf(hub.team)?.rawValue ?? "") alliance")
                        .font(.largeTitle.bold())
                    if let time = game.startTime { Text("Scheduled \(time.dropFirst(11).prefix(5)) · Event time") }
                    Text("Partner  \(game.partners(hub.team).map { "#\(String($0))" }.joined())")
                    if let side = game.sideOf(hub.team) { Text("Against  \(game.numbers(side.opponent))") }
                    if let brief = snapshot.brief(game), let odds = brief.odds {
                        Text("TrueSkill estimate · \(odds[game.sideOf(hub.team) == .red ? 2 : 0])% win").font(
                            .headline)
                    }
                    NavigationLink {
                        StrategyBriefView(snapshot: snapshot, match: game)
                    } label: {
                        Label("Prepare for \(game.shortTitle)", systemImage: "arrow.right.circle.fill")
                    }.buttonStyle(.glass).tint(.white)
                } else {
                    Text("\(snapshot.field.count) teams · \(snapshot.games.filter(\.complete).count) results")
                    Text(snapshot.event.dateLabel)
                }
            }
            .foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .background(
                LinearGradient(
                    colors: [.indigo, Color(red: 0.05, green: 0.12, blue: 0.34)], startPoint: .topLeading,
                    endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 24)
            )
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            DisclosureGroup {
                ForEach(snapshot.times.keys.sorted(), id: \.self) { key in
                    if let time = snapshot.times[key] { LabeledContent(key, value: time.formatted()) }
                }
                if !snapshot.issues.isEmpty {
                    Text("Missing or stale · " + snapshot.issues.joined(separator: ", ")).foregroundStyle(.orange)
                }
            } label: {
                Label(
                    "Saved \(snapshot.updated.formatted(date: .abbreviated,time:.shortened))",
                    systemImage: "arrow.down.circle.fill")
            }.font(.caption)
        }
        if let outlook = snapshot.outlooks?[hub.team], let rank = outlook.baseline, next?.matchKey == outlook.next
        {
            NavigationLink {
                StandingsLab(snapshot: snapshot)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Projected finish · \(EventOutlook.label(rank))").font(.headline)
                    Text("Central 80% · no bonus RP assumed · unresolved ties").font(.caption)
                    if let change = outlook.implications.first { Text(change).font(.subheadline) }
                }
            }.glassRow()
        }
        if let leaders = snapshot.teamStrength, !leaders.isEmpty {
            DisclosureGroup("Field strength · \(leaders.count)/\(snapshot.field.count) rated") {
                if let comparison = snapshot.scheduleDifficulty(hub.team) {
                    Text(comparison).font(.subheadline.bold())
                }
                Text("Best published NP OPR this season. May include events after this competition.").font(
                    .caption)
                ForEach(leaders.keys.sorted { leaders[$0]! > leaders[$1]! }.prefix(5), id: \.self) { id in
                    NavigationLink {
                        IntelligenceView(robot: id, season: snapshot.season)
                    } label: {
                        LabeledContent(
                            "#\(String(id))", value: leaders[id]!.formatted(.number.precision(.fractionLength(1))))
                    }
                }
            }
        }
        Section("Up next · \(hub.notebook.role)") {
            if hub.notebook.role == "Programmer" {
                NavigationLink {
                    FilmLibrary(snapshot: snapshot, filter: "auto")
                } label: {
                    Label("Review autonomous clips", systemImage: "film")
                }
            } else if hub.notebook.role == "Builder" || hub.notebook.role == "Mentor" {
                NavigationLink {
                    ImprovementView(snapshot: snapshot)
                } label: {
                    Label("Practice goals & reliability", systemImage: "wrench.and.screwdriver")
                }
            } else if hub.notebook.role == "Strategist" {
                NavigationLink {
                    SelectionWorkspace(
                        event: snapshot.event, season: snapshot.season, active: true, team: hub.team)
                } label: {
                    Label("Simulate draft scenarios", systemImage: "trophy")
                }
            }
            if let job = hub.tasks(snapshot).first {
                NavigationLink {
                    ScoutQueue(snapshot: snapshot)
                } label: {
                    Label(job.instruction, systemImage: "binoculars.fill")
                }.glassRow()
            }
            if next == nil && !snapshot.ours(hub.team).isEmpty {
                NavigationLink {
                    ImprovementView(snapshot: snapshot)
                } label: {
                    Label("Review performance", systemImage: "wrench.and.screwdriver")
                }
            }
            NavigationLink {
                DraftBoard(snapshot: snapshot)
            } label: {
                Label("Alliance war room", systemImage: "person.2")
            }
            NavigationLink {
                StandingsLab(snapshot: snapshot)
            } label: {
                Label("What needs to happen?", systemImage: "chart.line.uptrend.xyaxis")
            }
            NavigationLink {
                MatchSchedule(snapshot: snapshot)
            } label: {
                Label("Schedule & results", systemImage: "calendar")
            }
            ShareLink(item: packet) { Label("Share competition packet", systemImage: "square.and.arrow.up") }
            Button("Print packet", systemImage: "printer") {
                let printer = UIPrintInteractionController.shared
                printer.printFormatter = UISimpleTextPrintFormatter(text: packet)
                printer.present(animated: true)
            }
        }
    }
    private var packet: String {
        let schedule = snapshot.ours(hub.team).map {
            "\($0.shortTitle) · \($0.startTime ?? $0.actualStartTime ?? "TBD") · Red \($0.numbers(.red)) / Blue \($0.numbers(.blue))"
        }
        return
            (["\(snapshot.event.title) · Team \(hub.team)", snapshot.updated.formatted()] + schedule
            + hub.tasks(snapshot).map(\.instruction)).joined(separator: "\n")
    }
}

struct CompeteView: View {
    @Environment(CompanionStore.self) private var hub
    var body: some View {
        NavigationStack {
            List {
                if let s = hub.active {
                    Section(s.event.title) {
                        if let next = s.next(hub.team) {
                            NavigationLink {
                                StrategyBriefView(snapshot: s, match: next)
                            } label: {
                                Label("Prepare for \(next.shortTitle)", systemImage: "flag.checkered")
                            }.glassRow()
                        }
                        NavigationLink {
                            MatchSchedule(snapshot: s)
                        } label: {
                            Label("Match strategist", systemImage: "sportscourt")
                        }
                        NavigationLink {
                            ScoutQueue(snapshot: s)
                        } label: {
                            Label("Scouting assignments", systemImage: "binoculars")
                        }
                        NavigationLink {
                            DraftBoard(snapshot: s)
                        } label: {
                            Label("Alliance war room", systemImage: "person.2")
                        }
                        NavigationLink {
                            StandingsLab(snapshot: s)
                        } label: {
                            Label("Ranking scenarios", systemImage: "chart.bar")
                        }
                        NavigationLink {
                            FilmLibrary(snapshot: s)
                        } label: {
                            Label("Match footage", systemImage: "film")
                        }
                        NavigationLink {
                            SelectionWorkspace(
                                event: s.event, season: s.season, active: true, team: hub.team > 0 ? hub.team : nil
                            )
                        } label: {
                            Label("Advancement & alliance simulator", systemImage: "trophy")
                        }
                    }
                } else {
                    Text("Download an event to prepare match briefs and scouting assignments.")
                }
                Section("Tools") {
                    NavigationLink {
                        EventsView()
                    } label: {
                        Label("Find an event", systemImage: "calendar")
                    }
                    NavigationLink {
                        MatchPredictorView()
                    } label: {
                        Label("Match predictor", systemImage: "chart.xyaxis.line")
                    }
                    NavigationLink {
                        AllianceSelectionView()
                    } label: {
                        Label("Alliance selection", systemImage: "person.2.badge.plus")
                    }
                }
            }.competitionList().navigationTitle("Compete")
        }
    }
}

struct MatchSchedule: View {
    @Environment(CompanionStore.self) private var hub
    let snapshot: EventSnapshot
    @State var mine = true
    var body: some View {
        List {
            Toggle("My matches", isOn: $mine)
            let games = mine ? snapshot.ours(hub.team) : snapshot.games
            if games.isEmpty { Text("No matching fixtures saved. Refresh Home when the schedule is posted.") }
            ForEach(games, id: \.matchKey) { game in
                NavigationLink {
                    StrategyBriefView(snapshot: snapshot, match: game)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(game.title).font(.headline)
                        ForEach(Alliance.allCases, id: \.self) { side in
                            HStack {
                                Text(side.rawValue).foregroundStyle(side.color)
                                Text(game.numbers(side))
                                Spacer()
                                if let score = game.score(side) { Text("\(score)").bold() }
                            }
                        }
                    }
                }.glassRow()
            }
        }.competitionList().navigationTitle("Match strategist")
    }
}
