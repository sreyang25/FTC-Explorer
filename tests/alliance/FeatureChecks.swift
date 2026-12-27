import Foundation

enum FeatureChecks {
    private typealias Row = DraftFeatures.Row

    // Reconstruct invitations from the published accepted lineups solely to
    // exercise the feed adapter. FIRST's decline log is not in this fixture.
    private static func step(_ index: Int, _ team: Int, _ result: String = "ACCEPTED") -> Row {
        ["index": .number(Double(index)), "team": .number(Double(team)), "result": .text(result)]
    }

    static func run(event: FTCEvent, matches: [FTCMatch], details: FTCScoreDetails?, ranks: [Int],
                    analysis: AllianceSelection, report: AllianceStrategy.Report) async throws {
        let trace = [step(0, 2, "declined"), step(1, 4), step(2, 3)]
        let replay = DraftFeatures.replay(ranked: Array(1...8), captains: 2, selections: trace)
        precondition(replay?.invitations.count == 3 && replay?.invitations.first?.declined == true)
        precondition(replay?.invitations[1].available.contains(2) == false)
        precondition(replay?.invitations[2].available.contains(4) == false && replay?.lineups[1].lead == 2)
        for invalid in [[step(0,2)], [step(0,2), step(1,2)], [step(1,2), step(3,4)],
                        [step(0,4,"unknown"), step(1,5)], [step(0,4), step(1,2,"unavailable"), step(2,3)]] {
            precondition(DraftFeatures.replay(ranked: Array(1...8), captains: 2, selections: invalid) == nil)
        }
        let absent = DraftFeatures.replay(ranked: Array(1...8), captains: 2,
            selections: [step(1,1,"unavailable"), step(2,3), step(3,6)])
        precondition(absent?.lineups.map(\.lead) == [2,4])
        let accepted = [(12635,9614), (18715,20373), (22994,7641), (26713,31579)]
        let log = accepted.enumerated().map { step($0.offset, $0.element.1) }
        let official: [Row] = accepted.enumerated().map { index, pair in
            ["number": .number(Double(index + 1)),
             "captain": .object(["teamNumber": .number(Double(pair.0))]),
             "round1": .object(["teamNumber": .number(Double(pair.1))])]
        }
        let lineups = DraftFeatures.official(official, captains: 4, participants: Set(ranks))
        precondition(lineups?[2] == .init(number: 3, lead: 22994, partner: 7641))
        precondition(lineups?.contains(where: { $0.lead == 38834 }) == false)
        let rows = try ranks.enumerated().map { i, id in
            let data = try JSONSerialization.data(withJSONObject: ["teamNumber": id, "rank": i + 1, "matchesPlayed": 5])
            return try JSONDecoder().decode(FTCRanking.self, from: data)
        }
        func sample(_ games: [FTCMatch], _ feed: [Row], _ breakdown: FTCScoreDetails?) async -> DraftLearning.Sample? {
            await DraftFeatures.sample(event: event, season: 2026, matches: games,
                breakdown: breakdown, rankings: rows, selections: log, alliances: feed)
        }
        guard let complete = await sample(matches, official, details),
              let quals = await sample(matches.filter { $0.level == .qualification }, official, details),
              let sparse = await sample(matches, official, nil) else { fatalError("Expected full San Jose draft") }
        guard let acceptedOnly = await DraftFeatures.sample(event: event, season: 2026, matches: matches,
            breakdown: details, rankings: rows, selections: [], alliances: official) else {
            fatalError("Official final alliances should provide accepted-partner labels without invitation logs")
        }
        precondition(acceptedOnly.labelSource == .acceptedAlliance && acceptedOnly.turns.count == 4)
        let badFeed = await sample(matches, Array(official.prefix(3)), details)
        let partial = await sample(Array(matches.dropFirst()), official, details)
        precondition(badFeed == nil && partial == nil)
        precondition(complete.turns.map(\.options) == quals.turns.map(\.options), "Exclude playoff results")
        precondition(complete.turns.map { $0.options.count } == [19,17,15,13])
        precondition(sparse.turns.allSatisfy { !$0.hasContext })
        precondition(complete.turns[2].options[complete.turns[2].chosen].prefix(2) == [11.0/19,12.0/19],
                     "BettaFish ranked 9th in quals, 8th by OPR")
        let profile = try DraftSchedule(model: analysis, team: 22994, field: Set(ranks))
        guard let ours = report.schedule else { fatalError("Missing schedule") }
        precondition(ours.oprRank == 8 && profile.oprRank == 13 && ours.samples == 5 && profile.samples == 5)
        precondition(abs((ours.partnerOPR ?? 0) - 35.4423) < 0.01 && abs((ours.opponentOPR ?? 0) - 34.1593) < 0.01)
        precondition(abs((profile.partnerOPR ?? 0) - 41.6411) < 0.01 && abs((profile.opponentOPR ?? 0) - 38.4939) < 0.01)
        let opr = DraftFeatures.estimates(analysis.ratings, .opr)
        precondition(abs((opr[7641] ?? 0) - 39.664) < 0.01 && abs((opr[22994] ?? 0) - 24.72) < 0.01)
        let tech = report.options.first { $0.id == 38834 }!
        precondition(tech.paired > 0 && tech.paired == tech.pickedUs && tech.promoted == tech.captained)
        let mateo = report.options.first { $0.id == 22994 }!
        print("San Jose scenario replay · MateoBotics captained", mateo.captained, "invited BettaFish", mateo.offered,
              "· TechFire captained", tech.captained, "invited BettaFish", tech.offered, "of", report.trials)
        precondition(mateo.offered > 0 && report.learned == nil, "Untrained fallback allows actual pairing")
        try await modelIntegration(analysis, ranks: ranks, baseline: report)
        print("PASS selection logs, cross-checks, rating parity, actual captains, learned preferences and schedule context")
    }

    private static func modelIntegration(_ analysis: AllianceSelection, ranks: [Int], baseline: AllianceStrategy.Report) async throws {
        // Controlled training history tests plumbing only, never published.
        let sample = (1...24).map { i -> DraftLearning.Sample in
            let day = String(format: "2026-10-%02d", i)
            // Vary rank independently so rank and OPR are identifiable.
            let turns = (0..<4).map { offset in
                let options = (0..<4).map { j in [Double((j + offset) % 4) / 3, Double(j) / 3] }
                return DraftLearning.Turn(options: options, chosen: 3)
            }
            return .init(code: "SYN\(i)", start: day, end: day, turns: turns)
        }
        guard let model = DraftLearning.train(sample) else { fatalError("Missing controlled fit") }
        let snapshot = PublishedDraftModel(season: 2026, level: "entry", captains: 4, through: model.through,
                                          published: 100, model: model)
        func visible(_ date: String, _ cutoff: Double, _ count: Int = 4) -> Bool {
            snapshot.eligible(season: 2026, level: "entry", captains: count, before: date,
                              cutoff: Date(timeIntervalSince1970: cutoff))
        }
        precondition(visible("2026-10-25", 101) && !visible("2026-10-25", 100))
        precondition(!visible("2026-10-24", 101) && !visible("2026-10-25", 101, 6))
        let teams = ranks.enumerated().map { AllianceStrategy.TeamInput(team: $0.element, rank: $0.offset + 1) }
        let learned = try await AllianceStrategy.prepare(analysis, teams: teams, us: 7641, captains: 4, slots: nil,
            absent: [], finalRanks: true, assumeNoAwards: false, simulateAdvancement: false, declineRate: 0,
            history: .init(draftModel: model))
        precondition(learned.learned?.selected == "OPR", "Controlled OPR-only model should be used")
        precondition(learned.options.map(\.paired) != baseline.options.map(\.paired), "Learned picks must differ from fallback")
        precondition(learned.captained == 0 && learned.options.first { $0.id == 12635 }?.captained == learned.trials,
            "Learned preferences cannot rewrite official captain order")
    }
}
