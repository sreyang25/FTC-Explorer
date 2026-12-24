import SwiftUI

// MARK: - Team Model

struct Team: Identifiable {
    let id: Int
    let name: String
    let location: String
    let averageScore: Int
    let robotName: String
}

// MARK: - Sample Data

let sampleTeams: [Team] = [
    Team(
        id: 12345,
        name: "Example Robotics",
        location: "California",
        averageScore: 120,
        robotName: "Atlas"
    ),
    Team(
        id: 67890,
        name: "Cyber Knights",
        location: "Texas",
        averageScore: 105,
        robotName: "Nova"
    ),
    Team(
        id: 24680,
        name: "Tech Titans",
        location: "Washington",
        averageScore: 95,
        robotName: "Titan"
    )
]

struct ContentView: View {
    var body: some View {
        TabView {
            Tab("Explore", systemImage: "safari") { ExploreView() }
            Tab("Stats", systemImage: "chart.bar.xaxis") { StatsView() }
            Tab("Events", systemImage: "calendar") { EventsView() }
            Tab("Community", systemImage: "person.2") { CommunityView() }
            Tab("Profile", systemImage: "person.crop.circle") { ProfileView() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(.indigo)
    }
}

struct ExploreView: View {
    @State private var searchText = ""

    private var results: [Team] {
        sampleTeams.filter {
            searchText.isEmpty || String($0.id).contains(searchText)
                || $0.name.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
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
                            }
                        }
                    } header: {
                        Text(searchText.isEmpty ? "Featured Teams" : "Results (\(results.count))")
                            .font(.title2.bold())
                            .foregroundStyle(.primary)
                            .textCase(nil)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if results.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .navigationTitle("FTC Explorer")
            .searchable(text: $searchText, prompt: "Team name or number")
        }
    }
}

private struct SeasonBanner: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Current season", systemImage: "calendar")
                .font(.subheadline.weight(.medium))
                .padding(.bottom, 20)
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
                LinearGradient(colors: [Color(red: 0.08, green: 0.08, blue: 0.3),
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

private struct TeamBadge: View {
    let team: Team
    @ScaledMetric var size = 44.0

    var body: some View {
        let color: Color = switch team.id {
        case 67890: .purple
        case 24680: .teal
        default: .indigo
        }
        Image(systemName: String(team.name.prefix(1)).lowercased() + ".circle.fill")
            .font(.system(size: size))
            .foregroundStyle(color.gradient)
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
            VStack(spacing: 0) {
                Text("\(team.averageScore)")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                Text("Avg").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Average score \(team.averageScore)")
        }
        .padding(.vertical, 8)
    }
}

struct TeamDetailView: View {
    let team: Team

    var body: some View {
        List {
            VStack(spacing: 8) {
                TeamBadge(team: team).scaleEffect(1.5).padding()
                Text(team.name).font(.title.bold())
                Text("Team \(String(team.id)) · \(team.location)")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)

            Section("Performance") {
                LabeledContent {
                    Text("\(team.averageScore)")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .foregroundStyle(.primary)
                } label: {
                    Label("Average score", systemImage: "chart.bar.fill")
                }
            }
            Section("Robot Profile") {
                Label(team.robotName, systemImage: "gearshape.2.fill")
                    .font(.headline)
            }
        }
        .navigationTitle("Team Profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ShareLink(item: "FTC Team #\(team.id) · \(team.name) · \(team.location)\nRobot: \(team.robotName)\nAverage score: \(team.averageScore)")
        }
    }
}
// MARK: - Stats Screen

struct StatsView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Statistics",
                systemImage: "chart.bar.xaxis",
                description: Text("FTC team and competition statistics will appear here.")
            )
            .navigationTitle("Stats")
        }
    }
}

// MARK: - Events Screen

struct EventsView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Events",
                systemImage: "calendar",
                description: Text("Upcoming FTC competitions will appear here.")
            )
            .navigationTitle("Events")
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
            .navigationTitle("Profile")
        }
    }
}
