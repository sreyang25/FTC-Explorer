import SwiftUI

/// Current FIRST results only. Historical decision mode never mounts this view.
struct TournamentPerformances: View {
    let event: FTCEvent
    let season: Int
    let name: (Int) -> String
    let select: (Int) -> Void

    private struct Results {
        let standings: [AdvancementStanding]
        let positions: [Int: ClosedRange<Int>]
        let ranks: [FTCRanking]
        let matches: [FTCMatch]
        let awards: [FTCAward]
        let slots: Int?
        let destination: String?
        let advanced: Set<Int>
        let cutoff: Int?
    }
    @State private var state = CompetitionLoad<Results>()

    var body: some View {
        Group {
            if let data = state.value {
                Section {
                    if data.standings.isEmpty {
                        Text("FIRST hasn’t published a points breakdown. Open Selection Helper to explore pairings.").glassRow()
                    }
                    ForEach(data.standings, id: \.team) { row in
                        result(row, data)
                        if data.cutoff == row.team {
                            Label("Last confirmed advancement spot", systemImage: "flag.checkered")
                                .font(.caption.bold()).foregroundStyle(.secondary).listRowBackground(Color.clear)
                        }
                    }
                } header: {
                    Text((data.destination ?? "Advancement") + " · " + (data.slots.map { "\($0) spots" } ?? "Spots unknown"))
                } footer: {
                    Text("FIRST points order includes teams that may be ineligible. Checkmarks indicate confirmed advancement.")
                }
            } else {
                LoadStatus(state: state, message: "Loading advancement results…")
                if state.error != nil, let url = URL(string: "https://ftc-events.firstinspires.org/\(season)/\(event.code)/advancementpoints") {
                    Link("View advancement report on FIRST", destination: url).glassRow(interactive: true)
                }
            }
        }
        .task(id: state.retry) {
            await state.run {
                let store = CompetitionStore.shared
                async let points = store.advancementPoints(event.code, season: season)
                async let allocation = try? store.advancementAllocation(event.code, season: season)
                async let games = try? store.matches(event.code, season: season)
                async let awards = try? store.eventAwards(event.code, season: season)
                async let ranks = try? store.rankings(event.code, season: season)
                let raw = try await points.value ?? []
                let rows = raw.compactMap(\.standing)
                guard raw.count == rows.count else { throw FTCCompetitionError.invalidResponse }
                guard Set(rows.map(\.team)).count == rows.count else { throw FTCCompetitionError.invalidResponse }
                let bounds = AdvancementStanding.rankBounds(rows, eligible: Set(rows.map(\.team)))
                let sorted = rows.sorted { (bounds[$0.team]?.lowerBound ?? 0, $0.team) < (bounds[$1.team]?.lowerBound ?? 0, $1.team) }
                let info = await allocation?.value
                let listing = try? await store.events(season: season)
                let destination = listing?.events.first { $0.code == info?.advancesTo }?.title ?? info?.advancesTo
                var slots = info?.slots
                if slots == nil { slots = try? await store.cachedPublicAllocation(event.code, season: season)?.slots }
                let advanced = Set(info?.advancement?.filter(\.occupied).compactMap(\.team) ?? [])
                let cutoff = advanced.count == slots && !advanced.isEmpty && advanced.isSubset(of: Set(rows.map(\.team)))
                    ? sorted.last { advanced.contains($0.team) }?.team : nil
                return await Results(standings: sorted, positions: bounds, ranks: ranks ?? [], matches: games ?? [],
                    awards: awards?.value?.awards ?? [], slots: slots, destination: destination,
                    advanced: advanced, cutoff: cutoff)
            }
        }
    }

    private func partner(_ team: Int, games: [FTCMatch]) -> Int? {
        for game in games where game.level == .playoff {
            guard let members = game.teams, let side = members.first(where: { $0.teamNumber == team })?.side else { continue }
            if let partner = members.first(where: { $0.teamNumber != team && $0.side == side })?.teamNumber { return partner }
        }
        return nil
    }

    private func result(_ row: AdvancementStanding, _ data: Results) -> some View {
        let position = data.positions[row.team]
        let advanced = data.advanced.contains(row.team)
        return DisclosureGroup {
            if let rank = data.ranks.first(where: { $0.teamNumber == row.team })?.rank {
                LabeledContent("Qualification rank", value: "#\(rank)")
            }
            if row.selection > 0, (event.divisionCode ?? "").isEmpty,
               let rules = AdvancementRules.forSeason(season),
               let seed = (1...8).first(where: { rules.selection(.lead($0)) == row.selection }) {
                LabeledContent("Alliance", value: "#\(seed)")
            }
            if let number = partner(row.team, games: data.matches) {
                LabeledContent("Partner", value: name(number))
            }
            LabeledContent("Qualification", value: "\(row.qualification) pts")
            LabeledContent("Alliance selection", value: "\(row.selection) pts")
            if (event.divisionCode ?? "").isEmpty, let rules = AdvancementRules.forSeason(season) {
                let placements: [(AdvancementRules.PlayoffPlace, String)] = [(.winner, "Winner"), (.finalist, "Finalist"), (.third, "Third"), (.fourth, "Fourth")]
                if let place = placements.first(where: { rules.playoff($0.0) == row.playoff }) {
                    LabeledContent("Playoff finish", value: place.1)
                }
            }
            LabeledContent("Playoffs", value: "\(row.playoff) pts")
            let award = data.awards.first { $0.teamNumber == row.team && $0.judged != nil }
            LabeledContent(award?.name ?? "Judged awards", value: "\(row.awards) pts")
            if data.standings.contains(where: { $0.team != row.team && $0.total == row.total }) {
                Text("Tied on total. Judged awards, playoffs, selection and qualification points break ties in that order, followed by FIRST match criteria.")
                    .font(.caption)
            }
            if advanced { Text("Advanced · FIRST").foregroundStyle(.green) }
            Button("Use in Selection Helper") { select(row.team) }.buttonStyle(.glass)
        } label: {
            HStack {
                if let position { Text("#\(position.lowerBound)" + (position.lowerBound == position.upperBound ? "" : "–\(position.upperBound)")).foregroundStyle(.secondary) }
                Text(name(row.team)).font(.subheadline.weight(.medium))
                Spacer()
                if advanced { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).accessibilityLabel("Advanced") }
                Text(String(row.total)).bold().monospacedDigit()
            }
        }.glassRow(interactive: true)
    }
}
