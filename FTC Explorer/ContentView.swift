import SwiftUI

struct ContentView: View {
    @State private var assistant = ScoutAssistant()
    @State private var hub = CompanionStore.shared
    @AppStorage("scoutingTeam") private var number = 0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var assistant = assistant
        TabView(selection: $assistant.tab) {
            Tab("Home", systemImage: "house", value: ExplorerTab.home) { CompetitionHome() }
            Tab("Explore", systemImage: "safari", value: ExplorerTab.explore) { ExploreView() }
            Tab("Compete", systemImage: "flag.checkered", value: ExplorerTab.compete) { CompeteView() }
            Tab("Ask", systemImage: "sparkles", value: ExplorerTab.ask) {
                NavigationStack { AskView() }.id(assistant.chat.id)
            }
            Tab("Team", systemImage: "person.3", value: ExplorerTab.team) { CompanionTeamView() }
        }
        .environment(assistant)
        .environment(hub)
        .task(id: number) {
            assistant.companionAnswer = hub.answer
            hub.switchTeam(number)
            await hub.discover()
        }
        .task(id: "\(phase == .active)/\(number)") {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await hub.sync()
                do { try await Task.sleep(for: .seconds(125)) } catch { return }
                if hub.active != nil { await hub.refresh() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(.indigo)
    }
}

struct ExplorerBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
            if scheme == .light && !reduceTransparency {
                MeshGradient(
                    width: 3, height: 3,
                    points: [
                        [0, 0], [0.5, 0], [1, 0],
                        [0, 0.36], [0.66, 0.55], [1, 0.68],
                        [0, 1], [0.5, 1], [1, 1]
                    ],
                    colors: [
                        .indigo, .blue, .cyan,
                        .purple, .clear, .teal,
                        .clear, .indigo, .blue
                    ]
                )
                .opacity(0.34)
            }
        }
        .ignoresSafeArea()
    }
}

struct GlassPanel: View {
    var interactive = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if reduceTransparency {
            shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
        } else {
            let glass: Glass = interactive ? .clear.interactive() : .clear
            let dark = scheme == .dark
            shape.fill(LinearGradient(
                colors: [.white.opacity(dark ? 0.11 : 0.14),
                         .white.opacity(dark ? 0.045 : 0.14)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
                .glassEffect(glass, in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: dark
                                ? [.white.opacity(0.45), .clear, .white.opacity(0.06), .white.opacity(0.28)]
                                : [.white.opacity(0.58), .clear, .white.opacity(0.24)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
                    .allowsHitTesting(false)
                }
                .shadow(color: dark ? .clear : .indigo.opacity(0.10), radius: 8, y: 4)
        }
    }
}

struct ExploreView: View {
    @State private var model = ExploreViewModel()

    var body: some View {
        let results = model.results
        let searchText = model.query
        NavigationStack {
            List {
                if searchText.isEmpty {
                    NavigationLink { EventsView() } label: { Label("Events", systemImage: "calendar") }.glassRow()
                    NavigationLink { RankingsView() } label: { Label("World rankings", systemImage: "list.number") }.glassRow()
                    SeasonBanner()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    NavigationLink {
                        AllianceSelectionView()
                    } label: {
                        Label("Alliance Selection", systemImage: "person.2.badge.plus")
                            .font(.headline)
                    }
                    .glassRow(interactive: true)
                }
                if !results.isEmpty {
                    Section {
                        ForEach(results) { team in
                            NavigationLink {
                                TeamDetailView(team: team)
                            } label: {
                                TeamRow(team: team)
                                    .padding(.vertical, 6)
                            }
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(GlassPanel(interactive: true).padding(.vertical, 5))
                        }
                    } header: {
                        Text(searchText.isEmpty ? "Teams" : "Results (\(results.count))")
                            .font(.title2.bold())
                            .foregroundStyle(.primary)
                            .textCase(nil)
                    }
                }
                status(hasResults: !results.isEmpty)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background { ExplorerBackdrop() }
            .navigationTitle("FTC Explorer")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        ProfileView()
                    } label: {
                        Label("Profile", systemImage: "person.crop.circle")
                    }
                }
            }
            .searchable(text: $model.searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Team name or number")
        }
    }

    @ViewBuilder
    private func status(hasResults: Bool) -> some View {
        if model.isNumberSearch {
            switch model.lookup {
            case .loading:
                ProgressView("Searching teams…")
                    .task(id: model.searchText) { await model.search() }
            case .failed(let message):
                retry(message, action: model.retrySearch)
            case .missing:
                ContentUnavailableView.search(text: model.query)
            case .invalid:
                Text(FTCError.invalidNumber.localizedDescription)
            case .found:
                EmptyView()
            }
        } else if model.needsPage {
            if let message = model.pageError {
                retry(message, action: model.retryPage)
            } else {
                ProgressView("Loading teams…")
                    .task(id: model.nextPage) { await model.loadNextPage() }
            }
        } else if model.query.isEmpty {
            if !hasResults {
                ContentUnavailableView("No teams available", systemImage: "person.3")
            }
        } else {
            if !hasResults {
                ContentUnavailableView.search(text: model.query)
            }
            Text("Name search covers loaded teams only. Enter a team number to search all teams.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func retry(_ message: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Text(message).multilineTextAlignment(.center)
            Button("Retry", action: action).buttonStyle(.glass)
        }
    }
}

private struct SeasonBanner: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Current season", systemImage: "calendar")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .glassEffect(.clear, in: .capsule)
                .padding(.bottom, 14)
            Text("BIOBUZZ")
                .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                .minimumScaleFactor(0.65)
                .lineLimit(1)
            Text("2026–2027")
                .font(.headline)
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack(alignment: .trailing) {
                LinearGradient(colors: scheme == .dark
                               ? [Color(white: 0.12), Color(white: 0.19), Color(white: 0.32)]
                               : [Color(red: 0.08, green: 0.08, blue: 0.3),
                                        .indigo, .cyan],
                               startPoint: .leading, endPoint: .bottomTrailing)
                ZStack {
                    ForEach(0..<4) { index in
                        Image(systemName: "hexagon")
                            .font(.system(size: CGFloat(70 + index * 48), weight: .thin))
                            .rotationEffect(.degrees(Double(index) * 12))
                    }
                }
                .foregroundStyle(.white.opacity(0.35))
                .frame(width: 110)
                .accessibilityHidden(true)
                LinearGradient(colors: [.black.opacity(0.38), .clear],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .clipShape(.rect(cornerRadius: 26))
    }
}

struct TeamBadge: View {
    let team: Team
    @ScaledMetric var size = 44.0

    var body: some View {
        let initial = team.name.prefix(1).lowercased()
        let symbol = initial.range(of: "^[a-z0-9]$", options: .regularExpression) == nil
            ? "person.3.fill" : initial + ".circle.fill"
        Image(systemName: symbol)
            .font(.system(size: size))
            .foregroundStyle(Color.indigo.gradient)
            .accessibilityHidden(true)
    }
}

private struct TeamRow: View {
    let team: Team
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            TeamBadge(team: team)
            VStack(alignment: .leading, spacing: 4) {
                Text(team.name).font(.headline)
                Text("#\(String(team.id)) · \(team.location)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let score = team.averageScore {
                VStack(spacing: 0) {
                    Text("\(score)")
                        .font(.system(.title3, design: .rounded, weight: .bold))
                    Text("Avg").font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Average score \(score)")
            }
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Rankings Screen

struct RankingsView: View {
    @Environment(\.scenePhase) private var phase
    @State private var season: Int?
    @State private var seasons: [Int] = []
    @State private var metric = RankingMetric.np
    @State private var page: RankingPage?
    @State private var requestedSeason: Int?
    @State private var failure: LeaderboardError?
    @State private var retry = 0
    private let store = CompetitionStore.shared

    init(season: Int? = nil, metric: RankingMetric = .np) {
        _season = State(initialValue: season)
        _metric = State(initialValue: metric)
    }

    private var displayedPage: RankingPage? {
        requestedSeason == season && page?.metric == metric ? page : nil
    }

    var body: some View {
        Group {
            List {
                Section("Worldwide rankings") {
                    Picker("Season", selection: $season) {
                        Text("Latest season").tag(Int?.none)
                        ForEach(seasons, id: \.self) { year in
                            Text("\(String(year))–\(String(year + 1))").tag(Optional(year))
                        }
                    }.glassRow()
                    Picker("Rank by", selection: $metric) {
                        ForEach(RankingMetric.allCases) { Text($0.title).tag($0) }
                    }.glassRow()
                }
                if let failure {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(failure.localizedDescription)
                        if displayedPage != nil {
                            Text("Showing the last downloaded list.").font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Try again") { retry += 1 }.buttonStyle(.glass)
                    }.glassRow()
                }
                if let page = displayedPage {
                    leaderboard(page)
                } else if failure == nil {
                    ProgressView("Loading rankings…").glassRow()
                }
            }
            .competitionList()
            .navigationTitle("Rankings")
            .task(id: "\(season ?? 0)/\(metric.rawValue)/\(retry)/\(phase == .active)") {
                guard phase == .active else { return }
                let requested = season
                let selected = metric
                failure = nil
                if displayedPage == nil {
                    let copy = await RankingPage.saved(season: requested, metric: selected)
                    guard !Task.isCancelled else { return }
                    requestedSeason = requested
                    page = copy
                }
                while !Task.isCancelled {
                    async let listing = try? store.rankingSeasons()
                    do {
                        let result = try await store.leaderboard(season: requested, metric: selected)
                        guard !Task.isCancelled else { return }
                        page = result
                        failure = nil
                    } catch {
                        guard !Task.isCancelled else { return }
                        failure = .classify(error)
                    }
                    if let years = await listing, !Task.isCancelled { seasons = years }
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                }
            }
        }
    }

    @ViewBuilder private func leaderboard(_ page: RankingPage) -> some View {
        Section {
            if page.rows.isEmpty {
                Text("No \(page.metric.title) results published for this season.").glassRow()
            }
            ForEach(page.rows) { row in
                TeamLink(number: row.team, season: page.season) {
                    RankingTeamRow(rank: row.rank, number: row.team, season: page.season,
                                   fallbackName: row.displayName, event: row.event, value: row.value,
                                   matches: row.matches, observations: row.observations)
                }.glassRow(interactive: true)
            }
        } header: {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(String(page.season)) · \(page.rows.count) teams · \(page.events) events")
                Text(page.metric == .dpr ? "Lowest event DPR first" : "Highest event \(page.metric.title) first")
                Text("Updated \(page.updated.formatted(date: .abbreviated, time: .shortened))")
            }
        } footer: {
            Text("Estimates from FIRST qualification results. Each team appears once with its best event for this metric. NP excludes penalty points. DPR estimates opposing alliance scoring.")
        }
    }
}

private struct RankingTeamRow: View {
    let rank: Int
    let number: Int
    let season: Int
    let fallbackName: String
    let event: String
    let value: Double
    let matches: Int
    let observations: Int
    @State private var teamName: String?

    var body: some View {
        HStack(spacing: 12) {
            Text("#\(rank)").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(teamName ?? fallbackName).font(.headline)
                Text("Team \(number) · \(event)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(value.formatted(.number.precision(.fractionLength(2))))
                    .font(.headline.monospacedDigit()).foregroundStyle(.indigo)
                Text("\(matches) matches · \(observations) scores")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .task(id: "\(season)/\(number)") {
            if let team = try? await CompetitionStore.shared.team(number, season: season) {
                teamName = team.name
            }
        }
    }
}

// MARK: - Profile Screen

struct ProfileView: View {
    @AppStorage("scoutingTeam") private var team = 0
    @State private var choosing = false

    var body: some View {
        List {
            Section {
                Button { choosing = true } label: {
                    LabeledContent("My team", value: team > 0 ? "#\(team)" : "Choose a team")
                }.glassRow(interactive: true)
                if team > 0 {
                    Button("Remove team", role: .destructive) { team = 0 }.glassRow(interactive: true)
                }
            } footer: {
                Text("Ask uses this team when you say “we” or “my team”. This setting stays on this device.")
            }
        }
        .competitionList()
        .navigationTitle("Profile")
        .sheet(isPresented: $choosing) {
            PredictorDirectory(season: nil, used: []) {
                team = $0.id
                choosing = false
            }
        }
    }
}
