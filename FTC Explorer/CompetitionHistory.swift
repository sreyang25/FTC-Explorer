import Foundation

extension FTCEvent {
    var title: String { name ?? code }
    var location: String {
        [city, stateprov, country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    func matchesSearch(_ query: String) -> Bool {
        query.isEmpty || [title, code, location, venue ?? "", regionCode ?? ""]
            .contains { $0.localizedStandardContains(query) }
    }

    // FIRST dates are event-local wall times. Parse the date portion without
    // moving the day across time zones for viewers elsewhere.
    private static let dayParser: DateFormatter = {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        return parser
    }()

    var start: Date? { dateStart.flatMap { Self.dayParser.date(from: String($0.prefix(10))) } }
    var dateLabel: String {
        guard let start else { return "Date to be announced" }
        if let dateEnd, let end = Self.dayParser.date(from: String(dateEnd.prefix(10))), end > start {
            return (start..<end).formatted(.interval.day().month(.abbreviated).year())
        }
        return start.formatted(date: .abbreviated, time: .omitted)
    }

    var upcoming: Bool {
        guard let start else { return false }
        var calendar = Calendar(identifier: .gregorian)
        if let timezone, let zone = TimeZone(identifier: timezone) { calendar.timeZone = zone }
        let today = calendar.dateComponents([.year, .month, .day], from: .now)
        guard let date = Calendar(identifier: .gregorian).date(from: today) else { return false }
        return start > date
    }
}

nonisolated enum Alliance: String, CaseIterable, Sendable {
    case red = "Red", blue = "Blue"
    var opponent: Self { self == .red ? .blue : .red }
}

nonisolated extension FTCMatchTeam {
    var side: Alliance? {
        Alliance.allCases.first { station?.lowercased().hasPrefix($0.rawValue.lowercased()) == true }
    }
}

nonisolated extension TournamentLevel {
    init?(firstLabel: String?) {
        switch firstLabel?.uppercased() {
        case "QUALIFICATION", "QUAL": self = .qualification
        case "PLAYOFF", "SEMIFINAL", "FINAL": self = .playoff
        default: return nil
        }
    }
}

nonisolated extension FTCMatch {
    var level: TournamentLevel? { TournamentLevel(firstLabel: tournamentLevel) }

    var title: String {
        if let description, !description.isEmpty { return description }
        let label = tournamentLevel?.capitalized ?? "Match"
        return matchNumber.map { "\(label) \($0)" } ?? label
    }

    var complete: Bool { scoreRedFinal != nil && scoreBlueFinal != nil }
    func score(_ side: Alliance) -> Int? { side == .red ? scoreRedFinal : scoreBlueFinal }
    func members(_ side: Alliance) -> [FTCMatchTeam] {
        (teams ?? []).filter { $0.side == side }.sorted { ($0.station ?? "") < ($1.station ?? "") }
    }

    func numbers(_ side: Alliance, excluding team: Int? = nil) -> String {
        let values = members(side).compactMap(\.teamNumber).filter { $0 > 0 && $0 != team }.map(String.init)
        return values.isEmpty ? "TBD" : values.joined(separator: "  ·  ")
    }

    // Playoff match numbers repeat between series. Never attach ambiguous scores.
    func breakdown(in response: FTCScoreDetails) -> FTCMatchScore? {
        guard let matchNumber, let level, response.level == level else { return nil }
        let candidates = response.matchScores.filter {
            $0.matchNumber == matchNumber && ($0.matchSeries ?? 0) == (series ?? 0)
                && ($0.matchLevel == nil || $0.matchLevel?.uppercased() == tournamentLevel?.uppercased())
        }
        return candidates.count == 1 ? candidates.first : nil
    }
}

struct TeamAppearance: Sendable {
    enum Outcome: String, Sendable { case win = "Win", loss = "Loss", tie = "Tie" }
    let match: FTCMatch
    let side: Alliance
    let points: Int
    let against: Int
    let outcome: Outcome
    let disqualified: Bool

    init?(_ match: FTCMatch, team: Int) {
        guard let entry = match.teams?.first(where: { $0.teamNumber == team }),
              entry.onField != false, entry.noShow != true, let side = entry.side,
              let points = match.score(side), points >= 0, let against = match.score(side.opponent), against >= 0 else { return nil }
        self.match = match
        self.side = side
        self.points = points
        self.against = against
        disqualified = entry.dq == true
        outcome = disqualified || points < against ? .loss : (points == against ? .tie : .win)
    }
}

struct TeamRecord {
    let matches: [TeamAppearance]

    var record: String {
        let wins = matches.filter { $0.outcome == .win }.count
        let losses = matches.filter { $0.outcome == .loss }.count
        return "\(wins)–\(losses)–\(matches.count - wins - losses)"
    }
    var average: Double? {
        matches.isEmpty ? nil : matches.reduce(0.0) { $0 + Double($1.points) } / Double(matches.count)
    }
    var highest: Int? { matches.map(\.points).max() }
}

struct TeamCompetition: Sendable {
    let event: FTCEvent
    let ranking: FTCRanking?
    let matches: [TeamAppearance]
    let resultsFailed: Bool
    let rankingsFailed: Bool
    let ratings: EventRatings?
    var analyticsFailed = false

    var attended: Bool { !matches.isEmpty || (ranking?.matchesPlayed ?? 0) > 0 }
}

struct TeamSeason: Sendable {
    let season: Int
    let competitions: [TeamCompetition]
    var record: TeamRecord { TeamRecord(matches: competitions.flatMap(\.matches)) }
    var partial: Bool { competitions.contains { $0.resultsFailed || $0.rankingsFailed || $0.analyticsFailed } }
}

extension TeamSeason {
    var worldComparisonSeason: Int? {
        let hasRatings = competitions.contains { event in
            guard let ratings = event.ratings else { return false }
            return ratings.allianceOPRs.values.contains { $0.points != nil }
                || ratings.dpr.points != nil || ratings.components.contains { $0.estimate.points != nil }
        }
        return hasRatings ? season : nil
    }

    func filtered(eventCode: String?) -> Self {
        guard let eventCode else { return self }
        return Self(season: season, competitions: competitions.filter { $0.event.code == eventCode })
    }

    var summarySupport: String {
        let count = competitions.reduce(0) { $0 + $1.matches.count }
        let limited = count < 3 || competitions.contains {
            $0.resultsFailed || (!$0.event.upcoming && $0.ratings?.coverage != .complete)
        }
        let status = count == 0 ? "Unavailable" : (limited ? "Limited coverage" : "Reliable observed scores")
        return "\(status) · \(count) matches · \(count) alliance scores"
    }

    var chronologicalEvents: [TeamCompetition] {
        competitions.filter { $0.event.start != nil }.sorted {
            ($0.event.dateStart ?? "", $0.event.code) < ($1.event.dateStart ?? "", $1.event.code)
        }
    }
}

extension RatingEstimate {
    var points: Double? {
        if case .points(let value) = outcome { return value }
        return nil
    }

    var valueLabel: String { points?.formatted(.number.precision(.fractionLength(1))) ?? "Unavailable" }

    func support(in ratings: EventRatings) -> String {
        switch outcome {
        case .unavailable(.noData): return "Unavailable · No usable scores"
        case .unavailable(.insufficientSamples): return "Unavailable · Too few observations"
        case .unavailable(.unstableFit): return "Unavailable · Lineups cannot separate team effects"
        case .points:
            // A coverage label for fits that passed Week 5 numerical checks.
            if ratings.coverage != .complete { return "Limited · Qualification coverage unverified or partial" }
            if allianceScores < ratings.usableMatches * 2 { return "Limited · Missing category scores" }
            if teamMatches == 3 { return "Limited · Minimum team sample" }
            return "Reliable fit · Complete coverage"
        }
    }

    var sampleLabel: String { "\(teamMatches) team matches · \(allianceScores) alliance scores" }
}

extension TeamCompetition {
    var chronologicalMatches: [TeamAppearance] {
        matches.sorted {
            func order(_ game: TeamAppearance) -> (Int, String, Int, Int) {
                (game.match.level == .qualification ? 0 : 1, game.match.actualStartTime ?? game.match.startTime ?? "",
                 game.match.series ?? 0, game.match.matchNumber ?? 0)
            }
            return order($0) < order($1)
        }
    }

    func contributors(to game: TeamAppearance) -> [Int] {
        game.match.members(game.side).filter { $0.onField != false && $0.noShow != true && $0.dq != true }
            .compactMap(\.teamNumber).filter { $0 > 0 }
    }

    var averageSupport: String {
        let count = matches.count
        let status: String
        if count == 0 { status = "Unavailable" }
        else if count < 3 || ratings?.coverage != .complete { status = "Limited coverage" }
        else { status = "Reliable observed average" }
        return "\(status) · \(count) matches · \(count) alliance scores"
    }
}

extension FTCMatch {
    var analyticsTitle: String {
        guard let number = matchNumber else { return title }
        let phase = level == .qualification ? "Qualification" : tournamentLevel?.capitalized ?? "Match"
        if let series, series > 0 { return "\(phase) · Series \(series) · Match \(number)" }
        return "\(phase) · Match \(number)"
    }
}

extension ComponentRating {
    var isPhaseTotal: Bool { key == "autoPoints" || key == "teleopPoints" }
}

extension EventRatings {
    var componentDomain: ClosedRange<Double> {
        let points = components.compactMap { $0.estimate.points }
        return min(0, points.min() ?? 0)...max(1, points.max() ?? 1)
    }
}

enum EventTrendMetric: String, CaseIterable {
    case opr = "OPR", dpr = "DPR", average = "Avg score"

    func estimate(in event: TeamCompetition) -> RatingEstimate? {
        switch self {
        case .opr: event.ratings?.opr
        case .dpr: event.ratings?.dpr
        case .average: nil
        }
    }

    func value(in event: TeamCompetition) -> Double? {
        if self == .average { return TeamRecord(matches: event.matches).average }
        return estimate(in: event)?.points
    }
}
