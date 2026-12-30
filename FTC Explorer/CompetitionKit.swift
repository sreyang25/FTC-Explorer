import Foundation

nonisolated extension FTCMatch {
    var matchKey: String { "\(level?.rawValue ?? "?")/\(series ?? 0)/\(matchNumber ?? 0)" }
    var shortTitle: String {
        level == .qualification ? "Q\(matchNumber ?? 0)" : "P\(series ?? 0)·\(matchNumber ?? 0)"
    }
    var roster: [Int] { (teams ?? []).compactMap(\.teamNumber).filter { $0 > 0 } }
    func sideOf(_ team: Int) -> Alliance? { teams?.first { $0.teamNumber == team }?.side }
    func partners(_ team: Int) -> [Int] {
        guard let side = sideOf(team) else { return [] }
        return members(side).compactMap(\.teamNumber).filter { $0 != team }
    }
    func margin(_ team: Int) -> Int? {
        guard let side = sideOf(team), let own = score(side), let other = score(side.opponent),
            forfeit != true, blueForfeit != true, redForfeit != true,
            teams?.contains(where: { $0.dq == true || $0.noShow == true || $0.onField == false }) == false
        else { return nil }
        return own - other
    }
}

nonisolated struct MatchBrief: Codable {
    let red, blue: Int?
    let odds: [Int]?
    let matches: Int
    let at: Date
    let lineup: [Int]
    static func lineup(_ match: FTCMatch) -> [Int] {
        Alliance.allCases.flatMap { match.members($0).compactMap(\.teamNumber).sorted() }
    }
}

nonisolated struct EventSnapshot: Codable, Identifiable {
    let event: FTCEvent
    let season: Int
    var id: String { "\(season)/\(event.code.uppercased())" }
    var updated = Date.now
    var games: [FTCMatch] = []
    var ranks: [FTCRanking] = []
    var scoreFeeds: [String: FTCScoreDetails]?
    var autoRatings: [Int: Double]?
    var offense: [Int: Double]?
    var allocation: Int?
    var outlooks: [Int: EventOutlook]?
    var teamStrength: [Int: Double]?
    var roster: [Int] = []
    var fixtures: [FTCMatch] = []
    var playoffs: [FTCMatch] = []
    var results: [FTCMatch] = []
    var briefs: [String: MatchBrief] = [:]
    var selected: [Int] = []
    var fits: [Int: [Int: Double]] = [:]
    var issues: [String] = []
    var times: [String: Date] = [:]
    var field: [Int] { Set(roster + games.flatMap(\.roster) + ranks.compactMap(\.teamNumber)).sorted() }
    var remaining: [FTCMatch] { games.filter { !$0.complete } }
    func ours(_ team: Int) -> [FTCMatch] { games.filter { $0.roster.contains(team) } }
    func next(_ team: Int) -> FTCMatch? { ours(team).first { !$0.complete } }
    func brief(_ game: FTCMatch) -> MatchBrief? {
        guard let item = briefs[game.matchKey], item.lineup == MatchBrief.lineup(game) else { return nil }
        return item
    }

    mutating func reconcile() {
        var byID = [String: FTCMatch]()
        for game in fixtures + playoffs + results where game.level != nil && (game.matchNumber ?? 0) > 0 {
            if byID[game.matchKey]?.complete != true || game.complete { byID[game.matchKey] = game }
        }
        games = byID.values.sorted {
            if $0.level != $1.level { return $0.level == .qualification }
            if $0.level == .playoff {
                let a = $0.startTime ?? $0.actualStartTime ?? "~"
                let b = $1.startTime ?? $1.actualStartTime ?? "~"
                if a != b { return a < b }
            }
            return ($0.series ?? 0, $0.matchNumber ?? 0) < ($1.series ?? 0, $1.matchNumber ?? 0)
        }
        briefs = briefs.filter { key, value in
            guard let game = byID[key] else { return false }
            return value.lineup == MatchBrief.lineup(game)
        }
    }

    func assignments(
        team: Int, known: Set<Int>, scouts: Int, buffer: Int = 2,
        picks: Set<Int> = []
    ) -> [ScoutAssignment] {
        let queue = remaining
        let ours = queue.indices.filter { queue[$0].roster.contains(team) }
        let reservedTimes = Set(ours.compactMap { queue[$0].startTime })
        let slots = queue.indices.filter { index in
            !reservedTimes.contains(queue[index].startTime ?? "")
                && !ours.contains { (index...index + buffer).contains($0) } && !queue[index].roster.isEmpty
        }
        struct Need { let robot, deadline, priority: Int }
        var needs = [Need]()
        for index in ours {
            let match = queue[index]
            for robot in match.roster where robot != team && !known.contains(robot) {
                needs.append(
                    Need(robot: robot, deadline: index, priority: match.partners(team).contains(robot) ? 0 : 1))
            }
        }
        for robot in picks.subtracting(known).sorted() where robot != team {
            needs.append(Need(robot: robot, deadline: queue.count, priority: 2))
        }
        needs.sort { ($0.priority, $0.deadline, $0.robot) < ($1.priority, $1.deadline, $1.robot) }
        // A scout can watch one robot per time slot, even across different fields.
        struct Slot: Hashable {
            let time: String
            let scout: Int
        }
        struct Job {
            let need: Need
            let index: Int
        }
        var jobs = [Slot: Job]()
        func allocate(_ need: Need, seen: inout Set<Slot>) -> Bool {
            for i in slots where i < need.deadline && queue[i].roster.contains(need.robot) {
                for n in 1...max(1, scouts) {
                    let slot = Slot(time: queue[i].startTime ?? queue[i].matchKey, scout: n)
                    guard seen.insert(slot).inserted else { continue }
                    if let other = jobs[slot], !allocate(other.need, seen: &seen) { continue }
                    jobs[slot] = Job(need: need, index: i)
                    return true
                }
            }
            return false
        }
        var assigned = Set<Int>()
        var result = [ScoutAssignment]()
        for need in needs where !assigned.contains(need.robot) {
            var seen = Set<Slot>()
            if allocate(need, seen: &seen) {
                assigned.insert(need.robot)
            } else if need.priority == 0 {
                result.append(
                    .init(team: need.robot, watch: nil, target: queue[need.deadline], scout: 0, priority: 0))
            }
        }
        for (slot, job) in jobs.sorted(by: { ($0.value.index, $0.key.scout) < ($1.value.index, $1.key.scout) }) {
            result.append(
                .init(
                    team: job.need.robot, watch: queue[job.index],
                    target: job.need.deadline < queue.count ? queue[job.need.deadline] : nil,
                    scout: slot.scout, priority: job.need.priority))
        }
        return result
    }
}

nonisolated struct ScoutAssignment {
    let team: Int
    let watch, target: FTCMatch?
    let scout, priority: Int
    var instruction: String {
        let role = ["partner", "opponent", "draft candidate"][priority]
        let action =
            watch.map { "Scout \(scout) · Watch #\(team) in \($0.shortTitle)" }
            ?? "Visit #\(team) in the pits or check footage"
        return "\(action) · \(role)" + (target.map { " in \($0.shortTitle)" } ?? "")
    }
}

nonisolated enum RobotCapability: String, CaseIterable, Codable {
    case start, auto, scoring, park, interruption, defense
    var title: String {
        switch self {
        case .start: "Start from audience"
        case .auto: "Auto routine"
        case .scoring: "Scoring observed"
        case .park: "TeleOp park"
        case .interruption: "Stopped unexpectedly"
        case .defense: "Played defense"
        }
    }
    func values(_ year: Int) -> [String] {
        switch self {
        case .start: ["Left", "Center", "Right"]
        case .auto: ["Success", "Partial", "Failed"]
        case .scoring:
            year == 2026
                ? ["Hive", "Garden", "Flower"] : year == 2025 ? ["Classified", "Overflow", "Depot"] : ["Yes"]
        case .park: ["Success", "Failed"]
        default: ["Yes", "No"]
        }
    }
}

nonisolated struct ScoutObservation: Codable, Identifiable {
    var id = UUID()
    let season: Int
    let event, match: String
    let team: Int
    var at = Date.now
    var facts: [String: String] = [:]
    var note = ""
    var withdrawn = false
    var share = true
    var revision = 1
    var key: String { "\(season)/\(event)/\(match)/\(team)" }
    func valid(in snapshot: EventSnapshot) -> Bool {
        guard season == snapshot.season, event == snapshot.event.code,
            let game = snapshot.games.first(where: { $0.matchKey == match }),
            let member = game.teams?.first(where: { $0.teamNumber == team }),
            member.noShow != true, member.onField != false, member.side != nil
        else { return false }
        return facts.allSatisfy { RobotCapability(rawValue: $0.key)?.values(season).contains($0.value) == true }
    }
}

nonisolated struct RobotIntelligence: Codable, Identifiable {
    let season, team: Int
    let event, match, capability, value, status: String
    let sources: Int
    let played: String
    var key: String { "\(season)/\(event)/\(match)/\(team)" }
    var id: String { "\(key)/\(capability)" }

    static func summary(team: Int, season: Int, reports: [ScoutObservation], community: [Self]) -> [String] {
        var rows = [String: [String: String]]()
        var disputes = Set<String>()
        for item in community where item.team == team && item.season == season {
            rows[item.key, default: [:]][item.capability] = item.value
        }
        for report in reports where !report.withdrawn && report.team == team && report.season == season {
            for (key, value) in report.facts {
                if let old = rows[report.key]?[key], old != value { disputes.insert(report.key + key) }
                rows[report.key, default: [:]][key] = value
            }
        }
        return RobotCapability.allCases.compactMap { capability in
            let values = rows.compactMap { key, facts in
                disputes.contains(key + capability.rawValue) ? nil : facts[capability.rawValue]
            }
            guard !values.isEmpty else { return nil }
            let counts = Dictionary(grouping: values, by: { $0 })
            return "\(capability.title) · "
                + counts.keys.sorted().map { "\($0) \(counts[$0]!.count)/\(values.count)" }.joined(
                    separator: " · ")
        }
    }
}

nonisolated struct ImprovementScenario {
    let extraPoints: Int
    func flipped(_ games: [FTCMatch], team: Int) -> [FTCMatch] {
        games.filter { game in
            guard let margin = game.margin(team) else { return false }
            return margin < 0 && margin + extraPoints > 0
        }
    }
}

nonisolated struct RankingProjection: Sendable {
    struct Row: Sendable {
        let team: Int
        let score: Double
    }
    let rows: [Row]
    let range: ClosedRange<Int>?
    let impacts: [String]
    // BIOBUZZ manual sections 10 and 13. Preserve ties rather than inventing secondary criteria.
    @concurrent static func simulate(
        _ s: EventSnapshot, team: Int, choices: [String: String], bonuses: [String: Int]
    ) async -> Self? {
        let games = s.games.filter { $0.level == .qualification }
        let future = games.filter { !$0.complete }
        let ids = Set(games.flatMap(\.roster)).sorted()
        guard s.season == 2026, !ids.isEmpty, games.allSatisfy({ Set($0.roster).count == 4 }) else { return nil }
        var totals = [Int: Double]()
        var counts = [Int: Int]()
        for id in ids {
            let played = games.filter { g in
                g.complete && g.teams?.contains { $0.teamNumber == id && $0.surrogate != true } == true
            }.count
            let row = s.ranks.first { $0.teamNumber == id }
            if played > 0 {
                guard let rs = row?.sortOrder1, (0...6).contains(rs), row?.matchesCounted == played else {
                    return nil
                }
                totals[id] = (rs * Double(played)).rounded()
            }
            counts[id] = played
        }
        for game in future {
            for member in game.teams ?? [] where member.surrogate != true {
                if let id = member.teamNumber { counts[id, default: 0] += 1 }
            }
        }
        guard ids.allSatisfy({ counts[$0, default: 0] > 0 }) else { return nil }
        var sum = [Int: Double]()
        var low = [Int]()
        var high = [Int]()
        var conditional = [String: [String: [Double]]]()
        var seed: UInt64 = 431
        for _ in 0..<256 {
            if Task.isCancelled { return nil }
            var points = totals
            var outcomes = [String: String]()
            for game in future {
                let key = game.matchKey
                seed = seed &* 6_364_136_223_846_793_005 &+ 1
                let draw = Int((seed >> 33) % 100)
                let odds = s.brief(game)?.odds ?? [50, 0, 50]
                let choice = choices[key] ?? "Model"
                let winner =
                    choice != "Model" ? choice : draw < odds[0] ? "Blue" : draw < odds[0] + odds[1] ? "Tie" : "Red"
                outcomes[key] = winner
                for member in game.teams ?? [] where member.surrogate != true {
                    guard let id = member.teamNumber, let color = member.side?.rawValue else { return nil }
                    let base = winner == color ? 3 : winner == "Tie" ? 1 : 0
                    points[id, default: 0] += Double(base + (bonuses[key + color] ?? 0))
                }
            }
            var scores = [Int: Double]()
            for id in ids {
                let score = points[id, default: 0] / Double(counts[id]!)
                scores[id] = score
                sum[id, default: 0] += score
            }
            if let own = scores[team] {
                let first = scores.values.filter { $0 > own }.count + 1
                let last = scores.values.filter { $0 >= own }.count
                low.append(first)
                high.append(last)
                for (key, side) in outcomes {
                    conditional[key, default: [:]][side, default: []].append(Double(first + last) / 2)
                }
            }
        }
        var changes = [(Double, String)]()
        for game in future {
            guard let red = conditional[game.matchKey]?["Red"], let blue = conditional[game.matchKey]?["Blue"],
                red.count >= 12, blue.count >= 12
            else { continue }
            let diff = red.reduce(0, +) / Double(red.count) - blue.reduce(0, +) / Double(blue.count)
            guard abs(diff) >= 0.5 else { continue }
            changes.append(
                (
                    abs(diff),
                    "\(game.shortTitle) · \(diff < 0 ? "Red" : "Blue") wins coincide with \(abs(diff).formatted(.number.precision(.fractionLength(1)))) places better on average."
                ))
        }
        let rows = ids.map { Row(team: $0, score: sum[$0, default: 0] / 256) }.sorted { $0.score > $1.score }
        return Self(
            rows: rows, range: low.isEmpty ? nil : low.sorted()[25]...high.sorted()[230],
            impacts: changes.sorted { $0.0 > $1.0 }.map(\.1))
    }
}

nonisolated struct EventOutlook: Codable, Sendable {
    let baseline, win, loss: ClosedRange<Int>?
    let implications: [String]
    let next: String

    static func prepare(_ snapshot: EventSnapshot, team: Int) async -> Self? {
        guard let game = snapshot.next(team), let side = game.sideOf(team), game.level == .qualification,
            let base = await RankingProjection.simulate(snapshot, team: team, choices: [:], bonuses: [:])
        else { return nil }
        let win = await RankingProjection.simulate(
            snapshot, team: team, choices: [game.matchKey: side.rawValue], bonuses: [:])
        let loss = await RankingProjection.simulate(
            snapshot, team: team, choices: [game.matchKey: side.opponent.rawValue], bonuses: [:])
        return Self(
            baseline: base.range, win: win?.range, loss: loss?.range, implications: Array(base.impacts.prefix(3)),
            next: game.matchKey)
    }

    static func label(_ range: ClosedRange<Int>) -> String {
        range.lowerBound == range.upperBound ? "#\(range.lowerBound)" : "#\(range.lowerBound)–\(range.upperBound)"
    }
}

nonisolated extension EventSnapshot {
    func scheduleDifficulty(_ team: Int) -> String? {
        guard let strengths = teamStrength else { return nil }
        let games = ours(team).filter { !$0.complete && $0.level == .qualification }
        var opponents = [Double]()
        var partners = [Double]()
        for game in games {
            guard let side = game.sideOf(team) else { continue }
            partners += game.partners(team).compactMap { strengths[$0] }
            opponents += game.members(side.opponent).compactMap { $0.teamNumber.flatMap { strengths[$0] } }
        }
        guard !opponents.isEmpty && !partners.isEmpty else { return nil }
        func mean(_ sample: [Double]) -> String {
            String(format: "%.1f", sample.reduce(0, +) / Double(sample.count))
        }
        return
            "Remaining partners \(mean(partners)) (\(partners.count)/\(games.count)) · Opponents \(mean(opponents)) (\(opponents.count)/\(games.count*2)) · Field \(mean(Array(strengths.values)))"
    }

    func upsets(_ team: Int) -> [(FTCMatch, String)] {
        ours(team).compactMap { game in
            guard let margin = game.margin(team), margin < 0,
                let side = game.sideOf(team), let brief = brief(game), let odds = brief.odds,
                let stamp = game.actualStartTime,
                let zone = event.timezone.flatMap(TimeZone.init(identifier:))
            else { return nil }
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = zone
            parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            guard let start = parser.date(from: String(stamp.prefix(19))), brief.at < start else { return nil }
            let probability = odds[side == .red ? 2 : 0]
            guard probability > 50 else { return nil }
            var explanation = "\(game.shortTitle) · \(probability)% pre-match win estimate, lost by \(-margin)."
            if let red = game.scoreRedAuto, let blue = game.scoreBlueAuto {
                let auto = side == .red ? red - blue : blue - red
                explanation +=
                    " Alliance margin after auto \(auto), remaining score margin \(margin-auto) including fouls."
            }
            return (game, explanation)
        }
    }
}
