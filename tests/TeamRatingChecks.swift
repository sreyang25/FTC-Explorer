import Foundation

enum TeamRatingChecks {
    private static let pairings = [
        [1, 2, 3, 4], [1, 3, 2, 4], [1, 4, 2, 3],
        [1, 2, 3, 4], [1, 3, 2, 4], [1, 4, 2, 3]
    ]
    private static let offense = [0, 10, 20, 30, 40]
    private static let auto = [0, 0, 4, 7, 11]
    private static let stations = ["Red1", "Red2", "Blue1", "Blue2"]

    static func run() async throws {
        let matches = try pairings.indices.map { try match($0) }
        let payload = try breakdown(season: 2026)
        try await WorldPercentileChecks.run()
        let all = await EventRatings.worldwideSamples(season: 2026, eventCode: "TEST", matches: matches, breakdown: payload)
        precondition(all[.np] == nil) // Missing fouls cannot be assumed to be zero.
        let awarded = try pairings.indices.map { try match($0, penalties: true) }
        let adjusted = await EventRatings.worldwideSamples(season: 2026, eventCode: "TEST",
                                                            matches: awarded, breakdown: nil)
        for team in 1...4 {
            assertPoints(adjusted[.np]![team]!, Double(offense[team]), teamMatches: 6, allianceScores: 12)
            let profile = await calculate(matches, team: team, breakdown: payload)
            for (metric, estimate) in [(RatingMetric.opr, profile.opr), (.dpr, profile.dpr)] +
                profile.components.map({ (.component($0.key), $0.estimate) }) {
                let sample = all[metric]?[team]
                precondition(sample?.points == estimate.points && (sample?.teamMatches ?? 0) == estimate.teamMatches)
            }
        }
        let baseline = await calculate(matches, schedule: matches, breakdown: payload)
        assertPoints(baseline.opr, 10, teamMatches: 6, allianceScores: 12)
        assertPoints(baseline.dpr, 40, teamMatches: 6, allianceScores: 12)
        assertPoints(component("autoPoints", in: baseline), 3, teamMatches: 6, allianceScores: 12)
        assertPoints(component("autoHivePoints", in: baseline), 0, teamMatches: 6, allianceScores: 12)
        assertPoints(component("teleopGardenPoints", in: baseline), 0, teamMatches: 6, allianceScores: 12)
        precondition(baseline.coverage == .complete && baseline.usableMatches == 6)
        precondition(baseline.components.allSatisfy { $0.key != "endgamePoints" && $0.key != "teleopArtifactPoints" })

        let separateEstimates = await calculate(matches, team: 2, breakdown: payload)
        assertPoints(separateEstimates.opr, 20, teamMatches: 6, allianceScores: 12)
        assertPoints(component("autoPoints", in: separateEstimates), 7, teamMatches: 6, allianceScores: 12)
        assertPoints(component("autoLeavePoints", in: separateEstimates), 3, teamMatches: 6, allianceScores: 12)
        assertPoints(component("autoHivePoints", in: separateEstimates), 4, teamMatches: 6, allianceScores: 12)
        assertPoints(component("teleopPoints", in: separateEstimates), 13, teamMatches: 6, allianceScores: 12)
        assertPoints(component("teleopHivePoints", in: separateEstimates), 8, teamMatches: 6, allianceScores: 12)
        assertPoints(component("teleopParkPoints", in: separateEstimates), 5, teamMatches: 6, allianceScores: 12)

        // Add 12 to one red score. In the overdetermined fit it adds 2 to
        // each red team's OPR and subtracts 1 from each blue team's OPR.
        let noisy = [try match(0, red: 42)] + matches.dropFirst()
        let approximate = await calculate(noisy)
        assertPoints(approximate.opr, 12, teamMatches: 6, allianceScores: 12)
        assertPoints(approximate.dpr, 39, teamMatches: 6, allianceScores: 12)

        let incomplete = try match(0, number: 7, red: NSNull())
        let badScore = try match(0, number: 8, red: -10)
        let duplicateTeam = try match(0, number: 9, lineup: [1, 2, 1, 4])
        let disqualified = try match(0, number: 10, flag: "dq", value: true)
        let noShow = try match(0, number: 11, flag: "noShow", value: true)
        let offField = try match(0, number: 12, flag: "onField", value: false)
        let invalidStation = try match(0, number: 13, station: "Red3")
        let replayRows = try [match(0, number: 14), match(1, number: 14)]
        let playoff = try match(0, number: 1, red: 200, level: "PLAYOFF")
        let rejected = [incomplete, badScore, duplicateTeam, disqualified, noShow, offField, invalidStation]
        let partial = await calculate(matches + rejected + replayRows + [playoff],
                                      schedule: matches + [incomplete], breakdown: payload)
        assertPoints(partial.opr, 10, teamMatches: 6, allianceScores: 12)
        assertPoints(partial.dpr, 40, teamMatches: 6, allianceScores: 12)
        precondition(partial.coverage == .partial && partial.scheduledMatches == 7)

        let pending = await calculate([], schedule: [incomplete], breakdown: payload)
        assertUnavailable(pending.opr, .noData, teamMatches: 0, allianceScores: 0)
        precondition(pending.coverage == .partial && pending.breakdownStatus == .missing)
        let missing = await calculate(matches)
        precondition(missing.components.isEmpty && missing.breakdownStatus == .missing && missing.coverage == .unknown)
        assertPoints(missing.opr, 10, teamMatches: 6, allianceScores: 12)

        let sparse = await calculate(Array(matches.prefix(2)))
        assertUnavailable(sparse.opr, .insufficientSamples, teamMatches: 2, allianceScores: 4)
        let absent = await calculate(matches, team: 99)
        assertUnavailable(absent.dpr, .insufficientSamples, teamMatches: 0, allianceScores: 12)
        let singular = try pairings.indices.map { try match($0, lineup: pairings[0]) }
        let unstable = await calculate(singular)
        assertUnavailable(unstable.opr, .unstableFit, teamMatches: 6, allianceScores: 12)
        let nearSingular = RatingLeastSquares.solve(matrix: [1, 1, 1, 1, 1 + 1e-8, 1 - 1e-8],
                                                    rows: 3, columns: 2, observations: [2, 2, 2],
                                                    targets: 1)
        precondition(nearSingular == nil)

        let incompleteScores = try breakdown(season: 2026, partial: true)
        let componentCoverage = await calculate(matches, team: 2, breakdown: incompleteScores)
        assertPoints(component("autoPoints", in: componentCoverage), 7, teamMatches: 5, allianceScores: 9)
        assertPoints(component("autoHivePoints", in: componentCoverage), 4, teamMatches: 6, allianceScores: 12)
        assertUnavailable(component("teleopFlowerPoints", in: componentCoverage), .noData,
                          teamMatches: 0, allianceScores: 0)
        assertPoints(componentCoverage.opr, 20, teamMatches: 6, allianceScores: 12)

        let historical = await calculate(matches, team: 2, season: 2025, breakdown: try breakdown(season: 2025))
        assertPoints(component("autoPoints", in: historical), 7, teamMatches: 6, allianceScores: 12)
        assertPoints(component("autoArtifactPoints", in: historical), 4, teamMatches: 6, allianceScores: 12)
        assertPoints(component("teleopPoints", in: historical), 13, teamMatches: 6, allianceScores: 12)
        assertPoints(component("teleopArtifactPoints", in: historical), 8, teamMatches: 6, allianceScores: 12)
        precondition(historical.components.allSatisfy { $0.key != "autoHivePoints" })
        let wrongYear = await calculate(matches, season: 2025, breakdown: payload)
        let wrongEvent = await calculate(matches, breakdown: try breakdown(season: 2026, event: "OTHER"))
        precondition(wrongYear.breakdownStatus == .missing && wrongEvent.breakdownStatus == .missing)
        let unsupported = await calculate(matches, season: 2024, breakdown: try breakdown(season: 2024))
        precondition(unsupported.breakdownStatus == .unsupportedSeason && unsupported.components.isEmpty)
        assertPoints(unsupported.opr, 10, teamMatches: 6, allianceScores: 12)
        try await checkDashboard(baseline: baseline, partial: partial, historical: historical)
        print("Team ratings passed: least squares, independent subtotal and category estimates, data validation, season isolation")
    }

    private static func checkDashboard(baseline: EventRatings, partial: EventRatings,
                                       historical: EventRatings) async throws {
        func event(_ code: String, _ date: String?) throws -> FTCEvent {
            var json = ["code": code, "name": "Qualifier " + code]
            json["dateStart"] = date
            return try decode(json)
        }
        func entry(_ event: FTCEvent, _ matches: [FTCMatch], _ ratings: EventRatings?) -> TeamCompetition {
            TeamCompetition(event: event, ranking: nil, matches: matches.compactMap { TeamAppearance($0, team: 1) },
                            resultsFailed: false, rankingsFailed: false, ratings: ratings)
        }

        let large = try (0..<60).map { try match($0 % pairings.count, number: $0 + 1) }
        let fullRatings = await calculate(large, schedule: large)
        let full = try entry(event("LARGE", "2026-11-01"), large.reversed(), fullRatings)
        let sparse = Array(large.prefix(1))
        let few = try entry(event("FEW", "2026-10-01"), sparse, await calculate(sparse, schedule: sparse))
        let unknown = try entry(event("UNKNOWN", nil), [], nil)
        let season = TeamSeason(season: 2026, competitions: [full, unknown, few])
        precondition(season.chronologicalEvents.map(\.event.code) == ["FEW", "LARGE"])
        precondition(season.filtered(eventCode: nil).record.matches.count == 61)
        precondition(season.filtered(eventCode: "LARGE").record.matches.count == 60)
        precondition(season.filtered(eventCode: "FEW").record.matches.count == 1)
        precondition(season.filtered(eventCode: "UNKNOWN").record.average == nil)
        precondition(season.filtered(eventCode: "unlisted").competitions.isEmpty)
        precondition(EventTrendMetric.opr.value(in: few) == nil)
        precondition(EventTrendMetric.average.value(in: few) == 30)
        precondition(EventTrendMetric.average.value(in: unknown) == nil)
        precondition(full.chronologicalMatches.compactMap { $0.match.matchNumber } == Array(1...60))
        precondition(full.chronologicalMatches[0].match.analyticsTitle == "Qualification · Match 1")
        precondition(full.contributors(to: full.chronologicalMatches[0]) == [1, 2])
        assertPoints(fullRatings.allianceOPRs[2]!, 20, teamMatches: 60, allianceScores: 120)
        precondition(fullRatings.breakdownStatus == .missing)
        precondition(fullRatings.opr.support(in: fullRatings).hasPrefix("Reliable"))
        precondition(partial.opr.support(in: partial).hasPrefix("Limited"))
        precondition(few.ratings!.opr.support(in: few.ratings!).hasPrefix("Unavailable"))
        precondition(EventTrendMetric.dpr.value(in: full) == fullRatings.dpr.points)
        precondition(baseline.components.filter(\.isPhaseTotal).map(\.key) == ["autoPoints", "teleopPoints"])
        let old = try entry(event("LARGE", "2025-11-01"), sparse, historical)
        let oldSelection = TeamSeason(season: 2025, competitions: [old]).filtered(eventCode: "LARGE")
        precondition(oldSelection.season == 2025 && oldSelection.record.matches.count == 1)
        precondition(oldSelection.competitions[0].ratings!.components.contains { $0.key == "autoArtifactPoints" })
        print("Dashboard checks passed: season and event scope, chronological matches, sparse trends, partner OPR, coverage")
    }

    private static func calculate(_ matches: [FTCMatch], team: Int = 1, season: Int = 2026,
                                  schedule: [FTCMatch]? = nil, breakdown: FTCScoreDetails? = nil) async -> EventRatings {
        await EventRatings.calculate(team: team, season: season, eventCode: "TEST",
                                     matches: matches, schedule: schedule, breakdown: breakdown)
    }

    private static func match(_ index: Int, number: Int? = nil, red: Any? = nil,
                              lineup: [Int]? = nil, flag: String? = nil, value: Bool = false,
                              station: String? = nil, level: String = "QUALIFICATION", penalties: Bool = false) throws -> FTCMatch {
        let players = lineup ?? pairings[index]
        let teams = players.enumerated().map { offset, team in
            var player: [String: Any] = ["station": offset == 0 ? station ?? stations[offset] : stations[offset],
                                         "teamNumber": team, "onField": true]
            if offset == 0, let flag { player[flag] = value }
            return player
        }
        return try decode([
            "tournamentLevel": level, "series": 0, "matchNumber": number ?? index + 1,
            "scoreRedFoul": penalties ? 5 as Any : NSNull(), "scoreBlueFoul": penalties ? 20 as Any : NSNull(),
            "scoreRedFinal": red ?? players.prefix(2).reduce(penalties ? 20 : 0) { $0 + offense[$1] },
            "scoreBlueFinal": players.suffix(2).reduce(penalties ? 5 : 0) { $0 + offense[$1] }, "teams": teams
        ])
    }

    private static func breakdown(season: Int, event: String = "TEST", partial: Bool = false) throws -> FTCScoreDetails {
        let scores: [[String: Any]] = pairings.enumerated().map { offset, teams in
            let alliances: [[String: Any]] = ["Blue", "Red"].map { side in
                let players = side == "Blue" ? teams.suffix(2) : teams.prefix(2)
                let finalScore = players.reduce(0) { $0 + offense[$1] }
                let autoGamePoints = players.reduce(0) { $0 + auto[$1] }
                let leavePoints = players.count * 3
                let autoTotal = autoGamePoints + leavePoints
                let teleopTotal = finalScore - autoTotal
                let parkPoints = players.count * 5
                let teleopGamePoints = teleopTotal - parkPoints
                var result: [String: Any] = [
                    "alliance": side, "team": 0, "totalPoints": finalScore,
                    "autoPoints": autoTotal, "autoLeavePoints": leavePoints,
                    "autoHivePoints": autoGamePoints, "autoArtifactPoints": autoGamePoints,
                    "teleopPoints": teleopTotal, "teleopHivePoints": teleopGamePoints,
                    "teleopArtifactPoints": teleopGamePoints, "teleopParkPoints": parkPoints,
                    "teleopBasePoints": parkPoints, "teleopGardenPoints": 0, "endgamePoints": parkPoints
                ]
                if partial && side == "Red" {
                    if offset == 0 { result["autoPoints"] = NSNull() }
                    if offset == 1 { result["autoPoints"] = true }
                    if offset == 2 { result["autoPoints"] = -5 }
                }
                return result
            }
            return ["matchLevel": "QUAL", "matchSeries": 0, "matchNumber": offset + 1, "alliances": alliances]
        }
        return try decode(["season": season, "eventCode": event, "level": "qual", "matchScores": scores])
    }

    private static func decode<T: Decodable>(_ json: [String: Any]) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private static func component(_ key: String, in ratings: EventRatings) -> RatingEstimate {
        guard let estimate = ratings.components.first(where: { $0.key == key })?.estimate else {
            preconditionFailure("Missing component \(key)")
        }
        return estimate
    }

    private static func assertPoints(_ estimate: RatingEstimate, _ expected: Double,
                                     teamMatches: Int, allianceScores: Int, line: UInt = #line) {
        guard case .points(let points) = estimate.outcome else {
            preconditionFailure("Expected points at line \(line)")
        }
        precondition(abs(points - expected) < 1e-8 && estimate.teamMatches == teamMatches
                     && estimate.allianceScores == allianceScores, "Wrong estimate at line \(line): \(points)")
    }

    private static func assertUnavailable(_ estimate: RatingEstimate, _ reason: RatingEstimate.Unavailable,
                                          teamMatches: Int, allianceScores: Int, line: UInt = #line) {
        guard case .unavailable(let actual) = estimate.outcome else {
            preconditionFailure("Expected unavailable at line \(line)")
        }
        precondition(actual == reason && estimate.teamMatches == teamMatches
                     && estimate.allianceScores == allianceScores, "Wrong availability at line \(line)")
    }
}
