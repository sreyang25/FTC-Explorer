import Accelerate
import Foundation

nonisolated struct RatingEstimate: Sendable {
    enum Unavailable: Sendable {
        case noData, insufficientSamples, unstableFit
    }

    enum Outcome: Sendable {
        case points(Double)
        case unavailable(Unavailable)
    }

    let outcome: Outcome
    let teamMatches: Int
    let allianceScores: Int
}

nonisolated struct ComponentRating: Sendable {
    let key: String
    let label: String
    let estimate: RatingEstimate
}

nonisolated struct EventRatings: Sendable {
    enum Coverage: Sendable {
        case complete, partial, unknown
    }

    enum BreakdownStatus: Sendable {
        case available, missing, unsupportedSeason
    }

    let opr: RatingEstimate
    let allianceOPRs: [Int: RatingEstimate]
    let dpr: RatingEstimate
    let components: [ComponentRating]
    let breakdownStatus: BreakdownStatus
    let usableMatches: Int
    let scheduledMatches: Int?
    let coverage: Coverage

    @concurrent static func calculate(
        team: Int, season: Int, eventCode: String, matches: [FTCMatch],
        schedule: [FTCMatch]?, breakdown: FTCScoreDetails?
    ) async -> Self {
        evaluate(team: team, season: season, eventCode: eventCode, matches: matches,
                 schedule: schedule, breakdown: breakdown).profile
    }

    @concurrent static func worldwideSamples(season: Int, eventCode: String, matches: [FTCMatch],
                                             breakdown: FTCScoreDetails?) async -> EventRatingSamples {
        evaluate(team: nil, season: season, eventCode: eventCode, matches: matches,
                 schedule: nil, breakdown: breakdown).samples
    }

    private static func evaluate(team: Int?, season: Int, eventCode: String, matches: [FTCMatch],
                                 schedule: [FTCMatch]?, breakdown: FTCScoreDetails?) -> (profile: Self, samples: EventRatingSamples) {
        let qualifications = matches.filter { $0.level == .qualification }
        let results = Dictionary(grouping: qualifications, by: \.matchNumber)
        let played = results.values.compactMap { group in
            group.count == 1 ? PlayedQualification(group[0]) : nil
        }.sorted { $0.number < $1.number }

        let scheduleNumbers = schedule?.filter { $0.level == .qualification }.compactMap(\.matchNumber) ?? []
        let scheduled = Set(scheduleNumbers.filter { $0 > 0 })
        let coverage: Coverage
        if scheduled.isEmpty {
            coverage = played.count < qualifications.count ? .partial : .unknown
        } else {
            coverage = scheduled == Set(played.map(\.number)) && played.count == qualifications.count
                && schedule?.count == scheduled.count ? .complete : .partial
        }

        let fields = componentFields(season: season)
        let scoreRows: [FTCMatchScore]
        if let breakdown, breakdown.season == season, breakdown.level == .qualification,
           breakdown.eventCode.caseInsensitiveCompare(eventCode) == .orderedSame {
            scoreRows = breakdown.matchScores
        } else {
            scoreRows = []
        }
        let scores = Dictionary(grouping: scoreRows, by: \.matchNumber)
        var lineups: [[Int]] = []
        var ownScores: [Double?] = []
        var opponentScores: [Double?] = []
        var nonPenalty: [Double?] = []
        var details: [[String: FTCScoreValue]?] = []
        for game in played {
            let candidates = scores[game.number]?.filter {
                TournamentLevel(firstLabel: $0.matchLevel) == .qualification && ($0.matchSeries ?? 0) == game.series
            } ?? []
            let bySide = Dictionary(grouping: candidates.count == 1 ? candidates[0].alliances ?? [] : []) {
                $0.allianceSide
            }
            for side in Alliance.allCases {
                let alliance = game.alliance(side)
                lineups.append(alliance.teams)
                ownScores.append(alliance.score)
                if team == nil { nonPenalty.append(game.nonPenalty(side)) }
                opponentScores.append(game.alliance(side.opponent).score)
                if let rows = bySide[side], rows.count == 1, rows[0].agreesWith(score: alliance.score) {
                    details.append(rows[0])
                } else {
                    details.append(nil)
                }
            }
        }

        let breakdownStatus: BreakdownStatus
        if fields.isEmpty {
            breakdownStatus = .unsupportedSeason
        } else {
            breakdownStatus = details.contains { $0 != nil } ? .available : .missing
        }
        let availableFields = breakdownStatus == .available ? fields : []
        // Each reported subtotal and scoring category gets its own target column.
        var points = [ownScores, opponentScores] + availableFields.map { field in
            details.map { $0?[field.key]?.scoringPoints }
        }
        var keys: [RatingMetric] = [.opr, .dpr] + availableFields.map { .component($0.key) }
        // The publisher needs a separate target. Profile OPR still uses final points.
        if team == nil {
            points.append(nonPenalty)
            keys.append(.np)
        }
        let (estimates, samples) = fit(team: team, lineups: lineups, points: points, keys: keys)

        let profile = Self(
            opr: estimates[0], allianceOPRs: samples[.opr] ?? [:],
            dpr: estimates[1],
            components: zip(availableFields, estimates.dropFirst(2)).map { field, estimate in
                ComponentRating(key: field.key, label: field.label, estimate: estimate)
            },
            breakdownStatus: breakdownStatus, usableMatches: played.count,
            scheduledMatches: scheduled.isEmpty ? nil : scheduled.count, coverage: coverage
        )
        return (profile, samples)
    }

    // Cutoff-filtered qualification samples supplied in alliance-row order.
    static func selectionSamples(
        season: Int, lineups: [[Int]], own: [Double], opposing: [Double], components: [[String: Int]]
    ) -> EventRatingSamples {
        let fields = componentFields(season: season)
        let keys: [RatingMetric] = [.opr, .dpr] + fields.map { .component($0.key) }
        let points = fields.map { field in components.map { $0[field.key].map(Double.init) } }
        return fit(team: nil, lineups: lineups, points: [own.map(Optional.some), opposing.map(Optional.some)] + points,
                   keys: keys).1
    }

    static func supportsComponents(season: Int) -> Bool {
        !componentFields(season: season).isEmpty
    }

    // A[r,t] is 1 if team t is on the alliance for row r and 0 otherwise.
    // Each target solves min_x ||Ax - y||² with no intercept. OPR uses the
    // alliance final score, DPR uses the opposing final score, and component
    // OPR uses the alliance's reported points for one field.
    // DPR describes opponent scoring associated with a lineup and is not a
    // direct measure of defense. Lower estimates mean fewer opponent points.
    private static func fit(team: Int?, lineups: [[Int]], points: [[Double?]],
                            keys: [RatingMetric]) -> ([RatingEstimate], EventRatingSamples) {
        var allSamples: EventRatingSamples = [:]
        let rows = points.map { scores in scores.indices.filter { scores[$0] != nil } }
        let byCoverage = Dictionary(grouping: points.indices) { rows[$0] }
        var estimates = Array(
            repeating: RatingEstimate(outcome: .unavailable(.noData), teamMatches: 0, allianceScores: 0),
            count: points.count
        )
        for (included, metrics) in byCoverage where !included.isEmpty {
            let samples = included.map { lineups[$0] }
            let teams = Set(samples.flatMap { $0 }).sorted()
            var counts: [Int: Int] = [:]
            for lineup in samples {
                for number in lineup { counts[number, default: 0] += 1 }
            }
            let teamMatches = team.flatMap { counts[$0] } ?? 0
            let teamIndex = team.flatMap { teams.firstIndex(of: $0) }
            var coefficients: [[Double]]?
            if samples.count > teams.count && (team == nil || teamMatches >= 3 || metrics.contains(0)) {
                let matrix = teams.flatMap { number in
                    samples.map { $0.contains(number) ? 1.0 : 0.0 }
                }
                let observations = metrics.flatMap { points[$0].compactMap { $0 } }
                coefficients = RatingLeastSquares.solve(
                    matrix: matrix, rows: samples.count, columns: teams.count,
                    observations: observations, targets: metrics.count
                )
            }
            func estimate(_ index: Int?, appearances: Int, target: Int) -> RatingEstimate {
                let outcome: RatingEstimate.Outcome
                if appearances < 3 || samples.count <= teams.count {
                    outcome = .unavailable(.insufficientSamples)
                } else if let index, let coefficients {
                    outcome = .points(coefficients[target][index])
                } else {
                    outcome = .unavailable(.unstableFit)
                }
                return RatingEstimate(outcome: outcome, teamMatches: appearances, allianceScores: included.count)
            }
            for (target, metric) in metrics.enumerated() {
                estimates[metric] = estimate(teamIndex, appearances: teamMatches, target: target)
                guard team == nil || keys[metric] == .opr else { continue }
                var byTeam: [Int: RatingEstimate] = [:]
                for (index, number) in teams.enumerated() {
                    byTeam[number] = estimate(index, appearances: counts[number, default: 0], target: target)
                }
                allSamples[keys[metric]] = byTeam
            }
        }
        return (estimates, allSamples)
    }

    // Alliance points confirmed in FIRST qualification payloads. Keys are season-specific.
    static func componentFields(season: Int) -> [(key: String, label: String)] {
        let totals = [("autoPoints", "Autonomous total"), ("teleopPoints", "TeleOp total")]
        switch season {
        case 2026: // BIOBUZZ
            return totals + [
                ("autoLeavePoints", "Autonomous leave"), ("autoParkPoints", "Autonomous park"),
                ("autoHivePoints", "Autonomous hive"), ("teleopHivePoints", "TeleOp hive"),
                ("teleopFlowerPoints", "TeleOp flower"), ("teleopGardenPoints", "TeleOp garden"),
                ("teleopParkPoints", "TeleOp park")
            ]
        case 2025: // DECODE
            return totals + [
                ("autoLeavePoints", "Autonomous leave"), ("autoArtifactPoints", "Autonomous artifacts"),
                ("autoPatternPoints", "Autonomous pattern"), ("teleopArtifactPoints", "TeleOp artifacts"),
                ("teleopDepotPoints", "TeleOp depot"), ("teleopPatternPoints", "TeleOp pattern"),
                ("teleopBasePoints", "TeleOp base")
            ]
        default:
            return []
        }
    }
}

nonisolated private struct PlayedQualification {
    let number: Int
    let series: Int
    let red: (score: Double, teams: [Int])
    let blue: (score: Double, teams: [Int])

    private let redFoul: Int?
    private let blueFoul: Int?

    func nonPenalty(_ side: Alliance) -> Double? {
        // FIRST records fouls committed by each side. The other side receives the points.
        let final = alliance(side).score
        guard let awarded = side == .red ? blueFoul : redFoul,
              awarded >= 0, Double(awarded) <= final else { return nil }
        return final - Double(awarded)
    }

    func alliance(_ side: Alliance) -> (score: Double, teams: [Int]) {
        side == .red ? red : blue
    }

    init?(_ match: FTCMatch) {
        guard let number = match.matchNumber, number > 0, (match.series ?? 0) >= 0,
              let red = match.scoreRedFinal, red >= 0, let blue = match.scoreBlueFinal, blue >= 0,
              let teams = match.teams, teams.count == 4 else { return nil }
        var players: [String: Int] = [:]
        for team in teams {
            guard let number = team.teamNumber, number > 0,
                  let station = team.station?.lowercased(),
                  ["red1", "red2", "blue1", "blue2"].contains(station),
                  team.dq != true, team.noShow != true, team.onField != false,
                  players.updateValue(number, forKey: station) == nil else { return nil }
        }
        guard Set(players.values).count == 4,
              let red1 = players["red1"], let red2 = players["red2"],
              let blue1 = players["blue1"], let blue2 = players["blue2"] else { return nil }
        self.number = number
        redFoul = match.scoreRedFoul
        blueFoul = match.scoreBlueFoul
        series = match.series ?? 0
        self.red = (Double(red), [red1, red2])
        self.blue = (Double(blue), [blue1, blue2])
    }
}

nonisolated private extension FTCScoreValue {
    var scoringPoints: Double? {
        guard case .number(let points) = self, points.isFinite,
              points >= 0, points.rounded(.towardZero) == points else { return nil }
        return points
    }
}

private extension Dictionary where Key == String, Value == FTCScoreValue {
    nonisolated var allianceSide: Alliance? {
        guard case .text(let name) = self["alliance"] else { return nil }
        return Alliance(rawValue: name.capitalized)
    }

    nonisolated func agreesWith(score: Double) -> Bool {
        // FIRST identifies alliance totals with team 0. Some feeds omit the marker.
        if let team = self["team"], team.scoringPoints != 0 { return false }
        guard let total = self["totalPoints"] else { return true }
        if case .null = total { return true }
        return total.scoringPoints == score
    }
}

nonisolated enum RatingLeastSquares {
    // LAPACK operates on column-major A and B, overwriting B with the coefficients.
    static func solve(
        matrix: [Double], rows: Int, columns: Int, observations: [Double], targets: Int
    ) -> [[Double]]? {
        var rowCount = Int32(rows)
        var columnCount = Int32(columns)
        var targetCount = Int32(targets)
        var leadingA = rowCount
        var leadingB = rowCount
        var a = matrix
        var b = observations
        var singularValues = Array(repeating: 0.0, count: columns)
        var rank: Int32 = 0
        var info: Int32 = 0
        var tolerance = 1e-6
        var workspaceSize: Int32 = -1
        var recommendedSize = 0.0
        dgelss_(&rowCount, &columnCount, &targetCount, &a, &leadingA, &b, &leadingB,
                &singularValues, &tolerance, &rank, &recommendedSize, &workspaceSize, &info)
        guard info == 0, let size = Int32(exactly: recommendedSize), size > 0 else { return nil }

        workspaceSize = size
        var workspace = Array(repeating: 0.0, count: Int(size))
        dgelss_(&rowCount, &columnCount, &targetCount, &a, &leadingA, &b, &leadingB,
                &singularValues, &tolerance, &rank, &workspace, &workspaceSize, &info)
        guard info == 0, rank == columnCount else { return nil }
        let values = (0..<targets).map { target in
            Array(b[(target * rows)..<(target * rows + columns)])
        }
        return values.allSatisfy { $0.allSatisfy(\.isFinite) } ? values : nil
    }
}
