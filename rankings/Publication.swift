import Foundation

// Compiled only for the scheduled publisher and its checks.
struct EventResult: Codable, Sendable {
    struct Estimate: Codable, Sendable {
        let team: Int
        let value: Double
        let matches: Int
        let observations: Int
    }

    let season: Int
    let code: String
    let checked: Double
    let estimates: [String: [Estimate]]

    init(season: Int, code: String, checked: Date, samples: EventRatingSamples) {
        self.season = season
        self.code = code.uppercased()
        self.checked = checked.timeIntervalSince1970
        var values = [String: [Estimate]]()
        for metric in RankingMetric.allCases {
            let key: RatingMetric = switch metric {
            case .np: .np
            case .auto: .component("autoPoints")
            case .teleop: .component("teleopPoints")
            case .dpr: .dpr
            }
            values[metric.rawValue] = samples[key]?.compactMap { number, estimate in
                guard number > 0, let value = estimate.points, value.isFinite,
                      estimate.teamMatches >= 3 else { return nil }
                return Estimate(team: number, value: value, matches: estimate.teamMatches,
                                observations: estimate.allianceScores)
            }
        }
        estimates = values
    }

    static func publish(_ results: [EventResult], season: Int, at date: Date) -> [RankingPage] {
        RankingMetric.allCases.map { metric in
            var leaders = [Int: (code: String, score: Estimate)]()
            var events = 0
            func better(_ a: Double, _ b: Double) -> Bool { metric == .dpr ? a < b : a > b }
            for event in results where event.season == season {
                guard let scores = event.estimates[metric.rawValue], !scores.isEmpty else { continue }
                events += 1
                for score in scores {
                    if let previous = leaders[score.team] {
                        if better(previous.score.value, score.value) { continue }
                        if previous.score.value == score.value &&
                            (previous.score.matches > score.matches ||
                             (previous.score.matches == score.matches && previous.code <= event.code)) { continue }
                    }
                    leaders[score.team] = (event.code, score)
                }
            }
            let sorted = leaders.values.sorted { a, b in
                if a.score.value == b.score.value { return a.score.team < b.score.team }
                return better(a.score.value, b.score.value)
            }
            var rows = [RankingPage.Row]()
            var rank = 0
            for (index, leader) in sorted.enumerated() {
                let score = leader.score
                if rows.last?.value != score.value { rank = index + 1 }
                let percentile = metric == .np && sorted.count > 1
                    ? 100 * Double(sorted.count - rank + 1) / Double(sorted.count) : nil
                rows.append(.init(rank: rank, team: score.team, name: nil, value: score.value, matches: score.matches,
                                  observations: score.observations, event: leader.code, percentile: percentile))
            }
            return RankingPage(season: season, metric: metric, published: date.timeIntervalSince1970,
                               events: events, rows: rows)
        }
    }
}

extension FTCEvent {
    var eligibleForRankings: Bool {
        !upcoming && !["Kickoff", "Volunteer Signup", "Demo / Exhibition"].contains(typeName ?? "")
    }

    // Revisit newly played events frequently, then rotate through older results for late corrections.
    func needsUpdate(_ previous: EventResult?, now: Date) -> Bool {
        guard let previous else { return true }
        let last = Date(timeIntervalSince1970: previous.checked)
        let endDay = String((dateEnd ?? dateStart ?? "").prefix(10))
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = timezone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: 0)
        day.dateFormat = "yyyy-MM-dd"
        if let end = day.date(from: endDay), last < end.addingTimeInterval(3 * 86400) { return true }
        let interval: Double = previous.estimates.isEmpty ? 86400 : 14 * 86400
        return now.timeIntervalSince(last) >= interval
    }
}
