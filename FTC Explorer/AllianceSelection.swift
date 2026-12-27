import Foundation

nonisolated struct SelectionTeam: Equatable, Identifiable, Sendable {
    let id: Int
    let name: String?
    var title: String { name.map { "\(id) · \($0)" } ?? "Team \(id)" }
}

nonisolated struct AllianceLineup: Equatable, Sendable {
    var count = 2
    private(set) var red: [Int?] = [nil, nil]
    private(set) var blue: [Int?] = [nil, nil]

    mutating func resize(_ count: Int) {
        guard (1...2).contains(count) else { return }
        self.count = count
        red = Array(red.prefix(count)) + Array(repeating: nil, count: max(0, count - red.count))
        blue = Array(blue.prefix(count)) + Array(repeating: nil, count: max(0, count - blue.count))
    }

    mutating func replace(_ side: Alliance, slot: Int, with team: Int?) {
        guard (0..<count).contains(slot) else { return }
        let previous = side == .red ? red[slot] : blue[slot]
        guard previous == team || team.map({ !(red + blue).contains($0) }) ?? true else { return }
        if side == .red { red[slot] = team }
        else { blue[slot] = team }
    }

    var matchup: (red: [Int], blue: [Int])? {
        let r = red.compactMap { $0 }, b = blue.compactMap { $0 }
        return r.count == count && b.count == count ? (r, b) : nil
    }
}

nonisolated struct SelectionTiming: Sendable {
    enum Mode: String, CaseIterable, Sendable {
        case published = "Published results"
        case decision = "Decision cutoff"
    }

    let loadedAt: Date
    let firstPlayoff: Date?
    let eventEnd: Date?

    static func eventSnapshot(_ event: FTCEvent, playoffs: [FTCMatch], loadedAt: Date) -> Self {
        let firstPlayoff = playoffs
            .compactMap { match in
                [match.actualStartTime, match.startTime]
                    .compactMap { PredictorTimestamp.parse($0, timezone: event.timezone) }.min()
            }.min()
        let eventEnd = (event.dateEnd ?? event.dateStart).flatMap { value -> Date? in
            let knownZone = event.timezone.flatMap(TimeZone.init(identifier:))
            // If FIRST omits the zone, use the earliest plausible end of the
            // local date rather than treating an old event as open until now.
            guard let zone = knownZone ?? TimeZone(secondsFromGMT: 14 * 3600),
                  let lastDay = PredictorTimestamp.parse(String(value.prefix(10)) + "T12:00:00",
                    timezone: zone.identifier) else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.dateInterval(of: .day, for: lastDay)?.end
        }
        return Self(loadedAt: loadedAt, firstPlayoff: firstPlayoff, eventEnd: eventEnd)
    }

    var defaultMode: Mode {
        eventEnd.map { $0 <= loadedAt } == true ? .published : .decision
    }

    var decisionLimit: Date {
        [loadedAt, firstPlayoff, eventEnd].compactMap { $0 }.min() ?? loadedAt
    }

    func cutoff(for mode: Mode, decisionTime: Date? = nil, matchStart: Date? = nil) -> Date {
        switch mode {
        case .published: loadedAt
        case .decision: [decisionLimit, decisionTime, matchStart].compactMap { $0 }.min() ?? decisionLimit
        }
    }
}

nonisolated struct SelectionCheckpoint: Sendable {
    let event: String
    let observed: Date
    let games: [PredictorGame]

    static func rows(_ checkpoints: [Self], before cutoff: Date) -> [PredictorGame] {
        Dictionary(grouping: checkpoints.filter { $0.observed < cutoff }, by: \.event)
            .values.flatMap { versions in
                versions.max(by: { $0.observed < $1.observed })?.games ?? []
            }
    }
}

nonisolated struct AllianceSelection: Sendable {
    struct Evidence: Sendable {
        var matches = 0
        var events: Set<String> = []
        var breakdowns = 0
        var scores: [Double] = []
        var teammates: Set<Int> = []

        var average: Double? { scores.isEmpty ? nil : scores.reduce(0, +) / Double(scores.count) }
        var deviation: Double? {
            guard scores.count >= 3, let average else { return nil }
            return sqrt(scores.reduce(0) { $0 + pow($1 - average, 2) } / Double(scores.count - 1))
        }
    }

    struct Coverage: Equatable, Sendable {
        let rating: Double
        let filled, overlap: [String]
    }

    struct Recommendation: Identifiable, Equatable, Sendable {
        let id: Int
        let expected: Int?
        let strength, consistency: Double?
        let auto, teleop: Coverage?
        let confidence: Double
        let sharedMatches: Int
        let pairAdjustment: Double?

        var score: Double? {
            guard let strength else { return nil }
            // Missing coverage makes no adjustment. Limited experience pulls
            // the index toward neutral rather than rewarding small samples.
            let adjustment = 0.45 * (strength - 0.5)
                + 0.225 * ((auto?.rating ?? 0.5) - 0.5)
                + 0.225 * ((teleop?.rating ?? 0.5) - 0.5)
                + 0.10 * ((consistency ?? 0.5) - 0.5)
            return 50 + 100 * confidence * adjustment
        }
    }

    struct Matchup: Equatable, Sendable {
        let scores: PredictorScores
        let probabilities: OutcomeProbabilities?
        let margin, redScores, blueScores: ScoreMarginDistribution?
        let extrapolated: Bool
    }

    let season: Int
    let selectedEvent: String
    let cutoff: Date
    let target: PredictorMatchID?
    let snapshotDate: Date?
    let events: Set<String>
    let matches, breakdownMatches, residualCount: Int
    let evidence: [Int: Evidence]
    let ratings: EventRatingSamples
    private let model: PredictorScores.Model?
    private let games: [PredictorGame]
    private let residuals: [PredictorEngine.ScoreResidual]
    private let pairCounts: [ScoreLineupPair: Int]
    private let residualByTeam: [Int: [Double]]
    private let eventAverage: Double?
    private let pointScale: Double

    @concurrent static func prepare(
        _ checkpoints: [SelectionCheckpoint], season: Int, event: String, cutoff: Date,
        target: PredictorMatchID? = nil, snapshotDate: Date? = nil
    ) async throws -> Self {
        try Self([], season: season, event: event, cutoff: cutoff, target: target,
            snapshotDate: snapshotDate, checkpoints: checkpoints)
    }

    init(_ rows: [PredictorGame], season: Int, event: String, cutoff: Date,
         target: PredictorMatchID? = nil, snapshotDate: Date? = nil,
         checkpoints: [SelectionCheckpoint]? = nil) throws {
        self.season = season
        self.selectedEvent = event.uppercased()
        self.cutoff = cutoff
        self.target = target
        self.snapshotDate = snapshotDate
        func visible(_ before: Date, excluding match: PredictorMatchID?) -> [PredictorGame] {
            let available = checkpoints.map { SelectionCheckpoint.rows($0, before: before) } ?? rows
            let qualifications = available.filter { !$0.playoff && $0.id != target
                && $0.red.count == 2 && $0.blue.count == 2 }
            return PredictorEngine.visibleHistory(qualifications, season: season, cutoff: before, target: match)
        }
        let games = visible(cutoff, excluding: target)
        self.games = games
        matches = games.count
        events = Set(games.map(\.event))
        breakdownMatches = games.filter { !$0.redComponents.isEmpty && !$0.blueComponents.isEmpty }.count
        var evidence: [Int: Evidence] = [:]
        var pairs: [ScoreLineupPair: Int] = [:]
        for game in games {
            for (teams, points, components) in [(game.red, game.redPoints, game.redComponents),
                                               (game.blue, game.bluePoints, game.blueComponents)] {
                if let pair = ScoreLineupPair(teams) { pairs[pair, default: 0] += 1 }
                for team in teams {
                    evidence[team, default: .init()].matches += 1
                    evidence[team, default: .init()].events.insert(game.event)
                    evidence[team, default: .init()].scores.append(Double(points))
                    evidence[team, default: .init()].teammates.formUnion(teams.filter { $0 != team })
                    if !components.isEmpty { evidence[team, default: .init()].breakdowns += 1 }
                }
            }
        }
        self.evidence = evidence
        pairCounts = pairs
        let eventGames = games.filter { $0.event == event.uppercased() }
        ratings = EventRatings.selectionSamples(season: season, lineups: eventGames.flatMap { [$0.red, $0.blue] },
            own: eventGames.flatMap { [Double($0.redPoints), Double($0.bluePoints)] },
            opposing: eventGames.flatMap { [Double($0.bluePoints), Double($0.redPoints)] },
            components: eventGames.flatMap { [$0.redComponents, $0.blueComponents] })
        let reference = eventGames.isEmpty ? games : eventGames
        let scores = reference.flatMap { [Double($0.redPoints), Double($0.bluePoints)] }
        let average = scores.reduce(0, +) / Double(max(1, scores.count))
        eventAverage = scores.isEmpty ? nil : average
        pointScale = max(1, sqrt(scores.reduce(0) { $0 + pow($1 - average, 2) } / Double(max(1, scores.count))))
        try Task.checkCancellation()
        model = games.count >= 8 ? PredictorScores.Model(games, restricted: true) : nil
        let samples = try PredictorEngine.scoreResiduals(games, prior: { game, start in
            visible(start, excluding: game.id)
        }, predict: { earlier, game, _ in
            PredictorScores.Model(earlier, components: false, restricted: true)?
                .forecast(red: game.red, blue: game.blue, components: false)
        })
        residuals = samples
        residualCount = samples.count
        var byTeam: [Int: [Double]] = [:]
        for sample in samples {
            for team in sample.game.red { byTeam[team, default: []].append(abs(sample.red)) }
            for team in sample.game.blue { byTeam[team, default: []].append(abs(sample.blue)) }
        }
        residualByTeam = byTeam
    }

    func ranking(anchor: Int, candidates: [Int]) -> [Recommendation] {
        Set(candidates).filter { $0 != anchor }.map { candidate in
            let own = [anchor, candidate]
            let expected = model?.expected(own, versus: [])
            let strength = expected.flatMap { points in eventAverage.map { average in
                SkillForecast.cdf((Double(points) - average) / pointScale)
            } }
            let minimum = own.map { evidence[$0]?.matches ?? 0 }.min() ?? 0
            let pair = ScoreLineupPair(own)
            return Recommendation(id: candidate, expected: expected, strength: strength,
                consistency: consistency(candidate),
                auto: coverage(own, phase: "auto"), teleop: coverage(own, phase: "teleop"),
                confidence: min(1, Double(minimum) / 8),
                sharedMatches: pair.flatMap { pairCounts[$0] } ?? 0,
                pairAdjustment: model?.headline.pairAdjustment(own))
        }.sorted {
            let left = $0.score ?? -.infinity, right = $1.score ?? -.infinity
            return left == right ? $0.id < $1.id : left > right
        }
    }

    func matchup(red: [Int], blue: [Int]) -> Matchup? {
        let request = PredictionRequest(season: season, red: red, blue: blue, cutoff: cutoff)
        guard request.balanced, let model, let scores = model.forecast(red: red, blue: blue) else { return nil }
        let extrapolated = red.count == 1
        let r = red.sorted(), b = blue.sorted()
        let margin = extrapolated ? nil : ScoreMarginDistribution(expected: Double(scores.margin),
            errors: residuals.map { $0.margin(red: r, blue: b) })
        let results = games.filter { $0.result != nil }
        let supported = (red + blue).allSatisfy { team in
            results.lazy.filter { $0.red.contains(team) || $0.blue.contains(team) }.prefix(3).count == 3
        }
        let skills = supported ? PredictorSkill.forecast(results, red: r, blue: b,
            at: cutoff.timeIntervalSince1970, model: PredictorEngine.provisionalModel) : nil
        return Matchup(scores: scores, probabilities: skills?.outcomes,
            margin: margin, redScores: extrapolated ? nil : scoreDistribution(scores.red),
            blueScores: extrapolated ? nil : scoreDistribution(scores.blue),
            extrapolated: extrapolated)
    }

    private func consistency(_ team: Int) -> Double? {
        guard residuals.count >= ScoreMarginDistribution.minimumSampleCount,
              let teamErrors = residualByTeam[team], teamErrors.count >= 5 else { return nil }
        let pooled = residuals.flatMap { [abs($0.red), abs($0.blue)] }
        let baseline = pooled.reduce(0, +) / Double(pooled.count)
        let average = teamErrors.reduce(0, +) / Double(teamErrors.count)
        return SkillForecast.cdf((baseline - average) / max(1, baseline))
    }

    func strategySkill(_ team: Int) -> SkillForecast? {
        let results = games.filter { $0.result != nil }
        guard results.lazy.filter({ $0.red.contains(team) || $0.blue.contains(team) }).prefix(3).count == 3 else {
            return nil
        }
        // The classic model can report a single team's performance distribution
        // by comparing it with an empty lineup.
        return PredictorSkill.forecast(results, red: [team], blue: [],
            at: cutoff.timeIntervalSince1970, model: PredictorEngine.provisionalModel)
    }

    func eventQualificationGames(_ event: String) -> [PredictorGame] {
        games.filter { $0.event == event.uppercased() }
    }

    func neutralPhases(_ teams: [Int]) -> [(String, Int?)] {
        guard let model, let total = model.expected(teams, versus: []) else { return [] }
        return model.breakdown(teams, versus: [], total: total).filter {
            $0.0 == "Autonomous total" || $0.0 == "TeleOp total"
        }.map { ($0.0, $0.1) }
    }

    func neutralRange(_ points: Int) -> ClosedRange<Int>? { scoreDistribution(points)?.central80 }

    private func scoreDistribution(_ points: Int) -> ScoreMarginDistribution? {
        guard residuals.count >= ScoreMarginDistribution.minimumSampleCount else { return nil }
        return ScoreMarginDistribution(expected: Double(points),
            errors: residuals.flatMap { [$0.red, $0.blue] }, floor: 0)
    }

    private func coverage(_ own: [Int], phase: String) -> Coverage? {
        guard let fields = model?.fields.filter({ $0.key.hasPrefix(phase) && $0.key != phase + "Points" }),
            fields.count >= 2 else { return nil }
        let supported = fields.compactMap { field -> (String, Double, Double, Double)? in
            guard let fit = field.model, fit.supports(own, []), fit.mean > 0 else { return nil }
            let baseline = fit.mean / 2
            return (field.label, baseline,
                    max(0, baseline + fit.effects[own[0], default: 0]),
                    max(0, baseline + fit.effects[own[1], default: 0]))
        }
        return Self.categoryCoverage(supported)
    }

    static func categoryCoverage(_ rows: [(label: String, baseline: Double, a: Double, b: Double)]) -> Coverage? {
        guard rows.count >= 2 else { return nil }
        let totals = rows.reduce((0.0, 0.0, 0.0)) { ($0.0 + $1.baseline, $0.1 + $1.a, $0.2 + $1.b) }
        guard min(totals.0, totals.1, totals.2) > 0 else { return nil }
        var complement = 0.0, overlap = 0.0
        var filled: [String] = [], shared: [String] = []
        for row in rows {
            let baseline = row.baseline / totals.0
            let a = row.a / totals.1 - baseline, b = row.b / totals.2 - baseline
            if a * b < 0 {
                let offset = min(abs(a), abs(b))
                complement += offset
                if offset >= 0.05 { filled.append(row.label) }
            } else if a > 0 && b > 0 {
                let duplicate = min(a, b)
                overlap += duplicate
                if duplicate >= 0.05 { shared.append(row.label) }
            }
        }
        return Coverage(rating: 0.5 + (complement - overlap) / 2, filled: filled, overlap: shared)
    }
}
