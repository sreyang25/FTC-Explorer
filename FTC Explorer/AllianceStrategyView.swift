import SwiftUI

struct AllianceStrategyView: View {
    private enum Objective: String, CaseIterable {
        case realistic = "Best realistic"
        case competitive = "Best competitive"
        case available = "Best at our turn"
        case balanced = "Best balanced"
        case regional = "Best for advancement"
    }

    let event: FTCEvent
    let season: Int
    let snapshot: SelectionSnapshot
    let analysis: AllianceSelection
    let team: Int
    let absent: Set<Int>
    let permitCurrent: Bool
    let name: (Int) -> String

    @State private var source = CompetitionLoad<StrategyEventData>()
    @State private var results = CompetitionLoad<AllianceStrategy.Report>()
    @State private var objective = Objective.realistic
    @Binding var overrideSlots: String
    @State private var assumeNoAwards = true
    @State private var assumeUnknownEligible = true
    @State private var declineSensitivity = false
    @State private var eligibilityOverrides: [Int: Bool] = [:]

    var body: some View {
        Group {
            if AdvancementRules.forSeason(season) == nil {
                Text("Draft and advancement rules for this season are unavailable.").glassRow()
            } else if let data = source.value {
                configuration(data)
                if let ranked = data.ranks[team]?.rank {
                    position(data, rank: ranked)
                }
                if data.standingsConflict || data.captains == nil || data.ranks[team] == nil {
                    Text("The draft needs a verified bracket size and a complete qualification ranking. Try again once FIRST publishes the field and standings.")
                        .glassRow()
                } else if let report = results.value {
                    options(data, report)
                } else {
                    LoadStatus(state: results, message: "Simulating draft and playoff scenarios…")
                }
            } else {
                LoadStatus(state: source, message: "Loading FIRST tournament and advancement data…")
            }
        }
        .task(id: source.retry) {
            guard AdvancementRules.forSeason(season) != nil else { return }
            await source.run(key: String(source.retry)) {
                try await CompetitionStore.shared.strategyEvent(event, season: season, snapshot: snapshot,
                    analysis: analysis, permitCurrent: permitCurrent)
            }
        }
        .task(id: calculationKey) {
            guard let data = source.value, let captains = data.captains, !data.standingsConflict,
                  data.ranks[team] != nil else { return }
            let field = data.teams.map { row in
                var copy = row
                if copy.eligible == nil {
                    copy.eligible = eligibilityOverrides[row.team] ?? (assumeUnknownEligible ? true : nil)
                }
                return copy
            }
            await results.run(key: calculationKey) {
                try await AllianceStrategy.prepare(analysis, teams: field, us: team, captains: captains,
                    slots: slots(data), absent: absent, finalRanks: data.finalRanks, assumeNoAwards: assumeNoAwards,
                    simulateAdvancement: !data.division && AdvancementRules.EventLevel(event.typeName) != .other,
                    declineRate: declineSensitivity ? 0.10 : data.observedDeclineRate ?? 0)
            }
        }
    }

    private var calculationKey: String {
        let eligibility = eligibilityOverrides.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        return "\(source.value != nil)/\(source.retry)/\(overrideSlots)/\(assumeNoAwards)/\(assumeUnknownEligible)/\(declineSensitivity)/\(eligibility)/\(absent.sorted())/\(results.retry)"
    }

    private func slots(_ data: StrategyEventData) -> Int? {
        if let allocation = data.allocation { return allocation.slots }
        return Int(overrideSlots).flatMap { (0...128).contains($0) ? $0 : nil }
    }

    @ViewBuilder
    private func configuration(_ data: StrategyEventData) -> some View {
        Section("Advancement") {
            if let allocation = data.allocation {
                LabeledContent("Advancement spots · FIRST", value: allocation.slots.formatted()).glassRow()
                if let destination = allocation.destination {
                    LabeledContent("Advances to · FIRST", value: destination).glassRow()
                }
            } else {
                LabeledContent("Advancement spots", value: "Unknown").glassRow()
                TextField("Enter published or scenario slot count", text: $overrideSlots)
                    .keyboardType(.numberPad)
                    .glassRow(interactive: true)
                if let count = slots(data) {
                    LabeledContent("Advancement spots · Manual input", value: String(count)).glassRow()
                } else {
                    Text("Regional advancement estimates require the number of slots.").font(.footnote).glassRow()
                }
            }
            if let own = data.teams.first(where: { $0.team == team }) {
                LabeledContent("Event points · FIRST", value: points(own.officialPoints?.total)).glassRow()
                if own.officialPoints == nil, !data.standingsConflict {
                    let qualify = AdvancementRules.forSeason(season)?.qualification(rank: own.rank, field: data.teams.count)
                    LabeledContent("Points at current qualification rank", value: points(qualify)).glassRow()
                }
                LabeledContent("Eligibility", value: eligibilityLabel(own)).glassRow()
            }
            if data.currentAdvancers?.contains(team) == true {
                Label("Advanced from this event · FIRST", systemImage: "checkmark.seal").glassRow()
            }
            if data.division {
                Text("The displayed allocation applies to the whole tournament. Regional odds need both divisions and the cross-division finals.").glassRow()
            }
            DisclosureGroup("Scenario assumptions") {
                Toggle("Assume no additional judged awards", isOn: $assumeNoAwards)
                Toggle("Treat unverified teams as eligible", isOn: $assumeUnknownEligible)
                Toggle("Test a 10% invitation decline rate", isOn: $declineSensitivity)
                if let rate = data.observedDeclineRate {
                    Text("Earlier FIRST draft logs: \(data.historicalInvitations) recorded invitation decisions. Observed decline rate \(percent(rate)).")
                } else {
                    Text("Insufficient prior draft records to estimate acceptance behavior. Base scenarios assume invited teams accept. The decline stress test applies the same rate to each eligible team.")
                }
                if let count = data.currentInvitationCount, permitCurrent, data.finalRanks, count > 0 {
                    Text("FIRST reports \(count) selection records at this event. Its draft results are excluded from the simulated preferences.")
                }
                Text("You can enter a scenario assumption for teams whose eligibility is unverified. Known draft preferences, judged award outcomes, and event timing affect these scenarios.")
                ForEach(data.teams.filter { $0.eligible == nil }, id: \.team) { member in
                    Picker(name(member.team), selection: Binding(
                        get: { eligibilityOverrides[member.team] },
                        set: { eligibilityOverrides[member.team] = $0 }
                    )) {
                        Text(eligibilityLabel(member)).tag(Bool?.none)
                        Text("Eligible · Manual").tag(Optional(true))
                        Text("Ineligible · Manual").tag(Optional(false))
                    }
                }
            }
            .glassRow(interactive: true)
        }
    }

    @ViewBuilder
    private func position(_ data: StrategyEventData, rank: Int) -> some View {
        Section("Our selection position") {
            LabeledContent(data.finalRanks ? "Final qualification rank · FIRST" : "Qualification rank · FIRST",
                value: String(rank)).glassRow()
            LabeledContent("Alliance captains · BIOBUZZ rules", value: points(data.captains)).glassRow()
            if let report = results.value, let own = report.ourProfile {
                DisclosureGroup("Competitive profile") {
                    LabeledContent("OPR", value: decimal(own.opr))
                    LabeledContent("Autonomous OPR", value: decimal(own.autoOPR))
                    LabeledContent("TeleOp OPR", value: decimal(own.teleopOPR))
                    LabeledContent("TrueSkill performance", value: decimal(own.skill?.mean))
                    LabeledContent("TrueSkill performance uncertainty", value: decimal(own.skill?.deviation))
                    LabeledContent("Usable match and event history", value: "\(own.matches) matches · \(own.events) events")
                }.glassRow(interactive: true)
            }
            if let report = results.value, report.trials > 0 {
                LabeledContent("Scenario qualification ranks", value: range(report.projectedRank)).glassRow()
                LabeledContent("Captain across scenarios", value: frequency(report.captained, report.trials)).glassRow()
                LabeledContent("Most frequent captain turn", value: points(report.typicalTurn)).glassRow()
                LabeledContent("Typical partner projection", value: points(report.baselinePickScore)).glassRow()
                if report.captained == 0 {
                    Text("Focus on captains who invite your team in the simulated drafts.").glassRow()
                }
            }
        }
    }

    @ViewBuilder
    private func options(_ data: StrategyEventData, _ report: AllianceStrategy.Report) -> some View {
        let recommendations = analysis.ranking(anchor: team, candidates: report.options.map(\.id))
        let byTeam = recommendations.reduce(into: [Int: AllianceSelection.Recommendation]()) { $0[$1.id] = $1 }
        let ranked = sorted(report.options, objective: objective, byTeam: byTeam, turns: report.captained, trials: report.trials)
        Section("Strategic comparison") {
            if let best = recommendations.filter({ $0.expected != nil }).max(by: { ($0.expected ?? 0) < ($1.expected ?? 0) }) {
                summary("Theoretical scoring leader", best.id)
            }
            if report.trials > 0 {
                if let realistic = sorted(report.options, objective: .realistic, byTeam: byTeam,
                    trials: report.trials).first, realistic.attainable > 0 {
                    summary("Best realistic pairing", realistic.id)
                    Text("Favors scoring strength among partners within 10 percentage points of the highest draft reach.")
                        .font(.footnote).glassRow()
                }
                if let available = sorted(report.options, objective: .available, byTeam: byTeam, turns: report.captained).first, available.available > 0 {
                    summary("Best option at our turn", available.id)
                }
                if let regional = sorted(report.options, objective: .regional, byTeam: byTeam).first, regional.ourAdvancement != nil {
                    summary("Best conditional advancement", regional.id)
                }
                Picker("Recommendation objective", selection: $objective) {
                    ForEach(Objective.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.glassRow(interactive: true)
            }
            if report.trials == 0 {
                Text("Insufficient match evidence for draft frequencies.").glassRow()
            } else {
                Text("Draft percentages are frequencies across \(report.trials) simulated scenarios. They depend on ranking, scoring, compatibility and decline assumptions. Captain-specific likelihood has insufficient evidence for calibration.")
                    .font(.footnote).glassRow()
            }
            if !report.completeAwards && !assumeNoAwards {
                Text("Judged awards are incomplete. Points include a possible award range, and advancement odds are unavailable.").glassRow()
            }
            if !report.completeEligibility {
                Text("Eligibility is incomplete. Verify home region, earlier advancement, and the first three entry-level events, or enter scenario assumptions.")
                    .font(.footnote).glassRow()
            }
            if permitCurrent && data.finalRanks {
                Text("This is a conditional replay using current published data. Use Decision cutoff to restrict inputs to what was recorded earlier.")
                    .font(.footnote).glassRow()
            }
        }
        Section("Partner availability and advancement") {
            Text("Advancement is conditional on forming the alliance. What-if estimates assume the higher-ranked team gets a captain turn. The model uses a neutral estimate for opponents with sparse data.")
                .font(.footnote).glassRow()
            if assumeNoAwards || assumeUnknownEligible {
                Text(assumptionSummary).font(.footnote).glassRow()
            }
            ForEach(ranked) { option in
                partner(option, report: report, data: data, recommendation: byTeam[option.id])
            }
        }
    }

    private var assumptionSummary: String {
        var assumptions: [String] = []
        if assumeNoAwards { assumptions.append("no unannounced award points") }
        if assumeUnknownEligible { assumptions.append("teams with unverified eligibility can advance") }
        return "Scenario assumes " + assumptions.joined(separator: " and ") + "."
    }

    private func summary(_ title: String, _ team: Int) -> some View {
        LabeledContent(title, value: name(team)).glassRow()
    }

    @ViewBuilder
    private func partner(_ option: AllianceStrategy.Option, report: AllianceStrategy.Report, data: StrategyEventData,
                         recommendation: AllianceSelection.Recommendation?) -> some View {
        let rank = data.ranks[option.id]?.rank
        let better = rank.map { $0 < (data.ranks[team]?.rank ?? $0) } ?? false
        let assessment = option.tier(trials: report.trials, captained: report.captained, betterRank: better)?.rawValue
        DisclosureGroup {
            LabeledContent("Qualification rank · FIRST", value: points(rank))
            LabeledContent("Available if we captain", value: frequency(option.available, report.trials > 0 ? report.captained : 0))
            LabeledContent("Can select if we captain", value: frequency(option.attainableAtTurn, report.trials > 0 ? report.captained : 0))
            LabeledContent("Invites our team · Scenarios", value: invitation(option, report: report))
            LabeledContent("Pair attainable · Scenarios", value: frequency(option.attainable, report.trials))
            LabeledContent("Autonomous compatibility", value: recommendation?.auto.map { percent($0.rating) } ?? "Unavailable")
            LabeledContent("TeleOp compatibility", value: recommendation?.teleop.map { percent($0.rating) } ?? "Unavailable")
            LabeledContent("Scoring predictability", value: recommendation?.consistency.map(percent) ?? "Unavailable")
            LabeledContent("Projected 80% score range", value: range(recommendation?.expected.flatMap(analysis.neutralRange)))
            LabeledContent(data.division ? "Division title if paired" : "Playoff title if paired",
                value: frequency(option.playoffTitles, option.playoffScenarios))
            LabeledContent("Our projected points", value: range(option.ourPoints))
            LabeledContent("Partner projected points", value: range(option.partnerPoints))
            LabeledContent(option.usesAlternatePairing ? "Our advancement · What if paired" : "Our advancement if paired",
                value: probability(option.ourAdvancement))
            LabeledContent("Partner advancement if paired", value: probability(option.theirAdvancement))
            LabeledContent("Partner eligible position", value: range(option.partnerPosition))
            if option.qualificationScenarios > 0 {
                LabeledContent("Both advance", value: frequency(option.bothAdvance, option.qualificationScenarios))
                LabeledContent("Only partner advances", value: frequency(option.partnerOnly, option.qualificationScenarios))
                LabeledContent("Neither advances", value: frequency(option.neitherAdvance, option.qualificationScenarios))
            }
            if let availability = data.teams.first(where: { $0.team == option.id }) {
                LabeledContent("Already advanced", value: availability.alreadyAdvanced.map { $0 ? "Yes" : "No" } ?? "Unknown")
            }
            if let ours = option.ourAdvancement, let theirs = option.theirAdvancement,
               theirs.lowerBound > ours.upperBound {
                Text("This partner finishes in an advancement position more often than your team in these scenarios.")
                    .font(.footnote)
            }
            if let ours = option.ourAdvancement, let baseline = report.baseline {
                Text("Your base draft scenario: \(probability(baseline)). With this pairing: \(probability(ours)).")
                    .font(.footnote)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(name(option.id), value: assessment ?? "Insufficient evidence")
                Text("Projected score \(points(recommendation?.expected)) · Attainable \(frequency(option.attainable, report.trials))")
                    .font(.caption).foregroundStyle(.secondary)
                Text((option.usesAlternatePairing ? "Advancement · What if paired" : "Advancement if paired")
                    + ": " + probability(option.ourAdvancement))
                    .font(.subheadline.weight(.semibold))
            }
        }
        .glassRow(interactive: true)
    }

    private func sorted(_ options: [AllianceStrategy.Option], objective: Objective,
                        byTeam: [Int: AllianceSelection.Recommendation], turns: Int = 0, trials: Int = 0) -> [AllianceStrategy.Option] {
        let highestReach = options.map(\.attainable).max() ?? 0
        func value(_ option: AllianceStrategy.Option) -> [Double] {
            let recommendation = byTeam[option.id]
            let performance = Double(recommendation?.expected ?? -1)
            let available = Double(option.available)
            let attainable = Double(option.attainable)
            switch objective {
            case .realistic:
                if option.attainable > 0 && (highestReach - option.attainable) * 10 <= trials {
                    return [1, performance, attainable]
                }
                return [0, attainable, performance]
            case .competitive: return [attainable > 0 ? 1 : 0, performance, attainable]
            case .available: return [turns > 0 && option.available * 2 >= turns ? 1 : 0, available > 0 ? 1 : 0, performance, available]
            case .balanced:
                let coverage = [recommendation?.auto?.rating, recommendation?.teleop?.rating].compactMap { $0 }
                return [attainable > 0 ? 1 : 0, coverage.count == 2 ? (coverage.min() ?? 0) : -1,
                        recommendation?.consistency ?? -1, attainable, performance]
            case .regional:
                return [option.ourAdvancement?.lowerBound ?? -1, attainable, performance]
            }
        }
        return options.sorted {
            let a = value($0), b = value($1)
            return a == b ? $0.id < $1.id : b.lexicographicallyPrecedes(a)
        }
    }

    private func invitation(_ option: AllianceStrategy.Option, report: AllianceStrategy.Report) -> String {
        guard report.trials > 0 else { return "Insufficient evidence" }
        let chance = Double(option.offered) / Double(report.trials)
        let level = chance >= 0.5 ? "High" : chance >= 0.2 ? "Moderate" : "Low"
        return level + " · " + percent(chance)
    }

    private func decimal(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(1))) ?? "Unavailable"
    }

    private func eligibilityLabel(_ row: AllianceStrategy.TeamInput) -> String {
        if row.alreadyAdvanced == true { return "Already advanced · FIRST" }
        return row.eligible.map { $0 ? "Eligible · Calculated" : "Ineligible · Calculated" } ?? "Unverified"
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func frequency(_ count: Int, _ total: Int) -> String {
        total > 0 ? percent(Double(count) / Double(total)) : "Unavailable"
    }

    private func probability(_ value: ClosedRange<Double>?) -> String {
        guard let value else { return "Unavailable" }
        let low = percent(value.lowerBound), high = percent(value.upperBound)
        return low == high ? low : low + " to " + high
    }

    private func range(_ value: ClosedRange<Int>?) -> String {
        guard let value else { return "Unavailable" }
        return value.lowerBound == value.upperBound ? String(value.lowerBound) : "\(value.lowerBound) to \(value.upperBound)"
    }

    private func points(_ value: Int?) -> String { value.map(String.init) ?? "Unavailable" }
}
