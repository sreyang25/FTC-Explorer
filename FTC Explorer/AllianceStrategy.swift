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
    }

    enum Tier: String, Sendable {
        case likely = "Likely", competitive = "Competitive", reach = "Reach", unlikely = "Unlikely"
    }

    struct Option: Identifiable, Sendable {
        let id: Int
        var available = 0
        var offered = 0
        var attainable = 0
        var attainableAtTurn = 0
        var playoffTitles = 0
        var ourCertain = 0, ourPossible = 0, partnerCertain = 0, partnerPossible = 0
        var qualificationScenarios = 0
        var alternateScenarios = 0, alternateCertain = 0, alternatePossible = 0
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
        var theirAdvancement: ClosedRange<Double>? { probability(partnerCertain, partnerPossible) }

        private func probability(_ certain: Int, _ possible: Int) -> ClosedRange<Double>? {
            guard qualificationScenarios > 0 else { return nil }
            return Double(certain) / Double(qualificationScenarios)...Double(possible) / Double(qualificationScenarios)
        }

        var ourPoints: ClosedRange<Int>? { Self.bounds(ourLow, ourHigh) }
        var partnerPoints: ClosedRange<Int>? { Self.bounds(partnerLow, partnerHigh) }
        var partnerPosition: ClosedRange<Int>? { Self.bounds(partnerBestRank, partnerWorstRank) }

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

    struct Report: Sendable {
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
        declineRate: Double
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
        return try simulate(.init(rules: rules, teams: profiles, us: us, captains: captains, slots: slots,
            absent: absent, finalRanks: finalRanks, assumeNoAwards: assumeNoAwards,
            simulateAdvancement: simulateAdvancement, declineRate: declineRate, pairs: pairs))
    }

    static func simulate(_ input: Inputs, trials: Int = 300) throws -> Report {
        let ordered = input.teams.sorted { ($0.rank, $0.team) < ($1.rank, $1.team) }
        let field = ordered.count
        guard trials > 0, [2, 4, 6, 8].contains(input.captains), field >= input.captains,
              Set(ordered.map(\.team)).count == field, Set(ordered.map(\.rank)) == Set(1...field),
              ordered.contains(where: { $0.team == input.us }) else { throw FTCCompetitionError.invalidRequest }
        let byTeam = Dictionary(uniqueKeysWithValues: ordered.map { ($0.team, $0) })
        let completeAwards = ordered.allSatisfy { $0.officialPoints != nil }
        let completeEligibility = ordered.allSatisfy { $0.eligible != nil }
        let hasPlayoffEvidence = ordered.filter { !input.absent.contains($0.team) }.allSatisfy { $0.skill != nil }
        let active = ordered.filter { !input.absent.contains($0.team) }
        let modeledField = active.filter { $0.skill != nil }.count * 4 >= active.count * 3
        let canAdvance = input.simulateAdvancement && modeledField && byTeam[input.us]?.skill != nil && input.slots != nil
            && completeEligibility && (completeAwards || input.assumeNoAwards)
            && (input.finalRanks || ordered.allSatisfy { $0.remaining != nil })
        let eligible = Set(ordered.filter { $0.eligible == true }.map(\.team))
        let evidence = ordered.filter { $0.matches >= 3 }.count
        let supported = evidence >= max(4, input.captains)
        // Scenario comparisons use the same trial draws for every candidate.
        var options = Dictionary(uniqueKeysWithValues: ordered.filter { $0.team != input.us }
            .map { ($0.team, Option(id: $0.team)) })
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
            // Common per-team draws make forced-pick comparisons less sensitive
            // to unrelated changes in the rest of the same draft.
            let preferences: [Int: [Int: Double]] = Dictionary(uniqueKeysWithValues: teamIDs.map { lead in
                let values = Dictionary(uniqueKeysWithValues: teamIDs.filter { $0 != lead }.map {
                    ($0, Double.random(in: -0.14...0.14, using: &random))
                })
                return (lead, values)
            })
            let declines = Set(teamIDs.filter { _ in Double.random(in: 0..<1, using: &random) < min(1, max(0, input.declineRate)) })
            let preferenceStyle = trial % 3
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
                        func priority(_ candidate: Int) -> Double {
                            let rank = 1 - Double(rankByTeam[candidate, default: field] - 1) / Double(max(1, field - 1))
                            let info = pair(lead, candidate)
                            let points = info?.expected.map { SkillForecast.cdf((Double($0) - average) / scale) } ?? 0.5
                            let quality = (points + (merits[candidate] ?? 0.5)) / 2
                            let fit = info?.compatibility ?? 0.5
                            let reliability = info?.reliability ?? 0.5
                            let rankWeight = [0.40, 0.15, 0.10][preferenceStyle]
                            let fitWeight = [0.20, 0.40, 0.55][preferenceStyle]
                            return rank * rankWeight + (0.90 - rankWeight - fitWeight) * quality
                                + fitWeight * fit + 0.10 * reliability
                                + (preferences[lead]?[candidate] ?? 0)
                        }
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
            if let turn = baseline.ourTurn { turnCounts[turn, default: 0] += 1 }
            let ourAlliance = baseline.lineup(for: input.us)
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
                        qualification: input.rules.qualification(rank: index + 1, field: field) ?? 0,
                        selection: input.rules.selection(member?.1),
                        playoff: input.rules.playoff(member.flatMap { placements[$0.0] } ?? .other),
                        awards: official?.awards ?? 0, tiebreak: official?.tiebreak)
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
                            if let position = evaluate(whatIf).bounds[input.us], let slots = input.slots {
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
                if hasPlayoffEvidence && input.simulateAdvancement {
                    for entry in projection.rows where entry.team == input.us || entry.team == candidate {
                        var high = entry.total
                        if byTeam[entry.team]?.officialPoints == nil && !input.assumeNoAwards { high += 60 }
                        if entry.team == input.us {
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
        return .init(trials: supported ? trials : 0, captained: turnCounts.values.reduce(0, +),
            typicalTurn: turnCounts.keys.sorted().max { turnCounts[$0, default: 0] < turnCounts[$1, default: 0] },
            projectedRank: Option.range(ranks), options: options.values.sorted { $0.id < $1.id },
            baseline: canAdvance ? Double(baselineCertain) / Double(trials)...Double(baselinePossible) / Double(trials) : nil,
            baselinePickScore: baselinePickScores.isEmpty ? nil : baselinePickScores.sorted()[baselinePickScores.count / 2],
            completeAwards: completeAwards, completeEligibility: completeEligibility,
            ourProfile: byTeam[input.us])
    }
}
