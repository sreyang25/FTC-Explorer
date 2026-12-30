import SwiftUI

struct TeamLink<Label: View>: View {
    let number: Int?
    let season: Int
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let number, number > 0 {
            NavigationLink {
                LinkedTeamView(number: number, season: season)
            } label: { label() }
        } else {
            label()
        }
    }
}

struct LinkedTeamView: View {
    let number: Int
    let season: Int
    @State private var state = CompetitionLoad<Team>()

    var body: some View {
        Group {
            if let team = state.value {
                TeamDetailView(team: team, season: season)
            } else {
                List { LoadStatus(state: state, message: "Loading team…") }
                    .competitionList()
                    .navigationTitle("Team \(String(number))")
            }
        }
        .task(id: state.retry) {
            guard state.value == nil else { return }
            await state.run { try await CompetitionStore.shared.team(number, season: season) }
        }
    }
}

struct TeamDetailView: View {
    let team: Team
    @State private var eventCode: String?
    @State private var season: Int?
    @State private var state = CompetitionLoad<TeamSeason>()
    private let store = CompetitionStore.shared

    init(team: Team, season: Int? = nil) {
        self.team = team
        _season = State(initialValue: season == CompetitionStore.shared.currentSeason ? nil : season)
    }

    var body: some View {
        List {
            overview
            if let year = season ?? store.currentSeason ?? state.value?.season {
                NavigationLink { IntelligenceView(robot: team.id, season: year) } label: {
                    Label("Robot intelligence", systemImage: "scope")
                }.glassRow(interactive: true)
            }
            if let history = state.value, history.season == (season ?? store.currentSeason ?? history.season) {
                let visible = history.filtered(eventCode: eventCode)
                Picker("Event", selection: $eventCode) {
                    Text("All events").tag(String?.none)
                    ForEach(history.competitions, id: \.event.code) { entry in
                        Text(entry.event.title).tag(Optional(entry.event.code))
                    }
                }
                .glassRow()
                TeamAwardHistory(team: team.id, history: visible)
                    .id("\(history.season)/\(eventCode ?? "")")
                performance(visible)
                TeamAnalyticsDashboard(history: visible, team: team.id, eventCode: eventCode)
                    .id("\(history.season)/\(eventCode ?? "")")
                competitions(visible)
                matches(visible)
            } else {
                LoadStatus(state: state, message: "Loading competition history…")
            }
            Section("Robot Profile") {
                Label(team.robotName ?? "Robot name unavailable", systemImage: "gearshape.2.fill")
                    .font(.headline).glassRow()
            }
        }
        .competitionList()
        .navigationTitle("Team Profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem { AskButton(context: ScoutContext(teams: [team.id], season: season ?? store.currentSeason, event: eventCode)) }
            ToolbarItem { SeasonMenu(selection: $season) }
            ToolbarItem { ShareLink(item: shareText) }
        }
        .onChange(of: season) { eventCode = nil }
        .onChange(of: state.value?.competitions.map(\.event.code)) { _, codes in
            if let eventCode, let codes, !codes.contains(eventCode) { self.eventCode = nil }
        }
        .task(id: "\(season ?? 0)/\(state.retry)") {
            await state.run(key: String(season ?? 0)) { try await store.history(team: team.id, season: season) }
        }
    }

    private var overview: some View {
        VStack(spacing: 8) {
            TeamBadge(team: team).scaleEffect(1.5).padding()
            Text(team.name).font(.title.bold())
            Text("Team \(String(team.id)) · \(team.location)").foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Text(team.rookieYear.map { "Rookie year \(String($0))" } ?? "Rookie year unavailable")
                if let year = store.currentSeason {
                    Text("Current season \(String(year))")
                }
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .glassEffect(.clear, in: .capsule)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
    }

    private func performance(_ history: TeamSeason) -> some View {
        let record = history.record
        let attended = history.competitions.filter(\.attended).count
        return Section {
            VStack(spacing: 14) {
                if history.partial {
                    Label("Partial data · Some competition data couldn’t load.", systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                    Button("Retry missing data") { state.retry += 1 }.buttonStyle(.glass)
                }
                if !record.matches.isEmpty {
                    Text(record.record).font(.system(.largeTitle, design: .rounded, weight: .heavy))
                        .foregroundStyle(.indigo)
                    Text("Wins · Losses · Ties").font(.subheadline).foregroundStyle(.secondary)
                    Divider()
                }
                LabeledContent("Events attended", value: String(attended))
                LabeledContent("Matches played", value: String(record.matches.count))
                Text(history.summarySupport).font(.caption).foregroundStyle(.secondary)
                if let average = record.average, let high = record.highest {
                    LabeledContent("Average alliance score", value: average.formatted(.number.precision(.fractionLength(2))))
                    LabeledContent("Highest alliance score", value: String(high))
                } else {
                    Text("No completed matches available.").foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .glassRow()
        } header: {
            Text(eventCode == nil ? "\(String(history.season)) season performance" : "Event performance")
        } footer: {
            Text("Includes qualifications and playoffs. Events count toward attendance once FIRST reports a match played.")
        }
    }

    private func competitions(_ history: TeamSeason) -> some View {
        Section("Competition history") {
            if history.competitions.isEmpty {
                Text("No events listed for this season.").glassRow()
            }
            ForEach(history.competitions, id: \.event.code) { entry in
                NavigationLink {
                    EventDetailView(event: entry.event, season: history.season)
                } label: {
                    VStack(alignment: .leading, spacing: 9) {
                        EventLabel(event: entry.event)
                        if entry.event.upcoming {
                            Text("Upcoming").foregroundStyle(.secondary)
                        } else {
                            if let rank = entry.ranking?.rank {
                                Text("Official rank #\(rank)").font(.subheadline.bold())
                            } else {
                                Text(entry.rankingsFailed ? "Ranking couldn’t load" : "Ranking unpublished")
                            }
                            if !entry.matches.isEmpty {
                                Text("\(TeamRecord(matches: entry.matches).record) W–L–T · \(entry.matches.count) matches")
                            } else {
                                Text(entry.resultsFailed ? "Results couldn’t load" : "No completed matches")
                            }
                            if let record = entry.ranking?.record {
                                Text("Official ranking record \(record)").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .font(.subheadline)
                }
                .glassRow(interactive: true)
            }
        }
    }

    private func matches(_ history: TeamSeason) -> some View {
        Section("Match history") {
            if !history.competitions.contains(where: { !$0.matches.isEmpty }) {
                Text("Match history will appear when results are available.").glassRow()
            }
            ForEach(history.competitions, id: \.event.code) { entry in
                ForEach(entry.matches.enumerated(), id: \.offset) { _, game in
                    NavigationLink {
                        MatchDetailView(event: entry.event, season: history.season, match: game.match)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(entry.event.title).font(.caption.bold()).foregroundStyle(.secondary)
                            Text(game.match.analyticsTitle).font(.headline)
                            Text("\(game.side.rawValue) alliance · \(game.outcome.rawValue)")
                                .foregroundStyle(game.side.color)
                            Text("Alliance \(game.points) · Opponent \(game.against)")
                                .bold().monospacedDigit()
                            if let rating = entry.ratings?.opr, !game.disqualified, let ratings = entry.ratings {
                                Text("Event OPR estimate · \(rating.valueLabel)")
                                Text("\(rating.support(in: ratings)) · \(rating.sampleLabel)")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("Team contribution estimate unavailable").foregroundStyle(.secondary)
                            }
                            if game.disqualified { Text("Disqualified").font(.caption) }
                            Text("Partners · \(game.match.numbers(game.side, excluding: team.id))")
                            Text("Opponents · \(game.match.numbers(game.side.opponent))")
                        }
                        .font(.subheadline)
                    }
                    .glassRow(interactive: true)
                }
            }
        }
    }

    private var shareText: String {
        var text = "FTC Team #\(team.id) · \(team.name) · \(team.location)"
        if let robot = team.robotName { text += "\nRobot: \(robot)" }
        if let score = team.averageScore { text += "\nAverage score: \(score)" }
        return text
    }
}
