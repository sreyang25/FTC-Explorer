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

enum Alliance: String, CaseIterable {
    case red = "Red", blue = "Blue"
    var opponent: Self { self == .red ? .blue : .red }
}

extension FTCMatchTeam {
    var side: Alliance? {
        Alliance.allCases.first { station?.lowercased().hasPrefix($0.rawValue.lowercased()) == true }
    }
}

extension FTCMatch {
    var level: TournamentLevel? {
        switch tournamentLevel?.uppercased() {
        case "QUALIFICATION", "QUAL": .qualification
        case "PLAYOFF", "SEMIFINAL", "FINAL": .playoff
        default: nil
        }
    }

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

struct TeamAppearance {
    enum Outcome: String { case win = "Win", loss = "Loss", tie = "Tie" }
    let match: FTCMatch
    let side: Alliance
    let points: Int
    let against: Int
    let outcome: Outcome
    let disqualified: Bool

    init?(_ match: FTCMatch, team: Int) {
        guard let entry = match.teams?.first(where: { $0.teamNumber == team }),
              entry.onField != false, entry.noShow != true, let side = entry.side,
              let points = match.score(side), let against = match.score(side.opponent) else { return nil }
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
        matches.isEmpty ? nil : Double(matches.reduce(0) { $0 + $1.points }) / Double(matches.count)
    }
    var highest: Int? { matches.map(\.points).max() }
}

struct TeamCompetition {
    let event: FTCEvent
    let ranking: FTCRanking?
    let matches: [TeamAppearance]
    let resultsFailed: Bool
    let rankingsFailed: Bool

    var attended: Bool { !matches.isEmpty || (ranking?.matchesPlayed ?? 0) > 0 }
}

struct TeamSeason {
    let season: Int
    let competitions: [TeamCompetition]
    var record: TeamRecord { TeamRecord(matches: competitions.flatMap(\.matches)) }
    var partial: Bool { competitions.contains { $0.resultsFailed || $0.rankingsFailed } }
}
