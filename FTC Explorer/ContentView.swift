
import SwiftUI

struct Team: Identifiable {
    let id: Int
    let name: String
    let location: String
    let averageScore: Int
    let robotName: String
}

let sampleTeams = [
    Team(id: 12345, name: "Example Robotics", location: "California", averageScore: 120, robotName: "Atlas"),
    Team(id: 67890, name: "Cyber Knights", location: "Texas", averageScore: 105, robotName: "Nova"),
    Team(id: 24680, name: "Tech Titans", location: "Washington", averageScore: 95, robotName: "Titan")
]

struct ContentView: View {
    var body: some View {
        TabView {
            ExploreView()
                .tabItem {
                    Label("Explore", systemImage: "magnifyingglass")
                }

            StatisticsView()
                .tabItem {
                    Label("Stats", systemImage: "chart.bar")
                }

            EventsView()
                .tabItem {
                    Label("Events", systemImage: "calendar")
                }

            CommunityView()
                .tabItem {
                    Label("Community", systemImage: "person.3")
                }

            ProfileView()
                .tabItem {
                    Label("Profile", systemImage: "person.crop.circle")
                }
        }
        .tint(.blue)
    }
}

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
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("FTC Explorer")
                            .font(.largeTitle.bold())

                        Text("Discover FTC teams, robots, and competition data.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                    .listRowSeparator(.hidden)
                }

                Section("Featured Teams") {
                    ForEach(filteredTeams) { team in
                        NavigationLink {
                            TeamDetailView(team: team)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(team.name)
                                    .font(.headline)

                                Text("Team \(team.id) • \(team.location)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)

                                Text("Average score: \(team.averageScore)")
                                    .font(.caption)
                                    .foregroundStyle(.blue)
                            }
                            .padding(.vertical, 5)
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search teams or team numbers")
        }
    }
}

struct TeamDetailView: View {
    let team: Team

    var body: some View {
        List {
            Section("Team Information") {
                LabeledContent("Team Number", value: "\(team.id)")
                LabeledContent("Location", value: team.location)
                LabeledContent("Robot Name", value: team.robotName)
            }

            Section("Performance") {
                LabeledContent("Average Score", value: "\(team.averageScore)")
            }

            Section("Robot Profile") {
                Text("Robot photos, specifications, and build details will appear here.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(team.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct StatisticsView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Team Statistics",
                systemImage: "chart.bar",
                description: Text("OPR, score averages, and performance trends will appear here.")
            )
            .navigationTitle("Statistics")
        }
    }
}

struct EventsView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "FTC Events",
                systemImage: "calendar",
                description: Text("Event schedules, rankings, and match results will appear here.")
            )
            .navigationTitle("Events")
        }
    }
}

struct CommunityView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Community",
                systemImage: "person.3",
                description: Text("Robot reveals and team build updates will appear here.")
            )
            .navigationTitle("Community")
        }
    }
}

struct ProfileView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Your Profile",
                systemImage: "person.crop.circle",
                description: Text("Your account and followed teams will appear here.")
            )
            .navigationTitle("Profile")
        }
    }
}

#Preview {
    ContentView()
}
