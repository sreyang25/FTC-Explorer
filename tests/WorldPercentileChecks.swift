import Foundation

enum WorldPercentileChecks {
    static func run() async throws {
        func rating(_ value: Double, _ matches: Int = 5) -> RatingEstimate {
            RatingEstimate(outcome: .points(value), teamMatches: matches, allianceScores: 20)
        }
        let now = Date.now
        let a = EventResult(season: 2026, code: "aaa", checked: now, samples: [
            .np: [1: rating(5), 2: rating(20), 3: rating(20), 4: rating(1, 1), 5: rating(0)],
            .opr: [1: rating(200)], .dpr: [1: rating(12), 2: rating(4)],
            .component("autoPoints"): [1: rating(8), 3: rating(0)]
        ])
        let b = EventResult(season: 2026, code: "BBB", checked: now, samples: [
            .np: [1: rating(30, 9)], .dpr: [1: rating(10)],
            .component("autoPoints"): [1: rating(7)], .component("teleopPoints"): [3: rating(-2)]
        ])
        let old = EventResult(season: 2025, code: "AAA", checked: now, samples: [.np: [2: rating(90)]])
        let pages = EventResult.publish([a, b, old], season: 2026, at: now)
        let data = try JSONEncoder().encode(pages)
        let decoded = try JSONDecoder().decode([RankingPage].self, from: data)
        precondition(decoded.count == 4)
        let np = decoded.first { $0.metric == .np }!
        let latest = try RankingPage.publishedPage([np], season: nil, metric: .np)
        precondition(latest.rows.count == 4)
        do {
            _ = try RankingPage.publishedPage([], season: nil, metric: .np)
            preconditionFailure("Expected an unpublished list")
        } catch LeaderboardError.unpublished {}
        do {
            _ = try RankingPage.publishedPage([np], season: 2025, metric: .np)
            preconditionFailure("Accepted the wrong season")
        } catch LeaderboardError.invalidData {}
        precondition(LeaderboardError.database(code: "PGRST205") == .setup)
        precondition(LeaderboardError.database(code: "42501") == .denied)
        precondition(LeaderboardError.classify(URLError(.notConnectedToInternet)) == .offline)
        precondition(LeaderboardError.classify(URLError(.timedOut)) == .timeout)
        precondition(np.valid(for: 2026, metric: .np) && !np.valid(for: 2025, metric: .np))
        precondition(np.events == 2 && np.rows.map(\.team) == [1, 2, 3, 5])
        precondition(np.rows.map(\.rank) == [1, 2, 2, 4])
        precondition(np.rows.map(\.value) == [30, 20, 20, 0])
        precondition(np.rows.map(\.percentile) == [100, 75, 75, 25])
        precondition(np.rows.first?.event == "BBB" && np.rows.first?.matches == 9)
        precondition(decoded.first { $0.metric == .auto }?.rows.first?.event == "AAA")
        precondition(decoded.first { $0.metric == .teleop }?.rows.map(\.value) == [-2])
        precondition(decoded.first { $0.metric == .dpr }?.rows.map(\.value) == [4, 10])
        let event = try JSONDecoder().decode(FTCEvent.self, from: Data(#"{"code":"AAA","dateEnd":"2025-01-02"}"#.utf8))
        precondition(event.needsUpdate(nil, now: now))
        precondition(!event.needsUpdate(a, now: now))
        precondition(event.needsUpdate(a, now: now.addingTimeInterval(15 * 86400)))
        print("Published rankings passed: best event, distinct metrics, ties, field size, seasons, refresh")
    }
}
