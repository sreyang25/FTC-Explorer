// See tests/run_swift_checks.sh for the standalone unit test build.
// Pass a directory containing live-<query>.json files from the deployed GET routes.
import Foundation

@main
struct CompetitionChecks {
    static func main() async throws {
        try await TeamRatingChecks.run()
        let decoder = JSONDecoder()
        let upcoming = """
        {"season":2026,"eventCode":"ABC","level":"qual","schedule":[
          {"matchNumber":1,"scoreRedFinal":null,"teams":[{"station":"Red1","teamNumber":null}]},
          {"matchNumber":2,"scoreRedFinal":0,"scoreBlueFinal":0}
        ]}
        """
        let schedule = try decoder.decode(FTCEventSchedule.self, from: Data(upcoming.utf8))
        precondition(schedule.schedule[0].scoreRedFinal == nil)
        precondition(schedule.schedule[1].scoreRedFinal == 0)
        let games = """
        [
          {"scoreRedFinal":5,"scoreBlueFinal":2,"teams":[{"teamNumber":7,"station":"Red1"}]},
          {"scoreRedFinal":5,"scoreBlueFinal":2,"teams":[{"teamNumber":7,"station":"Blue2"}]},
          {"scoreRedFinal":0,"scoreBlueFinal":0,"teams":[{"teamNumber":7,"station":"Blue1"}]},
          {"scoreRedFinal":9,"scoreBlueFinal":2,"teams":[{"teamNumber":7,"station":"Red1","onField":false}]},
          {"scoreRedFinal":null,"scoreBlueFinal":2,"teams":[{"teamNumber":7,"station":"Red1"}]}
        ]
        """
        let played = try decoder.decode([FTCMatch].self, from: Data(games.utf8))
        let summary = TeamRecord(matches: played.compactMap { TeamAppearance($0, team: 7) })
        precondition(summary.record == "1–1–1" && summary.highest == 5 && summary.average == 7.0 / 3)
        precondition(TeamRecord(matches: []).average == nil)
        print("Unplayed, zero scores, alliance sides, off-field teams and ties passed")
        guard CommandLine.arguments.count == 2 else { return }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var checked = Set<String>()
        var publishedEvents: [String: FTCMatchResults] = [:]
        var scoreFeeds: [String: FTCScoreDetails] = [:]
        var qualifier: [FTCMatch] = []
        var qualificationSchedule: [FTCMatch]?
        var breakdowns: [FTCScoreDetails] = []
        for file in files where file.lastPathComponent.hasPrefix("live-") && file.pathExtension == "json" {
            let data = try Data(contentsOf: file)
            struct Header: Decodable {
                let success: Bool
                let resource: String?
                let available: Bool?
            }
            let header = try decoder.decode(Header.self, from: data)
            precondition(header.success)
            let count: Int
            switch header.resource {
            case "events":
                count = try decoder.decode(FTCEventList.self, from: data).events.count
            case "schedule":
                let schedule = try decoder.decode(FTCEventSchedule.self, from: data)
                count = schedule.schedule.count
                if schedule.season == 2026, schedule.eventCode == "USCANOSJQ", schedule.level == .qualification {
                    qualificationSchedule = schedule.schedule
                }
            case "matches":
                let results = try decoder.decode(FTCMatchResults.self, from: data)
                count = results.matches.count
                if results.level == nil && count > 0 {
                    publishedEvents["\(results.season)/\(results.eventCode)"] = results
                }
                if results.season == 2026 && results.eventCode == "USCANOSJQ" && results.level == nil {
                    qualifier = results.matches
                }
            case "scores":
                let scores = try decoder.decode(FTCScoreDetails.self, from: data)
                count = scores.matchScores.count
                if scores.level == .qualification {
                    scoreFeeds["\(scores.season)/\(scores.eventCode)"] = scores
                }
                if scores.season == 2026 && scores.eventCode == "USCANOSJQ" { breakdowns.append(scores) }
                let encoded = try JSONEncoder().encode(scores)
                let source = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let result = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
                let sourceScores = source?["matchScores"] as? [[String: Any]]
                let resultScores = result?["matchScores"] as? [[String: Any]]
                for (before, after) in zip(sourceScores ?? [], resultScores ?? []) {
                    let original = before["alliances"] as? NSArray
                    precondition(original == after["alliances"] as? NSArray)
                }
            case "rankings":
                count = try decoder.decode(FTCEventRankings.self, from: data).rankings.count
            case nil:
                let page = try decoder.decode(TeamPage.self, from: data)
                count = page.teams.count
                precondition(count == page.teamCountPage)
            default: fatalError("Unknown resource")
            }
            if let available = header.available { precondition(available == (count > 0)) }
            checked.insert(header.resource ?? "teams")
            print(file.lastPathComponent, count)
        }
        for (key, event) in publishedEvents where ["2025/USCANOSJQ4", "2026/USCANOSJQ"].contains(key) {
            guard let scores = scoreFeeds[key], EventRatings.supportsComponents(season: event.season) else { continue }
            let samples = await EventRatings.worldwideSamples(season: event.season, eventCode: event.eventCode,
                                                             matches: event.matches, breakdown: scores)
            let result = EventResult(season: event.season, code: event.eventCode, checked: .now, samples: samples)
            let saved = try decoder.decode(EventResult.self, from: JSONEncoder().encode(result))
            let lists = EventResult.publish([saved], season: event.season, at: .now)
            precondition(lists.allSatisfy { $0.valid(for: event.season, metric: $0.metric) && !$0.rows.isEmpty })
            for row in lists.first(where: { $0.metric == .np })!.rows {
                // Only in these two games do the two phases account for the full non-penalty total.
                let auto = samples[.component("autoPoints")]![row.team]!
                let teleop = samples[.component("teleopPoints")]![row.team]!
                if row.observations == auto.allianceScores && row.observations == teleop.allianceScores {
                    precondition(abs(row.value - auto.points! - teleop.points!) < 1e-7)
                }
            }
            print("Saved FIRST event \(key) passed all four publication checks")
        }
        if !qualifier.isEmpty {
            let record = TeamRecord(matches: qualifier.compactMap { TeamAppearance($0, team: 7641) })
            precondition(record.record == "4–4–0" && record.matches.count == 8)
            precondition(record.average == 72.25 && record.highest == 90)
            for match in qualifier {
                let details = breakdowns.compactMap { match.breakdown(in: $0) }
                precondition(details.count == 1)
                for alliance in details[0].alliances ?? [] {
                    guard case .text(let name) = alliance["alliance"], let side = Alliance(rawValue: name),
                          case .number(let total) = alliance["totalPoints"] else { preconditionFailure() }
                    precondition(match.score(side) == Int(total))
                }
            }
            print("Team 7641 record, scores and all 32 match breakdowns passed")
            let ratings = await EventRatings.calculate(team: 7641, season: 2026, eventCode: "USCANOSJQ",
                                                       matches: qualifier, schedule: qualificationSchedule,
                                                       breakdown: breakdowns.first { $0.level == .qualification })
            precondition(ratings.coverage == .complete && ratings.usableMatches == 25)
            precondition(ratings.opr.teamMatches == 5 && ratings.dpr.allianceScores == 50)
            precondition(ratings.components.count == 9)
            for estimate in [ratings.opr, ratings.dpr] + ratings.components.map(\.estimate) {
                guard case .points = estimate.outcome else { preconditionFailure("Published ratings failed") }
            }
            print("Saved BIOBUZZ event ratings and score coverage passed")
        }
        precondition(checked == ["teams", "events", "schedule", "matches", "scores", "rankings"])
    }
}
