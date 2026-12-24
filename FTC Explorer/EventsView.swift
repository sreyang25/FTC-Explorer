import SwiftUI

extension View {
    func competitionList() -> some View {
        listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background { ExplorerBackdrop() }
    }

    func glassRow(interactive: Bool = false) -> some View {
        padding(.vertical, 8)
            .listRowSeparator(.hidden)
            .listRowBackground(GlassPanel(interactive: interactive).padding(.vertical, 4))
    }
}

struct SeasonMenu: View {
    @Binding var selection: Int?
    private var current: Int? { CompetitionStore.shared.currentSeason }

    var body: some View {
        Menu {
            Picker("Season", selection: $selection) {
                Text("Current season").tag(Int?.none)
                if let current, current > 2019 {
                    ForEach((2019..<current).reversed(), id: \.self) { year in
                        Text("\(String(year))–\(String(year + 1))").tag(Optional(year))
                    }
                }
            }
        } label: {
            Label((selection ?? current).map(String.init) ?? "Season", systemImage: "calendar")
                .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel("Select season")
        .accessibilityValue((selection ?? current).map(String.init) ?? "Current")
    }
}

struct LoadStatus<Value>: View {
    let state: CompetitionLoad<Value>
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            if let error = state.error {
                Label("Couldn’t load data", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try again") { state.retry += 1 }.buttonStyle(.glass)
            } else {
                ProgressView(message)
            }
        }
        .frame(maxWidth: .infinity)
        .glassRow()
    }
}

struct EventLabel: View {
    let event: FTCEvent
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(event.code).font(.caption.bold()).foregroundStyle(.indigo)
            Text(event.title).font(.headline)
            Label(event.dateLabel, systemImage: "calendar")
            if !event.location.isEmpty {
                Label(event.location, systemImage: "mappin.and.ellipse")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.primary)
    }
}

struct EventsView: View {
    @State private var season: Int?
    @State private var search = ""
    @State private var state = CompetitionLoad<FTCEventList>()

    private func filtered(_ events: [FTCEvent], term: String) -> [FTCEvent] {
        guard !term.isEmpty else { return events }
        var matches = events.filter { $0.matchesSearch(term) }
        if let index = matches.firstIndex(where: { $0.code.caseInsensitiveCompare(term) == .orderedSame }) {
            let exact = matches.remove(at: index)
            matches.insert(exact, at: 0)
        }
        return matches
    }

    var body: some View {
        NavigationStack {
            List {
                if let response = state.value {
                    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
                    let events = filtered(response.events, term: term)
                    if events.isEmpty {
                        if term.isEmpty {
                            ContentUnavailableView("No events published", systemImage: "calendar")
                                .listRowBackground(Color.clear)
                        } else {
                            ContentUnavailableView.search(text: term).listRowBackground(Color.clear)
                        }
                    } else {
                        Section {
                            ForEach(events, id: \.code) { event in
                                NavigationLink {
                                    EventDetailView(event: event, season: response.season)
                                } label: {
                                    EventLabel(event: event)
                                }
                                .glassRow(interactive: true)
                            }
                        } header: {
                            Text("\(String(response.season)) season · \(events.count) events")
                                .font(.headline).textCase(nil)
                        }
                    }
                } else {
                    LoadStatus(state: state, message: "Loading events…")
                }
            }
            .competitionList()
            .navigationTitle("Events")
            .toolbar { SeasonMenu(selection: $season) }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Event name, location or code")
            .task(id: "\(season ?? 0)/\(state.retry)") {
                await state.run(key: String(season ?? 0)) {
                    let response = try await CompetitionStore.shared.events(season: season)
                    // FIRST supplies a full season in one response. List renders rows lazily.
                    let today = Date.now.formatted(.iso8601.year().month().day())
                    let sorted = response.events.sorted { lhs, rhs in
                        let left = lhs.dateEnd ?? lhs.dateStart ?? ""
                        let right = rhs.dateEnd ?? rhs.dateStart ?? ""
                        if (left < today) != (right < today) { return left >= today }
                        if left == right { return lhs.title < rhs.title }
                        return left < today ? left > right : left < right
                    }
                    return FTCEventList(season: response.season, events: sorted)
                }
            }
        }
    }
}

struct EventDetailView: View {
    let event: FTCEvent
    let season: Int
    private enum Tab: String, CaseIterable { case matches = "Matches", rankings = "Rankings", details = "Details" }
    private enum Feed: String, CaseIterable { case qualification = "Quals", playoff = "Playoffs", results = "Results" }
    @State private var tab = Tab.matches
    @State private var feed = Feed.qualification
    @State private var games = CompetitionLoad<[FTCMatch]>()
    @State private var ranks = CompetitionLoad<[FTCRanking]>()
    private let store = CompetitionStore.shared

    var body: some View {
        List {
            EventLabel(event: event).glassRow()
            Picker("Event section", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            switch tab {
            case .matches: matchRows
            case .rankings: rankingRows
            case .details:
                Section("Event details") {
                    VStack(spacing: 14) {
                        LabeledContent("Season", value: String(season))
                        LabeledContent("Event code", value: event.code)
                        LabeledContent("Dates", value: event.dateLabel)
                        LabeledContent("Location", value: event.location.isEmpty ? "Not published" : event.location)
                        if let venue = event.venue { LabeledContent("Venue", value: venue) }
                        if let type = event.typeName { LabeledContent("Type", value: type) }
                        if let zone = event.timezone { LabeledContent("Time zone", value: zone) }
                    }
                    .glassRow()
                    Link("FIRST Tech Challenge data", destination: URL(string: "https://ftc-events.firstinspires.org/services/API")!)
                        .glassRow(interactive: true)
                }
            }
        }
        .competitionList()
        .navigationTitle(event.code)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(tab)/\(feed)/\(games.retry)/\(ranks.retry)") {
            switch tab {
            case .matches:
                await games.run(key: feed.rawValue) {
                    switch feed {
                    case .qualification: try await store.schedule(event.code, season: season, level: .qualification)
                    case .playoff: try await store.schedule(event.code, season: season, level: .playoff)
                    case .results: try await store.matches(event.code, season: season)
                    }
                }
            case .rankings:
                await ranks.run { try await store.rankings(event.code, season: season) }
            case .details: break
            }
        }
    }

    @ViewBuilder private var matchRows: some View {
        Section {
            Picker("Match list", selection: $feed) {
                ForEach(Feed.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if let matches = games.value {
                if matches.isEmpty {
                    Text(feed == .results ? "No results published yet." : "No schedule published yet.")
                        .glassRow()
                }
                ForEach(matches.enumerated(), id: \.offset) { _, match in
                    NavigationLink {
                        MatchDetailView(event: event, season: season, match: match)
                    } label: {
                        MatchRow(match: match)
                    }
                    .glassRow(interactive: true)
                }
            } else {
                LoadStatus(state: games, message: "Loading matches…")
            }
        } header: {
            Text(feed == .results ? "Completed matches" : "Schedule · Event local time")
        }
    }

    @ViewBuilder private var rankingRows: some View {
        Section("Official rankings · W–L–T") {
            if let rows = ranks.value {
                if rows.isEmpty { Text("Rankings haven’t been published yet.").glassRow() }
                ForEach(rows.enumerated(), id: \.offset) { _, row in
                    TeamLink(number: row.teamNumber, season: season) {
                        HStack(spacing: 12) {
                            Text(row.rank.map(String.init) ?? "—")
                                .font(.title2.bold()).foregroundStyle(.indigo)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.teamName ?? "Team").font(.headline)
                                Text(row.teamNumber.map { "#\(String($0))" } ?? "Number unavailable")
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let record = row.record { Text(record).monospacedDigit() }
                        }
                    }
                    .glassRow(interactive: true)
                }
            } else {
                LoadStatus(state: ranks, message: "Loading rankings…")
            }
        }
    }
}

extension FTCRanking {
    var record: String? {
        guard let wins, let losses, let ties else { return nil }
        return "\(wins)–\(losses)–\(ties)"
    }
}
