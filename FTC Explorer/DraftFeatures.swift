import Foundation

/// Shared by the scheduled trainer and the phone. Only qualification results
/// from the event being drafted enter the field-relative predictors.
nonisolated struct DraftFeatures: Sendable {
    typealias Row = [String: FTCScoreValue]
    struct AllianceScore: Sendable {
        let teams: [Int]
        let points: Double
    }

    let field: Int
    let offense: [Int: Double]
    let specialization: [Int: Double]
    let consistency: [Int: Double]

    static func captainCount(season: Int, field: Int) -> Int? {
        AllianceDraft.captainCount(season: season, field: field)
    }

    static func level(_ event: FTCEvent) -> String? {
        switch AdvancementRules.EventLevel(event.typeName) {
        case .entry: return "entry"
        case .superQualifier: return "superQualifier"
        case .regional: return "regional"
        case .other, .unknown: return nil
        }
    }

    static func estimates(_ ratings: EventRatingSamples, _ key: RatingMetric) -> [Int: Double] {
        (ratings[key] ?? [:]).compactMapValues { estimate in
            guard case .points(let x) = estimate.outcome, x.isFinite, estimate.teamMatches >= 3 else { return nil }
            return x
        }
    }

    // Ties share their midpoint. Rounding limits solver noise around equal fits.
    private static func percentiles(_ values: [Int: Double]) -> [Int: Double] {
        let rounded = values.mapValues { ($0 * 1e6).rounded() }
        let sorted = rounded.values.sorted()
        return rounded.mapValues { x in
            let lower = sorted.prefix { $0 < x }.count
            let tied = sorted.filter { $0 == x }.count
            return (Double(lower) + Double(tied - 1) / 2) / Double(sorted.count - 1)
        }
    }

    init?(teams: [Int], ratings: EventRatingSamples, scores: [AllianceScore]) {
        let opr = Self.estimates(ratings, .opr)
        guard teams.count >= 4, opr.count == teams.count, Set(opr.keys) == Set(teams) else { return nil }
        field = teams.count
        offense = Self.percentiles(opr)
        let auto = Self.estimates(ratings, .component("autoPoints"))
        let tele = Self.estimates(ratings, .component("teleopPoints"))
        guard Set(auto.keys) == Set(teams), Set(tele.keys) == Set(teams) else {
            specialization = [:]
            consistency = [:]
            return
        }
        // Contrast phase ranks to avoid adding two correlated phase totals to OPR.
        let a = Self.percentiles(auto), t = Self.percentiles(tele)
        var phase: [Int: Double] = [:], errors: [Int: [Double]] = [:]
        for id in teams { phase[id] = (1 + a[id]! - t[id]!) / 2 }
        for score in scores {
            guard score.teams.count == 2, let left = opr[score.teams[0]], let right = opr[score.teams[1]] else { return nil }
            let residual = abs(score.points - left - right)
            for team in score.teams { errors[team, default: []].append(residual) }
        }
        // Shared alliance residuals are evidence of consistency, not individual blame.
        let stability = errors.compactMapValues { values -> Double? in
            guard values.count >= 3 else { return nil }
            return -values.reduce(0, +) / Double(values.count)
        }
        specialization = phase
        consistency = stability.count == teams.count ? Self.percentiles(stability) : [:]
    }

    func vector(lead: Int, candidate: Int, rank: Int) -> [Double] {
        guard let opr = offense[candidate], (1...field).contains(rank) else { return [] }
        let pair = [Double(field - rank) / Double(field - 1), opr]
        guard let a = specialization[lead], let b = specialization[candidate],
              let stable = consistency[candidate] else { return pair }
        return pair + [b, stable, abs(a - b)]
    }

    private static func int(_ value: FTCScoreValue?) -> Int? {
        switch value {
        case .number(let number): return Int(exactly: number)
        case .text(let text): return Int(text)
        case .object(let member): return int(member["teamNumber"])
        default: return nil
        }
    }

    static func official(_ rows: [Row], captains: Int, participants: Set<Int>) -> [AllianceDraft.Lineup]? {
        guard captains > 0, rows.count == captains else { return nil }
        var members = Set<Int>(), results: [AllianceDraft.Lineup] = []
        for row in rows {
            guard let seed = int(row["number"]), let lead = int(row["captain"]), let partner = int(row["round1"]),
                  participants.contains(lead), participants.contains(partner),
                  members.insert(lead).inserted, members.insert(partner).inserted else { return nil }
            results.append(.init(number: seed, lead: lead, partner: partner))
        }
        guard Set(results.map(\.number)) == Set(1...captains) else { return nil }
        return results.sorted { $0.number < $1.number }
    }

    private static func acceptedTurns(ranked: [Int], captains: Int,
                                      lineups: [AllianceDraft.Lineup]) -> [Invitation]? {
        guard lineups.count == captains else { return nil }
        var selected = Set<Int>(), turns = [Invitation]()
        for lineup in lineups.sorted(by: { $0.number < $1.number }) {
            let lead = lineup.lead
            guard let partner = lineup.partner else { return nil }
            let available = ranked.filter { $0 != lead && !selected.contains($0) }
            guard available.contains(partner) else { return nil }
            turns.append(.init(lead: lead, available: available, invited: partner, declined: false))
            selected.insert(partner)
        }
        return turns
    }

    enum Action { case accept, decline, unavailable, captain }
    static func action(_ row: Row) -> Action? {
        if case .text(let result) = row["result"] {
            switch result.lowercased().filter(\.isLetter) {
            case "accept", "accepted", "selected", "pick", "picked", "acceptinvitation": return .accept
            case "decline", "declined", "declineinvitation": return .decline
            case "unavailable", "absent": return .unavailable
            case "captain": return .captain
            default: return nil
            }
        }
        if case .flag(let declined) = row["declined"] { return declined ? .decline : .accept }
        return nil
    }

    struct Invitation {
        let lead: Int
        let available: [Int]
        let invited: Int
        let declined: Bool
    }

    /// Replay the recorded invitations, including declines, through the same
    /// selection rules as simulation. Do not infer rejected offers from playoffs.
    static func replay(ranked: [Int], captains: Int, selections: [Row]) -> (lineups: [AllianceDraft.Lineup], invitations: [Invitation])? {
        guard !selections.isEmpty, captains > 0, ranked.count >= 2 * captains,
              Set(ranked).count == ranked.count else { return nil }
        var absent = Set<Int>(), steps: [(team: Int, action: Action, lead: Int?)] = []
        let indexed = selections.contains { $0["index"] != nil }
        var previous: Int?
        for row in selections {
            if indexed {
                guard let index = int(row["index"]), index >= 0,
                      previous.map({ $0 < Int.max && index == $0 + 1 }) ?? (index <= 1) else { return nil }
                previous = index
            }
            guard let id = int(row["team"] ?? row["teamNumber"]), ranked.contains(id),
                  let action = action(row) else { return nil }
            if action == .unavailable {
                guard steps.isEmpty, absent.insert(id).inserted else { return nil }
            } else {
                steps.append((id, action, int(row["captain"])))
            }
        }
        var index = 0, invitations: [Invitation] = []
        let outcome = AllianceDraft.run(ranked: ranked, captains: captains, absent: absent, us: -1,
            choose: { lead, available in
                guard index < steps.count else { return nil }
                if steps[index].action == .captain {
                    guard lead == steps[index].team else { return nil }
                    index += 1
                }
                guard index < steps.count else { return nil }
                let step = steps[index]
                guard step.action != .captain, step.lead == nil || step.lead == lead,
                      available.contains(step.team) else { return nil }
                invitations.append(.init(lead: lead, available: available, invited: step.team, declined: step.action == .decline))
                index += 1
                return step.team
            }, accepts: { _, _ in steps[index - 1].action == .accept })
        guard index == steps.count, outcome.alliances.count == captains,
              outcome.alliances.allSatisfy({ $0.partner != nil }) else { return nil }
        return (outcome.alliances, invitations)
    }

    static func sample(event: FTCEvent, season: Int, matches: [FTCMatch], breakdown: FTCScoreDetails?,
                       rankings: [FTCRanking], selections: [Row], alliances: [Row]? = nil) async -> DraftLearning.Sample? {
        guard level(event) != nil,
              let date = event.dateStart, let end = event.dateEnd ?? event.dateStart else { return nil }
        let played = rankings.filter { ($0.matchesPlayed ?? 0) > 0 }.sorted { ($0.rank ?? 0) < ($1.rank ?? 0) }
        let teams = played.compactMap(\.teamNumber)
        guard let count = captainCount(season: season, field: teams.count),
              teams.count == played.count, played.compactMap(\.rank) == Array(1...teams.count) else { return nil }
        let finalLineups = alliances.flatMap { $0.isEmpty ? nil : official($0, captains: count, participants: Set(teams)) }
        if alliances?.isEmpty == false && finalLineups == nil { return nil }
        let trace = selections.isEmpty ? nil : replay(ranked: teams, captains: count, selections: selections)
        if let finalLineups, let trace, finalLineups != trace.lineups { return nil }
        guard let choices = trace?.invitations ?? finalLineups.flatMap({ acceptedTurns(ranked: teams, captains: count, lineups: $0) }) else { return nil }
        let quals = matches.filter { $0.level == .qualification }
        let games = quals.compactMap(PlayedQualification.init)
        guard games.count == quals.count, Set(games.map(\.number)).count == games.count else { return nil }
        let scores = games.flatMap { game in
            [AllianceScore(teams: game.red.teams, points: game.red.score),
             AllianceScore(teams: game.blue.teams, points: game.blue.score)]
        }
        let appearances = Dictionary(grouping: scores.flatMap(\.teams), by: { $0 })
        guard played.allSatisfy({ (appearances[$0.teamNumber!]?.count ?? 0) >= ($0.matchesPlayed ?? 0) }) else { return nil }
        let ratings = await EventRatings.worldwideSamples(season: season, eventCode: event.code,
            matches: quals, breakdown: breakdown)
        guard let profile = Self(teams: teams, ratings: ratings, scores: scores) else { return nil }
        let ranks = Dictionary(uniqueKeysWithValues: zip(teams, 1...teams.count))
        let turns = choices.map { invitation in
            DraftLearning.Turn(options: invitation.available.map {
                profile.vector(lead: invitation.lead, candidate: $0, rank: ranks[$0]!)
            }, chosen: invitation.available.firstIndex(of: invitation.invited)!)
        }
        return .init(code: event.code.uppercased(), start: String(date.prefix(10)), end: String(end.prefix(10)),
            turns: turns, labelSource: trace == nil ? .acceptedAlliance : .invitation)
    }
}
