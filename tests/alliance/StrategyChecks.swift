import Foundation

enum StrategyChecks {
    static func run() throws {
        let rules = AdvancementRules.forSeason(2026)!
        verify(AdvancementRules.forSeason(2025) == nil, "Do not apply BIOBUZZ rules to another season")
        verify([3, 4, 10, 11, 20, 21, 40, 41, 64, 65].map { rules.captainCount(qualificationTeams: $0) }
            == [nil, 2, 2, 4, 4, 6, 6, 8, 8, nil], "Published captain counts across field sizes")
        let examples = [1: 16, 2: 15, 3: 14, 4: 14, 12: 10, 13: 10, 14: 10, 25: 6, 26: 5, 27: 5, 28: 4]
        verify(examples.allSatisfy { rules.qualification(rank: $0.key, field: 28) == $0.value },
            "Qualification points reproduce every BIOBUZZ Table 4-3 example")
        verify(rules.selection(.lead(3)) == 18 && rules.selection(.accepted(3)) == 18 && rules.selection(nil) == 0,
            "Alliance lead and accepted invitation earn the same seed points once")
        verify([AdvancementRules.PlayoffPlace.winner, .finalist, .third, .fourth, .divisionFinalist, .divisionThird]
            .map(rules.playoff) == [40, 20, 10, 5, 10, 5], "Playoff point tables")
        verify(rules.award(.inspire, place: 3, field: 20, homeRegion: true) == nil
            && rules.award(.inspire, place: 3, field: 21, homeRegion: true) == 15
            && rules.award(.inspire, place: 1, field: 21, homeRegion: false) == nil
            && rules.award(.inspire, place: 1, field: 21, homeRegion: true, previousEntryInspireWin: true) == nil
            && rules.award(.control, place: 2, field: 21, homeRegion: false) == 6,
            "Award size restrictions, repeat Inspire winner, and home region")
        verify(rules.award(.judgesChoice, place: 1, field: 10, homeRegion: true) == 12,
            "Judges' Choice when awarded at the tournament")
        let current = event("Q04", day: "2026-11-21")
        let entries = [event("Q01", day: "2026-10-25"), event("Q02", day: "2026-11-01"), event("Q03", day: "2026-11-07")]
        verify(rules.eligibleEntry(event: current, homeRegion: "TESTREGION", entryHistory: Array(entries.prefix(2)),
            alreadyAdvanced: false) == true, "Third entry-level tournament is eligible")
        verify(rules.eligibleEntry(event: current, homeRegion: "TESTREGION", entryHistory: entries,
            alreadyAdvanced: false) == false, "Fourth entry-level tournament is ineligible")
        verify(rules.eligibleEntry(event: current, homeRegion: "OTHER", entryHistory: [],
            alreadyAdvanced: false) == false, "Outside home region")
        verify(rules.eligibleEntry(event: current, homeRegion: "TESTREGION", entryHistory: [],
            alreadyAdvanced: true) == false, "Already advanced")
        verify(rules.eligibleEntry(event: current, homeRegion: "TESTREGION", entryHistory: nil,
            alreadyAdvanced: false) == nil, "Unknown entry history cannot establish eligibility")
        verify(rules.eligibleEntry(event: event("MEET", day: "2026-11-21", type: "League Meet"),
            homeRegion: "TESTREGION", entryHistory: [], alreadyAdvanced: false) == false, "League meet does not advance")

        let field = Array(1...12)
        let first = AllianceDraft.run(ranked: field, captains: 4, us: 1, choose: { _, pool in pool.first },
            accepts: { _, _ in true })
        verify(first.ourTurn == 1 && first.alliances.map(\.lead) == [1, 3, 5, 7]
            && first.alliances.compactMap(\.partner) == [2, 4, 6, 8], "Higher seed takes a lower captain and the ladder promotes")
        let late = AllianceDraft.run(ranked: field, captains: 4, us: 7, choose: { _, pool in pool.first },
            accepts: { _, _ in true })
        verify(late.ourTurn == 4 && !late.optionsAtOurTurn.contains(2) && late.optionsAtOurTurn.contains(8),
            "Earlier captains exhaust the strongest partners before our turn")
        let declined = AllianceDraft.run(ranked: field, captains: 4, us: 2, choose: { _, pool in pool.first },
            accepts: { _, invited in invited != 2 })
        verify(declined.ourTurn == 2 && declined.invitingCaptains == [1] && declined.declined == [2]
            && declined.alliances.allSatisfy { $0.partner != 2 }, "Declining lead retains command and cannot be invited again")
        let nonCaptain = AllianceDraft.run(ranked: field, captains: 4, absent: [1], us: 9,
            choose: { _, pool in pool.first }, accepts: { _, _ in true })
        verify(nonCaptain.ourTurn == nil && nonCaptain.invitingCaptains == [8]
            && nonCaptain.lineup(for: 9)?.lead == 8, "Absent captains are replaced and a noncaptain can be invited")
        for count in [2, 4, 6, 8] {
            let placement = BioBuzzBracket.play(captains: count, win: min)
            verify(placement.count == count && placement[1] == .winner
                && placement.values.filter { $0 == .finalist }.count == 1, "Bracket produces unique places for \(count) alliances")
        }

        var finals = 0
        _ = BioBuzzBracket.play(captains: 4) { left, right in
            finals += 1
            return min(left, right)
        }
        verify(finals == 6, "An undefeated upper-bracket finalist wins on the first finals victory")
        finals = 0
        let reset = BioBuzzBracket.play(captains: 4) { left, right in
            finals += 1
            return finals == 6 ? right : min(left, right)
        }
        verify(finals == 7 && reset[1] == .winner, "A lower-bracket finals win forces the second final")
        let scores = [
            AdvancementStanding(team: 1, qualification: 16, selection: 20, playoff: 40, awards: 12),
            AdvancementStanding(team: 2, qualification: 14, selection: 20, playoff: 40, awards: 0),
            AdvancementStanding(team: 3, qualification: 16, selection: 19, playoff: 20, awards: 60)
        ]
        verify(AdvancementStanding.positions(scores, eligible: [1, 2, 3], slots: 1)?.certain == [3],
            "Neither partner advances with one spot and a stronger eligible competitor")
        verify(AdvancementStanding.positions(scores, eligible: [1, 2, 3], slots: 2)?.certain == [1, 3],
            "One partner advances with two spots")
        verify(AdvancementStanding.positions(scores, eligible: [1, 2], slots: 2)?.certain == [1, 2],
            "Both advance when the already-qualified or ineligible team is excluded")
        verify(AdvancementStanding.positions(scores, eligible: [1, 2, 3], slots: nil) == nil,
            "Missing slots must not produce advancement probabilities")
        let tied = [AdvancementStanding(team: 1, qualification: 16, selection: 20, playoff: 40, awards: 0),
                    AdvancementStanding(team: 2, qualification: 16, selection: 20, playoff: 40, awards: 0)]
        let ambiguous = AdvancementStanding.positions(tied, eligible: [1, 2], slots: 1)
        verify(ambiguous?.certain.isEmpty == true && ambiguous?.possible == [1, 2], "Unknown playoff tiebreak does not settle the boundary")

        let historical = AllianceDraft.run(
            ranked: [12635, 9614, 18715, 22994, 26713, 38834, 19896, 31579, 7641, 31785,
                     26121, 25690, 18340, 30450, 20373, 16481, 24409, 31902, 36417, 27479],
            captains: 4, us: 7641,
            choose: { lead, _ in [12635: 9614, 18715: 20373, 22994: 7641, 26713: 31579][lead] },
            accepts: { _, _ in true }
        )
        verify(historical.lineup(for: 7641) == .init(number: 3, lead: 22994, partner: 7641),
            "Reproduce the published San Jose #1 alliances and promotions when the real picks are supplied")
        let playoff = BioBuzzBracket.play(captains: 4) { left, right in
            let rank = [1: 0, 4: 1, 3: 2, 2: 3]
            return rank[left, default: 4] < rank[right, default: 4] ? left : right
        }
        let official = AdvancementStanding(team: 7641, qualification: rules.qualification(rank: 9, field: 20)!,
            selection: rules.selection(.accepted(3)), playoff: rules.playoff(playoff[3]!), awards: 12)
        verify(official.total == 50, "Reproduce San Jose #1's published 50 points for team 7641")
        let rivals = (1...4).map { AdvancementStanding(team: $0, qualification: 14, selection: 20, playoff: 20, awards: 0) }
            + [AdvancementStanding(team: 5, qualification: 11, selection: 19, playoff: 20, awards: 0)]
        verify(official.position(against: rivals, awardPoints: 12) == 5...5
            && official.position(against: rivals, awardPoints: 0) == 6...6,
            "A judged award can win the last available place on tiebreak at a five-slot tournament")
        verify(tied[0].position(against: tied, awardPoints: tied[0].awards) == 1...2,
            "Sensitivity preserves unresolved ties")
        let reports = ["<td>5 teams advance to <a>NorCal Regional Championship</a></td>",
            "<td>2 teams advance to <a>NorCal Regional Championship</a></td>"]
        verify(reports.map { StrategyEventData.publishedAllocation($0)?.slots } == [5, 2]
            && StrategyEventData.publishedAllocation("<p>Allocation pending.</p>") == nil,
            "First-party allocation parser uses the event's published slots and leaves missing data unknown")
        verify(!StrategyDataScope.includes(observed: Date(timeIntervalSince1970: 100),
            cutoff: Date(timeIntervalSince1970: 100), permitCurrent: false), "A feed received at the cutoff is unavailable")

        let profiles = Array(1...8).map { number -> AllianceStrategy.TeamInput in
            .init(team: number, rank: number, remaining: 0,
                skill: .init(mean: Double(33 - number), deviation: 4, margin: 0.4),
                opr: Double(34 - number), matches: 5, events: 1,
                officialPoints: nil, eligible: true, alreadyAdvanced: false)
        }
        var input = AllianceStrategy.Inputs(rules: rules, teams: profiles, us: 1, captains: 2, slots: 4,
            finalRanks: true)
        let unawarded = try AllianceStrategy.simulate(input, trials: 40)
        verify(unawarded.options.allSatisfy { $0.ourAdvancement == nil },
            "Incomplete awards leave qualification odds unavailable")
        input.assumeNoAwards = true
        let simulation = try AllianceStrategy.simulate(input, trials: 40)
        let repeated = try AllianceStrategy.simulate(input, trials: 40)
        verify(simulation.captained == 40 && simulation.typicalTurn == 1
            && simulation.options.allSatisfy { $0.available == 40 && $0.attainable == 40 },
            "Top captain is first and all other participants are available at the first turn")
        verify(simulation.options.map(\.ourAdvancement) == repeated.options.map(\.ourAdvancement),
            "Scenario frequencies are reproducible with the same seed and inputs")
        verify(simulation.options.allSatisfy { $0.bothAdvance == 40 },
            "The two playoff alliances fit inside four available advancement slots in this simulation")
        input = .init(rules: rules, teams: profiles, us: 8, captains: 2, slots: nil, finalRanks: true)
        let last = try AllianceStrategy.simulate(input, trials: 40)
        verify(last.captained == 0 && last.options.allSatisfy { $0.ourAdvancement == nil },
            "Noncaptain has no captain turn and unknown allocation suppresses advancement odds")
        input = .init(rules: rules, teams: profiles, us: 8, captains: 2, slots: 2,
            finalRanks: true, assumeNoAwards: true)
        let hypothetical = try AllianceStrategy.simulate(input, trials: 40)
        verify(hypothetical.options.allSatisfy { $0.ourAdvancement != nil },
            "Each supported pairing receives a conditional chance when slots are known")
        verify(hypothetical.options.contains { $0.usesAlternatePairing && $0.attainable == 0 && $0.theirAdvancement != nil && $0.partnerPoints != nil },
            "What-if advancement odds do not inflate draft attainability")
        let crossed = (1...12).map { number -> AllianceStrategy.TeamInput in
            .init(team: number, rank: number, remaining: 0,
                skill: .init(mean: number == 5 ? 29 : number == 6 ? 27 : 28, deviation: 5, margin: 0.4),
                opr: number == 5 ? 29 : number == 6 ? 27 : 28, matches: 5, events: 1,
                eligible: true, alreadyAdvanced: false)
        }
        var fit: [ScoreLineupPair: AllianceStrategy.PairInput] = [:]
        for a in 1..<12 {
            for b in (a + 1)...12 {
                let details = a == 1 && b == 6 ? (138, 0.9) : a == 1 && b == 5 ? (64, 0.1) : (90, 0.5)
                fit[ScoreLineupPair([a, b])!] = .init(expected: details.0, compatibility: details.1, reliability: 0.5)
            }
        }
        let balanced = try AllianceStrategy.simulate(.init(rules: rules, teams: crossed, us: 1, captains: 4,
            slots: 1, finalRanks: true, assumeNoAwards: true, pairs: fit), trials: 160)
        let strongIndividual = balanced.options.first { $0.id == 5 }?.ourAdvancement
        let strongFit = balanced.options.first { $0.id == 6 }?.ourAdvancement
        verify((strongFit?.lowerBound ?? 0) > (strongIndividual?.upperBound ?? 1),
            "A lower individual rating with better alliance fit can improve conditional advancement")
        let awards = try JSONDecoder().decode(FTCAwards.self, from: Data(#"""
        {"awards":[{"name":"Inspire Award 2nd Place","teamNumber":9614},{"name":"Reach Award","teamNumber":7641,"fullTeamName":"Botics, Inc."},
        {"name":"Design Award","person":"Individual","teamNumber":7641},{"name":"Winning Alliance - Captain","teamNumber":12635},{"teamNumber":1234}]}
        """#.utf8)).awards ?? []
        verify(awards.count == 5 && awards[0].place == 2 && awards[0].judged == .inspire && awards[1].judged == .reach
            && awards[1].teamName == "Botics, Inc." && awards[4].name == "Award"
            && awards[2].judged == nil && awards[3].group == .alliance, "FIRST awards separate people, judged placements and alliances")
        verify([8, 20, 21, 41].map { rules.awardPool(field: $0).count } == [4,9,11,17], "Required Table 6-1 awards by field")
        var provisional = profiles[0]
        provisional.officialPoints = tied[0]
        provisional.awardsFinal = false
        verify(provisional.awardPoints == nil, "Provisional zero points do not lock judging before results")
        var entrants = profiles
        entrants[0].publishedAward = 12
        entrants[1].home = false
        entrants[2].previousInspire = true
        var rng = SelectionRandom(state: 123)
        for _ in 0..<50 {
            let distributed = rules.distributeAwards(teams: entrants, weights: [:], random: &rng)
            verify(distributed[1] == 12 && distributed[2] != 60 && distributed[3] != 60
                && distributed.values.sorted() == [12,12,12,60], "Award exclusivity, published locks and Inspire eligibility")
        }
        var prior = TournamentHistory()
        for day in 1...10 {
            let rows = profiles.map { row in
                AdvancementStanding(team: row.team, qualification: 10,
                    selection: row.rank <= 2 ? 20 : row.rank <= 4 ? 19 : 0,
                    playoff: 0, awards: row.rank == 1 ? 60 : row.rank <= 4 ? 12 : 0)
            }
            let date = String(format: "2026-11-%02d", day)
            prior.events.append(.init(start: date, end: date,
                ranks: Dictionary(uniqueKeysWithValues: profiles.map { ($0.team, $0.rank) }), rows: rows))
        }
        verify(prior.rankSlope(field: 8, rules: rules) != nil && prior.awardWeights(field: 8, rules: rules)?[1] ?? 0 > 1,
            "Chronologically validated repeated recognition and observed rank preferences")
        verify(prior.awardWeights(field: 30, rules: rules) == nil, "Incomparable fields cannot validate the model")
        prior.events = Array(prior.events.prefix(2))
        verify(prior.awardWeights(field: 8, rules: rules) == nil && prior.rankSlope(field: 8, rules: rules) == nil,
            "Insufficient tournament history uses only scenarios")
        print("PASS strategy rules, official San Jose draft and points regression, availability scenarios, and advancement bounds")
    }

    private static func verify(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    private static func event(_ code: String, day: String, type: String = "Qualifier") -> FTCEvent {
        .init(eventId: nil, code: code, name: nil, divisionCode: nil, typeName: type, regionCode: "TESTREGION",
            leagueCode: nil, venue: nil, city: nil, stateprov: nil, country: nil, timezone: "UTC", dateStart: day, dateEnd: day)
    }
}
