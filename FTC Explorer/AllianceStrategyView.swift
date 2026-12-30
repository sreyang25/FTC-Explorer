import SwiftUI

struct AllianceStrategyView: View {
    enum Objective: String, CaseIterable {
        case likely = "Most likely"
        case realistic = "Best realistic"
        case competitive = "Best theoretical"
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

    let source: CompetitionLoad<StrategyEventData>
    @State private var results = CompetitionLoad<AllianceStrategy.Report>()
    @Binding var objective: Objective
    @State private var configuring = false
    @State private var testAcceptedPicks = false
    @State private var selected: AllianceStrategy.Option?
    @Binding var overrideSlots: String
    let compared: Set<Int>
    let toggleCompare: (Int) -> Void
    @Binding var assumeNoAwards: Bool
    @Binding var assumeUnknownEligible: Bool
    @Binding var declineSensitivity: Bool
    @Binding var eligibilityOverrides: [Int: Bool]

    var body: some View {
        Section {
            if AdvancementRules.forSeason(season) == nil {
                Text("Draft and advancement rules for this season are unavailable.").glassRow()
            } else if let data = source.value {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(data.allocation?.destination ?? "Advancement").font(.headline)
                        Text("Quals #\(points(data.ranks[team]?.rank)) · \(points(data.captains)) leads · \(slots(data).map(String.init) ?? "?") spots")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let schedule = results.value?.schedule, let rank = schedule.oprRank {
                            Text("OPR \(decimal(results.value?.ourProfile?.opr)) · #\(rank) by OPR")
                                .font(.caption)
                        }
                        if let report = results.value, report.trials > 0 {
                            Text("Baseline \(probability(report.baseline)) · Unpaired \(frequency(report.unpaired, report.trials))")
                                .font(.caption.weight(.medium))
                            if report.unpaired > (report.options.map(\.paired).max() ?? 0) {
                                Text("Going unpaired was the most frequent outcome.").font(.caption.weight(.semibold))
                            }
                            Text(status(report, data: data)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Strategy settings", systemImage: "gearshape") { configuring = true }
                        .labelStyle(.iconOnly).buttonStyle(.glass)
                }
                .glassRow()
                .sheet(isPresented: $configuring) {
                    NavigationStack {
                        List {
                            configuration(data)
                            if let rank = data.ranks[team]?.rank { position(data, rank: rank) }
                            if let report = results.value {
                                preferenceDetails(report, data: data)
                                Section("Method") {
                                    Text("Who to talk to ranks incoming invitations after your third match. The model uses earlier events and the results available so far. With no validated model or with scenario overrides, we use simulated approaches. Scouting candidates are teams we might pick.")
                                    Text(report.usesAcceptedFit ? "An approach means a completed pick in this scenario. We cannot observe declined invitations in the training data." : "An approach means an invitation, including one we declined.")
                                    Text("Priority means they lead in at least half the drafts and approach us in at least one in five. Potential means at least half their turns require promotion. Reach covers less frequent opportunities. Scouting means we picked them more often than they approached us.")
                                    Text("Draft results are frequencies in \(report.trials) simulations. Earlier picks remove teams, and leads can move up. These are not calibrated captain probabilities.")
                                    Text("Best realistic weights projected score by draft opportunity. Best for advancement compares a preferred pick with the ordinary draft, including missed opportunities.")
                                    Text("Award scenarios use required placements for the field size. Unverified teams are assumed eligible for Inspire unless a prior win is known. Earlier award points are shrunk toward the field mean and weighted only when they improve prediction error on later events. Optional awards enter once published.")
                                    Text("Local award and fallback sample · \(data.history.events.count) earlier tournaments")
                                }
                            }
                        }.competitionList().navigationTitle("Strategy settings")
                            .toolbar { Button("Done") { configuring = false } }
                    }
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
        .sheet(item: $selected) { choice in
            if let report = results.value, let data = source.value {
                NavigationStack {
                    List {
                        Button(compared.contains(choice.id) ? "Remove from Compare" : "Add to Compare",
                               systemImage: "rectangle.split.2x1") { toggleCompare(choice.id) }
                            .glassRow(interactive: true)
                        partner(choice, report: report, data: data,
                                recommendation: analysis.ranking(anchor: team, candidates: [choice.id]).first)
                    }.competitionList().navigationTitle(name(choice.id)).navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Done") { selected = nil } }
                }
            }
        }
        .task(id: source.retry) {
            guard source.value == nil, AdvancementRules.forSeason(season) != nil else { return }
            await source.run(key: String(source.retry)) {
                if let saved = snapshot.savedStrategy {
                    guard permitCurrent else { throw FTCCompetitionError.invalidRequest }
                    return saved
                }
                return try await CompetitionStore.shared.strategyEvent(event, season: season, snapshot: snapshot,
                    analysis: analysis, us: team, permitCurrent: permitCurrent)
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
            let pilot = testAcceptedPicks ? acceptedFit(data) : nil
            let rate = pilot != nil ? 0 : (declineSensitivity ? 0.10 : data.observedDeclineRate ?? 0)
            await results.run(key: calculationKey) {
                try await AllianceStrategy.prepare(analysis, teams: field, us: team, captains: captains,
                    slots: slots(data), absent: absent, finalRanks: data.finalRanks, assumeNoAwards: assumeNoAwards,
                    simulateAdvancement: !data.division && AdvancementRules.EventLevel(event.typeName) != .other,
                    declineRate: rate, history: data.history, acceptedFit: pilot)
            }
        }
    }

    private var calculationKey: String {
        let eligibility = eligibilityOverrides.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        return "\(team)/\(testAcceptedPicks)/\(source.value != nil)/\(source.retry)/\(overrideSlots)/\(assumeNoAwards)/\(assumeUnknownEligible)/\(declineSensitivity)/\(eligibility)/\(absent.sorted())/\(results.retry)"
    }

    private func acceptedFit(_ data: StrategyEventData) -> AcceptedPartnerFit? {
        guard data.finalRanks, !data.division,
              Set(DraftFeatures.estimates(analysis.ratings, .opr).keys) == Set(data.teams.map(\.team)) else { return nil }
        return AcceptedPartnerFit.eligible(season: season, event: event, captains: data.captains, cutoff: analysis.cutoff)
    }

    private func slots(_ data: StrategyEventData) -> Int? {
        if let allocation = data.allocation { return allocation.slots }
        return Int(overrideSlots).flatMap { (0...128).contains($0) ? $0 : nil }
    }

    @ViewBuilder
    private func configuration(_ data: StrategyEventData) -> some View {
        if acceptedFit(data) != nil {
            Section("Experimental draft") {
                Toggle("Use DECODE + BIOBUZZ picks", isOn: $testAcceptedPicks).glassRow(interactive: true)
                Text("Models completed partnerships using rank and OPR. Declined offers are unknown, so this scenario skips separate decline adjustments.").font(.footnote).glassRow()
            }
        }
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
                if !testAcceptedPicks || acceptedFit(data) == nil {
                    Toggle("Test a 10% invitation decline rate", isOn: $declineSensitivity)
                }
                if testAcceptedPicks && acceptedFit(data) != nil {
                    Text("The experimental scenario models accepted picks directly.")
                } else if let rate = data.observedDeclineRate {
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
    private func preferenceDetails(_ report: AllianceStrategy.Report, data: StrategyEventData) -> some View {
        Section("How captains choose") {
            if report.usesAcceptedFit {
                Label("Accepted picks · Experimental", systemImage: "flask")
                Text("64 partnerships across 11 DECODE and 5 BIOBUZZ qualifiers. We compare the remaining teams after each pairing. Draft order still follows qualification rank.")
                DisclosureGroup("Rank and OPR effects") {
                    LabeledContent("OPR odds multiplier", value: multiplier(AcceptedPartnerFit.weights[1]))
                    LabeledContent("Rank odds multiplier", value: multiplier(AcceptedPartnerFit.weights[0]))
                    Text("Each multiplier describes the change in relative odds of pairing for a ten percentile point improvement, holding the other input fixed.")
                }
                DisclosureGroup("Test on six later BIOBUZZ events") {
                    Text("The model placed 18 of 24 partners in the top three and 7 first. Rank alone placed 16 in the top three and 8 first. This small test cannot establish individual captain preferences.")
                }
            } else if let fit = report.learned {
                let metric = fit.weights.count == 5 && !report.usesContext ? "Rank + OPR" : fit.selected
                LabeledContent("Invitation model", value: metric)
                Text("\(fit.trainingTurns) invitations at \(fit.trainingEvents) comparable tournaments worldwide through \(fit.through). The model compares available teams at each pick.")
                LabeledContent("BIOBUZZ events", value: String(fit.trainingEvents - fit.priorEvents))
                if fit.priorEvents > 0 {
                    LabeledContent("DECODE events", value: String(fit.priorEvents))
                }
                if report.usesContext {
                    Text("The model also uses relative autonomous and TeleOp strengths, differences between robots’ scoring profiles and the consistency of their alliance scores.")
                } else if fit.weights.count == 5 {
                    Text("Some phase or consistency data is missing. This event uses the two main predictors only.")
                }
                DisclosureGroup("OPR versus qualification rank") {
                    LabeledContent("OPR odds multiplier", value: multiplier(fit.weights[1]))
                    LabeledContent("Rank odds multiplier", value: multiplier(fit.weights[0]))
                    Text("For a ten percentile point improvement with other inputs held constant, each multiplier describes the change in invitation odds against the same alternatives. A value of 1× means no change. Draft order still follows qualification rank.")
                }
                DisclosureGroup("Tests on later tournaments") {
                    Text("\(fit.validation.turns) invitations across \(fit.validation.events) later BIOBUZZ events. Lower log loss means better predictions.")
                    if fit.bootstrap {
                        Text("Early-season check. We tested a DECODE fit on BIOBUZZ before refitting with both seasons.")
                    }
                    if let current = fit.currentOnly {
                        LabeledContent("BIOBUZZ alone · loss", value: metricText(current.logLoss))
                        LabeledContent("Transfer test · loss", value: metricText(fit.validation.logLoss))
                    }
                    LabeledContent("Rank only · loss", value: metricText(fit.rankOnly.logLoss))
                    LabeledContent("OPR only · loss", value: metricText(fit.oprOnly.logLoss))
                    LabeledContent("Rank + OPR · loss", value: metricText(fit.combined.logLoss))
                    if let rich = fit.enriched {
                        LabeledContent("With scoring profiles · loss", value: metricText(rich.logLoss))
                    }
                    LabeledContent("Selected model · top pick", value: percent(fit.validation.top1))
                    LabeledContent("Among top three", value: percent(fit.validation.top3))
                    LabeledContent("Top-pick calibration error", value: percent(fit.validation.calibrationError))
                    Text("These results measure choices across events. They do not establish an individual captain’s preferences.")
                }
            } else {
                Label("Scenario fallback", systemImage: "info.circle")
                Text(data.finalRanks ? "No validated OPR model is available for this field and cutoff, or some teams lack usable OPR." : "The learned model requires final qualification standings.")
                Text(report.historicalDraft ? "Rank preferences come from earlier comparable drafts." : "Limited draft history. The rank assumption adds one unit of log odds per ten percentile points.")
                Text("OPR, phase scoring, skill, projected pair score, consistency and fit adjust the scenario. Their effects are assumptions.")
            }
        }
    }

    private func multiplier(_ coefficient: Double) -> String {
        exp(coefficient / 10).formatted(.number.precision(.fractionLength(2))) + "×"
    }

    private func metricText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(3)))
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
                    if let schedule = report.schedule {
                        LabeledContent("Event OPR rank", value: points(schedule.oprRank))
                        LabeledContent("Average partner OPR", value: decimal(schedule.partnerOPR))
                        LabeledContent("Average opponent OPR", value: decimal(schedule.opponentOPR))
                        Text("Schedule estimates use \(schedule.samples) of \(schedule.matches) matches. Each rating excludes the match being assessed. Schedule strength alone cannot explain a team’s rank.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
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
                    Text("Focus on captains who pick your team in the simulated drafts.").glassRow()
                }
            }
        }
    }

    @ViewBuilder
    private func options(_ data: StrategyEventData, _ report: AllianceStrategy.Report) -> some View {
        let recommendations = analysis.ranking(anchor: team, candidates: report.options.map(\.id))
        let byTeam = recommendations.reduce(into: [Int: AllianceSelection.Recommendation]()) { $0[$1.id] = $1 }
        let candidates = report.options.filter { !absent.contains($0.id) }
        let ranked = sorted(candidates, objective: objective, byTeam: byTeam)
        if report.trials == 0 {
            Text("Insufficient match evidence for draft estimates.").glassRow()
        } else {
            outreach(report, data: data, byTeam: byTeam)
            Picker("Partners", selection: $objective) {
                ForEach(Objective.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu).glassRow(interactive: true)
            if objective == .available && report.captained == 0 {
                Text("No captain turns in these drafts. Try Most likely for possible partners.").glassRow()
            } else if objective == .regional && report.baseline == nil {
                Text("Advancement needs a known allocation, eligibility and enough performance data. Check Strategy settings.").glassRow()
            } else {
                ForEach(ranked) { option in
                    Button { selected = option } label: {
                        partnerLabel(option, report: report, data: data, recommendation: byTeam[option.id])
                    }.buttonStyle(.plain).glassRow(interactive: true)
                }
            }
        }
    }

    /// Official lineups are display-only. A missing or partial report
    /// cannot rule out captaincy, and must not influence simulated picks.
    private func actualRole(_ id: Int, data: StrategyEventData) -> String? {
        guard permitCurrent, data.finalRanks, let alliances = data.actualAlliances,
              alliances.count == data.captains, alliances.allSatisfy({ $0.partner != nil }) else { return nil }
        if let lineup = alliances.first(where: { $0.lead == id }) {
            return "Captained alliance \(lineup.number)"
        }
        if let lineup = alliances.first(where: { $0.partner == id }) {
            return "Picked by \(String(lineup.lead)) for alliance \(lineup.number)"
        }
        return "Did not captain or join a playoff alliance"
    }

    private func conversation(_ recommendation: AllianceSelection.Recommendation?) -> String {
        if let category = recommendation?.auto?.filled.first {
            return "Compare autonomous paths for \(category). Your scoring profiles look complementary."
        }
        if let category = recommendation?.teleop?.filled.first {
            return "Discuss how to split \(category) in TeleOp. The model sees complementary strengths."
        }
        if let category = recommendation?.auto?.overlap.first {
            return "Check for overlapping autonomous paths around \(category)."
        }
        if let category = recommendation?.teleop?.overlap.first {
            return "Ask how you could share \(category) opportunities in TeleOp."
        }
        return "Compare autonomous routes and ask what scoring role they need."
    }

    @ViewBuilder
    private func outreach(_ report: AllianceStrategy.Report, data: StrategyEventData,
                          byTeam: [Int: AllianceSelection.Recommendation]) -> some View {
        let learned = absent.isEmpty && !testAcceptedPicks && !declineSensitivity ? data.predictions : []
        let contacts = learned.isEmpty ? report.incoming() : learned.prefix(3).compactMap { prediction in
            report.options.first { $0.id == prediction.id }
        }
        let scouts = report.scouting()
        if !scouts.isEmpty {
            DisclosureGroup("Teams to scout if you captain") {
                ForEach(scouts) { option in
                    Button { selected = option } label: {
                        Text(name(option.id) + " · picked in \(option.wePicked) of \(report.trials) drafts")
                    }
                }
            }.glassRow(interactive: true)
        }
        if let first = contacts.first {
            DisclosureGroup {
                if let role = actualRole(team, data: data) {
                    Text("Your result · FIRST · \(role)").font(.subheadline.weight(.medium))
                }
                ForEach(contacts) { option in
                    Button { selected = option } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name(option.id)).font(.headline)
                            let contact = option.contact(trials: report.trials)
                            if let prediction = learned.first(where: { $0.id == option.id }) {
                                Text("Estimated invitation chance · \(prediction.probability.formatted(.percent.precision(.fractionLength(1))))")
                                if prediction.previous > 0 {
                                    Text("They selected you at \(prediction.previous) previous drafts.")
                                }
                                Text(data.finalRanks ? "Based on final qualifications" : "Based on qualifications so far")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("They led \(option.captained) times and \(report.usesAcceptedFit ? "picked" : "invited") you in \(option.offered) of \(report.trials) drafts.")
                                if let ours = report.schedule?.oprRank, let seed = report.ourProfile?.rank, ours < seed {
                                    Text("Mention your scoring contribution. Your event OPR ranks #\(ours), ahead of your #\(seed) qualification finish.")
                                }
                                if contact == .potential {
                                    Text("An earlier captain joining another alliance could move them up. Introduce yourself before the draft.")
                                }
                            }
                            Text(conversation(byTeam[option.id]))
                            if let role = actualRole(option.id, data: data) {
                                Text("FIRST · \(role)").fontWeight(.medium).foregroundStyle(.secondary)
                            }
                        }.font(.footnote).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if report.unpaired > (report.options.map(\.paired).max() ?? 0) {
                    Text("Talk to several teams while scouting. No invitation is guaranteed.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Who to talk to", systemImage: "bubble.left.and.bubble.right").font(.subheadline.bold())
                    Text(name(first.id) + (learned.isEmpty ? " · Simulation" : " · Invitation model"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.glassRow(interactive: true)
        }
    }

    private func status(_ report: AllianceStrategy.Report, data: StrategyEventData) -> String {
        var labels = [permitCurrent && data.finalRanks ? "Replay" : "Scenarios"]
        labels.append(report.usesAcceptedFit ? "experimental picks" : report.learned == nil ? "draft fallback" : "learned picks")
        if report.completeAwards { labels.append("published awards") }
        else if assumeNoAwards { labels.append("no new awards") }
        else { labels.append(report.historicalAwards ? "history-weighted awards" : "equal award chances") }
        if assumeUnknownEligible && data.teams.contains(where: { $0.eligible == nil && eligibilityOverrides[$0.team] == nil }) {
            labels.append("unknowns eligible")
        }
        if data.allocation == nil && slots(data) != nil { labels.append("manual slots") }
        return labels.joined(separator: " · ")
    }

    private func advancementLabel(_ option: AllianceStrategy.Option) -> String {
        if (1..<20).contains(option.qualificationScenarios) {
            let count = option.ourCertain == option.ourPossible ? String(option.ourCertain) : "\(option.ourCertain)–\(option.ourPossible)"
            return "\(count) of \(option.qualificationScenarios) · sparse"
        }
        return probability(option.ourAdvancement)
    }

    private func partnerLabel(_ option: AllianceStrategy.Option, report: AllianceStrategy.Report, data: StrategyEventData,
                              recommendation: AllianceSelection.Recommendation?) -> some View {
        let better = (data.ranks[option.id]?.rank ?? Int.max) < (data.ranks[team]?.rank ?? 0)
        let tier = option.tier(trials: report.trials, captained: report.captained, betterRank: better)?.rawValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name(option.id)).font(.headline)
                Spacer()
                Text(tier ?? "Unknown").font(.caption.weight(.semibold)).foregroundStyle(.indigo)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            Text("Paired \(frequency(option.paired, report.trials)) · Attainable \(frequency(option.attainable, report.trials)) · Score \(points(recommendation?.expected))")
                .font(.caption).foregroundStyle(.secondary)
            Text((option.usesAlternatePairing ? "What-if advancement " : "Advance if paired ") + advancementLabel(option))
                .font(.subheadline.weight(.medium))
            if objective == .regional && option.qualificationScenarios > 0 {
                Text("Change vs baseline · \(decimal(100 * Double(option.advancementGain) / Double(report.trials))) percentage points")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.contentShape(Rectangle())
    }

    @ViewBuilder
    private func partner(_ option: AllianceStrategy.Option, report: AllianceStrategy.Report, data: StrategyEventData,
                         recommendation: AllianceSelection.Recommendation?) -> some View {
        let rank = data.ranks[option.id]?.rank
        let details = option.details
        Section("Captain opportunities · Simulated") {
            if let role = actualRole(option.id, data: data) {
                LabeledContent("Actual result · FIRST", value: role)
            }
            DisclosureGroup {
                LabeledContent("Captain", value: frequency(option.captained, report.trials))
                LabeledContent("Promoted to captain", value: frequency(option.promoted, report.trials))
                LabeledContent("Most frequent seed as captain", value: points(option.typicalSeed))
                if option.captained > 0 {
                    if !report.usesAcceptedFit {
                        LabeledContent("Invites us when captain", value: "\(frequency(option.offered, option.captained)) · \(option.offered) of \(option.captained)")
                    }
                    LabeledContent("Picks us when captain", value: "\(frequency(option.pickedUs, option.captained)) · \(option.pickedUs) of \(option.captained)")
                }
                LabeledContent("We picked them", value: "\(frequency(option.wePicked, report.trials)) · \(option.wePicked) of \(report.trials)")
                LabeledContent("They picked us", value: "\(frequency(option.pickedUs, report.trials)) · \(option.pickedUs) of \(report.trials)")
                Text(report.usesAcceptedFit ? "Experimental scenarios count completed pairings only." : "Invitations include declines. Picks count only accepted invitations in ordinary drafts.").font(.caption)
            } label: {
                LabeledContent(report.usesAcceptedFit ? "Picks us across all drafts" : "Invites us across all drafts", value: invitation(option, report: report))
            }
        }
        Section(option.usesAlternatePairing ? "Hypothetical pairing" : "Advancement if paired") {
            Text(status(report, data: data)).font(.caption)
            LabeledContent("Baseline", value: probability(report.baseline))
            LabeledContent("With this partner", value: advancementLabel(option))
            LabeledContent("Qualification", value: range(AllianceStrategy.Option.range(details.qualification)))
            LabeledContent("Alliance selection", value: range(AllianceStrategy.Option.range(details.selection)))
            LabeledContent("Playoffs", value: range(AllianceStrategy.Option.range(details.playoff)))
            if !details.awards.isEmpty {
                LabeledContent("Mean judged award points", value: decimal(Double(details.awards.reduce(0, +)) / Double(details.awards.count)))
            }
            LabeledContent("Total points", value: range(AllianceStrategy.Option.range(details.totals)))
            LabeledContent("Eligible position", value: range(AllianceStrategy.Option.range(details.positions)))
            LabeledContent("Rival cutoff points", value: range(AllianceStrategy.Option.range(details.lastSlot)))
            Text("Middle 80% of \(details.totals.count) scenarios. Small samples can be unstable. Ties may require FIRST tiebreakers.")
                .font(.caption).foregroundStyle(.secondary)
            if option.usesAlternatePairing {
                Text("For this what-if only, the higher-ranked team receives a captain turn and the pair is reserved.")
            }
        }
        if !details.sensitivityCount.isEmpty {
            Section("Award sensitivity") {
                ForEach(details.sensitivityCount.keys.sorted(), id: \.self) { points in
                    let label = points == 0 ? "No award" : points >= 15 ? "Inspire +\(points)" : "Judged +\(points)"
                    let count = Double(details.sensitivityCount[points] ?? 1)
                    let low = Double(details.sensitivity[points] ?? 0) / count
                    let high = Double(details.sensitivityUpper[points] ?? 0) / count
                    LabeledContent(label, value: probability(low...high))
                }
                Text("Share advancing with rival scores held fixed. Ranges reflect unresolved ties. This does not predict an award win.").font(.caption)
            }
        }
        Section("Draft and performance") {
            Text("Paired counts completed drafts. Attainable also includes opportunities to pick this team yourself.").font(.caption)
            LabeledContent("Paired in ordinary drafts", value: frequency(option.paired, report.trials))
            LabeledContent("Qualification rank · FIRST", value: points(rank))
            if let opr = DraftFeatures.estimates(analysis.ratings, .opr)[option.id] {
                LabeledContent("Partner event OPR", value: decimal(opr))
            }
            LabeledContent("Available if we captain", value: frequency(option.available, report.trials > 0 ? report.captained : 0))
            LabeledContent("Can select if we captain", value: frequency(option.attainableAtTurn, report.trials > 0 ? report.captained : 0))
            LabeledContent("Pair attainable · Scenarios", value: frequency(option.attainable, report.trials))
            LabeledContent("Autonomous compatibility", value: recommendation?.auto.map { percent($0.rating) } ?? "Unavailable")
            LabeledContent("TeleOp compatibility", value: recommendation?.teleop.map { percent($0.rating) } ?? "Unavailable")
            LabeledContent("Scoring predictability", value: recommendation?.consistency.map(percent) ?? "Unavailable")
            LabeledContent("Projected 80% score range", value: range(recommendation?.expected.flatMap(analysis.neutralRange)))
            LabeledContent(data.division ? "Division title if paired" : "Playoff title if paired",
                value: frequency(option.playoffTitles, option.playoffScenarios))

            LabeledContent("Partner projected points", value: range(option.partnerPoints))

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
        }
    }

    private func sorted(_ options: [AllianceStrategy.Option], objective: Objective,
                        byTeam: [Int: AllianceSelection.Recommendation]) -> [AllianceStrategy.Option] {
        func value(_ option: AllianceStrategy.Option) -> [Double] {
            let recommendation = byTeam[option.id]
            let performance = Double(recommendation?.expected ?? -1)
            let available = Double(option.available)
            let attainable = Double(option.attainable)
            switch objective {
            case .likely: return [Double(option.paired), attainable, performance]
            case .realistic: return [attainable * max(0, performance), attainable]
            case .competitive: return [performance, attainable]
            case .available: return [Double(option.attainableAtTurn) * max(0, performance), available]
            case .balanced:
                let coverage = [recommendation?.auto?.rating, recommendation?.teleop?.rating].compactMap { $0 }
                return [attainable > 0 ? 1 : 0, coverage.count == 2 ? (coverage.min() ?? 0) : -1,
                        recommendation?.consistency ?? -1, attainable, performance]
            case .regional:
                return [option.qualificationScenarios > 0 ? 1 : 0, Double(option.advancementGain), Double(option.ourCertain), attainable]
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
