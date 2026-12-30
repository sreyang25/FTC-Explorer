import Foundation

struct Replay: Decodable {
    let event: FTCEvent
    let games: [FTCMatch]
    let season, maximum: Int
}

@main struct CompanionChecks {
    static func main() async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let events = try JSONDecoder().decode([Replay].self, from: data)
        var runs = 0
        var observed = 0
        var possible = 0
        for (index, replay) in events.enumerated() {
            var s = EventSnapshot(event: replay.event, season: replay.season)
            s.fixtures = replay.games
            s.reconcile()
            try require(
                try JSONDecoder().decode(EventSnapshot.self, from: JSONEncoder().encode(s)).games == s.games)
            let games = s.games
            var live = 0
            var eligible = 0
            for team in s.field {
                runs += 1
                let jobs = s.assignments(team: team, known: [], scouts: 1)
                var taken = Set<String>()
                let ours = games.indices.filter { games[$0].roster.contains(team) }
                let available = games.indices.filter { i in !ours.contains { (i...i + 2).contains($0) } }
                for i in ours {
                    for partner in games[i].partners(team) {
                        if available.contains(where: { $0 < i && games[$0].roster.contains(partner) }) {
                            eligible += 1
                        }
                        if jobs.contains(where: { job in
                            guard let match = job.watch, job.team == partner, let j = games.firstIndex(of: match)
                            else { return false }
                            return j < i
                        }) {
                            live += 1
                        }
                    }
                }
                for job in jobs {
                    guard let watch = job.watch else { continue }
                    precondition(taken.insert(watch.startTime ?? watch.matchKey).inserted)
                    precondition(
                        watch.roster.contains(job.team) && available.contains(games.firstIndex(of: watch)!))
                    if let target = job.target {
                        precondition(games.firstIndex(of: watch)! < games.firstIndex(of: target)!)
                    }
                }
            }
            if index == 1 { precondition(live == 64 && eligible == 65) }
            observed += live
            possible += eligible
            print(s.id, live, "of", eligible, "joint maximum", replay.maximum)
            let first = games[0]
            let robot = first.roster[0]
            var item = ScoutObservation(season: s.season, event: s.event.code, match: first.matchKey, team: robot)
            item.facts["auto"] = "Success"
            precondition(item.valid(in: s))
            let facts = RobotIntelligence.summary(
                team: robot, season: s.season, reports: [item, item], community: [])
            precondition(facts == ["Auto routine · Success 1/1"])
            var changed = item
            changed.facts["auto"] = "Failed"
            precondition(
                RobotIntelligence.summary(team: robot, season: s.season, reports: [item, changed], community: [])
                    .isEmpty)
            changed.facts["auto"] = "Impossible"
            precondition(!changed.valid(in: s))
            if index == 1 {
                let choices = Dictionary(uniqueKeysWithValues: games.map { ($0.matchKey, "Tie") })
                let projection = await RankingProjection.simulate(s, team: robot, choices: choices, bonuses: [:])
                precondition(projection?.range == 1...s.field.count)
                precondition(projection?.rows.allSatisfy { $0.score == 1 } == true)
            }
        }
        let maximum = events.map(\.maximum).reduce(0, +)
        print("Joint capacity", observed, "of", maximum)
        precondition(observed <= maximum && observed * 100 >= maximum * 95)
        print(
            events.count, "events,", runs, "team schedules,", observed, "/", possible,
            "individually feasible partner opportunities")
    }
    static func require(_ test: Bool) throws { precondition(test) }
}
