import Foundation

// Preserve each feed's receipt time when reconstructing model inputs from SwiftData.
extension EventSnapshot {
    func savedSelection() -> SelectionSnapshot {
        let recorded = times["Results"] ?? updated
        let feeds = (scoreFeeds ?? [:]).compactMap { key, details -> (FTCScoreDetails, Date?)? in
            guard details.level == .qualification, let time = times["Scores · " + key] else { return nil }
            return (details, time)
        }
        let collection = PredictorCollection.collect(
            season: season, event: event,
            matches: results.filter { $0.level == .qualification }, observed: recorded, details: feeds,
            playoffSchedule: nil)
        let checkpoint = SelectionCheckpoint(
            event: event.code.uppercased(), observed: recorded, games: collection.games)
        let teams = field.map { robot in
            SelectionTeam(id: robot, name: ranks.first { $0.teamNumber == robot }?.teamName)
        }
        let targets = games.compactMap { g -> SelectionSnapshot.Target? in
            guard g.level == .qualification, let n = g.matchNumber,
                let time = PredictorTimestamp.parse(g.actualStartTime ?? g.startTime, timezone: event.timezone)
            else { return nil }
            return .init(
                id: .init(
                    season: season, event: event.code.uppercased(), level: .qualification, series: g.series ?? 0,
                    number: n),
                label: g.shortTitle, start: time)
        }
        let timing = SelectionTiming.eventSnapshot(
            event, playoffs: games.filter { $0.level == .playoff },
            loadedAt: max(updated, times.values.max() ?? updated).addingTimeInterval(0.001))
        return .init(
            teams: teams, checkpoints: [checkpoint], targets: targets, timing: timing, issues: issues,
            exclusions: collection.exclusions.values.reduce(0, +), savedStrategy: offlineStrategy())
    }
    private func offlineStrategy() -> StrategyEventData {
        var seen = [Int: FTCRanking]()
        var entrants = [AllianceStrategy.TeamInput]()
        for row in ranks {
            guard let robot = row.teamNumber, let rank = row.rank, rank > 0, seen[robot] == nil else { continue }
            seen[robot] = row
            let count = remaining.filter { $0.level == .qualification && $0.roster.contains(robot) }.count
            entrants.append(.init(team: robot, rank: rank, remaining: count, awardsFinal: false))
        }
        let division = !(event.divisionCode ?? "").isEmpty
        let schedule = games.filter { $0.level == .qualification }
        let conflict =
            seen.count != ranks.count || seen.isEmpty
            || Set(seen.values.compactMap(\.rank)) != Set(1...max(seen.count, 1))
            || !Set(schedule.flatMap(\.roster)).isSubset(of: Set(seen.keys))
        let count = division ? nil : AllianceDraft.captainCount(season: season, field: entrants.count)
        return .init(
            ranks: seen, allocation: allocation.map { .init(slots: $0, destination: nil) },
            captains: count, teams: entrants.sorted { $0.rank < $1.rank },
            finalRanks: !conflict && !schedule.isEmpty && schedule.allSatisfy(\.complete),
            division: division, standingsConflict: conflict, historicalInvitations: 0,
            observedDeclineRate: nil, currentInvitationCount: nil, currentAdvancers: nil)
    }
}
