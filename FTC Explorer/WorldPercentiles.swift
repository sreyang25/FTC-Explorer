import Foundation
import Observation

nonisolated enum RatingMetric: Hashable, Sendable {
    case opr, dpr, component(String)
}

typealias EventRatingSamples = [RatingMetric: [Int: RatingEstimate]]

nonisolated struct WorldRatingAccumulator: Sendable {
    private struct Total: Sendable {
        var weightedPoints = 0.0
        var appearances = 0
    }
    private var totals: [RatingMetric: [Int: Total]] = [:]
    private var bestEventRatings: [RatingMetric: [Int: WorldTeamRating]] = [:]

    mutating func include(_ samples: EventRatingSamples) {
        for (metric, teams) in samples {
            for (team, rating) in teams {
                guard case .points(let points) = rating.outcome, points.isFinite, rating.teamMatches > 0 else { continue }
                totals[metric, default: [:]][team, default: Total()].weightedPoints += points * Double(rating.teamMatches)
                totals[metric, default: [:]][team, default: Total()].appearances += rating.teamMatches
                let candidate = WorldTeamRating(team: team, value: points, matches: rating.teamMatches)
                let previous = bestEventRatings[metric]?[team]
                let improves = previous.map {
                    metric == .dpr ? points < $0.value : points > $0.value
                } ?? true
                if improves { bestEventRatings[metric, default: [:]][team] = candidate }
            }
        }
    }

    func finish(season: Int, checkedEvents: Int) -> WorldPercentiles {
        let rankings = totals.mapValues { teams in
            teams.compactMap { team, total -> WorldTeamRating? in
                guard total.appearances > 0 else { return nil }
                return WorldTeamRating(team: team, value: total.weightedPoints / Double(total.appearances),
                                       matches: total.appearances)
            }.sorted { $0.value == $1.value ? $0.team < $1.team : $0.value > $1.value }
        }
        let distributions = rankings.mapValues { $0.map { WorldPercentiles.bin($0.value) }.sorted() }
        return WorldPercentiles(season: season, checkedEvents: checkedEvents, asOf: .now,
                                distributions: distributions, rankings: rankings)
    }

    func finishByBestEvent(season: Int, checkedEvents: Int) -> WorldPercentiles {
        let rankings = bestEventRatings.mapValues { values in
            values.values.sorted {
                if $0.value == $1.value { return $0.team < $1.team }
                return $0.value > $1.value
            }
        }
        let distributions = rankings.mapValues { $0.map { WorldPercentiles.bin($0.value) }.sorted() }
        return WorldPercentiles(season: season, checkedEvents: checkedEvents, asOf: .now,
                                distributions: distributions, rankings: rankings)
    }
}

nonisolated struct WorldTeamRating: Sendable {
    let team: Int
    let value: Double
    let matches: Int
}

nonisolated struct WorldPercentiles: Sendable {
    let season: Int
    let checkedEvents: Int
    let asOf: Date
    fileprivate let distributions: [RatingMetric: [Double]]
    fileprivate let rankings: [RatingMetric: [WorldTeamRating]]

    func teams(for metric: RatingMetric) -> [WorldTeamRating] {
        let teams = rankings[metric] ?? []
        return metric == .dpr ? teams.sorted {
            $0.value == $1.value ? $0.team < $1.team : $0.value < $1.value
        } : teams
    }

    // Rank at the same tenth-point precision used in the profile; absorb solver roundoff at half-tenths.
    fileprivate static func bin(_ value: Double) -> Double {
        ((value * 1e8).rounded() / 1e7).rounded()
    }

    func rank(_ estimate: RatingEstimate, metric: RatingMetric) -> (percentile: Double, teams: Int)? {
        guard case .points(let points) = estimate.outcome, points.isFinite,
              let scores = distributions[metric], scores.count >= 2 else { return nil }
        let target = Self.bin(points)
        func boundary(_ belongsBefore: (Double) -> Bool) -> Int {
            var low = 0
            var high = scores.count
            while low < high {
                let mid = low + (high - low) / 2
                if belongsBefore(scores[mid]) { low = mid + 1 } else { high = mid }
            }
            return low
        }
        let below = boundary { $0 < target }
        let through = boundary { $0 <= target }
        let worse = metric == .dpr ? scores.count - through : below
        let percentile = 100 * (Double(worse) + Double(through - below) / 2) / Double(scores.count)
        return (percentile, scores.count)
    }
}

@MainActor protocol WorldRatingSource: Sendable {
    func events(season: Int?, team: Int?) async throws -> FTCEventList
    func worldwideSamples(at event: FTCEvent, season: Int) async throws -> EventRatingSamples
}

// One resumable pass per season, shared by all profiles in the app session.
// Commit an event only after all of its requests succeed. A failed fetch can
// then be retried without counting the event twice or publishing a partial cohort.
@Observable @MainActor
final class WorldSeasonComparison {
    enum Phase { case idle, loading, paused, failed(String), ready }

    let season: Int
    private(set) var phase = Phase.idle
    private(set) var checked = 0
    private(set) var total = 0
    private(set) var snapshot: WorldPercentiles?
    @ObservationIgnored private var events: [FTCEvent]?
    @ObservationIgnored private var completed = Set<Int>()
    @ObservationIgnored private var accumulator = WorldRatingAccumulator()
    @ObservationIgnored private var job: Task<Void, Never>?

    init(season: Int) { self.season = season }

    @discardableResult
    func start(using store: any WorldRatingSource) -> Task<Void, Never> {
        if let job { return job }
        if case .ready = phase {
            events = nil
            completed.removeAll()
            checked = 0
            total = 0
        }
        phase = .loading
        let task = Task {
            do {
                try Task.checkCancellation()
                if events == nil {
                    let list = try await store.events(season: season, team: nil)
                    try Task.checkCancellation()
                    guard list.season == season else { throw CocoaError(.coderReadCorrupt) }
                    var seen = Set<String>()
                    events = list.events.filter {
                        !$0.upcoming && $0.typeName != "Kickoff" && $0.typeName != "Volunteer Signup"
                            && seen.insert($0.code.uppercased()).inserted
                    }
                    total = events?.count ?? 0
                }
                if let events {
                    let remaining = events.indices.filter { !completed.contains($0) }
                    // Bound concurrency to avoid flooding FIRST or the proxy.
                    for offset in stride(from: 0, to: remaining.count, by: 4) {
                        try Task.checkCancellation()
                        let batch = remaining[offset..<min(offset + 4, remaining.count)]
                        let failure = await withTaskGroup(of: (Int, Result<EventRatingSamples, Error>).self) { group in
                            for index in batch {
                                let event = events[index]
                                let year = season
                                group.addTask {
                                    do {
                                        return (index, .success(try await store.worldwideSamples(at: event, season: year)))
                                    } catch {
                                        return (index, .failure(error))
                                    }
                                }
                            }
                            var failure: Error?
                            for await (index, result) in group {
                                guard !Task.isCancelled else { break }
                                switch result {
                                case .success(let samples):
                                    accumulator.include(samples)
                                    completed.insert(index)
                                    checked = completed.count
                                case .failure(let error):
                                    failure = failure ?? error
                                }
                            }
                            return failure
                        }
                        try Task.checkCancellation()
                        if let failure { throw failure }
                    }
                }
                snapshot = accumulator.finish(season: season, checkedEvents: checked)
                accumulator = WorldRatingAccumulator()
                events = nil
                phase = .ready
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
            job = nil
        }
        job = task
        return task
    }

    @ObservationIgnored private var viewers = Set<UUID>()

    func enter(_ viewer: UUID, using store: any WorldRatingSource) {
        viewers.insert(viewer)
        if case .idle = phase { start(using: store) }
    }

    func leave(_ viewer: UUID) {
        viewers.remove(viewer)
        if viewers.isEmpty, job != nil {
            pause()
            phase = .idle
        }
    }

    func pause() {
        guard job != nil else { return }
        job?.cancel()
        job = nil
        phase = .paused
    }
}
