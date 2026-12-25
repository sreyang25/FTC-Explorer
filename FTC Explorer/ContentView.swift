import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            Tab("Explore", systemImage: "safari") { ExploreView() }
            Tab("Rankings", systemImage: "list.number") { RankingsView() }
            Tab("Events", systemImage: "calendar") { EventsView() }
            Tab("Community", systemImage: "person.2") { CommunityView() }
            Tab("Profile", systemImage: "person.crop.circle") { ProfileView() }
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
                    SeasonBanner()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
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

private struct GlassPlaceholder: ViewModifier {
    func body(content: Content) -> some View {
        ScrollView {
            content
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 16)
                .background { GlassPanel() }
                .padding(20)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .background { ExplorerBackdrop() }
    }
}

// MARK: - Rankings Screen

struct RankingsView: View {
    @State private var season: Int?
    @State private var metric = EventRankingMetric.np
    @State private var error: String?
    private let store = CompetitionStore.shared

    var body: some View {
        let year = season ?? store.currentSeason
        let snapshot = year.flatMap { store.worldRatingSnapshot(season: $0) }
        NavigationStack {
            List {
                Section("Worldwide rankings") {
                    Picker("Season", selection: $season) {
                        Text("Current season").tag(Int?.none)
                        let current = store.currentSeason ?? Calendar.current.component(.year, from: .now)
                        if current > 2019 {
                            ForEach((2019..<current).reversed(), id: \.self) {
                                Text("\($0)–\($0 + 1)").tag(Optional($0))
                            }
                        }
                    }.glassRow()
                    Picker("Rank by", selection: $metric) {
                        ForEach(EventRankingMetric.allCases) { Text($0.title).tag($0) }
                    }.glassRow()
                }
                if let error {
                    Text(error).foregroundStyle(.secondary).glassRow()
                } else if let year, let snapshot {
                    let rows = snapshot.teams(for: metric.ratingMetric)
                    Section(metric == .dpr ? "\(year) · lower DPR ranks higher" : "\(year) · \(metric.title)") {
                        if rows.isEmpty {
                            Text("No reliable \(metric.title) values are cached for this season yet.").glassRow()
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.team) { index, row in
                            TeamLink(number: row.team, season: year) {
                                HStack(spacing: 12) {
                                    Text("#\(index + 1)").font(.headline.monospacedDigit())
                                        .foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                                    Text("Team \(row.team)").font(.headline)
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 3) {
                                        Text(row.value.formatted(.number.precision(.fractionLength(1))))
                                            .font(.headline.monospacedDigit()).foregroundStyle(.indigo)
                                        Text("\(row.matches) matches").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }.glassRow()
                            }
                        }
                    }
                    Section {
                        Text("Ranked by each team’s best reliable event OPR, matching the season ranking rule. This list updates as team stats pages load more events. Teams without a reliable fit are omitted. OPR is an estimate, not an official FIRST ranking.")
                            .font(.caption).foregroundStyle(.secondary).glassRow()
                        Text("Cached events: \(snapshot.checkedEvents)")
                            .font(.caption).foregroundStyle(.secondary).glassRow()
                    }
                } else if year != nil {
                    ContentUnavailableView(
                        "No cached ratings yet",
                        systemImage: "chart.bar.xaxis",
                        description: Text("Open team stats pages to load event OPRs. Rankings will use those existing values and update as more events become available.")
                    ).modifier(GlassPlaceholder())
                } else {
                    ProgressView("Loading season…").glassRow()
                }
            }
            .competitionList()
            .navigationTitle("Rankings")
            .task(id: season ?? 0) {
                error = nil
                guard season == nil, store.currentSeason == nil else { return }
                do { _ = try await store.events(season: nil) }
                catch { self.error = error.localizedDescription }
            }
        }
    }
}

enum EventRankingMetric: String, CaseIterable, Identifiable {
    case np, auto, teleop, dpr
    var id: String { rawValue }
    var title: String {
        switch self {
        case .np: "Total NP OPR"
        case .auto: "Autonomous OPR"
        case .teleop: "TeleOp OPR"
        case .dpr: "Defensive PR"
        }
    }
    var ratingMetric: RatingMetric {
        switch self {
        case .np: .opr
        case .dpr: .dpr
        case .auto: .component("autoPoints")
        case .teleop: .component("teleopPoints")
        }
    }
}

// MARK: - Community Screen

struct CommunityView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Community",
                systemImage: "person.2",
                description: Text("Connect with other FTC teams here.")
            )
            .modifier(GlassPlaceholder())
            .navigationTitle("Community")
        }
    }
}

// MARK: - Profile Screen

struct ProfileView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Your Profile",
                systemImage: "person.crop.circle",
                description: Text("Your team and account information will appear here.")
            )
            .modifier(GlassPlaceholder())
            .navigationTitle("Profile")
        }
    }
}
