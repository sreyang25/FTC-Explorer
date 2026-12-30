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
        Group {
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
    private enum Tab: String, CaseIterable { case matches = "Matches", rankings = "Rankings", awards = "Awards", details = "Details" }
    private enum Feed: String, CaseIterable { case qualification = "Quals", playoff = "Playoffs", results = "Results" }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab = Tab.matches
    @State private var feed = Feed.qualification
    @State private var matchTeamSearch = ""
    @FocusState private var isTeamSearchFocused: Bool
    @State private var selectedMatchTeam: Int?
    @State private var eventMatchTeams: [FTCMatchTeam] = []
    @State private var directoryTeamNames: [Int: [String]] = [:]
    @State private var games = CompetitionLoad<[FTCMatch]>()
    @State private var ranks = CompetitionLoad<[FTCRanking]>()
    private let store = CompetitionStore.shared

    @State private var selecting: Bool
    @State private var opened: Bool

    init(event: FTCEvent, season: Int, selection: Bool = false, awards: Bool = false) {
        self.event = event
        self.season = season
        _selecting = State(initialValue: selection)
        _opened = State(initialValue: selection)
        _tab = State(initialValue: awards ? .awards : .matches)
    }

    var body: some View {
        ZStack {
            details.opacity(selecting ? 0 : 1).allowsHitTesting(!selecting).accessibilityHidden(selecting)
            if opened {
                SelectionWorkspace(event: event, season: season, active: selecting)
                    .opacity(selecting ? 1 : 0).allowsHitTesting(selecting).accessibilityHidden(!selecting)
            }
        }
        .navigationTitle(selecting ? event.title : event.code)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if selecting {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Event") { selecting = false }.accessibilityLabel("Return to event details")
                }
            } else {
                ToolbarItem { AskButton(context: ScoutContext(season: season, event: event.code)) }
            }
        }
    }

    private var details: some View {
        VStack(spacing: 0) {
            if tab == .matches { teamSearchBar }
            eventList
        }
        .background { ExplorerBackdrop() }
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if showsTeamSuggestions {
                    teamSearchSuggestions
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.24), value: showsTeamSuggestions)
            .padding(.top, 52)
            .padding(.horizontal, 16)
        }
        .task(id: "\(tab)/\(feed)/\(games.retry)") {
            guard tab == .matches else { return }
            await games.run(key: feed.rawValue) { try await loadMatches(feed) }
        }
        .task(id: ranks.retry) {
            await ranks.run { try await store.rankings(event.code, season: season) }
        }
        .task(id: isTeamSearchFocused) {
            guard isTeamSearchFocused else { return }
            async let qualifications = try? loadMatches(.qualification)
            async let playoffs = try? loadMatches(.playoff)
            async let results = try? loadMatches(.results)
            let feeds = await [qualifications, playoffs, results]
            guard !Task.isCancelled else { return }
            eventMatchTeams = feeds.compactMap { $0 }.flatMap { $0.flatMap { $0.teams ?? [] } }
        }
        .task(id: teamsMissingNames) {
            await lookUpTeamNames(teamsMissingNames)
        }
    }

    private var showsTeamSuggestions: Bool {
        tab == .matches && isTeamSearchFocused && !teamQuery.isEmpty
    }

    private func loadMatches(_ feed: Feed) async throws -> [FTCMatch] {
        switch feed {
        case .qualification: try await store.schedule(event.code, season: season, level: .qualification)
        case .playoff: try await store.schedule(event.code, season: season, level: .playoff)
        case .results: try await store.matches(event.code, season: season)
        }
    }

    private var eventList: some View {
        List {
            EventLabel(event: event).glassRow()
            DownloadEventButton(event: event, season: season)
            Button {
                isTeamSearchFocused = false
                opened = true
                selecting = true
            } label: {
                Label("Alliance Selection", systemImage: "person.2.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .listRowBackground(Color.clear)
            Picker("Event section", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            switch tab {
            case .matches: matchRows
            case .rankings: rankingRows
            case .awards: EventAwardsView(event: event, season: season, rankings: ranks.value ?? [])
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
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private var teamSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField("Find matches by team name or number", text: $matchTeamSearch)
                .focused($isTeamSearchFocused)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onChange(of: matchTeamSearch) {
                    if !teamQuery.isEmpty { selectedMatchTeam = nil }
                }
            if !matchTeamSearch.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { matchTeamSearch = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var matchRows: some View {
        Section {
            Picker("Match list", selection: $feed) {
                ForEach(Feed.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if let selectedMatchTeam {
                HStack {
                    Label(teamLabel(selectedMatchTeam, publishedName: publishedTeamNames[selectedMatchTeam]),
                          systemImage: "line.3.horizontal.decrease")
                    Spacer()
                    Button("Clear team filter", systemImage: "xmark.circle.fill") { self.selectedMatchTeam = nil }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
                .glassRow()
            }
            if let matches = games.value {
                let filteredMatches = matches.enumerated().filter { _, match in
                    if let selectedMatchTeam {
                        return match.teams?.contains { $0.teamNumber == selectedMatchTeam } == true
                    }
                    guard !teamQuery.isEmpty else { return true }
                    let matchingTeams = matchingTeamNumbers
                    return match.teams?.contains { member in
                        guard let number = member.teamNumber else { return false }
                        return matchingTeams.contains(number)
                    } == true
                }
                if matches.isEmpty {
                    Text(feed == .results ? "No results published yet." : "No schedule published yet.")
                        .glassRow()
                } else if filteredMatches.isEmpty {
                    Text("No matches found for that team.").glassRow()
                }
                ForEach(filteredMatches, id: \.offset) { _, match in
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

    private var teamSearchSuggestions: some View {
        let names = publishedTeamNames
        let suggestions = eventTeamNumbers.sorted().filter { number in
            if let teamNumberQuery { return String(number).contains(teamNumberQuery) }
            return names[number]?.localizedStandardContains(teamQuery) == true
                || directoryTeamNames[number]?.contains { $0.localizedStandardContains(teamQuery) } == true
        }

        let visibleCount = min(max(suggestions.count, 1), 3)
        return Group {
            if suggestions.isEmpty {
                Text(resolvingTeamNames ? "Looking up team names…" : "No teams found.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(suggestions, id: \.self) { number in
                                Button {
                                    selectedMatchTeam = number
                                    isTeamSearchFocused = false
                                    matchTeamSearch = ""
                                } label: {
                                    Text(teamLabel(number, publishedName: names[number]))
                                        .lineLimit(1)
                                        .padding(.horizontal, 12)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(TeamSuggestionButtonStyle())
                            }
                        }
                    }
                    .scrollDismissesKeyboard(.never)
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: teamQuery) {
                        if let first = suggestions.first { scroll.scrollTo(first, anchor: .top) }
                    }
                }
            }
        }
        .frame(height: CGFloat(visibleCount * 44))
        .padding(4)
        .frame(maxWidth: 300, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: visibleCount)
    }

    private func teamLabel(_ number: Int, publishedName: String?) -> String {
        let name = publishedName ?? directoryTeamNames[number]?.first
        return name.map { "#\(String(number)) · \($0)" } ?? "Team \(String(number))"
    }

    private var teamQuery: String {
        matchTeamSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var teamNumberQuery: String? {
        let query = teamQuery
        let digits = query.hasPrefix("#") ? String(query.dropFirst()) : query
        return !digits.isEmpty && digits.allSatisfy(\.isNumber) ? digits : nil
    }

    private var matchTeams: [FTCMatchTeam] {
        eventMatchTeams + (games.value ?? []).flatMap { $0.teams ?? [] }
    }

    private var eventTeamNumbers: Set<Int> {
        let numbers = matchTeams.compactMap(\.teamNumber) + (ranks.value ?? []).compactMap(\.teamNumber)
        return Set(numbers.filter { $0 > 0 })
    }

    private var matchingTeamNumbers: Set<Int> {
        if let query = teamNumberQuery {
            return Set(eventTeamNumbers.filter { String($0).contains(query) })
        }
        let query = teamQuery
        let names = publishedTeamNames
        return Set(eventTeamNumbers.filter { number in
            names[number]?.localizedStandardContains(query) == true
                || directoryTeamNames[number]?.contains { $0.localizedStandardContains(query) } == true
        })
    }

    private var publishedTeamNames: [Int: String] {
        var names: [Int: String] = [:]
        for row in ranks.value ?? [] {
            if let number = row.teamNumber, let name = row.teamName, !name.isEmpty { names[number] = name }
        }
        for member in matchTeams {
            if let number = member.teamNumber, let name = member.teamName, !name.isEmpty { names[number] = name }
        }
        return names
    }

    private var teamsMissingNames: [Int] {
        guard isTeamSearchFocused, !teamQuery.isEmpty, teamNumberQuery == nil,
              ranks.value != nil || ranks.error != nil else { return [] }
        let names = publishedTeamNames
        return eventTeamNumbers.filter { names[$0] == nil }.sorted()
    }

    private var resolvingTeamNames: Bool {
        guard !teamQuery.isEmpty, teamNumberQuery == nil else { return false }
        return (ranks.value == nil && ranks.error == nil)
            || teamsMissingNames.contains { directoryTeamNames[$0] == nil }
    }

    private func lookUpTeamNames(_ numbers: [Int]) async {
        let remaining = numbers.filter { directoryTeamNames[$0] == nil }
        for start in stride(from: 0, to: remaining.count, by: 4) {
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: (Int, [String]).self) { group in
                for number in remaining.dropFirst(start).prefix(4) {
                    group.addTask { [store, season] in
                        guard let team = try? await store.team(number, season: season) else { return (number, []) }
                        return (number, [team.name, team.nameFull].compactMap { $0 })
                    }
                }
                for await (number, names) in group where !Task.isCancelled {
                    directoryTeamNames[number] = names
                }
            }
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

private struct TeamSuggestionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.10 : 0), in: .rect(cornerRadius: 14))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension FTCRanking {
    var record: String? {
        guard let wins, let losses, let ties else { return nil }
        return "\(wins)–\(losses)–\(ties)"
    }
}
