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

// MARK: - App Tabs

enum AppTab: String, CaseIterable, Identifiable {
    case explore = "Explore"
    case stats = "Stats"
    case events = "Events"
    case community = "Community"
    case profile = "Profile"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .explore: return "safari"
        case .stats: return "chart.bar.xaxis"
        case .events: return "calendar"
        case .community: return "person.2"
        case .profile: return "person.crop.circle"
        }
    }
}

// MARK: - Main Content View

struct ContentView: View {
    @State private var selectedTab: AppTab = .explore

    var body: some View {
        Group {
            switch selectedTab {
            case .explore:
                ExploreView()
            case .stats:
                StatsView()
            case .events:
                EventsView()
            case .community:
                CommunityView()
            case .profile:
                ProfileView()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 4) {
                    ForEach(AppTab.allCases) { tab in
                        Button {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
                                selectedTab = tab
                            }
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: tab.symbol)
                                    .font(.system(size: 19, weight: .medium))

                                Text(tab.rawValue)
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(
                                selectedTab == tab ? Color.primary : Color.secondary
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            selectedTab == tab
                                ? .regular
                                : .clear,
                            in: Capsule()
                        )
                    }
                }
                .padding(6)
                .glassEffect(.regular, in: Capsule())
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 4)
        }
    }
}

// MARK: - Explore Screen

struct ExploreView: View {
    @State private var searchText = ""

    var filteredTeams: [Team] {
        if searchText.isEmpty {
            return sampleTeams
        }

        return sampleTeams.filter {
            String($0.id).contains(searchText) ||
            $0.name.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {

                    // Header
                    VStack(alignment: .leading, spacing: 6) {
                        Text("FTC EXPLORER")
                            .font(.caption)
                            .fontWeight(.bold)
                            .foregroundStyle(.blue)

                        Text("Discover FTC.")
                            .font(.largeTitle.bold())

                        Text("Teams, robots, and competition data.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Season Section
                    VStack(alignment: .leading, spacing: 8) {
                        Text("CURRENT SEASON")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)

                        Text("2026–2027")
                            .font(.largeTitle.bold())

                        Text("BIOBUZZ")
                            .font(.headline)
                            .foregroundStyle(.blue)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: 24)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.blue.opacity(0.15),
                                        Color.cyan.opacity(0.07)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    }

                    // Teams
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Featured Teams")
                                .font(.title2.bold())

                            Spacer()

                            Text("\(filteredTeams.count) teams")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        ForEach(filteredTeams) { team in
                            NavigationLink {
                                TeamDetailView(team: team)
                            } label: {
                                TeamCard(team: team)
                            }
                            .buttonStyle(.plain)
                        }

                        if filteredTeams.isEmpty {
                            ContentUnavailableView.search(
                                text: searchText
                            )
                        }
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                prompt: "Search teams or numbers"
            )
        }
    }
}

// MARK: - Team Card

struct TeamCard: View {
    let team: Team

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "gearshape.2.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)
                    .frame(width: 50, height: 50)
                    .background(Color.blue.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                VStack(alignment: .leading, spacing: 4) {
                    Text(team.name)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Text("Team \(team.id)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Text(team.location)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }

            Divider()

            HStack {
                Text("Average Score")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Text("\(team.averageScore)")
                    .font(.subheadline.bold())
                    .foregroundStyle(.blue)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }
}

// MARK: - Team Detail

struct TeamDetailView: View {
    let team: Team

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {

                VStack(alignment: .leading, spacing: 8) {
                    Text("TEAM \(team.id)")
                        .font(.caption)
                        .fontWeight(.bold)
                        .foregroundStyle(.blue)

                    Text(team.name)
                        .font(.largeTitle.bold())

                    Label(team.location, systemImage: "mappin.and.ellipse")
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Performance")
                        .font(.title2.bold())

                    HStack {
                        VStack(alignment: .leading) {
                            Text("Average Score")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text("\(team.averageScore)")
                                .font(.largeTitle.bold())
                        }

                        Spacer()

                        Image(systemName: "chart.bar.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.blue)
                    }
                    .padding()
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Robot Profile")
                        .font(.title2.bold())

                    HStack {
                        Image(systemName: "gearshape.2.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.blue)

                        VStack(alignment: .leading) {
                            Text(team.robotName)
                                .font(.headline)

                            Text("Robot information coming soon")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Team Profile")
        .navigationBarTitleDisplayMode(.inline)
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
