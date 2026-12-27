import SwiftUI

struct EventAwardsView: View {
    let event: FTCEvent
    let season: Int
    let rankings: [FTCRanking]
    @State private var state = CompetitionLoad<[FTCAward]>()

    var body: some View {
        Section {
            if let rows = state.value {
                if rows.isEmpty {
                    Label("No awards published by FIRST yet", systemImage: "trophy").glassRow()
                }
                ForEach(FTCAward.Group.allCases, id: \.self) { group in
                    let items = rows.filter { $0.group == group }
                    if !items.isEmpty {
                        Section(group.rawValue) {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, award in
                                TeamLink(number: award.teamNumber, season: season) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(award.name).font(.headline)
                                        if let person = award.person, !person.isEmpty { Text(person) }
                                        if let number = award.teamNumber, number > 0 {
                                            let name = award.teamName ?? rankings.first { $0.teamNumber == number }?.teamName
                                            Text([String(number), name].compactMap { $0 }.joined(separator: " · "))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }.glassRow(interactive: true)
                            }
                        }
                    }
                }
            } else {
                LoadStatus(state: state, message: "Loading awards…")
                if state.error != nil, let url = URL(string: "https://ftc-events.firstinspires.org/\(season)/\(event.code)/awards") {
                    Link("View awards on FIRST", destination: url).glassRow(interactive: true)
                }
            }
        }
        .task(id: state.retry) {
            await state.run {
                try await CompetitionStore.shared.eventAwards(event.code, season: season).value?.awards ?? []
            }
        }
    }
}

struct TeamAwardHistory: View {
    let team: Int
    let history: TeamSeason
    @State private var records: [String: [FTCAward]] = [:]
    @State private var loaded = false
    @State private var retry = 0

    var body: some View {
        let events = history.competitions.map(\.event).filter { !$0.upcoming }
        let awards = records.values.flatMap { $0 }
        DisclosureGroup {
            ForEach(events, id: \.code) { event in
                if let list = records[event.code], !list.isEmpty {
                    NavigationLink {
                        EventDetailView(event: event, season: history.season, awards: true)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(event.title).font(.subheadline).foregroundStyle(.secondary)
                            ForEach(list, id: \.self) { Text($0.name) }
                        }
                    }
                }
            }
            if loaded && records.count < events.count {
                Button("Some awards unavailable · Retry") { retry += 1 }
            } else if loaded && awards.isEmpty {
                Text("No published team awards in this selection.").foregroundStyle(.secondary)
            }
        } label: {
            Label {
                if !loaded { Text("Loading awards…") }
                else if records.count < events.count { Text("Awards · \(awards.count) found · Partial") }
                else { Text("Awards · \(awards.count) total · \(awards.filter { $0.group == .inspire }.count) Inspire") }
            } icon: { Image(systemName: "trophy.fill").foregroundStyle(.orange) }
        }
        .glassRow(interactive: true)
        .task(id: retry) {
            loaded = false
            for event in events where records[event.code] == nil {
                guard !Task.isCancelled else { return }
                if let feed = try? await CompetitionStore.shared.eventAwards(event.code, season: history.season) {
                    records[event.code] = (feed.value?.awards ?? []).filter { $0.teamNumber == team && $0.person?.isEmpty != false }
                }
            }
            loaded = true
        }
    }
}
