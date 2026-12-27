import Foundation

nonisolated struct AllianceStrategy {
    struct TeamInput: Sendable {
        let team, rank: Int
        var remaining: Int? = nil
        var skill: SkillForecast? = nil
        var opr: Double? = nil
        var autoOPR: Double? = nil
        var teleopOPR: Double? = nil
        var matches = 0
        var events = 0
        var officialPoints: AdvancementStanding? = nil
        var eligible: Bool? = nil
        var alreadyAdvanced: Bool? = nil
        var home: Bool?
        var previousInspire = false
        var discretionaryAward = false
        var publishedAward: Int?
        var awardsFinal = true
        var awardPoints: Int? {
            if let value = officialPoints?.awards, value > 0 || awardsFinal { return value }
            return publishedAward
        }
    }

    struct PairInput: Sendable {
        let expected: Int?
        let compatibility: Double?
        let reliability: Double?

        init(expected: Int?, compatibility: Double?, reliability: Double?) {
            self.expected = expected
            self.compatibility = compatibility
            self.reliability = reliability
        }

        init(_ recommendation: AllianceSelection.Recommendation) {
            expected = recommendation.expected
            let coverage = [recommendation.auto?.rating, recommendation.teleop?.rating].compactMap { $0 }
            compatibility = coverage.isEmpty ? nil : coverage.reduce(0, +) / Double(coverage.count)
            reliability = recommendation.consistency
        }
    }

    struct Inputs: Sendable {
        let rules: AdvancementRules
        let teams: [TeamInput]
        let us, captains: Int
        let slots: Int?
        var absent: Set<Int> = []
        var finalRanks = false
        var assumeNoAwards = false
        var simulateAdvancement = true
        var declineRate: Double = 0
        var pairs: [ScoreLineupPair: PairInput] = [:]
        var history = TournamentHistory()
        var modelAwards = false
        var features: DraftFeatures?
        var acceptedFit: AcceptedPartnerFit?
    }

    enum Tier: String, Sendable {
        case likely = "Likely", competitive = "Competitive", reach = "Reach", unlikely = "Unlikely"
    }

    enum Contact: String, Sendable {
        case priority = "Priority connection"
        case potential = "Potential connection"
        case reach = "Reach"
        case scout = "Scouting candidate"
    }

    struct Option: Identifiable, Sendable {
        let id: Int
        var matches = 0
        var paired = 0
        // Only the ordinary simulation contributes to these counters.
        // An invitation can be declined even when the team later captains.
        var seeds: [Int: Int] = [:]
        var promoted = 0
        var pickedUs = 0
        var wePicked = 0
        var captained: Int { seeds.values.reduce(0, +) }
        var typicalSeed: Int? {
            seeds.keys.sorted().max { seeds[$0, default: 0] < seeds[$1, default: 0] }
        }

        func contact(trials: Int) -> Contact? {
            guard trials > 0 else { return nil }
            if wePicked > offered { return .scout }
            guard offered > 0, captained > 0 else { return nil }
            if promoted * 2 >= captained { return .potential }
            if captained * 2 >= trials && offered * 5 >= trials { return .priority }
            return .reach
        }

        var advancementGain = 0
        var breakdown = Breakdown()
        var alternate = Breakdown()
        var details: Breakdown { usesAlternatePairing ? alternate : breakdown }
        var available = 0
        var offered = 0
        var attainable = 0
        var attainableAtTurn = 0
        var playoffTitles = 0
        var ourCertain = 0, ourPossible = 0, partnerCertain = 0, partnerPossible = 0
        var qualificationScenarios = 0
        var alternateScenarios = 0, alternateCertain = 0, alternatePossible = 0
        var alternatePartnerCertain = 0, alternatePartnerPossible = 0
        var alternatePartnerPoints: [Int] = [], alternatePartnerPositions: [Int] = []
        var usesAlternatePairing: Bool { qualificationScenarios == 0 && alternateScenarios > 0 }
        var ourLow: [Int] = [], ourHigh: [Int] = [], partnerLow: [Int] = [], partnerHigh: [Int] = []
        var partnerBestRank: [Int] = [], partnerWorstRank: [Int] = []
        var bothAdvance = 0, partnerOnly = 0, neitherAdvance = 0
        var playoffScenarios = 0

        func tier(trials: Int, captained: Int, betterRank: Bool) -> Tier? {
            guard trials > 0 else { return nil }
            let frequency = Double(attainable) / Double(trials)
            if frequency >= 0.5 { return .likely }
            if frequency >= 0.2, !betterRank { return .competitive }
            if frequency >= 0.05 || (attainable > 0 && captained > 0 && available > 0) { return .reach }
            return .unlikely
        }

        var ourAdvancement: ClosedRange<Double>? {
            if usesAlternatePairing {
                return Double(alternateCertain) / Double(alternateScenarios)...Double(alternatePossible) / Double(alternateScenarios)
            }
            return probability(ourCertain, ourPossible)
        }
        var theirAdvancement: ClosedRange<Double>? {
            if usesAlternatePairing {
                return Double(alternatePartnerCertain) / Double(alternateScenarios)...Double(alternatePartnerPossible) / Double(alternateScenarios)
            }
            return probability(partnerCertain, partnerPossible)
        }

        private func probability(_ certain: Int, _ possible: Int) -> ClosedRange<Double>? {
            guard qualificationScenarios > 0 else { return nil }
            return Double(certain) / Double(qualificationScenarios)...Double(possible) / Double(qualificationScenarios)
        }

        var ourPoints: ClosedRange<Int>? { Self.bounds(ourLow, ourHigh) }
        var partnerPoints: ClosedRange<Int>? { usesAlternatePairing ? Self.range(alternatePartnerPoints) : Self.bounds(partnerLow, partnerHigh) }
        var partnerPosition: ClosedRange<Int>? { usesAlternatePairing ? Self.range(alternatePartnerPositions) : Self.bounds(partnerBestRank, partnerWorstRank) }

        private static func bounds(_ low: [Int], _ high: [Int]) -> ClosedRange<Int>? {
            guard let minimum = range(low)?.lowerBound, let maximum = range(high)?.upperBound else { return nil }
            return minimum...maximum
        }

        static func range(_ points: [Int]) -> ClosedRange<Int>? {
            guard !points.isEmpty else { return nil }
            let sorted = points.sorted()
            return sorted[(sorted.count - 1) / 10]...sorted[(sorted.count - 1) * 9 / 10]
        }
    }

    struct Breakdown: Sendable {
        var qualification: [Int] = [], selection: [Int] = [], playoff: [Int] = [], awards: [Int] = []
        var totals: [Int] = [], positions: [Int] = [], lastSlot: [Int] = []
        var sensitivity: [Int: Int] = [:], sensitivityUpper: [Int: Int] = [:]
        var sensitivityCount: [Int: Int] = [:]

        mutating func record(_ row: AdvancementStanding, field: [AdvancementStanding],
                             eligible: Set<Int>, slots: Int?, position: ClosedRange<Int>?,
                             scenarios: [Int]) {
            qualification.append(row.qualification)
            selection.append(row.selection)
            playoff.append(row.playoff)
            awards.append(row.awards)
            totals.append(row.total)
            if let position { positions += [position.lowerBound, position.upperBound] }
            guard let slots, slots > 0, eligible.contains(row.team) else { return }
            let rivals = field.filter { $0.team != row.team && eligible.contains($0.team) }
            let cutoff = rivals.count >= slots ? rivals.map(\.total).sorted(by: >)[slots - 1] : nil
            if let cutoff { lastSlot.append(cutoff) }
            // Keep rivals fixed. Show the points needed to beat their cutoff,
            // not an extra award being distributed to the field.
            for points in scenarios {
                let position = row.position(against: rivals, awardPoints: points)
                if position.upperBound <= slots { sensitivity[points, default: 0] += 1 }
                if position.lowerBound <= slots { sensitivityUpper[points, default: 0] += 1 }
                sensitivityCount[points, default: 0] += 1
            }
        }
    }

    struct Report: Sendable {
        // Rank across *all* trials, never by P(invitation | captained).
        // Very rare promotions can otherwise look like guaranteed invitations.
        func outreach(byTeam: [Int: AllianceSelection.Recommendation] = [:]) -> [Option] {
            guard trials > 0, let own = ourProfile, own.matches >= 3 else { return [] }
            let contacts = options.filter { $0.matches >= 3 && $0.contact(trials: trials) != nil }
            func order(_ option: Option) -> [Double] {
                let stability = option.wePicked > option.offered ? option.available : option.captained
                let fit = byTeam[option.id]?.score ?? 50
                let advance = option.qualificationScenarios >= 20 ? option.ourAdvancement?.lowerBound : nil
                return [Double(max(option.wePicked, option.offered)), Double(stability), fit,
                        advance ?? baseline?.lowerBound ?? 0]
            }
            return Array(contacts.sorted {
                let a = order($0), b = order($1)
                return a == b ? $0.id < $1.id : b.lexicographicallyPrecedes(a)
            }.prefix(3))
        }

        var schedule: DraftSchedule?
        var learned: DraftLearning.Model?
        var usesAcceptedFit = false
        var usesContext = false
        let historicalDraft, historicalAwards: Bool
        let unpaired: Int
        let trials, captained: Int
        let typicalTurn: Int?
        let projectedRank: ClosedRange<Int>?
        let options: [Option]
        let baseline: ClosedRange<Double>?
        let baselinePickScore: Int?
        let completeAwards, completeEligibility: Bool
        let ourProfile: TeamInput?
    }

    @concurrent static func prepare(
        _ model: AllianceSelection, teams: [TeamInput], us: Int, captains: Int, slots: Int?,
        absent: Set<Int>, finalRanks: Bool, assumeNoAwards: Bool, simulateAdvancement: Bool,
        declineRate: Double, history: TournamentHistory = .init(), acceptedFit: AcceptedPartnerFit? = nil
    ) async throws -> Report {
        var profiles = teams
        let ids = profiles.map(\.team)
        var pairs: [ScoreLineupPair: PairInput] = [:]
        for index in profiles.indices {
            try Task.checkCancellation()
            let team = profiles[index].team
            profiles[index].skill = model.strategySkill(team)
            profiles[index].matches = model.evidence[team]?.matches ?? 0
            profiles[index].events = model.evidence[team]?.events.count ?? 0
            func rating(_ key: RatingMetric) -> Double? {
                guard case .points(let value) = model.ratings[key]?[team]?.outcome else { return nil }
                return value
            }
            profiles[index].opr = rating(.opr)
            profiles[index].autoOPR = rating(.component("autoPoints"))
            profiles[index].teleopOPR = rating(.component("teleopPoints"))
            for candidate in model.ranking(anchor: team, candidates: Array(ids.dropFirst(index + 1))) {
                if let pair = ScoreLineupPair([team, candidate.id]) { pairs[pair] = .init(candidate) }
            }
        }
        guard let rules = AdvancementRules.forSeason(model.season) else { throw FTCCompetitionError.invalidRequest }
        let eventScores = model.eventQualificationGames(model.selectedEvent).flatMap { game in
            [DraftFeatures.AllianceScore(teams: game.red, points: Double(game.redPoints)),
             DraftFeatures.AllianceScore(teams: game.blue, points: Double(game.bluePoints))]
        }
        let features = DraftFeatures(teams: ids, ratings: model.ratings, scores: eventScores)
        var report = try simulate(.init(rules: rules, teams: profiles, us: us, captains: captains, slots: slots,
            absent: absent, finalRanks: finalRanks, assumeNoAwards: assumeNoAwards,
            simulateAdvancement: simulateAdvancement, declineRate: declineRate, pairs: pairs, history: history,
            modelAwards: true, features: features, acceptedFit: acceptedFit))
        report.schedule = try DraftSchedule(model: model, team: us, field: Set(ids))
        return report
    }

    static func simulate(_ input: Inputs, trials: Int = 300) throws -> Report {
        let ordered = input.teams.sorted { ($0.rank, $0.team) < ($1.rank, $1.team) }
        let field = ordered.count
        guard trials > 0, [2, 4, 6, 8].contains(input.captains), field >= input.captains,
              Set(ordered.map(\.team)).count == field, Set(ordered.map(\.rank)) == Set(1...field),
              ordered.contains(where: { $0.team == input.us }) else { throw FTCCompetitionError.invalidRequest }
        let byTeam = Dictionary(uniqueKeysWithValues: ordered.map { ($0.team, $0) })
        let completeAwards = ordered.allSatisfy { $0.awardPoints != nil }
        let historyWeights = input.history.awardWeights(field: field, rules: input.rules)
        // Estimate preferences only for a complete field. In-progress ranks
        // still use the original cutoff-aware scenario until quals finish.
        let ready = input.finalRanks && input.features != nil
        let useAccepted = ready && input.acceptedFit != nil && input.captains == 4 && input.declineRate == 0
        let learned = ready && !useAccepted ? input.history.draftModel : nil
        let weights = useAccepted ? AcceptedPartnerFit.weights : learned?.weights
        let rankSlope = weights == nil ? input.history.rankSlope(field: field, rules: input.rules) : nil
        var utilities: [Int: [Int: Double]] = [:]
        if let weights, let features = input.features {
            for lead in ordered {
                var scores: [Int: Double] = [:]
                for row in ordered where row.team != lead.team {
                    let vector = features.vector(lead: lead.team, candidate: row.team, rank: row.rank)
                    scores[row.team] = DraftLearning.utility(weights, vector)
                }
                utilities[lead.team] = scores
            }
        }
        let own = byTeam[input.us]
        let awardScenarios = [0] + Array(Set(input.rules.awardPool(field: field))).sorted().filter {
            $0 < 15 || (own?.home != false && ($0 != 60 || own?.previousInspire != true))
        }
        let completeEligibility = ordered.allSatisfy { $0.eligible != nil }
        let hasPlayoffEvidence = ordered.filter { !input.absent.contains($0.team) }.allSatisfy { $0.skill != nil }
        let active = ordered.filter { !input.absent.contains($0.team) }
        let modeledField = active.filter { $0.skill != nil }.count * 4 >= active.count * 3
        let canAdvance = input.simulateAdvancement && modeledField && byTeam[input.us]?.skill != nil && input.slots != nil
            && completeEligibility && (completeAwards || input.assumeNoAwards || input.modelAwards)
            && (input.finalRanks || ordered.allSatisfy { $0.remaining != nil })
        let eligible = Set(ordered.filter { $0.eligible == true }.map(\.team))
        let evidence = ordered.filter { $0.matches >= 3 }.count
        let supported = evidence >= max(4, input.captains)
        // Scenario comparisons use the same trial draws for every candidate.
        var options = Dictionary(uniqueKeysWithValues: ordered.filter { $0.team != input.us }
            .map { ($0.team, Option(id: $0.team, matches: $0.matches)) })
        var turnCounts: [Int: Int] = [:]
        var ranks: [Int] = []
        var baselineCertain = 0, baselinePossible = 0
        var baselinePickScores: [Int] = []
        let teamIDs = ordered.map(\.team)
        let performance = input.pairs.values.compactMap(\.expected).map(Double.init)
        let average = performance.reduce(0, +) / Double(max(1, performance.count))
        let scale = max(1, sqrt(performance.reduce(0) { $0 + pow($1 - average, 2) } / Double(max(1, performance.count))))
        func pair(_ a: Int, _ b: Int) -> PairInput? {
            ScoreLineupPair([a, b]).flatMap { input.pairs[$0] }
        }
        func normalized(_ value: Double?, among values: [Double]) -> Double? {
            guard let value, values.count >= 3 else { return nil }
            return Double(values.filter { $0 < value }.count) / Double(values.count - 1)
        }
        let oprs = ordered.compactMap(\.opr), autos = ordered.compactMap(\.autoOPR), teleops = ordered.compactMap(\.teleopOPR)
        var merits: [Int: Double] = [:]
        for row in ordered {
            let rank = 1 - Double(row.rank - 1) / Double(max(1, field - 1))
            let skill = row.skill.map { SkillForecast.cdf(($0.mean - 25) / max(1, $0.deviation)) }
            let offense = normalized(row.opr, among: oprs)
            let phase = [normalized(row.autoOPR, among: autos), normalized(row.teleopOPR, among: teleops)].compactMap { $0 }
            var value = 0.50 * rank + 0.25 * (skill ?? 0.5) + 0.15 * (offense ?? 0.5)
            value += 0.10 * (phase.isEmpty ? 0.5 : phase.reduce(0, +) / Double(phase.count))
            merits[row.team] = value
        }

        let qualificationPoints = (1...field).map { input.rules.qualification(rank: $0, field: field) ?? 0 }
        for trial in 0..<trials {
            try Task.checkCancellation()
            var random = SelectionRandom(state: UInt64(trial + 1) &* 169721)
            let ranked: [Int]
            if input.finalRanks || ordered.contains(where: { $0.remaining == nil }) {
                ranked = teamIDs
            } else {
                let provisional = ordered.map { row in
                    let remaining = Double(row.remaining ?? 0)
                    let change = (Double.random(in: -1...1, using: &random) + (merits[row.team, default: 0.5] - 0.5))
                        * sqrt(remaining) * Double(field) / 12
                    return (team: row.team, rank: Double(row.rank) - change)
                }
                ranked = provisional.sorted { ($0.rank, $0.team) < ($1.rank, $1.team) }.map(\.team)
            }
            let rankByTeam = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element, $0.offset + 1) })
            ranks.append(rankByTeam[input.us] ?? field)
            // Gumbel-max samples conditional choices without replacement.
            // Use common draws across counterfactuals so only the pick changes.
            var awardRandom = SelectionRandom(state: UInt64(trial + 1) &* 7919)
            let awards = input.modelAwards && !completeAwards && !input.assumeNoAwards
                ? input.rules.distributeAwards(teams: ordered, weights: historyWeights ?? [:], random: &awardRandom) : [:]
            let declines = Set(teamIDs.filter { _ in Double.random(in: 0..<1, using: &random) < min(1, max(0, input.declineRate)) })
            var preferences: [Int: [Int: Double]] = [:]
            for lead in ranked {
                var values: [Int: Double] = [:]
                for candidate in ranked where candidate != lead {
                    let noise = -log(-log(Double.random(in: Double.ulpOfOne..<1, using: &random)))
                    if let utility = utilities[lead]?[candidate] {
                        // Sample directly from the fitted choice distribution.
                        // Adding the fallback strength here would count OPR twice.
                        values[candidate] = utility + noise
                        continue
                    }
                    let rank = 1 - Double(rankByTeam[candidate, default: field] - 1) / Double(max(1, field - 1))
                    let info = pair(lead, candidate)
                    let points = info?.expected.map { SkillForecast.cdf((Double($0) - average) / scale) } ?? 0.5
                    let support = min(1, Double(min(byTeam[lead]?.matches ?? 0, byTeam[candidate]?.matches ?? 0)) / 8)
                    let fit = ((info?.compatibility ?? 0.5) - 0.5) * support
                    let quality = (merits[candidate] ?? 0.5) - 0.5 * rank - 0.25
                    // Historical rank slope is the base log-odds. Performance
                    // and fit are scenario adjustments, not calibrated effects.
                    let strength = 6 * quality + 3 * (points - 0.5) + fit + (info?.reliability ?? 0.5) - 0.5
                    values[candidate] = (rankSlope ?? 10) * rank + strength + noise
                }
                preferences[lead] = values
            }
            func draft(preferred: Int?, hypothetical: Bool = false) -> AllianceDraft.Result {
                var draftRanks = ranked
                if hypothetical, let preferred {
                    // Keep the actual qualification points. For the what-if
                    // draft give the higher-ranked member at least the last captain turn.
                    let lead = rankByTeam[input.us, default: field] < rankByTeam[preferred, default: field] ? input.us : preferred
                    draftRanks.removeAll { $0 == lead }
                    let insertion = min(rankByTeam[lead, default: field] - 1, input.captains - 1)
                    draftRanks.insert(lead, at: insertion)
                }
                return AllianceDraft.run(ranked: draftRanks, captains: input.captains, absent: input.absent, us: input.us,
                    choose: { lead, available in
                        if let preferred {
                            if lead == input.us, available.contains(preferred) { return preferred }
                            if hypothetical, lead == preferred, available.contains(input.us) { return input.us }
                        }
                        let choices = hypothetical ? available.filter { $0 != input.us && $0 != preferred } : available
                        func priority(_ candidate: Int) -> Double { preferences[lead]?[candidate] ?? 0 }
                        return choices.max {
                            let a = priority($0), b = priority($1)
                            return a == b ? $0 > $1 : a < b
                        }
                    }, accepts: { lead, invited in
                        (hypothetical && ((lead == input.us && invited == preferred)
                            || (lead == preferred && invited == input.us))) || !declines.contains(invited)
                    }
                )
            }
            let baseline = draft(preferred: nil)
            let initialLeads = Set(ranked.lazy.filter { !input.absent.contains($0) }.prefix(input.captains))
            for lineup in baseline.alliances {
                options[lineup.lead]?.seeds[lineup.number, default: 0] += 1
                if !initialLeads.contains(lineup.lead) { options[lineup.lead]?.promoted += 1 }
                if lineup.partner == input.us { options[lineup.lead]?.pickedUs += 1 }
                if lineup.lead == input.us, let partner = lineup.partner { options[partner]?.wePicked += 1 }
            }
            if let turn = baseline.ourTurn { turnCounts[turn, default: 0] += 1 }
            let ourAlliance = baseline.lineup(for: input.us)
            if let teammate = ourAlliance?.teams.first(where: { $0 != input.us }) { options[teammate]?.paired += 1 }
            if let ours = ourAlliance, let teammate = ours.teams.first(where: { $0 != input.us }),
               let score = pair(input.us, teammate)?.expected {
                baselinePickScores.append(score)
            }
            func evaluate(_ outcome: AllianceDraft.Result) -> (rows: [AdvancementStanding], champion: Int?, bounds: [Int: ClosedRange<Int>]) {
                var bracketRandom = SelectionRandom(state: UInt64(trial + 1) &* 67631)
                let alliances = Dictionary(uniqueKeysWithValues: outcome.alliances.map { ($0.number, $0) })
                let placements = BioBuzzBracket.play(captains: input.captains) { red, blue in
                    guard let a = alliances[red] else { return blue }
                    guard let b = alliances[blue] else { return red }
                    func skill(_ team: Int) -> (Double, Double) {
                        if let rating = byTeam[team]?.skill { return (rating.mean, pow(rating.deviation, 2)) }
                        return (25, 85)
                    }
                    func allianceSkill(_ teams: [Int]) -> (Double, Double) {
                        teams.map(skill).reduce((0, 0)) { ($0.0 + $1.0, $0.1 + $1.1) }
                    }
                    let left = allianceSkill(a.teams), right = allianceSkill(b.teams)
                    let skillP = SkillForecast.cdf((left.0 - right.0) / sqrt(left.1 + right.1))
                    let matchP: Double
                    if let x = a.partner.flatMap({ pair(a.lead, $0)?.expected }),
                       let y = b.partner.flatMap({ pair(b.lead, $0)?.expected }) {
                        let scoreP = SkillForecast.cdf(Double(x - y) / (sqrt(2) * scale))
                        matchP = 0.65 * skillP + 0.35 * scoreP
                    } else {
                        matchP = skillP
                    }
                    return Double.random(in: 0..<1, using: &bracketRandom) < matchP ? red : blue
                }
                var seeds: [Int: (Int, AdvancementRules.Selection)] = [:]
                for lineup in outcome.alliances {
                    seeds[lineup.lead] = (lineup.number, .lead(lineup.number))
                    if let partner = lineup.partner { seeds[partner] = (lineup.number, .accepted(lineup.number)) }
                }
                let rows = ranked.enumerated().map { index, number in
                    let member = seeds[number]
                    let official = byTeam[number]?.officialPoints
                    return AdvancementStanding(team: number,
                        qualification: qualificationPoints[index],
                        selection: input.rules.selection(member?.1),
                        playoff: input.rules.playoff(member.flatMap { placements[$0.0] } ?? .other),
                        awards: byTeam[number]?.awardPoints ?? awards[number] ?? 0, tiebreak: official?.tiebreak)
                }
                let bounds = canAdvance ? AdvancementStanding.rankBounds(rows, eligible: eligible) : [:]
                let champion = placements.first { $0.value == .winner }?.key
                return (rows, champion, bounds)
            }
            let base = evaluate(baseline)
            if canAdvance {
                let slots = input.slots ?? 0
                if let position = base.bounds[input.us] {
                    if position.upperBound <= slots { baselineCertain += 1 }
                    if position.lowerBound <= slots { baselinePossible += 1 }
                }
            }
            for candidate in teamIDs where candidate != input.us {
                let available = baseline.optionsAtOurTurn.contains(candidate)
                let invited = ourAlliance?.lead == candidate
                if available { options[candidate]?.available += 1 }
                if baseline.invitingCaptains.contains(candidate) { options[candidate]?.offered += 1 }
                if !invited && (!available || declines.contains(candidate)) {
                    // Keep the hypothetical pairing independent of draft reach.
                    if canAdvance, byTeam[candidate]?.skill != nil,
                       !input.absent.contains(input.us), !input.absent.contains(candidate),
                       trial < min(60, trials) {
                        let whatIf = draft(preferred: candidate, hypothetical: true)
                        if whatIf.lineup(for: input.us)?.teams.contains(candidate) == true {
                            options[candidate]?.alternateScenarios += 1
                            let simulation = evaluate(whatIf)
                            if let row = simulation.rows.first(where: { $0.team == input.us }) {
                                options[candidate]?.alternate.record(row, field: simulation.rows, eligible: eligible,
                                    slots: input.slots, position: simulation.bounds[input.us], scenarios: awardScenarios)
                            }
                            if let row = simulation.rows.first(where: { $0.team == candidate }) {
                                options[candidate]?.alternatePartnerPoints.append(row.total)
                            }
                            if let position = simulation.bounds[candidate], let slots = input.slots {
                                options[candidate]?.alternatePartnerPositions += [position.lowerBound, position.upperBound]
                                if position.upperBound <= slots { options[candidate]?.alternatePartnerCertain += 1 }
                                if position.lowerBound <= slots { options[candidate]?.alternatePartnerPossible += 1 }
                            }
                            if let position = simulation.bounds[input.us], let slots = input.slots {
                                if position.upperBound <= slots { options[candidate]?.alternateCertain += 1 }
                                if position.lowerBound <= slots { options[candidate]?.alternatePossible += 1 }
                            }
                        }
                    }
                    continue
                }
                let forced = invited ? baseline : draft(preferred: candidate)
                guard let lineup = forced.lineup(for: input.us), lineup.teams.contains(candidate) else { continue }
                options[candidate]?.attainable += 1
                if lineup.lead == input.us { options[candidate]?.attainableAtTurn += 1 }
                let projection = invited ? base : evaluate(forced)
                if hasPlayoffEvidence {
                    options[candidate]?.playoffScenarios += 1
                    if projection.champion == lineup.number { options[candidate]?.playoffTitles += 1 }
                }
                if (hasPlayoffEvidence || canAdvance) && input.simulateAdvancement && byTeam[candidate]?.skill != nil {
                    for entry in projection.rows where entry.team == input.us || entry.team == candidate {
                        var high = entry.total
                        if byTeam[entry.team]?.awardPoints == nil && !input.assumeNoAwards && !input.modelAwards { high += 60 }
                        if entry.team == input.us {
                            options[candidate]?.breakdown.record(entry, field: projection.rows, eligible: eligible,
                                slots: canAdvance ? input.slots : nil, position: projection.bounds[input.us], scenarios: awardScenarios)
                            options[candidate]?.ourLow.append(entry.total)
                            options[candidate]?.ourHigh.append(high)
                        } else {
                            options[candidate]?.partnerLow.append(entry.total)
                            options[candidate]?.partnerHigh.append(high)
                        }
                    }
                }
                if canAdvance && byTeam[candidate]?.skill != nil {
                    options[candidate]?.qualificationScenarios += 1
                    let slots = input.slots ?? 0
                    let ownRank = projection.bounds[input.us]
                    let partnerRank = projection.bounds[candidate]
                    let ownCertain = ownRank.map { $0.upperBound <= slots } ?? false
                    let ownPossible = ownRank.map { $0.lowerBound <= slots } ?? false
                    let partnerCertain = partnerRank.map { $0.upperBound <= slots } ?? false
                    let partnerPossible = partnerRank.map { $0.lowerBound <= slots } ?? false
                    let baselineWon = base.bounds[input.us].map { $0.upperBound <= slots } ?? false
                    options[candidate]?.advancementGain += (ownCertain ? 1 : 0) - (baselineWon ? 1 : 0)
                    if ownCertain { options[candidate]?.ourCertain += 1 }
                    if ownPossible { options[candidate]?.ourPossible += 1 }
                    if partnerCertain { options[candidate]?.partnerCertain += 1 }
                    if partnerPossible { options[candidate]?.partnerPossible += 1 }
                    if ownCertain && partnerCertain { options[candidate]?.bothAdvance += 1 }
                    if !ownPossible && partnerCertain { options[candidate]?.partnerOnly += 1 }
                    if !ownPossible && !partnerPossible { options[candidate]?.neitherAdvance += 1 }
                    if let partnerRank {
                        options[candidate]?.partnerBestRank.append(partnerRank.lowerBound)
                        options[candidate]?.partnerWorstRank.append(partnerRank.upperBound)
                    }
                }
            }
        }
        return .init(learned: learned, usesAcceptedFit: useAccepted,
            usesContext: learned?.weights.count == 5 && input.features?.consistency.count == field,
            historicalDraft: rankSlope != nil, historicalAwards: historyWeights != nil,
            unpaired: trials - options.values.reduce(0) { $0 + $1.paired }, trials: supported ? trials : 0, captained: turnCounts.values.reduce(0, +),
            typicalTurn: turnCounts.keys.sorted().max { turnCounts[$0, default: 0] < turnCounts[$1, default: 0] },
            projectedRank: Option.range(ranks), options: options.values.sorted { $0.id < $1.id },
            baseline: canAdvance ? Double(baselineCertain) / Double(trials)...Double(baselinePossible) / Double(trials) : nil,
            baselinePickScore: baselinePickScores.isEmpty ? nil : baselinePickScores.sorted()[baselinePickScores.count / 2],
            completeAwards: completeAwards, completeEligibility: completeEligibility,
            ourProfile: byTeam[input.us])
    }
}
