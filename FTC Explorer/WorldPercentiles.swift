import Foundation

nonisolated enum RatingMetric: Hashable, Sendable {
    case opr, np, dpr, component(String)
}

typealias EventRatingSamples = [RatingMetric: [Int: RatingEstimate]]

nonisolated enum LeaderboardError: LocalizedError, Equatable {
    case setup, denied, unpublished, invalidData, offline, timeout, unreachable, service

    static func database(code: String?) -> Self {
        switch code {
        case "PGRST205", "PGRST204", "42P01", "42703": .setup
        case "42501", "PGRST301", "PGRST302", "PGRST303": .denied
        default: .service
        }
    }

    static func classify(_ error: Error) -> Self {
        if let known = error as? Self { return known }
        if error is DecodingError { return .invalidData }
        guard let url = error as? URLError else { return .service }
        switch url.code {
        case .notConnectedToInternet: return .offline
        case .timedOut: return .timeout
        default: return .unreachable
        }
    }

    var errorDescription: String? {
        switch self {
        case .setup: "The rankings table is missing or needs an update on the server."
        case .denied: "The server denied access to the rankings."
        case .unpublished: "No leaderboard has been published for this selection yet."
        case .invalidData: "The published leaderboard is in an unexpected format."
        case .offline: "You’re offline. Reconnect to refresh the rankings."
        case .timeout: "The rankings server took too long to respond."
        case .unreachable: "Couldn’t reach the rankings server."
        case .service: "The rankings service is unavailable. Please try again later."
        }
    }
}

nonisolated enum RankingMetric: String, Codable, CaseIterable, Identifiable, Sendable {
    case np, auto, teleop, dpr
    var id: String { rawValue }
    var title: String {
        switch self {
        case .np: "Total NP OPR"
        case .auto: "Autonomous OPR"
        case .teleop: "TeleOp OPR"
        case .dpr: "Defensive PR"
        }
    }
}

// The app consumes the publisher's order, ranks and percentiles verbatim.
nonisolated struct RankingPage: Codable, Sendable {
    struct Row: Codable, Identifiable, Sendable {
        let rank: Int
        let team: Int
        let name: String?
        let value: Double
        let matches: Int
        let observations: Int
        let event: String
        let percentile: Double?
        var id: Int { team }
        var displayName: String {
            let candidate = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return candidate.isEmpty ? "Team \(team)" : candidate
        }
    }

    let season: Int
    let metric: RankingMetric
    let published: Double
    let events: Int
    let rows: [Row]
    var updated: Date { Date(timeIntervalSince1970: published) }

    static func publishedPage(_ pages: [Self], season: Int?, metric: RankingMetric) throws -> Self {
        guard let page = pages.first else { throw LeaderboardError.unpublished }
        guard page.valid(for: season, metric: metric) else { throw LeaderboardError.invalidData }
        return page
    }

    func valid(for year: Int?, metric requested: RankingMetric) -> Bool {
        guard (year == nil || year == season), metric == requested, season >= 2019,
              published > 0, events >= 0 else { return false }
        var seen = Set<Int>()
        return rows.allSatisfy {
            $0.rank > 0 && $0.rank <= rows.count && $0.team > 0 && $0.matches >= 3 &&
            $0.observations >= $0.matches && $0.value.isFinite && seen.insert($0.team).inserted
        }
    }
}
