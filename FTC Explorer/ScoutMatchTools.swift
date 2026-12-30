import Foundation

extension ScoutTools {
    func matches(_ request: ScoutRequest, context: ScoutContext, event: FTCEvent?, season: Int,
                 scheduled: Bool) async throws -> [ScoutEvidence] {
        let requestedLevel = request.playoff.map { $0 ? TournamentLevel.playoff : .qualification }
        let focused = context.match.flatMap { game -> FTCMatch? in
            guard request.listMatches != true, game.complete != scheduled,
                  request.match == nil || request.match == game.matchNumber,
                  requestedLevel == nil || requestedLevel == game.level,
                  request.playoffSeries == nil || request.playoffSeries == game.series else { return nil }
            return game
        }
        let number = request.match ?? focused?.matchNumber
        let series = request.playoffSeries ?? focused?.series
        let level = requestedLevel ?? focused?.level ?? (series != nil ? .playoff : nil)
        let candidates: [(FTCEvent, FTCMatch)]
        if let event {
            let games: [FTCMatch]
            if scheduled {
                games = try await store.schedule(event.code, season: season, level: level ?? .qualification)
                    .filter { !$0.complete }
                    .sorted { ($0.startTime ?? "") < ($1.startTime ?? "") }
            } else {
                let results = try await store.matches(event.code, season: season)
                games = results.filter(\.complete).sorted { ($0.actualStartTime ?? "") > ($1.actualStartTime ?? "") }
            }
            candidates = games.map { (event, $0) }
        } else if let team = context.teams.first, !scheduled, number == nil {
            let history = try await store.history(team: team, season: season)
            candidates = history.chronologicalEvents.reversed().flatMap { entry in
                entry.chronologicalMatches.reversed().map { (entry.event, $0.match) }
            }
        } else {
            throw ScoutClarification("Which event should I check for that match? Include the event code or open Ask from the schedule.")
        }
        let filtered = candidates.filter { _, game in
            (number == nil || number == game.matchNumber) && (level == nil || level == game.level)
                && (series == nil || series == (game.series ?? 0))
                && context.teams.allSatisfy { team in game.teams?.contains { $0.teamNumber == team } == true }
        }
        if number != nil && filtered.count > 1 {
            throw ScoutClarification("Several matches have that number. Specify qualifications or the playoff series.")
        }
        guard !filtered.isEmpty else {
            throw ScoutClarification(scheduled ? "I couldn’t find an upcoming game in this schedule." : "I couldn’t find a matching published result. Check the event and match number.")
        }
        var sources = [ScoutEvidence]()
        let nextOnly = scheduled && request.tools.contains(.prediction)
        for (event, game) in filtered.prefix(nextOnly ? 1 : 5) {
            try Task.checkCancellation()
            var lines = Alliance.allCases.map { side in
                let score = game.score(side).map { " · \($0) points" } ?? ""
                let absent = game.members(side).filter { $0.noShow == true || $0.onField == false }.compactMap(\.teamNumber)
                let dq = game.members(side).filter { $0.dq == true }.compactMap(\.teamNumber)
                let flags = absent.map { "#\($0) off field" } + dq.map { "#\($0) DQ" }
                return "\(side.rawValue) \(game.numbers(side))\(score)" + flags.map { " · \($0)" }.joined()
            }
            if game.complete, (game.redWins == true) != (game.blueWins == true) {
                lines.append(game.redWins == true ? "Red won" : "Blue won")
            }
            if let start = game.actualStartTime ?? game.startTime { lines.append("Event time \(start.prefix(19))") }
            if let red = game.scoreRedAuto, let blue = game.scoreBlueAuto {
                lines.append("Alliance auto · Red \(red) · Blue \(blue)")
            }
            if filtered.count == 1, game.complete, let level = game.level,
               let feed = try? await store.scores(event.code, season: season, level: level),
               let breakdown = game.breakdown(in: feed)?.alliances {
                for scores in breakdown {
                    guard case .text(let color) = scores["alliance"] else { continue }
                    let fields = EventRatings.componentFields(season: season).compactMap { key, label -> String? in
                        guard case .number(let points) = scores[key] else { return nil }
                        return "\(label) \(points.formatted())"
                    }
                    if !fields.isEmpty { lines.append("\(color) · " + fields.joined(separator: ", ")) }
                }
            }
            sources.append(.init(.official, season, "\(event.code) · \(game.analyticsTitle)", lines, .match(event, game)))
        }
        return sources
    }

    func prediction(teams: [Int], season: Int, match: FTCMatch?) async throws -> ScoutEvidence {
        let red: [Int]
        let blue: [Int]
        if teams.count < 2, let match {
            red = match.members(.red).compactMap(\.teamNumber)
            blue = match.members(.blue).compactMap(\.teamNumber)
        } else {
            red = Array(teams.prefix(teams.count / 2))
            blue = Array(teams.dropFirst(teams.count / 2))
        }
        guard PredictionRequest(season: season, red: red, blue: blue, cutoff: .now).balanced else {
            throw ScoutClarification("Give me two different teams for a 1v1, or two teams per alliance for a 2v2.")
        }
        let result = try await store.prediction(red: red, blue: blue, season: season)
        let forecast = result.forecast
        var lines = ["Current model · \(forecast.matches) matches · \(result.loadedEvents) of \(result.listedEvents) events"]
        if let scores = forecast.scores { lines.append("Projected score · Red \(scores.red) · Blue \(scores.blue)") }
        if let odds = forecast.skills[PredictorEngine.provisionalModel]?.outcomes.percentages {
            lines.append("TrueSkill · Red \(odds[2])% · Draw \(odds[1])% · Blue \(odds[0])%")
        }
        if let odds = forecast.distribution?.probabilities.percentages {
            lines.append("Score model · Red \(odds[2])% · Draw \(odds[1])% · Blue \(odds[0])%")
        }
        if lines.count == 1 { lines.append("Insufficient match history for a projection") }
        let names = { (ids: [Int]) in ids.map(String.init).joined(separator: " + ") }
        return .init(.forecast, season, "Red \(names(red)) vs Blue \(names(blue))", lines, .prediction(red, blue))
    }

    func partners(teams: [Int], season: Int, event: FTCEvent) async throws -> ScoutEvidence {
        guard let anchor = teams.first else {
            throw ScoutClarification("Which team would be choosing a partner at \(event.code)?")
        }
        let snapshot = try await store.selectionSnapshot(event: event, season: season, includePrior: false)
        let field = snapshot.teams.map(\.id)
        guard teams.allSatisfy(field.contains) else {
            throw ScoutClarification("I couldn’t verify that lineup in the published field for \(event.code).")
        }
        let timing = snapshot.timing
        let cutoff = timing.cutoff(for: timing.defaultMode)
        let analysis = try await AllianceSelection.prepare(snapshot.checkpoints, season: season, event: event.code,
                                                            cutoff: cutoff, snapshotDate: snapshot.loadedAt)
        let candidates = teams.count > 1 ? Array(teams.dropFirst()) : field
        let ranked = analysis.ranking(anchor: anchor, candidates: candidates)
        var lines = ["\(analysis.matches) qualifying matches · \(timing.defaultMode.rawValue)"]
        for item in ranked.filter({ $0.expected != nil }).prefix(3) {
            if let score = item.expected {
                lines.append("With #\(item.id) · \(score) projected points · \(item.sharedMatches) past matches together")
            }
        }
        if lines.count == 1 { lines.append("Insufficient evidence to project pair scores") }
        if AdvancementRules.forSeason(season) != nil {
            let data = try await store.strategyEvent(event, season: season, snapshot: snapshot, analysis: analysis,
                                                    us: anchor, permitCurrent: cutoff == timing.loadedAt)
            if let captains = data.captains, !data.standingsConflict, data.ranks[anchor] != nil {
                let participants = data.teams.map { row in
                    var member = row
                    if member.eligible == nil { member.eligible = true }
                    return member
                }
                let report = try await AllianceStrategy.prepare(analysis, teams: participants, us: anchor,
                    captains: captains, slots: data.allocation?.slots, absent: [], finalRanks: data.finalRanks,
                    assumeNoAwards: false, simulateAdvancement: !data.division && AdvancementRules.EventLevel(event.typeName) != .other,
                    declineRate: data.observedDeclineRate ?? 0, history: data.history)
                if report.trials > 0 {
                    lines.append("Captain in \(report.captained) of \(report.trials) simulated drafts")
                    if let range = report.baseline {
                        lines.append("Simulated advancement \(range.lowerBound.formatted(.percent))–\(range.upperBound.formatted(.percent))")
                        if data.teams.contains(where: { $0.eligible == nil }) {
                            lines.append("Unverified teams assumed eligible")
                        }
                    }
                    for option in report.options where teams.dropFirst().contains(option.id) {
                        lines.append("Paired with #\(option.id) in \(option.paired) of \(report.trials) simulations")
                        if let range = option.ourAdvancement {
                            lines.append("Advancement if paired with #\(option.id) · \(range.lowerBound.formatted(.percent))–\(range.upperBound.formatted(.percent))")
                        }
                    }
                }
            }
        }
        if !snapshot.issues.isEmpty { lines.append("Partial event data") }
        return .init(.forecast, season, "#\(anchor) · \(event.code) · Partner analysis", lines, .selection(event, anchor))
    }
}
