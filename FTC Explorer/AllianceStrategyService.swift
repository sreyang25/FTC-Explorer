import Foundation

extension CompetitionStore {
    func strategyEvent(
        _ event: FTCEvent, season: Int, snapshot: SelectionSnapshot, analysis: AllianceSelection,
        us: Int, permitCurrent: Bool
    ) async throws -> StrategyEventData {
        func visible<Value: Sendable>(_ response: ObservedResponse<Value>?) -> Value? {
            guard let response, StrategyDataScope.includes(observed: response.observed,
                cutoff: analysis.cutoff, permitCurrent: permitCurrent) else { return nil }
            return response.value
        }
        async let seasonEvents = try? observedEvents(season: season, team: nil)
        async let standings = try? observedRankings(event.code, season: season)
        async let rawSchedule = try? observedSchedule(event.code, season: season, level: .qualification)
        async let awardsFeed = try? eventAwards(event.code, season: season)
        async let rawPoints = try? advancementPoints(event.code, season: season)
        async let invitations = try? allianceInvitations(event.code, season: season)
        let listing = visible(await seasonEvents)?.events
        let officialRankings = visible(await standings)?.rankings ?? []
        let schedule = visible(await rawSchedule)?.schedule
        let currentAwards = visible(await awardsFeed).flatMap { $0 }?.awards ?? []
        let publishedPoints = visible(await rawPoints).flatMap { $0 } ?? []
        let selectionRows = visible(await invitations).flatMap { $0 }?.selections
        let invitationCount = selectionRows?.count
        try Task.checkCancellation()

        let parent = event.divisionCode.flatMap { $0.isEmpty ? nil : $0 }
        let parentCode = parent ?? event.code
        let children = listing?.filter {
            $0.code.caseInsensitiveCompare(parentCode) != .orderedSame
                && $0.divisionCode?.caseInsensitiveCompare(parentCode) == .orderedSame
        } ?? []
        let division = parent != nil || !children.isEmpty
        let aggregate = parent == nil && !children.isEmpty

        let official = visible(try? await advancementAllocation(parentCode, season: season)).flatMap { $0 }
        let advancingEvent = official?.advancesTo.flatMap { $0.isEmpty ? nil : $0 }
        var allocation = official?.slots.flatMap { slots -> StrategyEventData.Allocation? in
            guard (0...128).contains(slots), slots > 0 || advancingEvent != nil
                    || AdvancementRules.EventLevel(event.typeName) == .other else { return nil }
            return .init(slots: slots, destination: listing?.first { $0.code == advancingEvent }?.title ?? advancingEvent)
        }
        if allocation == nil, permitCurrent { allocation = try? await cachedPublicAllocation(parentCode, season: season) }

        let visibleGames = analysis.eventQualificationGames(event.code)
        let officialGames = Set(visibleGames.map(\.id.number))
        let scheduledIDs = Set((schedule ?? []).compactMap(\.matchNumber))
        let qualificationsComplete = (permitCurrent && snapshot.timing.defaultMode == .published)
            || (!scheduledIDs.isEmpty && scheduledIDs.isSubset(of: officialGames))
        var participants = Set(visibleGames.flatMap { $0.red + $0.blue })
            .union(officialRankings.compactMap { ($0.matchesPlayed ?? 0) > 0 ? $0.teamNumber : nil })
        if !qualificationsComplete {
            participants.formUnion((schedule ?? []).flatMap { ($0.teams ?? []).compactMap(\.teamNumber) })
        }
        var effectiveField: Int? = participants.isEmpty ? nil : participants.count
        if division {
            if aggregate || children.count != 2 || effectiveField == nil { effectiveField = nil }
            else if let sibling = children.first(where: { $0.code.caseInsensitiveCompare(event.code) != .orderedSame }),
                    let other = visible(try? await observedRankings(sibling.code, season: season)) {
                let counted = Set(other.rankings.compactMap { ($0.matchesPlayed ?? 0) > 0 ? $0.teamNumber : nil }).count
                effectiveField = counted >= 4 ? min(participants.count, counted) : nil
            } else { effectiveField = nil }
        }
        let rules = AdvancementRules.forSeason(season)
        let captains = effectiveField.flatMap { rules?.captainCount(qualificationTeams: $0) }
        let rankGroups = Dictionary(grouping: officialRankings.compactMap { row -> (Int, FTCRanking)? in
            guard let team = row.teamNumber, let rank = row.rank, rank > 0, participants.contains(team) else { return nil }
            return (team, row)
        }, by: \.0)
        let ranks = rankGroups.compactMapValues { $0.count == 1 ? $0.first?.1 : nil }
        let standingsConflict = ranks.count != participants.count || Set(ranks.values.compactMap(\.rank)) != Set(1...max(1, ranks.count))
        let finalRanks = !standingsConflict && qualificationsComplete
        async let preferenceModel = try? draftPreferences(event: event, season: season,
            captains: finalRanks && !division ? captains : nil, cutoff: analysis.cutoff)
        var actualAlliances: [AllianceDraft.Lineup]?
        if permitCurrent, finalRanks, let captains, !division {
            let rows = try? await officialAlliances(event.code, season: season).value?.alliances
            if let rows, !rows.isEmpty {
                actualAlliances = DraftFeatures.official(rows, captains: captains, participants: participants)
            } else if let selectionRows {
                let order = ranks.keys.sorted { (ranks[$0]?.rank ?? 0) < (ranks[$1]?.rank ?? 0) }
                actualAlliances = DraftFeatures.replay(ranked: order, captains: captains, selections: selectionRows)?.lineups
            }
        }
        var scheduledAppearances: [Int: Int] = [:]
        for match in schedule ?? [] {
            for member in match.teams ?? [] where member.surrogate != true {
                if let number = member.teamNumber { scheduledAppearances[number, default: 0] += 1 }
            }
        }

        let pointsGroups = Dictionary(grouping: publishedPoints, by: \.team)
        let points = pointsGroups.compactMapValues { $0.count == 1 ? $0.first?.standing : nil }
        let earlierEvents = (listing ?? []).filter { prior in
            guard let end = prior.dateEnd ?? prior.dateStart, let current = event.dateStart else { return false }
            return end.prefix(10) < current.prefix(10)
        }
        let earlierCodes = Set(earlierEvents.map { $0.code.uppercased() })
        var previouslyAdvanced: Set<Int> = []
        var priorStatusKnown = false
        if let advancingEvent, let source = visible(try? await advancementSources(advancingEvent, season: season)).flatMap({ $0 }),
           listing != nil {
            priorStatusKnown = true
            for feed in source {
                guard let code = feed.advancedFrom?.uppercased() else { priorStatusKnown = false; continue }
                guard code != parentCode.uppercased() else { continue }
                guard earlierCodes.contains(code) else {
                    if feed.advancement?.contains(where: \.occupied) == true {
                        let date = listing?.first { $0.code.uppercased() == code }?.dateStart
                        if date.map({ String($0.prefix(10)) }) == event.dateStart.map({ String($0.prefix(10)) })
                            || date == nil {
                            priorStatusKnown = false
                        }
                    }
                    continue
                }
                guard let rows = feed.advancement else { priorStatusKnown = false; continue }
                for row in rows where row.declined != true {
                    if row.occupied, let team = row.team { previouslyAdvanced.insert(team) }
                    else if (row.team ?? 0) > 0, (row.slot ?? 0) > 0 { priorStatusKnown = false }
                }
            }
        }

        var regions: [Int: String] = [:]
        if let first = visible(try? await advancementRoster(event.code, season: season, page: 1)).flatMap({ $0 }) {
            var pages = [first]
            let count = min(first.pageTotal ?? 1, 8)
            if count > 1 {
                for page in 2...count {
                    if let response = visible(try? await advancementRoster(event.code, season: season, page: page)).flatMap({ $0 }) {
                        pages.append(response)
                    }
                }
            }
            for team in pages.flatMap({ $0.teams ?? [] }) {
                if let region = team.homeRegion { regions[team.teamNumber] = region }
            }
        }

        var histories: [Int: [FTCEvent]] = [:]
        let orderedTeams = ranks.keys.sorted()
        if rules != nil && !division && !standingsConflict {
            for batch in stride(from: 0, to: orderedTeams.count, by: 4) {
                try Task.checkCancellation()
                await withTaskGroup(of: (Int, ObservedResponse<FTCEventList>?).self) { tasks in
                    for team in orderedTeams[batch..<min(batch + 4, orderedTeams.count)] {
                        tasks.addTask { (team, try? await self.observedEvents(season: season, team: team)) }
                    }
                    for await (team, response) in tasks {
                        histories[team] = visible(response)?.events
                    }
                }
            }
        }

        // FIRST event lists identify registrations. Confirm played qualifiers
        // before treating a registration as a consumed entry-level event.
        let priorEntries = Set(histories.values.joined().filter { prior in
            earlierCodes.contains(prior.code.uppercased()) && AdvancementRules.EventLevel(prior.typeName) == .entry
        }.map { $0.code.uppercased() }).sorted()
        var confirmed: [String: Set<Int>] = [:]
        for batch in stride(from: 0, to: priorEntries.count, by: 4) {
            try Task.checkCancellation()
            await withTaskGroup(of: (String, ObservedResponse<FTCEventRankings>?).self) { tasks in
                for code in priorEntries[batch..<min(batch + 4, priorEntries.count)] {
                    tasks.addTask { (code, try? await self.observedRankings(code, season: season)) }
                }
                for await (code, feed) in tasks {
                    let ranks = visible(feed)?.rankings
                    if let ranks, !ranks.isEmpty {
                        confirmed[code] = Set(ranks.compactMap { ($0.matchesPlayed ?? 0) > 0 ? $0.teamNumber : nil })
                    }
                }
            }
        }
        func competingHistory(_ team: Int) -> [FTCEvent]? {
            guard let history = histories[team] else { return nil }
            var entries: [FTCEvent] = [], unconfirmed = 0
            for prior in history {
                let code = prior.code.uppercased()
                if earlierCodes.contains(code), AdvancementRules.EventLevel(prior.typeName) == .entry {
                    if let field = confirmed[code] {
                        if field.contains(team) { entries.append(prior) }
                    } else {
                        unconfirmed += 1
                    }
                } else {
                    entries.append(prior)
                }
            }
            let competed = entries.filter {
                earlierCodes.contains($0.code.uppercased()) && AdvancementRules.EventLevel($0.typeName) == .entry
            }.count
            if competed < 3 && competed + unconfirmed >= 3 { return nil }
            return entries
        }

        // Earlier draft logs may provide an event-level decline frequency.
        // They never supply a captain-specific likelihood or use this
        // tournament's decisions to train its simulated draft.
        let historyCodes = Set(histories.values.joined().map { $0.code.uppercased() }).intersection(earlierCodes)
        let priorDrafts = earlierEvents.filter { historyCodes.contains($0.code.uppercased()) }
            .sorted { ($0.dateStart ?? "", $0.code) > ($1.dateStart ?? "", $1.code) }.prefix(8)
        var knownInvitations = 0, declines = 0
        for prior in priorDrafts {
            try Task.checkCancellation()
            guard let rows = visible(try? await allianceInvitations(prior.code, season: season)).flatMap({ $0 })?.selections else { continue }
            for row in rows {
                switch DraftFeatures.action(row) {
                case .accept: knownInvitations += 1
                case .decline: knownInvitations += 1; declines += 1
                default: break
                }
            }
        }

        var training = TournamentHistory()
        let sameLevel = earlierEvents.filter {
            AdvancementRules.EventLevel($0.typeName) == AdvancementRules.EventLevel(event.typeName)
                && ($0.divisionCode ?? "").isEmpty && $0.regionCode == event.regionCode
        }.sorted { ($0.dateStart ?? "", $0.code) > ($1.dateStart ?? "", $1.code) }
        let relevant = sameLevel.filter { historyCodes.contains($0.code.uppercased()) }
        let extra = sameLevel.filter { !historyCodes.contains($0.code.uppercased()) }
        let sample = Array((relevant + extra).prefix(24))
        if rules != nil && !division && !standingsConflict {
            for batch in stride(from: 0, to: sample.count, by: 4) {
                try Task.checkCancellation()
                await withTaskGroup(of: TournamentHistory.Sample?.self) { tasks in
                    for prior in sample[batch..<min(batch + 4, sample.count)] {
                        let cutoff = analysis.cutoff
                        tasks.addTask {
                            async let priorPoints = try? await self.advancementPoints(prior.code, season: season)
                            async let priorRanks = try? await self.observedRankings(prior.code, season: season)
                            guard let pointsFeed = await priorPoints, let rankFeed = await priorRanks,
                                  StrategyDataScope.includes(observed: max(pointsFeed.observed, rankFeed.observed),
                                      cutoff: cutoff, permitCurrent: permitCurrent),
                                  let rows = pointsFeed.value?.compactMap(\.standing), rows.count >= 4,
                                  let start = prior.dateStart else { return nil }
                            var ranks: [Int: Int] = [:]
                            for entry in rankFeed.value.rankings {
                                if let team = entry.teamNumber, let rank = entry.rank { ranks[team] = rank }
                            }
                            guard Set(rows.map(\.team)) == Set(ranks.keys), rows.count == ranks.count,
                                  Set(ranks.values) == Set(1...rows.count) else { return nil }
                            return .init(start: String(start.prefix(10)), end: String((prior.dateEnd ?? start).prefix(10)),
                                ranks: ranks, rows: rows)
                        }
                    }
                    for await item in tasks { if let item { training.events.append(item) } }
                }
            }
        }
        training.events.sort { ($0.start, $0.ranks.keys.min() ?? 0) < ($1.start, $1.ranks.keys.min() ?? 0) }
        let priorWinners = Set(training.events.flatMap { $0.rows.filter { $0.awards == 60 }.map(\.team) })

        // A provisional points feed can contain zeros before judging ends.
        let awardsFinal = snapshot.timing.defaultMode == .published && permitCurrent
            && points.values.contains { $0.awards > 0 }
        let inputs = orderedTeams.compactMap { team -> AllianceStrategy.TeamInput? in
            guard let row = ranks[team], let rank = row.rank else { return nil }
            let remaining = scheduledAppearances[team].flatMap { count in row.matchesPlayed.map { max(0, count - $0) } }
            let advanced = previouslyAdvanced.contains(team) ? true : (priorStatusKnown ? false : nil)
            let eligible = rules?.eligibleEntry(event: event, homeRegion: regions[team],
                entryHistory: competingHistory(team), alreadyAdvanced: advanced)
            var member = AllianceStrategy.TeamInput(team: team, rank: rank, remaining: remaining,
                officialPoints: points[team], eligible: eligible, alreadyAdvanced: advanced)
            if let region = regions[team], let host = event.regionCode {
                member.home = region.caseInsensitiveCompare(host) == .orderedSame
            }
            member.awardsFinal = awardsFinal
            member.previousInspire = AdvancementRules.EventLevel(event.typeName) == .entry && priorWinners.contains(team)
            if let award = currentAwards.first(where: { $0.teamNumber == team && $0.judged != nil }),
               let kind = award.judged {
                member.publishedAward = rules?.award(kind, place: award.place, field: participants.count, homeRegion: true)
                member.discretionaryAward = kind == .judgesChoice || award.place == 3 && kind != .inspire
                    || award.place == 2 && kind != .think && kind != .inspire && participants.count <= 40
            }
            return member
        }
        let advancers = official?.advancement.map { Set($0.filter(\.occupied).compactMap(\.team)) }
        training.draftModel = await preferenceModel
        try Task.checkCancellation()
        var predictions = [Outreach.Prediction]()
        if let captains, let date = event.dateStart, !standingsConflict,
           visibleGames.filter({ ($0.red + $0.blue).contains(us) }).count >= 3 {
            let remaining = finalRanks ? [] : Outreach.schedule(schedule ?? [], played: officialGames)
            if finalRanks || !remaining.isEmpty {
                let teams = participants.sorted()
                let cutoff = analysis.cutoff
                let start = String(date.prefix(10))
                let remote = try? await outreachSnapshot(teams: teams, start: start, final: finalRanks, cutoff: cutoff)
                let field = Outreach.Field(season: season, captains: captains, start: start, region: event.regionCode ?? "",
                    type: event.typeName ?? "", teams: teams, finalRanks: finalRanks ? ranks.compactMapValues(\.rank) : nil,
                    games: visibleGames, remaining: remaining)
                predictions = (try? await Task.detached {
                    if let remote {
                        let result = try Outreach.predict(remote, field: field, us: us, cutoff: cutoff)
                        if !result.isEmpty { return result }
                    }
                    guard let local = Outreach.bundledCatalog?.snapshot(
                        teams: teams, start: start, final: finalRanks, cutoff: cutoff
                    ) else { return [] }
                    return try Outreach.predict(local, field: field, us: us, cutoff: cutoff)
                }.value) ?? []
            }
        }
        try Task.checkCancellation()
        return .init(predictions: predictions, history: training, actualAlliances: actualAlliances, ranks: ranks, allocation: allocation, captains: captains, teams: inputs,
            finalRanks: finalRanks, division: division, standingsConflict: standingsConflict,
            historicalInvitations: knownInvitations,
            observedDeclineRate: knownInvitations >= 30 ? Double(declines) / Double(knownInvitations) : nil,
            currentInvitationCount: invitationCount, currentAdvancers: advancers)
    }

    func publicAllocation(_ event: String, season: Int) async throws -> StrategyEventData.Allocation? {
        guard (2019...9999).contains(season),
              event.range(of: #"\A[A-Za-z0-9]{3,32}\z"#, options: .regularExpression) != nil,
              let url = URL(string: "https://ftc-events.firstinspires.org/\(season)/\(event)") else { return nil }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10))
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.url?.host == url.host, let html = String(data: data, encoding: .utf8) else { return nil }
        return StrategyEventData.publishedAllocation(html)
    }
}

extension CompetitionStore {
    enum DraftPreview: Sendable {
        case forecast(Outreach.DraftForecast)
        case unavailable(String)
    }

    func draftPreview(event: FTCEvent, season: Int, snapshot: SelectionSnapshot, analysis: AllianceSelection,
                      absent: Set<Int>, permitCurrent: Bool) async throws -> DraftPreview {
        guard (event.divisionCode ?? "").isEmpty, DraftFeatures.level(event) != nil,
              let start = event.dateStart.map({ String($0.prefix(10)) }) else {
            return .unavailable("This forecast supports single-division tournaments.")
        }
        let games = analysis.eventQualificationGames(event.code)
        guard !games.isEmpty else {
            return .unavailable("The forecast needs qualification results.")
        }
        async let listing = try? observedEvents(season: season, team: nil)
        async let standings = try? observedRankings(event.code, season: season)
        async let schedule = try? observedSchedule(event.code, season: season, level: .qualification)
        func visible<Value: Sendable>(_ response: ObservedResponse<Value>?) -> Value? {
            guard let response, StrategyDataScope.includes(observed: response.observed,
                cutoff: analysis.cutoff, permitCurrent: permitCurrent) else { return nil }
            return response.value
        }
        if (await listing)?.value.events.contains(where: {
            $0.code.caseInsensitiveCompare(event.code) != .orderedSame
                && $0.divisionCode?.caseInsensitiveCompare(event.code) == .orderedSame
        }) == true {
            return .unavailable("This forecast supports single-division tournaments.")
        }
        let rankRows = visible(await standings)?.rankings.filter { ($0.matchesPlayed ?? 0) > 0 } ?? []
        let matches = visible(await schedule)?.schedule ?? []
        try Task.checkCancellation()

        let played = Set(games.map(\.id.number))
        let scheduled = Set(matches.compactMap(\.matchNumber))
        let complete = (permitCurrent && snapshot.timing.defaultMode == .published)
            || (!scheduled.isEmpty && scheduled.isSubset(of: played))
        let remaining = complete ? [] : Outreach.schedule(matches, played: played)
        let teams = Set(games.flatMap { $0.red + $0.blue } + remaining.flatMap { $0 }
            + rankRows.compactMap(\.teamNumber)).sorted()
        guard let captains = AllianceDraft.captainCount(season: season, field: teams.count) else {
            return .unavailable("The forecast needs a supported qualification field.")
        }

        var finalRanks: [Int: Int]?
        if complete {
            let rows = rankRows.compactMap { row -> (Int, Int)? in
                guard let team = row.teamNumber, let rank = row.rank else { return nil }
                return (team, rank)
            }
            guard rows.count == teams.count, Set(rows.map(\.0)).count == teams.count,
                  Set(rows.map(\.1)) == Set(1...teams.count) else {
                return .unavailable("The forecast is waiting for complete final standings.")
            }
            finalRanks = Dictionary(uniqueKeysWithValues: rows)
        } else if remaining.isEmpty {
            return .unavailable("The forecast needs the remaining qualification schedule.")
        }

        let cutoff = analysis.cutoff
        let field = Outreach.Field(season: season, captains: captains, start: start, region: event.regionCode ?? "",
            type: event.typeName ?? "", teams: teams, finalRanks: finalRanks, games: games, remaining: remaining)
        let (local, replay, history) = await Task.detached {
            let catalog = Outreach.bundledCatalog
            let local = catalog?.snapshot(teams: teams, start: start, final: complete, cutoff: cutoff)
            let replay = catalog.flatMap { start <= $0.through ? Outreach.bundledReplay : nil }
                .flatMap { $0.through < start ? $0 : nil }
            let history = replay == nil ? [] : catalog?.history ?? []
            return (local, replay, history)
        }.value
        try Task.checkCancellation()
        let forecast: Outreach.DraftForecast?
        if let local {
            forecast = try await Outreach.forecastDraft(local, field: field, absent: absent, cutoff: cutoff)
        } else if let replay {
            forecast = try await Outreach.forecastDraft(replay, field: field, history: history, absent: absent)
        } else if let remote = try? await outreachSnapshot(teams: teams, start: start, final: complete, cutoff: cutoff) {
            forecast = try await Outreach.forecastDraft(remote, field: field, absent: absent, cutoff: cutoff)
        } else {
            return .unavailable("No trained model from before this event is available.")
        }
        guard let forecast else {
            return .unavailable("The forecast needs more teams with at least three qualification matches.")
        }
        return .forecast(forecast)
    }
}
