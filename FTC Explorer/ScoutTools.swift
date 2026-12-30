import Foundation

/// All model-selected lookups run against the same store and season as the app.
struct ScoutTools {
    let store = CompetitionStore.shared

    struct WorldLeader {
        let metric: RankingMetric
        let season: Int?

        // Only intercept standalone questions about the worldwide leader.
        // Comparisons, event filters, and references to previous answers go to the model.
        init?(_ question: String) {
            let normalized = question.lowercased().replacing(#/\s+/#, with: " ")
            let query = normalized.replacing(#/^(?:(?:which|what) (?:ftc )?team (?:is |has )?|who (?:is |has )?|show (?:me )?)/#,
                                              with: "")
            let leader = #/(?:the )?(?:best|highest|top)(?: (?:team|score))?(?: (?:in|by|for|at))? (n[ -]?opr|(?:total )?np[ -]+opr|autonomous opr|auto opr|tele-?op opr)(?: (?:worldwide|in the world|globally))?(?: (?:in |for )?([0-9]{4}))?[?!.]?/#
            guard let match = query.wholeMatch(of: leader)
            else { return nil }
            switch match.1 {
            case "autonomous opr", "auto opr": metric = .auto
            case "teleop opr", "tele-op opr": metric = .teleop
            default: metric = .np
            }
            season = match.2.flatMap { Int($0) }
        }
    }

    func worldLeader(_ lookup: WorldLeader, preview: (ScoutContext, String, [ScoutEvidence]) -> Void)
        async throws -> (ScoutContext, String, [ScoutEvidence]) {
        let saved = await RankingPage.saved(season: lookup.season, metric: lookup.metric)
        try Task.checkCancellation()
        let cached = saved.flatMap { try? leaderAnswer($0, saved: true) }
        if let (context, answer, sources) = cached { preview(context, answer, sources) }
        do {
            let page = try await store.leaderboard(season: lookup.season, metric: lookup.metric)
            return try leaderAnswer(page, saved: false)
        } catch {
            try Task.checkCancellation()
            if let cached { return cached }
            throw error
        }
    }

    private func leaderAnswer(_ page: RankingPage, saved: Bool) throws -> (ScoutContext, String, [ScoutEvidence]) {
        let leaders = page.rows.prefix { $0.rank == 1 }
        guard let first = leaders.first else {
            throw ScoutClarification("No \(page.metric.title) rankings have been published for \(page.season)–\(page.season + 1).")
        }
        let value = decimal(first.value)
        let season = "\(page.season)–\(page.season + 1)"
        let team = "Team #\(first.team)" + (first.name.map { $0.isEmpty ? "" : " (\($0))" } ?? "")
        let date = page.updated.formatted(date: .abbreviated, time: .shortened)
        let publication = saved ? "Saved rankings published \(date)" : "Published \(date)"
        let lead = leaders.count == 1 ? "ranks first" : "is tied for first"
        var answer = "\(team) \(lead) worldwide for \(page.metric.title) in \(season) with \(value). [1]"
        if saved { answer += "\n\n\(publication)." }
        let details = leaders.prefix(5).map { row in
            "#\(row.team) · \(decimal(row.value)) · \(row.event) · \(row.matches) matches"
        } + [publication]
        let source = ScoutEvidence(.calculated, page.season, "World rankings · \(page.metric.title)", details,
                                   .rankings(page.metric))
        let context = ScoutContext(teams: leaders.count == 1 ? [first.team] : [], season: page.season)
        return (context, answer, [source])
    }

    func lookup(_ request: ScoutRequest, question: String, chat: ScoutConversation, myTeam: Int,
                status: (String) -> Void) async throws -> (ScoutContext, [ScoutEvidence]) {
        let prior = chat.recentSources
        var context = chat.context
        if let position = request.source {
            guard position > 0, position <= prior.count else {
                throw ScoutClarification("Which result did you mean? Use a source number from the last answer.")
            }
            context = prior[position - 1].context
            if context.teams.isEmpty && context.season == chat.context.season {
                if let match = context.match {
                    context.teams = chat.context.teams.filter { team in
                        match.teams?.contains { $0.teamNumber == team } == true
                    }
                } else {
                    context.teams = chat.context.teams
                }
            }
        }
        if request.tools == [.previous] {
            guard !prior.isEmpty else { throw ScoutClarification("Which team, event or match should I look up first?") }
            return (context, request.source.map { [prior[$0 - 1]] } ?? prior)
        }
        let season: Int
        if let year = request.season ?? context.season ?? store.currentSeason {
            season = year
        } else {
            season = try await store.events(season: nil).season
        }
        guard (2019...9999).contains(season) else { throw FTCCompetitionError.invalidRequest }
        let known = [question, chat.recentContext, "My team \(myTeam)", context.label].joined(separator: "\n")
        let numbers = Set(known.split { !$0.isNumber }.compactMap { Int($0) })
        if let year = request.season, !numbers.contains(year), year != store.currentSeason {
            throw ScoutClarification("Which season should I check? Use the year it started.")
        }
        let names = try request.teams.map { name in
            guard ["we", "us", "my team", "our team"].contains(name.lowercased()) else { return name }
            guard myTeam > 0 else { throw ScoutClarification("Which team is yours? Enter its number or choose My team in Profile.") }
            return String(myTeam)
        }
        let teams = try await resolveTeams(names, season: season, known: numbers, status: status)
        let changedTeams = !teams.isEmpty && teams != context.teams
        let changedSeason = context.season != nil && context.season != season
        if !teams.isEmpty { context.teams = teams }
        context.season = season
        if changedSeason || (changedTeams && !chat.context.teams.isEmpty && request.source == nil) {
            context.event = nil
            context.match = nil
        } else if changedTeams, let match = context.match,
                  !teams.allSatisfy({ team in match.teams?.contains { $0.teamNumber == team } == true }) {
            context.match = nil
        }
        if request.tools.contains(.partners), context.teams.isEmpty, myTeam > 0 {
            context.teams = [myTeam]
        }
        let requestedEvent = request.event?.trimmingCharacters(in: .whitespacesAndNewlines)
        let eventName = requestedEvent.flatMap { $0.isEmpty ? nil : $0 } ?? context.event
        var event: FTCEvent?
        if let eventName, eventName.lowercased() != "all" {
            status("Finding the event…")
            event = try await resolveEvent(eventName, season: season, team: context.teams.first)
        } else if request.tools.contains(.schedule), let team = context.teams.first {
            status("Checking the team’s event schedule…")
            let now = Date.now
            let events = try await store.events(season: season, team: team).events
            event = events.filter {
                let end = SelectionTiming.eventSnapshot($0, playoffs: [], loadedAt: now).eventEnd
                return $0.upcoming || (end.map { $0 > now } ?? false)
            }.min { ($0.dateStart ?? "") < ($1.dateStart ?? "") }
            if event == nil {
                throw ScoutClarification("Team \(team) has no current or upcoming event listed for \(season).")
            }
        }
        if event?.code != context.event { context.match = nil }
        context.event = event?.code

        var evidence = [ScoutEvidence]()
        var seen = Set<ScoutLookup>()
        for tool in request.tools where seen.insert(tool).inserted {
            try Task.checkCancellation()
            switch tool {
            case .team, .performance:
                status("Checking team history…")
                guard !context.teams.isEmpty else { throw ScoutClarification("Which team should I look up? Enter its name or number.") }
                for team in context.teams {
                    let source = try await teamSummary(team, season: season, event: event, performance: tool == .performance)
                    evidence.append(source)
                }
            case .worldRanking:
                status("Checking world rankings…")
                evidence += try await rankings(teams: context.teams, season: season, metrics: request.metrics ?? [])
            case .event:
                guard let event else { throw missingEvent }
                let details = [event.dateLabel, event.typeName, event.venue, event.location, event.timezone]
                    .compactMap { $0 }.filter { !$0.isEmpty }
                evidence.append(.init(.official, season, "\(event.code) · \(event.title)", details, .event(event)))
            case .standings:
                status("Checking event standings…")
                guard let event else { throw missingEvent }
                let rows = try await store.rankings(event.code, season: season)
                evidence.append(standings(rows, event: event, season: season, teams: context.teams))
            case .matches, .schedule:
                status(tool == .schedule ? "Checking the match schedule…" : "Checking match results…")
                let results = try await matches(request, context: context, event: event, season: season, scheduled: tool == .schedule)
                if results.count == 1, case let .match(matchEvent, game) = results[0].destination {
                    event = matchEvent
                    context.event = matchEvent.code
                    context.match = game
                } else {
                    context.match = nil
                }
                evidence += results
            case .awards:
                status("Looking up awards…")
                evidence += try await awards(teams: context.teams, season: season, event: event)
            case .prediction:
                status("Running the match predictor…")
                evidence.append(try await prediction(teams: context.teams, season: season, match: context.match))
            case .partners:
                status("Simulating alliance selection…")
                guard let event else { throw missingEvent }
                evidence.append(try await partners(teams: context.teams, season: season, event: event))
            case .previous:
                if let position = request.source {
                    evidence.append(prior[position - 1])
                } else {
                    evidence += prior
                }
            case .terminology:
                evidence.append(.init(.method, season, "How FTC Explorer measures performance", [
                    "OPR estimates a robot’s offensive contribution from qualification alliance scores. NP excludes penalties.",
                    "DPR estimates opponent scoring. Lower is better, and a low DPR alone cannot prove defensive play.",
                    "World rankings take each team’s best eligible event for that metric. Records are wins–losses–ties.",
                    "TrueSkill models outcomes. The score model estimates points. Their forecasts can disagree."
                ]))
            case .footage:
                evidence.append(.init(.method, season, "Match footage", [
                    "Video analysis is unavailable. Match scores cannot establish a robot’s path, mechanism or cause of a miss."
                ]))
            }
        }
        guard !evidence.isEmpty else { throw ScoutClarification("Which team, event or match should I check?") }
        var ids = Set<UUID>()
        return (context, Array(evidence.filter { ids.insert($0.id).inserted }.prefix(8)))
    }

    private var missingEvent: ScoutClarification {
        ScoutClarification("Which tournament should I use? Include the event name or code, or open Ask from the event.")
    }

    private func resolveTeams(_ names: [String], season: Int, known: Set<Int>,
                              status: (String) -> Void) async throws -> [Int] {
        var teams = [Int]()
        var directory = [Team]()
        for name in names {
            let term = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            let identifier = term.replacing(#/^(?i:team\s+)?#?\s*/#, with: "")
            if let number = Int(identifier) {
                guard (1...99999).contains(number), known.contains(number) else {
                    throw ScoutClarification("Which team number did you mean?")
                }
                teams.append(number)
                continue
            }
            if directory.isEmpty {
                status("Searching the FIRST team directory…")
                var page = 1
                while true {
                    try Task.checkCancellation()
                    let response = try await store.teamPage(page, season: season)
                    directory += response.teams
                    guard page < response.pageTotal else { break }
                    page += 1
                }
            }
            let matches = directory.filter { $0.name.localizedStandardContains(term) || $0.nameFull?.localizedStandardContains(term) == true }
            let exact = matches.filter { $0.name.localizedCaseInsensitiveCompare(term) == .orderedSame ||
                $0.nameFull?.localizedCaseInsensitiveCompare(term) == .orderedSame }
            let candidates = exact.isEmpty ? matches : exact
            guard let team = candidates.first else { throw ScoutClarification("I couldn’t find “\(term)” in \(season). Try its team number.") }
            if candidates.count > 1 {
                let choices = candidates.prefix(4).map { "#\($0.id) \($0.name)" }
                throw ScoutClarification("Which team did you mean? " + choices.joined(separator: " · "))
            }
            teams.append(team.id)
        }
        guard Set(teams).count == teams.count else { throw ScoutClarification("Please use each team only once.") }
        return teams
    }

    private func resolveEvent(_ name: String, season: Int, team: Int?) async throws -> FTCEvent {
        if ["latest", "next"].contains(name.lowercased()) {
            guard let team else { throw missingEvent }
            let upcoming = name.lowercased() == "next"
            let events = try await store.events(season: season, team: team).events
                .filter { $0.start != nil && $0.upcoming == upcoming }
                .sorted { ($0.dateStart ?? "") < ($1.dateStart ?? "") }
            guard let event = upcoming ? events.first : events.last else {
                throw ScoutClarification("I couldn’t find that event on Team \(team)’s schedule for \(season).")
            }
            return event
        }
        let events = try await store.events(season: season).events
        if let event = events.first(where: { $0.code.caseInsensitiveCompare(name) == .orderedSame }) { return event }
        let candidates = events.filter { $0.matchesSearch(name) }
        if candidates.count == 1 { return candidates[0] }
        if candidates.isEmpty { throw ScoutClarification("I couldn’t find “\(name)” in \(season). Try the event code.") }
        let choices = candidates.prefix(4).map { "\($0.code) · \($0.title)" }
        throw ScoutClarification("Which event did you mean?\n" + choices.joined(separator: "\n"))
    }

    private func teamSummary(_ team: Int, season: Int, event: FTCEvent?, performance: Bool) async throws -> ScoutEvidence {
        let profile = try await store.team(team, season: season)
        let title = "#\(team) · \(profile.name)"
        if !performance {
            let events = try await store.events(season: season, team: team).events
            var lines = [profile.location]
            if let first = profile.rookieYear { lines.append("Rookie year \(first)") }
            if let name = profile.robotName { lines.append("Robot \(name)") }
            lines += events.sorted { ($0.dateStart ?? "") > ($1.dateStart ?? "") }.prefix(5)
                .map { "\($0.code) · \($0.title) · \($0.dateLabel)" }
            return .init(.official, season, title, lines.filter { !$0.isEmpty }, .team(team))
        }
        let history = try await store.history(team: team, season: season).filtered(eventCode: event?.code)
        let record = history.record
        var lines = [history.partial ? "Partial data" : "", "\(record.matches.count) recorded matches"]
        if let average = record.average, let high = record.highest {
            lines.append("W–L–T \(record.record) · Alliance average \(decimal(average)) · High \(high)")
            if record.matches.count >= 3 {
                let squared = record.matches.reduce(0.0) { $0 + pow(Double($1.points) - average, 2) }
                lines.append("Alliance score standard deviation \(decimal(sqrt(squared / Double(record.matches.count - 1))))")
            }
        }
        for entry in history.chronologicalEvents.reversed().filter(\.attended).prefix(3) {
            var items = [entry.event.code]
            if let rank = entry.ranking?.rank { items.append("Rank \(rank)") }
            if let ratings = entry.ratings {
                items.append("OPR \(ratings.opr.valueLabel)")
                items.append("DPR \(ratings.dpr.valueLabel)")
                for component in ratings.components where component.isPhaseTotal && component.estimate.points != nil {
                    items.append("\(component.label) OPR \(component.estimate.valueLabel)")
                }
                items.append("\(ratings.opr.teamMatches) quals")
                if ratings.coverage != .complete { items.append("Limited coverage") }
            }
            lines.append(items.joined(separator: " · "))
        }
        return .init(.calculated, season, title + (event.map { " · \($0.code)" } ?? ""),
                     lines.filter { !$0.isEmpty }, .team(team))
    }

    private func decimal(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    private func rankings(teams: [Int], season: Int, metrics: [ScoutMetric]) async throws -> [ScoutEvidence] {
        let selected = metrics.isEmpty ? [.overall] : metrics
        var sources = [ScoutEvidence]()
        var seen = Set<RankingMetric>()
        for metric in selected.map(\.ranking) where seen.insert(metric).inserted {
            let page = try await store.leaderboard(season: season, metric: metric)
            let rows = teams.isEmpty ? Array(page.rows.prefix(5)) : page.rows.filter { teams.contains($0.team) }
            var details = rows.map {
                "Team \($0.team) · rank \($0.rank) · \(decimal($0.value)) at \($0.event) · \($0.matches) matches"
            }
            for team in teams where !rows.contains(where: { $0.team == team }) {
                details.append("Team \(team) has no published entry")
            }
            details.append("Best eligible event · \(page.rows.count) teams · \(page.updated.formatted())")
            sources.append(.init(.calculated, season, "World · \(metric.title)", details, .rankings(metric)))
        }
        return sources
    }

    private func standings(_ rows: [FTCRanking], event: FTCEvent, season: Int, teams: [Int]) -> ScoutEvidence {
        let sorted = rows.filter { $0.rank != nil }.sorted { ($0.rank ?? 0) < ($1.rank ?? 0) }
        let selected = teams.isEmpty ? Array(sorted.prefix(6)) : sorted.filter { teams.contains($0.teamNumber ?? 0) }
        var details = selected.compactMap { row -> String? in
            guard let rank = row.rank, let team = row.teamNumber else { return nil }
            return "Rank \(rank) · Team \(team) \(row.teamName ?? "")" + (row.matchesPlayed.map { " · \($0) matches" } ?? "")
        }
        for team in teams where !selected.contains(where: { $0.teamNumber == team }) {
            details.append("No published rank for Team \(team)")
        }
        return .init(.official, season, "\(event.code) · Qualification standings",
                     details.isEmpty ? ["No matching published standings"] : details, .event(event))
    }

    private func awards(teams: [Int], season: Int, event: FTCEvent?) async throws -> [ScoutEvidence] {
        let events: [FTCEvent]
        if let event {
            events = [event]
        } else if let team = teams.first, teams.count == 1 {
            events = try await store.events(season: season, team: team).events.filter { !$0.upcoming }
                .sorted { ($0.dateStart ?? "") > ($1.dateStart ?? "") }
        } else { throw missingEvent }
        var results = [ScoutEvidence]()
        for event in events.prefix(6) {
            try Task.checkCancellation()
            let feed = try await store.eventAwards(event.code, season: season).value
            let awards = (feed?.awards ?? []).filter { teams.isEmpty || teams.contains($0.teamNumber ?? 0) }
            var lines = awards.prefix(10).map { award in
                award.name + (award.teamNumber.map { " · Team \($0)" } ?? "")
            }
            if lines.isEmpty { lines.append("No matching published awards found") }
            if awards.count > lines.count { lines.append("Showing \(lines.count) of \(awards.count) awards") }
            if events.count > 6 && results.isEmpty { lines.append("Only the six most recent events were checked") }
            results.append(.init(.official, season, "\(event.code) · Awards", lines, .awards(event)))
        }
        if results.isEmpty { throw ScoutClarification("I couldn’t find a past event for that team in \(season).") }
        return results
    }
}

extension ScoutEvidence {
    var context: ScoutContext {
        switch destination {
        case .team(let team), .intelligence(let team): .init(teams: [team], season: season)
        case .clip(let event, _), .scenarios(let event): .init(season: season, event: event)
        case .event(let event), .awards(let event): .init(season: season, event: event.code)
        case .selection(let event, let anchor): .init(teams: [anchor], season: season, event: event.code)
        case .match(let event, let match): .init(season: season, event: event.code, match: match)
        case .prediction(let red, let blue): .init(teams: red + blue, season: season)
        case .rankings, nil: .init(season: season)
        }
    }
}
