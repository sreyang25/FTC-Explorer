import Foundation

private func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

private let decision = date(20_000)

private func schedule(
    teamCount: Int = 8, count: Int = 96, event: String = "TEST", season: Int = 2025, pairBonus: Int = 18
) -> [PredictorGame] {
    var random: UInt64 = 917
    func draw(_ upper: Int) -> Int {
        random = random &* 2862933555777941757 &+ 3037000493
        return Int((random >> 32) % UInt64(upper))
    }
    func components(_ alliance: [Int], index: Int) -> [String: Int] {
        func a(_ team: Int) -> Int { [1: 18, 2: 19, 3: 1][team] ?? 8 + team % 3 }
        func b(_ team: Int) -> Int { [1: 1, 2: 1, 3: 18][team] ?? 8 + team % 3 }
        let artifacts = alliance.map(a).reduce(0, +)
        let patterns = alliance.map(b).reduce(0, +)
        let leave = index % 3
        let bonus = Set(alliance) == [1, 3] ? pairBonus : 0
        return ["autoPoints": artifacts + patterns + leave,
                "autoArtifactPoints": artifacts, "autoPatternPoints": patterns, "autoLeavePoints": leave,
                "teleopPoints": artifacts + patterns + bonus,
                "teleopArtifactPoints": artifacts, "teleopPatternPoints": patterns, "teleopBasePoints": bonus]
    }
    return (1...count).map { index in
        var teams = Array(1...teamCount)
        for i in 0..<4 { teams.swapAt(i, i + draw(teams.count - i)) }
        let red = Array(teams.prefix(2)), blue = Array(teams[2..<4])
        let r = components(red, index: index), b = components(blue, index: index)
        let redPoints = r["autoPoints"]! + r["teleopPoints"]! + index % 5
        let bluePoints = b["autoPoints"]! + b["teleopPoints"]! + (index + 2) % 5
        let start = index * 100
        return PredictorGame(id: .init(season: season, event: event, level: .qualification, series: 0, number: index),
            eventName: event, timing: .init(start: date(start), completed: date(start + 10),
                posted: date(start + 15), modified: date(start + 16), observed: date(start + 20)),
            players: zip(teams, ["red1", "red2", "blue1", "blue2"]).map { .init(team: $0.0, station: $0.1) },
            redPoints: redPoints, bluePoints: bluePoints, result: (redPoints - bluePoints).signum(),
            redFoulsAwarded: index % 5, blueFoulsAwarded: (index + 2) % 5,
            breakdown: nil, breakdownObserved: date(start + 25), redComponents: r, blueComponents: b)
    }
}

@main
struct AllianceChecks {
    static func main() async throws {
        let rows = schedule()
        let analysis = try AllianceSelection(rows, season: 2025, event: "TEST", cutoff: decision)
        let candidates = [1, 2, 3, 3, 90]
        let ranking = analysis.ranking(anchor: 1, candidates: candidates)
        check(ranking.map(\.id) == [3, 2, 90], "Complementary partner should outrank overlapping scoring and zero data")
        check(ranking.last?.score == nil && ranking.last?.expected == nil, "Zero-match team remains visible and unrated")
        check(ranking[0].pairAdjustment.map { $0 > 0 } == true, "Repeated pair overperformance contributes to scores")
        check(ranking[0].auto?.filled.isEmpty == false && ranking[1].auto?.overlap.isEmpty == false,
            "Compatibility must distinguish opposing strengths from shared categories")
        check(analysis.evidence[1]?.events.count == 1 && analysis.evidence[1]?.average != nil
            && analysis.evidence[1]?.deviation != nil && analysis.evidence[90] == nil, "Measured coverage and variation")
        check(analysis.ratings[.opr]?[1] != nil && analysis.ratings[.dpr]?[1] != nil, "Shared event rating fit")
        let index = AllianceSelection.Recommendation(id: 99, expected: 80, strength: 1, consistency: nil,
            auto: .init(rating: 1, filled: [], overlap: []), teleop: nil,
            confidence: 0.5, sharedMatches: 0, pairAdjustment: nil)
        check(abs((index.score ?? 0) - 66.875) < 1e-12, "Scoring weights, evidence shrinkage and neutral missing terms")
        let broad = AllianceSelection.categoryCoverage([("A", 5, 9, 1), ("B", 5, 1, 9)])
        let overlap = AllianceSelection.categoryCoverage([("A", 5, 9, 9), ("B", 5, 1, 1)])
        check(broad?.filled == ["A", "B"] && broad?.rating == 0.9, "Complementary coverage")
        check(overlap?.overlap == ["A"] && overlap?.rating == 0.3, "Overlapping coverage")
        check(AllianceSelection.categoryCoverage([("only", 10, 5, 5)]) == nil, "One category cannot establish complementarity")

        let forecast = try require(analysis.matchup(red: [1, 3], blue: [4, 5]), "Matchup forecast")
        let reverse = try require(analysis.matchup(red: [5, 4], blue: [3, 1]), "Reversed forecast")
        check(forecast.scores.red == reverse.scores.blue && forecast.scores.blue == reverse.scores.red, "Side symmetry")
        let chance = try require(forecast.probabilities, "TrueSkill outcomes")
        check(abs(chance.values.reduce(0, +) - 1) < 1e-10 && chance.percentages.reduce(0, +) == 100, "Normalized outcomes")
        check(abs(chance.values[2] - (reverse.probabilities?.values[0] ?? -1)) < 1e-10, "Reversed win probability")
        check(forecast.margin != nil && forecast.redScores != nil && forecast.blueScores != nil, "Pre-match residual distributions")
        check(forecast.redScores?.masses.keys.min().map { $0 >= 0 } == true, "Nonnegative score bins")
        let autonomous = forecast.scores.components.first { $0.name == "Autonomous total" }?.red
        let autoChildren = forecast.scores.components.filter { $0.nested && $0.name.hasPrefix("Autonomous") }
        check(autonomous == autoChildren.compactMap(\.red).reduce(0, +), "Category children partition the phase subtotal")
        check(forecast.scores.red == forecast.scores.components.filter { !$0.nested }.compactMap(\.red).reduce(0, +),
            "Subtotals and categories cannot be counted twice")

        var lineup = AllianceLineup()
        lineup.replace(.red, slot: 0, with: 1)
        lineup.replace(.red, slot: 1, with: 3)
        lineup.replace(.blue, slot: 0, with: 4)
        lineup.replace(.blue, slot: 1, with: 5)
        check(lineup.matchup?.red == [1, 3], "2v2 slots")
        lineup.replace(.red, slot: 1, with: 4)
        check(lineup.matchup?.red == [1, 3], "Cannot select an opposing team twice")
        lineup.replace(.red, slot: 1, with: 2)
        let replaced = try require(lineup.matchup, "Replacement retains full lineup")
        check(analysis.matchup(red: replaced.red, blue: replaced.blue)?.scores != forecast.scores,
            "Replacement recalculates score")
        lineup.resize(1)
        let solo = try require(lineup.matchup, "1v1 slots")
        let experiment = try require(analysis.matchup(red: solo.red, blue: solo.blue), "1v1 extrapolation")
        check(experiment.extrapolated && experiment.margin == nil && experiment.redScores == nil,
            "1v1 does not use the 2v2 error distribution")
        check(analysis.matchup(red: [1], blue: [4, 5]) == nil
            && analysis.matchup(red: [1, 3], blue: [3, 4]) == nil
            && analysis.matchup(red: [1, 3], blue: [4, 90]) == nil, "Invalid and unseen lineups are unsupported")

        let missing = rows.map { original -> PredictorGame in
            var row = original
            row.breakdownObserved = decision
            return row
        }
        let noPairBonus = try AllianceSelection(schedule(pairBonus: 0), season: 2025, event: "TEST", cutoff: decision)
        guard case .points(let overlappingOPR) = noPairBonus.ratings[.opr]?[2]?.outcome,
              case .points(let complementaryOPR) = noPairBonus.ratings[.opr]?[3]?.outcome else {
            throw NSError(domain: "OPR estimates for the compatibility fixture", code: 1)
        }
        check(overlappingOPR > complementaryOPR && noPairBonus.ranking(anchor: 1, candidates: [2, 3]).first?.id == 3,
            "A lower-OPR candidate can outrank a higher-OPR candidate on complementary category coverage")
        let noDetails = try AllianceSelection(missing, season: 2025, event: "TEST", cutoff: decision)
        let noDetailsItem = noDetails.ranking(anchor: 1, candidates: [3])[0]
        check(noDetailsItem.score != nil && noDetailsItem.auto == nil && noDetailsItem.teleop == nil,
            "Missing details use neutral coverage without inventing compatibility")
        check(noDetails.matchup(red: [1, 3], blue: [4, 5])?.scores.components
            .first { $0.name == "Autonomous total" }?.red == nil, "Missing components remain unavailable")
        let resultAuto = missing.map { original -> PredictorGame in
            var row = original
            row.redAuto = original.redComponents["autoPoints"]
            row.blueAuto = original.blueComponents["autoPoints"]
            return row
        }
        let autoOnly = try AllianceSelection(resultAuto, season: 2025, event: "TEST", cutoff: decision)
        let estimates = autoOnly.matchup(red: [1, 3], blue: [4, 5])?.scores.components
        check(estimates?.first { $0.name == "Autonomous total" }?.red != nil
            && estimates?.first { $0.name == "TeleOp total" }?.red == nil
            && autoOnly.ranking(anchor: 1, candidates: [3])[0].auto == nil,
            "Official result autonomous totals support phase estimates without inventing category compatibility")
        let small = try AllianceSelection(Array(rows.prefix(4)), season: 2025, event: "TEST", cutoff: decision)
        check(small.matchup(red: [1, 3], blue: [4, 5]) == nil
            && small.ranking(anchor: 1, candidates: [3])[0].score == nil, "Insufficient history")
        let another = schedule(teamCount: 26, count: 128, event: "PRIOR")
        let larger = try AllianceSelection(rows + another, season: 2025, event: "TEST", cutoff: decision)
        check(larger.ranking(anchor: 1, candidates: Array(1...26)).count == 25
            && larger.evidence[1]?.events == ["TEST", "PRIOR"], "Larger field, unique teams and multi-event evidence")

        var changed = rows[0]
        changed.redPoints += 1000
        changed.timing.observed = decision
        let unrelated = schedule(event: "OTHER", season: 2024)
        let stable = try AllianceSelection(rows.reversed() + [changed] + unrelated, season: 2025, event: "TEST", cutoff: decision)
        check(stable.ranking(anchor: 1, candidates: candidates.reversed() + [91]).filter { $0.id != 91 } == ranking,
            "Input order, future edits, unrelated seasons and zero-data teams cannot change existing scores")
        check(stable.matchup(red: [1, 3], blue: [4, 5]) == forecast,
            "Future edits cannot change any scores, probabilities or distributions")
        let target = rows[0]
        let excluded = try AllianceSelection(rows, season: 2025, event: "TEST", cutoff: decision, target: target.id)
        let removed = try AllianceSelection(Array(rows.dropFirst()), season: 2025, event: "TEST", cutoff: decision)
        check(excluded.matches == rows.count - 1 && excluded.matchup(red: [1, 3], blue: [4, 5])
            == removed.matchup(red: [1, 3], blue: [4, 5]), "Target match always excluded")

        let checkpoints = [
            SelectionCheckpoint(event: "TEST", observed: date(6500), games: Array(rows.prefix(64))),
            SelectionCheckpoint(event: "TEST", observed: date(9900), games: rows),
            SelectionCheckpoint(event: "TEST", observed: date(20_100), games: [])
        ]
        let asOf = try AllianceSelection([], season: 2025, event: "TEST", cutoff: date(8000), checkpoints: checkpoints)
        check(asOf.matches == 64, "Use only checkpoints observed before the decision")
        let corrected = try AllianceSelection([], season: 2025, event: "TEST", cutoff: date(20_200), checkpoints: checkpoints)
        check(corrected.matches == 0, "A newer feed can withdraw results without rewriting a prior view")
        let archived = try AllianceSelection([], season: 2025, event: "TEST", cutoff: decision, checkpoints: checkpoints)
        check(archived.matches == 96 && archived.residualCount >= 12, "Earlier snapshots enable real pre-match residuals")
        print("PASS alliance ranking, score weights, coverage, sparsity, 1v1/2v2, simulations, replacement, uncertainty, stability and cutoff checks")
        try await fixture()
        try StrategyChecks.run()
        try LearningChecks.run()
        try AcceptedDraftChecks.run()
        try PublicationChecks.run()
        try OutreachChecks.run()
        try await OutreachChecks.learning(Array(rows.prefix(24)))
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else {
            throw NSError(domain: message, code: 1)
        }
        return value
    }

    private struct SavedEvent: Decodable {
        let event: FTCEvent
        let season: Int
        let matches: [FTCMatch]
        let details: [FTCScoreDetails]
    }

    private static func fixture() async throws {
        let path = CommandLine.arguments[1]
        let savedEvents = try JSONDecoder().decode([SavedEvent].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let saved = try require(savedEvents.first { $0.season == 2026 && !$0.details.isEmpty }, "Saved FIRST event")
        let playoffs = saved.matches.filter { $0.level == .playoff }
        let receipt = try require(PredictorTimestamp.parse("2026-12-26T19:35:00Z", timezone: nil),
            "Post-event fixture observation time")
        let observed = receipt.addingTimeInterval(-1)
        let timing = SelectionTiming.eventSnapshot(saved.event, playoffs: playoffs, loadedAt: receipt)
        check(timing.defaultMode == .published, "A completed event defaults to published results")
        let playoffStart = try require(timing.firstPlayoff, "Official playoff start")
        let during = SelectionTiming.eventSnapshot(saved.event, playoffs: playoffs,
            loadedAt: playoffStart.addingTimeInterval(60))
        check(during.defaultMode == .decision && during.cutoff(for: .decision) == playoffStart,
            "Same-day selection keeps the pre-playoff cutoff")
        let hypothetical = playoffStart.addingTimeInterval(-3600)
        check(timing.cutoff(for: .decision, decisionTime: hypothetical, matchStart: playoffStart) == hypothetical
            && timing.cutoff(for: .published, decisionTime: hypothetical, matchStart: playoffStart) == receipt,
            "Earlier match and decision times apply only to historical analysis")

        let collection = PredictorCollection.collect(season: saved.season, event: saved.event, matches: saved.matches,
            observed: observed, details: saved.details.map { ($0, observed) })
        let checkpoints = [SelectionCheckpoint(event: saved.event.code, observed: observed, games: collection.games)]
        let before = try AllianceSelection([], season: saved.season, event: saved.event.code,
            cutoff: timing.cutoff(for: .decision), checkpoints: checkpoints)
        let after = try AllianceSelection([], season: saved.season, event: saved.event.code,
            cutoff: timing.cutoff(for: timing.defaultMode), checkpoints: checkpoints)
        check(before.matches == 0 && before.events.isEmpty,
            "Freshly fetched FIRST responses cannot backfill a historical decision")
        check((after.evidence[7641]?.matches ?? 0) > 0 && after.evidence[7641]?.events == [saved.event.code],
            "MSET BettaFish has qualification history in the default completed-event view")
        check(after.matches > 20 && after.breakdownMatches > 0, "Valid official qualifications and joined score breakdowns")
        let game = try require(collection.games.first { !$0.playoff && Set($0.red + $0.blue).allSatisfy {
            (after.evidence[$0]?.teammates.count ?? 0) >= 2 && (after.evidence[$0]?.matches ?? 0) >= 3
        } }, "Fixture with a supported lineup")
        check(after.matchup(red: game.red, blue: game.blue) != nil && after.residualCount == 0,
            "An official payload supports a contemporary estimate but supplies no recorded pre-match errors")
        let ranks = [12635, 9614, 18715, 22994, 26713, 38834, 19896, 31579, 7641, 31785,
                     26121, 25690, 18340, 30450, 20373, 16481, 24409, 31902, 36417, 27479]
        let teams = ranks.enumerated().map { AllianceStrategy.TeamInput(team: $0.element, rank: $0.offset + 1, eligible: true) }
        let report = try await AllianceStrategy.prepare(after, teams: teams, us: 7641, captains: 4, slots: 5, absent: [],
            finalRanks: true, assumeNoAwards: false, simulateAdvancement: true, declineRate: 0)
        let hyperion = try require(report.options.first { $0.id == 9614 }, "San Jose second seed")
        let most = try require(report.options.max { $0.paired < $1.paired }, "Most frequent ordinary pick")
        print("San Jose draft scenarios: Hyperion", hyperion.paired, "leading partner", most.id, most.paired,
              "unpaired", report.unpaired, "of", report.trials)
        check(hyperion.paired < most.paired && hyperion.attainable < most.attainable,
            "Early invitations reduce Hyperion availability without supplying the actual picks")
        check(report.options.reduce(report.unpaired) { $0 + $1.paired } == report.trials,
            "Ordinary pairing outcomes include unpaired trials exactly once")
        check(most.details.sensitivityCount[12] != nil && most.details.totals.count == most.paired,
            "Reach Award sensitivity and point breakdown use supported trials")
        try await FeatureChecks.run(event: saved.event, matches: saved.matches,
            details: saved.details.first { $0.level == .qualification }, ranks: ranks, analysis: after, report: report)
        print("PASS completed-event default and strict cutoff using saved San Jose #1 QT qualifications")
    }
}
