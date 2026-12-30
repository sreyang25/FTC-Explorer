import Foundation

nonisolated struct SelectionSnapshot: Sendable {
    struct Target: Identifiable, Sendable {
        let id: PredictorMatchID
        let label: String
        let start: Date
    }

    let teams: [SelectionTeam]
    let checkpoints: [SelectionCheckpoint]
    let targets: [Target]
    let timing: SelectionTiming
    var loadedAt: Date { timing.loadedAt }
    let issues: [String]
    let exclusions: Int
    var savedStrategy: StrategyEventData? = nil
}

extension CompetitionStore {
    func selectionSnapshot(event: FTCEvent, season: Int, includePrior: Bool) async throws -> SelectionSnapshot {
        async let selected = loadPredictorEvent(event, year: season, qualificationsOnly: true)
        async let qualification = try? schedule(event.code, season: season, level: .qualification)
        async let playoff = try? schedule(event.code, season: season, level: .playoff)
        async let standings = try? rankings(event.code, season: season)
        let (result, scheduled, playoffs, ranked) = try await (selected, qualification, playoff, standings)
        try Task.checkCancellation()
        var issues: [String] = []
        if result.failure != nil { issues.append("Event results could not be loaded.") }
        if result.missingDetails > 0 { issues.append("The qualification scoring breakdown is missing.") }
        if scheduled == nil { issues.append("The qualification schedule could not be loaded.") }
        if playoffs == nil { issues.append("The playoff schedule could not be loaded.") }
        if ranked == nil { issues.append("Standings could not be loaded.") }

        var roster: [Int: SelectionTeam] = [:]
        func add(_ number: Int?, name: String?) {
            guard let number, number > 0 else { return }
            let cleaned = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            roster[number] = SelectionTeam(id: number,
                name: cleaned.flatMap { $0.isEmpty ? nil : $0 } ?? roster[number]?.name)
        }
        for game in result.matches + (scheduled ?? []) + (playoffs ?? []) {
            for team in game.teams ?? [] { add(team.teamNumber, name: team.teamName) }
        }
        for row in ranked ?? [] { add(row.teamNumber, name: row.teamName) }
        let teams = roster.values.sorted { $0.id < $1.id }
        recordSelection(result, season: season)
        var codes: Set<String> = [event.code.uppercased()]
        var exclusions = result.collection?.exclusions.values.reduce(0, +) ?? 0

        var targets: [PredictorMatchID: SelectionSnapshot.Target] = [:]
        for match in (scheduled ?? []) + result.matches {
            guard match.level == .qualification, let number = match.matchNumber, number > 0,
                  let start = PredictorTimestamp.parse(match.actualStartTime ?? match.startTime,
                    timezone: event.timezone) else { continue }
            let id = PredictorMatchID(season: season, event: event.code.uppercased(),
                level: .qualification, series: match.series ?? 0, number: number)
            let earliest = min(start, targets[id]?.start ?? start)
            targets[id] = .init(id: id, label: match.description ?? "Qualification \(number)", start: earliest)
        }

        if includePrior {
            var priorEvents: [String: FTCEvent] = [:]
            var failedListings = 0
            let firstDay = event.dateStart.map { String($0.prefix(10)) }
            // Bound FIRST requests and merge event codes across all participant histories.
            for batch in stride(from: 0, to: teams.count, by: 4) {
                try Task.checkCancellation()
                try await withThrowingTaskGroup(of: FTCEventList?.self) { tasks in
                    for team in teams[batch..<min(batch + 4, teams.count)] {
                        tasks.addTask { try? await self.events(season: season, team: team.id) }
                    }
                    for try await listing in tasks {
                        guard let listing else { failedListings += 1; continue }
                        for prior in listing.events {
                            let code = prior.code.uppercased()
                            guard code != event.code.uppercased(), let firstDay,
                                  let end = prior.dateEnd ?? prior.dateStart,
                                  String(end.prefix(10)) < firstDay, !prior.upcoming else { continue }
                            priorEvents[code] = prior
                        }
                    }
                }
            }
            if failedListings > 0 { issues.append("\(failedListings) team event histories could not be loaded.") }
            let ordered = priorEvents.values.sorted { $0.code < $1.code }
            var failedEvents = 0, missingDetails = 0
            for batch in stride(from: 0, to: ordered.count, by: 2) {
                try Task.checkCancellation()
                try await withThrowingTaskGroup(of: PredictorEventLoad.self) { tasks in
                    for prior in ordered[batch..<min(batch + 2, ordered.count)] {
                        tasks.addTask { try await self.loadPredictorEvent(prior, year: season, qualificationsOnly: true) }
                    }
                    for try await prior in tasks {
                        codes.insert(prior.code)
                        if let collection = prior.collection {
                            recordSelection(prior, season: season)
                            exclusions += collection.exclusions.values.reduce(0, +)
                        } else {
                            failedEvents += 1
                        }
                        missingDetails += prior.missingDetails
                    }
                }
            }
            if failedEvents > 0 { issues.append("\(failedEvents) prior event results could not be loaded.") }
            if missingDetails > 0 { issues.append("\(missingDetails) prior event scoring breakdowns are missing.") }
        }
        try Task.checkCancellation()
        let now = Date.now
        return SelectionSnapshot(teams: teams, checkpoints: selectionCheckpoints(season: season, codes: codes),
            targets: targets.values.sorted { ($0.start, $0.id) < ($1.start, $1.id) },
            timing: .eventSnapshot(event,
                playoffs: result.matches.filter { $0.level == .playoff } + (playoffs ?? []), loadedAt: now),
            issues: issues, exclusions: exclusions)
    }
}
