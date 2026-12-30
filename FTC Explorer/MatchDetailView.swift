import SwiftUI

extension Alliance {
    var color: Color { self == .red ? .red : .blue }
}

struct MatchRow: View {
    let match: FTCMatch
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(match.title).font(.headline)
            if let time = match.startTime ?? match.actualStartTime {
                Text(time.prefix(16).replacingOccurrences(of: "T", with: "  ·  "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Alliance.allCases, id: \.self) { side in
                HStack {
                    Text(side.rawValue).font(.caption.bold()).foregroundStyle(side.color)
                        .frame(minWidth: 36, alignment: .leading)
                    Text(match.numbers(side)).font(.subheadline)
                    Spacer()
                    Text(match.score(side).map(String.init) ?? "—")
                        .bold().monospacedDigit()
                }
            }
            if !match.complete { Text("Awaiting result").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct MatchDetailView: View {
    let event: FTCEvent
    let season: Int
    let match: FTCMatch
    @State private var scores = CompetitionLoad<FTCScoreDetails>()

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(event.code) · \(String(season))").font(.caption.bold()).foregroundStyle(.indigo)
                Text(match.title).font(.title3.bold())
                Text([match.tournamentLevel?.capitalized, match.series.flatMap { $0 > 0 ? "Series \($0)" : nil },
                      match.matchNumber.map { "Match \($0)" }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    scoreboard(.red)
                    Spacer()
                    Text(match.complete ? "Final" : "Pending").font(.subheadline.bold())
                    Spacer()
                    scoreboard(.blue)
                }
            }
            .glassRow()
            if let s = CompanionStore.shared.library["\(season)/\(event.code.uppercased())"] {
                NavigationLink { StrategyBriefView(snapshot: s, match: match) } label: {
                    Label("Match strategy & scouting", systemImage: "sportscourt")
                }.glassRow()
            } else { DownloadEventButton(event: event, season: season) }
            ForEach(Alliance.allCases, id: \.self) { side in
                Section("\(side.rawValue) alliance") {
                    let members = match.members(side)
                    if members.isEmpty { Text("Lineup unavailable").glassRow() }
                    ForEach(members.enumerated(), id: \.offset) { _, member in
                        TeamLink(number: member.teamNumber, season: season) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(member.teamNumber.map { "Team \(String($0))" } ?? "To be determined")
                                    .font(.headline).foregroundStyle(side.color)
                                if let name = member.teamName { Text(name).font(.subheadline) }
                                if member.dq == true { Text("Disqualified").font(.caption) }
                                if member.surrogate == true { Text("Surrogate").font(.caption) }
                                if member.noShow == true || member.onField == false {
                                    Text("Off field").font(.caption)
                                }
                            }
                        }
                        .glassRow(interactive: true)
                    }
                }
            }
            Section("Official score breakdown") {
                if !match.complete || match.level == nil {
                    Text("Score details are unavailable for this match.").glassRow()
                } else if let response = scores.value {
                    if let details = match.breakdown(in: response)?.alliances, !details.isEmpty {
                        ForEach(details.enumerated(), id: \.offset) { _, alliance in
                            ScoreCard(values: alliance).glassRow()
                        }
                    } else {
                        Text("No score breakdown published for this match.").glassRow()
                    }
                } else {
                    LoadStatus(state: scores, message: "Loading score details…")
                }
            }
        }
        .competitionList()
        .navigationTitle("Match details")
        .toolbar {
            ToolbarItem { AskButton(context: ScoutContext(season: season, event: event.code, match: match)) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scores.retry) {
            guard match.complete, let level = match.level else { return }
            await scores.run {
                if let saved = CompanionStore.shared.library["\(season)/\(event.code.uppercased())"]?.scoreFeeds?[level.rawValue],
                   match.breakdown(in: saved) != nil { return saved }
                return try await CompetitionStore.shared.scores(event.code, season: season, level: level)
            }
        }
    }

    private func scoreboard(_ side: Alliance) -> some View {
        VStack(spacing: 2) {
            Text(side.rawValue).font(.caption.bold())
            Text(match.score(side).map(String.init) ?? "—")
                .font(.system(.largeTitle, design: .rounded, weight: .heavy))
        }
        .foregroundStyle(side.color)
    }
}

private struct ScoreCard: View {
    let values: [String: FTCScoreValue]
    private let summary = ["autoPoints", "teleopPoints", "endgamePoints", "preFoulTotal",
                           "foulPointsCommitted", "totalPoints"]

    var body: some View {
        let name = values["alliance"]?.display ?? "Alliance"
        let keys = values.keys.filter { !summary.contains($0) && $0 != "alliance" && $0 != "team" }.sorted()
        VStack(alignment: .leading, spacing: 12) {
            Text(name).font(.headline)
                .foregroundStyle(Alliance(rawValue: name.capitalized)?.color ?? .primary)
            fields(summary)
            if !keys.isEmpty {
                DisclosureGroup("Scoring details") {
                    VStack(spacing: 10) { fields(keys) }.padding(.top, 8)
                }
            }
        }
    }

    private func fields(_ keys: [String]) -> some View {
        ForEach(keys, id: \.self) { key in
            if let value = values[key] {
                LabeledContent(key.scoreLabel, value: value.display).font(.subheadline)
            }
        }
    }
}

private extension String {
    var scoreLabel: String {
        let spaced = replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "teleop", with: "TeleOp")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }
}

private extension FTCScoreValue {
    var display: String {
        switch self {
        case .flag(let value): value ? "Yes" : "No"
        case .number(let value): value.formatted()
        case .text(let value): value
        case .array(let items): items.isEmpty ? "None" : items.map(\.display).joined(separator: ", ")
        case .object(let items): items.keys.sorted().compactMap { key in
            items[key].map { "\(key.scoreLabel) \($0.display)" }
        }.joined(separator: " · ")
        case .null: "Unavailable"
        }
    }
}
