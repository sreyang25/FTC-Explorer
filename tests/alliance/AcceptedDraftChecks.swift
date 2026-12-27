import Foundation

/// Offline outcome study. A pairing is observable even when invitations,
/// declines and attendance at selection are not. Never publish as an offer model.
enum AcceptedDraftChecks {
    private struct Event: Decodable {
        let season: Int
        let code, day: String
        let ranked: [Int]
        let alliances, qualifications: [[Int]]

        func profile() -> DraftFeatures {
            precondition(code != DraftPublication.holdout && Set(ranked).count == ranked.count)
            precondition(DraftFeatures.captainCount(season: season, field: ranked.count) == alliances.count)
            var lineups = [[Int]](), own = [Double](), opposing = [Double]()
            for game in qualifications {
                precondition(game.count == 6 && Set(game.prefix(4)).count == 4 && game.min()! >= 0)
                lineups += [Array(game[0...1]), Array(game[2...3])]
                own += [Double(game[4]), Double(game[5])]
                opposing += [Double(game[5]), Double(game[4])]
            }
            let ratings = EventRatings.selectionSamples(season: season, lineups: lineups, own: own,
                opposing: opposing, components: Array(repeating: [:], count: own.count))
            guard let features = DraftFeatures(teams: ranked, ratings: ratings, scores: []) else {
                fatalError("Incomplete qualification field at \(season) \(code)")
            }
            return features
        }

        func sample(orderOnly: Bool) -> DraftLearning.Sample {
            let features = profile()
            var remaining = ranked
            var turns = [DraftLearning.Turn]()
            for (i, pair) in alliances.enumerated() {
                precondition(pair.count == 2 && remaining.first == pair[0])
                let lead = remaining.removeFirst()
                // A second, descriptive analysis conditions on who ultimately
                // accepted. It can only describe ordering, never predict a field.
                let pool = orderOnly ? remaining.filter { id in alliances[i...].contains { $0[1] == id } } : remaining
                let options = pool.map { features.vector(lead: lead, candidate: $0, rank: ranked.firstIndex(of: $0)! + 1) }
                precondition(options.allSatisfy { $0.count == 2 })
                if options.count > 1 {
                    turns.append(.init(options: options, chosen: pool.firstIndex(of: pair[1])!))
                }
                remaining.remove(at: remaining.firstIndex(of: pair[1])!)
            }
            return .init(code: "\(season)/\(code)", start: day, end: day, turns: turns)
        }
    }

    static func run() throws {
        let file = URL(fileURLWithPath: "tests/alliance/accepted-drafts.json")
        let events = try JSONDecoder().decode([Event].self, from: Data(contentsOf: file))
        for orderOnly in [false, true] {
            let samples = events.map { $0.sample(orderOnly: orderOnly) }
            let training = samples.filter { $0.end < "2026-12-12" }
            let current = training.filter { $0.code.hasPrefix("2026/") }
            let test = samples.filter { $0.start >= "2026-12-12" }
            precondition(training.count == 16 && current.count == 5 && test.count == 6)
            precondition(test.allSatisfy { $0.code.hasPrefix("2026/") })
            print(orderOnly ? "Order among eventual partners only" : "Accepted partner among unpaired teams")
            for (name, data, active) in [("Rank", training, [0]), ("OPR", training, [1]),
                                         ("Both", training, [0, 1]), ("BIOBUZZ only, both", current, [0, 1])] {
                let weights = DraftLearning.fit(data.flatMap(\.turns), active: active)
                guard let metrics = DraftLearning.evaluate(weights, on: test) else { fatalError(name) }
                precondition(metrics.events == test.count && metrics.turns == (orderOnly ? 18 : 24))
                precondition(metrics.logLoss.isFinite && weights.allSatisfy(\.isFinite))
                if !orderOnly && name == "Both" {
                    precondition(zip(weights, AcceptedPartnerFit.weights).allSatisfy { abs($0 - $1) < 1e-7 })
                    precondition(metrics.top1 == 7.0/24 && metrics.top3 == 18.0/24)
                } else if !orderOnly && name == "Rank" {
                    precondition(metrics.top1 == 8.0/24 && metrics.top3 == 16.0/24)
                }
                print(name, weights, "loss", metrics.logLoss, "top pick", metrics.top1, "top 3", metrics.top3)
            }
        }
        try scenario(events.last!)
        print("PASS retrospective DECODE + BIOBUZZ accepted-partner analysis with later events held out")
    }

    private static func scenario(_ fixture: Event) throws {
        func eligible(_ start: String = "2027-01-15", _ captains: Int = 4,
                      _ cutoff: Date = AcceptedPartnerFit.fittedAt.addingTimeInterval(86_400)) throws -> AcceptedPartnerFit? {
            let raw = Data(#"{"code":"USDEMO","typeName":"Qualifier","dateStart":"\#(start)"}"#.utf8)
            let event = try JSONDecoder().decode(FTCEvent.self, from: raw)
            return AcceptedPartnerFit.eligible(season: 2026, event: event, captains: captains, cutoff: cutoff)
        }
        let unavailable = try [eligible("2026-11-21"), eligible("2027-01-15", 6),
                               eligible("2027-01-15", 4, AcceptedPartnerFit.fittedAt)]
        precondition(unavailable.allSatisfy { $0 == nil })
        let teams = fixture.ranked.enumerated().map { AllianceStrategy.TeamInput(team: $0.element, rank: $0.offset + 1, matches: 5) }
        var input = AllianceStrategy.Inputs(rules: .init(), teams: teams, us: fixture.ranked.last!, captains: 4,
            slots: nil, finalRanks: true, features: fixture.profile(), acceptedFit: try eligible())
        let simulated = try AllianceStrategy.simulate(input, trials: 50)
        precondition(simulated.usesAcceptedFit && simulated.learned == nil)
        precondition(simulated.options.allSatisfy { $0.pickedUs == $0.offered })
        input.declineRate = 0.1
        let stress = try AllianceStrategy.simulate(input, trials: 50)
        precondition(!stress.usesAcceptedFit)
        input.declineRate = 0
        input.features = nil
        let missing = try AllianceStrategy.simulate(input, trials: 50)
        precondition(!missing.usesAcceptedFit)
    }
}
