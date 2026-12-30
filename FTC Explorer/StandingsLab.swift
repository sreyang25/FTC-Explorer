import SwiftUI

struct DraftBoard: View {
    @Environment(CompanionStore.self) private var hub
    let snapshot: EventSnapshot
    private var s: EventSnapshot { hub.library[snapshot.id] ?? snapshot }
    private var pins: Set<Int> { hub.notebook.pins[s.id] ?? [] }
    private var out: Set<Int> {
        Set(s.selected).union(hub.notebook.excluded[s.id] ?? []).union(hub.notebook.picks[s.id] ?? [])
    }
    @State private var priority = "Fit"
    private var order: [Int] {
        let scores: [Int: Double]
        switch priority {
        case "Auto": scores = s.autoRatings ?? [:]
        case "Offense": scores = s.offense ?? [:]
        default: scores = s.fits[hub.team] ?? [:]
        }
        return s.field.filter { $0 != hub.team && !out.contains($0) }.sorted {
            if pins.contains($0) != pins.contains($1) { return pins.contains($0) }
            if scores[$0] != scores[$1] { return (scores[$0] ?? -1) > (scores[$1] ?? -1) }
            return $0 < $1
        }
    }
    var body: some View {
        List {
            NavigationLink("Compare, simulate invitations & advancement") {
                SelectionWorkspace(
                    event: s.event, season: s.season, active: true, team: hub.team > 0 ? hub.team : nil,
                    unavailable: out.subtracting([hub.team]))
            }
            NavigationLink("Simulate from saved event") {
                SelectionWorkspace(
                    event: s.event, season: s.season, active: true, team: hub.team > 0 ? hub.team : nil,
                    offline: s, unavailable: out.subtracting([hub.team])
                )
                .navigationTitle("Offline simulator")
            }
            Picker("Prioritize", selection: $priority) {
                ForEach(["Fit", "Auto", "Offense"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            Section("Unavailable · \(out.count)") {
                ForEach(out.sorted(), id: \.self) { id in
                    if s.selected.contains(id) {
                        Text("#\(String(id)) · FIRST selection")
                    } else {
                        Button("Restore #\(String(id))") {
                            hub.notebook.excluded[s.id]?.remove(id)
                            hub.notebook.picks[s.id]?.removeAll { $0 == id }
                            hub.save()
                        }
                    }
                }
            }
            Section {
                ForEach(order, id: \.self) { id in
                    VStack(alignment: .leading, spacing: 8) {
                        NavigationLink {
                            IntelligenceView(robot: id, season: s.season)
                        } label: {
                            HStack {
                                if pins.contains(id) { Image(systemName: "pin.fill").foregroundStyle(.indigo) }
                                Text("#\(String(id))").font(.headline)
                                Spacer()
                                if priority == "Fit", let fit = s.fits[hub.team]?[id] {
                                    Text("Fit \(Int(fit.rounded()))/100")
                                } else if priority == "Offense", let value = s.offense?[id] {
                                    Text("OPR \(value.formatted(.number.precision(.fractionLength(1))))")
                                } else if priority == "Auto", let value = s.autoRatings?[id] {
                                    Text("Auto OPR \(value.formatted(.number.precision(.fractionLength(1))))")
                                }
                            }
                        }
                        let summary = hub.summary(id, season: s.season)
                        if !summary.isEmpty { Text(summary.joined(separator: "\n")).font(.caption) }
                        HStack {
                            Button(pins.contains(id) ? "Unpin" : "Pin") {
                                if pins.contains(id) {
                                    hub.notebook.pins[s.id]?.remove(id)
                                } else {
                                    hub.notebook.pins[s.id, default: []].insert(id)
                                }
                                hub.save()
                            }
                            Button("Picked") {
                                hub.notebook.picks[s.id, default: []].append(id)
                                hub.save()
                            }
                            Button("Exclude") {
                                hub.notebook.excluded[s.id, default: []].insert(id)
                                hub.save()
                            }
                        }.buttonStyle(.bordered)
                    }.glassRow()
                }
            } header: {
                Text("Available · \(order.count)")
            } footer: {
                Text(
                    "Pins come first. Fit uses projected scoring, phase coverage and consistency. Auto and Offense use qualification OPR estimates. Observations are separate. Pull to refresh."
                )
            }
        }.competitionList().navigationTitle("War room").refreshable { await hub.refresh() }
    }
}

struct StandingsLab: View {
    @Environment(CompanionStore.self) private var hub
    let snapshot: EventSnapshot
    @State private var overrides = [String: String]()
    @State private var bonuses = [String: Int]()
    @State private var projection: RankingProjection?
    private var s: EventSnapshot { hub.library[snapshot.id] ?? snapshot }
    private var remaining: [FTCMatch] { s.remaining.filter { $0.level == .qualification } }
    var body: some View {
        List {
            Section("What needs to happen?") {
                if let p = projection {
                    if let range = p.range {
                        Text("Projected rank · \(range.lowerBound)–\(range.upperBound)").font(.title2.bold())
                        Text("Central 80% of simulated outcomes, including unresolved ties.")
                    }
                    ForEach(p.impacts.prefix(4), id: \.self) { Text($0) }
                    Text(
                        "256 scenarios · Saved TrueSkill odds when available, otherwise a 50/50 split. Bonus RP default to zero. No estimated tiebreakers."
                    ).font(.caption)
                } else {
                    Text("Needs BIOBUZZ qualification fixtures and complete ranking scores for played matches.")
                }
                if let slots = s.allocation { LabeledContent("Published advancement slots", value: String(slots)) }
                if let ranks = projection?.range, let rules = AdvancementRules.forSeason(s.season),
                    let best = rules.qualification(rank: ranks.lowerBound, field: s.field.count),
                    let worst = rules.qualification(rank: ranks.upperBound, field: s.field.count)
                {
                    Text(
                        "Qualification contribution · \(worst)–\(best) points in this range. Awards, selection, playoffs and eligibility are separate."
                    )
                }
                NavigationLink("Simulate advancement, awards and playoffs") {
                    SelectionWorkspace(
                        event: s.event, season: s.season, active: true, team: hub.team > 0 ? hub.team : nil)
                }
            }
            if s.season == 2026 {
                Section("Set match outcomes") {
                    ForEach(remaining, id: \.matchKey) { game in
                        DisclosureGroup("\(game.shortTitle) · \(overrides[game.matchKey] ?? "Model")") {
                            Picker(
                                "Outcome",
                                selection: Binding(
                                    get: { overrides[game.matchKey] ?? "Model" },
                                    set: { overrides[game.matchKey] = $0 })
                            ) {
                                ForEach(["Model", "Red", "Tie", "Blue"], id: \.self) { Text($0) }
                            }.pickerStyle(.segmented)
                            ForEach(Alliance.allCases, id: \.self) { side in
                                let key = game.matchKey + side.rawValue
                                Text("\(side.rawValue) · \(game.numbers(side))")
                                Stepper(
                                    "Bonus RP · \(bonuses[key] ?? 0)",
                                    value: Binding(get: { bonuses[key] ?? 0 }, set: { bonuses[key] = $0 }),
                                    in: 0...3)
                            }
                        }
                    }
                    Button("Reset assumptions") {
                        overrides = [:]
                        bonuses = [:]
                    }
                }
            }
            Section("Mean simulated RP per match") {
                ForEach(projection?.rows ?? [], id: \.team) { row in
                    LabeledContent(
                        "#\(String(row.team))", value: row.score.formatted(.number.precision(.fractionLength(2))))
                }
            }
        }.competitionList().navigationTitle("Rank scenarios")
            .task(id: "\(overrides)/\(bonuses)/\(s.updated)") {
                let result = await RankingProjection.simulate(
                    s, team: hub.team, choices: overrides, bonuses: bonuses)
                if !Task.isCancelled { projection = result }
            }
    }
}
