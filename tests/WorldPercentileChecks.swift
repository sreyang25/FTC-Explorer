import Foundation

@MainActor
enum WorldPercentileChecks {
    static func run() async throws {
        let component = RatingMetric.component("autoPoints")
        func estimate(_ value: Double, _ matches: Int = 3) -> RatingEstimate {
            RatingEstimate(outcome: .points(value), teamMatches: matches, allianceScores: 20)
        }

        let unavailable = RatingEstimate(outcome: .unavailable(.insufficientSamples), teamMatches: 1, allianceScores: 4)
        let first = [1: estimate(10), 2: estimate(20), 3: estimate(20.000000001), 4: unavailable]
        let second = [1: estimate(30, 9)]
        var accumulator = WorldRatingAccumulator()
        accumulator.include([.opr: first, .dpr: first, component: [2: estimate(0), 3: estimate(0)]])
        accumulator.include([.opr: second, .dpr: second])
        let world = accumulator.finish(season: 2026, checkedEvents: 2)
        // The unique team averages are 25, 20 and 20, including the 3:9 weighting for team 1.
        func check(_ value: Double, _ metric: RatingMetric, _ expected: Double, _ count: Int) {
            guard let rank = world.rank(estimate(value), metric: metric) else { preconditionFailure() }
            precondition(abs(rank.percentile - expected) < 1e-8 && rank.teams == count)
        }
        check(20, .opr, 100.0 / 3, 3)
        check(25, .opr, 250.0 / 3, 3)
        check(20, .dpr, 200.0 / 3, 3)
        check(-1, .opr, 0, 3)
        check(-1, .dpr, 100, 3)
        check(0, component, 50, 2)
        precondition(world.rank(unavailable, metric: .opr) == nil)
        precondition(world.rank(estimate(1), metric: .component("absent")) == nil)
        let bestEventWorld = accumulator.finishByBestEvent(season: 2026, checkedEvents: 2)
        let bestOPR = bestEventWorld.teams(for: .opr)
        precondition(bestOPR.map(\.team) == [1, 3, 2])
        precondition(bestOPR.map(\.value) == [30, 20.000000001, 20])
        let bestDPR = bestEventWorld.teams(for: .dpr)
        precondition(bestDPR.map(\.team) == [1, 2, 3])
        precondition(bestDPR.map(\.value) == [10, 20, 20.000000001])
        var small = WorldRatingAccumulator()
        small.include([.opr: second])
        precondition(small.finish(season: 2025, checkedEvents: 1).rank(estimate(30), metric: .opr) == nil)

        let source = try Source(samples: [.opr: first], next: [.opr: second])
        let scan = WorldSeasonComparison(season: 2026)
        let pausedTask = scan.start(using: source)
        scan.pause()
        await pausedTask.value
        guard case .paused = scan.phase else { preconditionFailure() }
        precondition(scan.checked == 0 && source.listRequests == 0)
        await scan.start(using: source).value
        guard case .failed = scan.phase else { preconditionFailure() }
        precondition(scan.checked == 1 && scan.snapshot == nil && scan.total == 2)
        await scan.start(using: source).value
        precondition(source.fetched.filter { $0 == "FIRST" }.count == 1 && source.fetched.filter { $0 == "SECOND" }.count == 2)
        precondition(scan.snapshot?.rank(estimate(20), metric: .opr)?.teams == 3 && scan.checked == 2)
        precondition(scan.snapshot?.season == 2026 && source.listRequests == 1)
        await scan.start(using: source).value
        precondition(source.listRequests == 2 && scan.checked == 2)
        precondition(scan.snapshot?.rank(estimate(25), metric: .opr)?.percentile == world.rank(estimate(25), metric: .opr)?.percentile)
        print("World percentile checks passed: team weighting, best-event ranks, ties, DPR direction, metric cohorts, duplicate events, interrupted scans, retry and refresh")
    }

    @MainActor private final class Source: WorldRatingSource {
        let listing: FTCEventList
        let samples: EventRatingSamples
        let next: EventRatingSamples
        var fetched: [String] = []
        var listRequests = 0

        init(samples: EventRatingSamples, next: EventRatingSamples) throws {
            self.samples = samples
            self.next = next
            let json = """
            {"season":2026,"events":[{"code":"FIRST"},{"code":"first"},{"code":"SECOND"},
            {"code":"FUTURE","dateStart":"2099-01-01"},{"code":"KICKOFF","typeName":"Kickoff"}]}
            """
            listing = try JSONDecoder().decode(FTCEventList.self, from: Data(json.utf8))
        }

        func events(season: Int?, team: Int?) async throws -> FTCEventList {
            precondition(season == listing.season && team == nil)
            listRequests += 1
            return listing
        }

        func worldwideSamples(at event: FTCEvent, season: Int) async throws -> EventRatingSamples {
            precondition(season == listing.season)
            fetched.append(event.code)
            if event.code == "SECOND", fetched.filter({ $0 == "SECOND" }).count == 1 { throw URLError(.networkConnectionLost) }
            return event.code == "FIRST" ? samples : next
        }
    }
}
