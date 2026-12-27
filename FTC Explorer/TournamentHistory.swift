import Foundation

/// Verified, earlier tournaments. A shared selection point value identifies
/// the two members of a BIOBUZZ alliance, even without an invitation log.
nonisolated struct TournamentHistory: Sendable {
    struct Sample: Sendable {
        let start, end: String
        let ranks: [Int: Int]
        let rows: [AdvancementStanding]
    }
    var events: [Sample] = []
    var draftModel: DraftLearning.Model?

    // Conditional logit over remaining choices. Fit the qualification rank
    // coefficient with a weak ridge penalty. Skip ambiguous drafts.
    func rankSlope(field: Int, rules: AdvancementRules) -> Double? {
        var choices: [[Double]] = []
        for event in events where rules.captainCount(qualificationTeams: event.rows.count) == rules.captainCount(qualificationTeams: field) {
            guard let count = rules.captainCount(qualificationTeams: event.rows.count) else { continue }
            var pool = event.ranks
            var turns: [[Double]] = []
            for seed in 1...count {
                let members = event.rows.filter { $0.selection == rules.selection(.lead(seed)) }
                guard members.count == 2, let lead = pool.min(by: { $0.value < $1.value })?.key,
                      members.contains(where: { $0.team == lead }),
                      let partner = members.first(where: { $0.team != lead })?.team,
                      let chosen = pool[partner] else { break }
                pool[lead] = nil
                turns.append(pool.values.sorted().map { Double(chosen - $0) / Double(event.rows.count - 1) })
                pool[partner] = nil
            }
            if turns.count == count { choices += turns }
        }
        guard choices.count >= 20 else { return nil }
        var beta = 0.0
        for _ in 0..<15 {
            var gradient = -beta / 100, curvature = 0.01
            for differences in choices {
                let weights = differences.map { exp(beta * $0) }
                let total = weights.reduce(0, +)
                let mean = zip(weights, differences).reduce(0) { $0 + $1.0 * $1.1 } / total
                gradient -= mean
                curvature += zip(weights, differences).reduce(0) { $0 + $1.0 * pow($1.1 - mean, 2) } / total
            }
            beta = min(40, max(0, beta + gradient / curvature))
        }
        return beta
    }

    // Test past-event points estimates on later events before enabling
    // history weighting. Never train on another event on the same date.
    func awardWeights(field: Int, rules: AdvancementRules) -> [Int: Double]? {
        let samples = events.filter { sample in
            rules.captainCount(qualificationTeams: sample.rows.count) == rules.captainCount(qualificationTeams: field)
                && sample.rows.contains { $0.awards == 60 }
        }
        func estimates(_ training: [Sample]) -> [Int: Double] {
            let rows = training.flatMap(\.rows)
            let mean = Double(rows.reduce(0) { $0 + $1.awards }) / Double(max(1, rows.count))
            return Dictionary(grouping: rows, by: \.team).mapValues { history in
                (Double(history.reduce(0) { $0 + $1.awards }) + 3 * mean) / (Double(history.count) + 3) / max(mean, 1)
            }
        }
        var tested = 0, contests = 0
        var error = 0.0, reference = 0.0
        for event in samples {
            let training = samples.filter { $0.end < event.start }
            guard training.count >= 3 else { continue }
            let weights = estimates(training)
            let seen = event.rows.filter { weights[$0.team] != nil }
            guard !seen.isEmpty else { continue }
            contests += 1
            let prior = training.flatMap(\.rows)
            let mean = Double(prior.reduce(0) { $0 + $1.awards }) / Double(prior.count)
            for row in seen {
                error += pow(Double(row.awards) - mean * (weights[row.team] ?? 1), 2)
                reference += pow(Double(row.awards) - mean, 2)
                tested += 1
            }
        }
        guard tested >= 30, contests >= 3, error < reference else { return nil }
        return estimates(samples)
    }
}

nonisolated extension AdvancementRules {
    // Table 6-1 mandatory placements only. Optional awards enter when published.
    func awardPool(field: Int) -> [Int] {
        guard captainCount(qualificationTeams: field) != nil else { return [] }
        let inspire = (1...3).compactMap { award(.inspire, place: $0, field: field, homeRegion: true) }
        let standard = Array(repeating: 12, count: field <= 10 ? 3 : 7)
        let second = Array(repeating: 6, count: field >= 41 ? 7 : field >= 21 ? 1 : 0)
        return inspire + standard + second
    }

    func distributeAwards(teams: [AllianceStrategy.TeamInput], weights: [Int: Double],
                          random: inout SelectionRandom) -> [Int: Int] {
        var pool = awardPool(field: teams.count)
        var result: [Int: Int] = [:]
        for team in teams {
            if let value = team.awardPoints {
                result[team.team] = value
                if !team.discretionaryAward, let index = pool.firstIndex(of: value) { pool.remove(at: index) }
            }
        }
        for points in pool {
            let candidates = teams.filter {
                result[$0.team] == nil && (points < 15 || ($0.home != false && (points != 60 || !$0.previousInspire)))
            }
            guard !candidates.isEmpty else { continue }
            let total = candidates.reduce(0.0) { $0 + (weights[$1.team] ?? 1) }
            var draw = Double.random(in: 0..<total, using: &random)
            for candidate in candidates {
                draw -= weights[candidate.team] ?? 1
                if draw < 0 { result[candidate.team] = points; break }
            }
        }
        return result
    }
}
