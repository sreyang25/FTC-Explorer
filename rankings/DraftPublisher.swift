import Foundation

// Built only by the draft workflow. Event checkpoints hold feature vectors and
// choice indices. The only public artifact is the dated, validated model.
private struct DraftCheckpoint: Codable {
    let season: Int
    let code, level: String
    let checked: Double
    let captains: Int?
    let sample: DraftLearning.Sample?

    func needsRefresh(_ event: FTCEvent, now: Date) -> Bool {
        guard level == DraftFeatures.level(event) else { return true }
        if let sample {
            guard sample.start == String((event.dateStart ?? "").prefix(10)),
                  sample.end == String((event.dateEnd ?? event.dateStart ?? "").prefix(10)) else { return true }
        }
        let days = (now.timeIntervalSince1970 - checked) / 86_400
        return days >= (sample == nil ? 3 : 14)
    }
}

private struct DraftSnapshot: Codable {
    let season: Int
    let level: String
    let captains: Int
    let through: String
    let model: DraftLearning.Model
}

private struct DraftCommand: Encodable {
    let p_season: Int
    var p_offset: Int?
    var p_events: [DraftCheckpoint]?
    var p_models: [DraftSnapshot]?
}

private struct DraftFeed: Decodable {
    struct Content: Decodable {
        let selections, alliances: [[String: FTCScoreValue]]?
    }
    let season: Int
    let eventCode: String
    let data: Content?
}

private struct Cohort: Hashable {
    let level: String
    let captains: Int
}

extension Server {
    private func draftRPC(_ command: DraftCommand) async throws -> Data {
        try await send("/rest/v1/rpc/ftc_publish_drafts", body: JSONEncoder().encode(command))
    }

    private func fetchDraft(_ event: FTCEvent, level: String, season: Int) async throws -> DraftCheckpoint {
        let code = event.code.uppercased()
        let prefix = "/functions/v1/ftc-api?season=\(season)&eventCode=\(code)&resource="
        func result(_ sample: DraftLearning.Sample?, captains: Int? = nil) -> DraftCheckpoint {
            DraftCheckpoint(season: season, code: code, level: level, checked: Date.now.timeIntervalSince1970,
                            captains: sample == nil ? nil : captains, sample: sample)
        }
        func feed(_ resource: String) async throws -> DraftFeed.Content? {
            do {
                let envelope: DraftFeed = try await read(prefix + resource)
                guard envelope.season == season, envelope.eventCode.uppercased() == code else {
                    throw PublicationError.invalidResponse(code)
                }
                return envelope.data
            } catch PublicationError.http(404, _) { return nil }
        }
        let log = try await feed("allianceSelection")?.selections ?? []
        let alliances: [[String: FTCScoreValue]]?
        do { alliances = try await feed("alliances")?.alliances }
        catch PublicationError.http(400, _) {
            // Older deployments provide only the detailed selections endpoint.
            alliances = nil
        }
        guard !log.isEmpty || !(alliances ?? []).isEmpty else {
            print("\(code) · excluded · missing invitation log and official alliances")
            return result(nil)
        }
        let standings: FTCEventRankings
        do { standings = try await read(prefix + "rankings") }
        catch PublicationError.http(404, _) { return result(nil) }
        guard standings.season == season, standings.eventCode.uppercased() == code else {
            throw PublicationError.invalidResponse(code)
        }
        let field = standings.rankings.filter { ($0.matchesPlayed ?? 0) > 0 }
        guard let captains = DraftFeatures.captainCount(season: season, field: field.count) else { return result(nil) }
        let (matches, breakdown) = try await qualifications(code, season: season)
        let sample = await DraftFeatures.sample(event: event, season: season, matches: matches,
            breakdown: breakdown, rankings: field, selections: log, alliances: alliances)
        if sample == nil {
            let fields = log.first?.keys.sorted().joined(separator: ",") ?? ""
            print("\(code) · rejected draft or qualification data · \(log.count) log rows · fields [\(fields)] · \(field.count) ranked teams · \(matches.count) matches")
        }
        return result(sample, captains: captains)
    }

    private func draftSamples(season: Int, force: Bool) async throws -> [Cohort: [DraftLearning.Sample]] {
        let list: FTCEventList = try await read("/functions/v1/ftc-api?resource=events&season=\(season)")
        guard list.season == season else { throw PublicationError.invalidResponse("season") }
        var checkpoints = [String: DraftCheckpoint]()
        while true {
            let data = try await draftRPC(DraftCommand(p_season: season, p_offset: checkpoints.count))
            let page = try JSONDecoder().decode([DraftCheckpoint].self, from: data)
            if page.isEmpty { break }
            for item in page {
                guard item.season == season, checkpoints.updateValue(item, forKey: item.code) == nil else {
                    throw PublicationError.invalidResponse("draft checkpoint")
                }
            }
        }

        let now = Date.now
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let parents = Set(list.events.compactMap { $0.divisionCode?.uppercased() })
        let grouped = Dictionary(grouping: list.events) { $0.code.uppercased() }
        var exclusions = [String: Int]()
        func exclude(_ reason: String) { exclusions[reason, default: 0] += 1 }
        var events = [FTCEvent]()
        for code in grouped.keys.sorted() {
            guard let items = grouped[code] else { continue }
            guard items.count == 1, let event = items.first else { exclude("duplicate event listing"); continue }
            guard !parents.contains(code) else { exclude("parent event with division listings"); continue }
            guard DraftFeatures.level(event) != nil else { exclude("unsupported event level"); continue }
            guard code.range(of: #"\A[A-Z0-9]{3,32}\z"#, options: .regularExpression) != nil else {
                exclude("invalid event code"); continue
            }
            guard let start = event.dateStart else { exclude("missing start date"); continue }
            // Unknown time zone: wait until the latest plausible local day has ended.
            day.timeZone = event.timezone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: -12 * 3600)
            let end = String((event.dateEnd ?? start).prefix(10))
            guard day.date(from: end) != nil else { exclude("invalid end date"); continue }
            guard end < day.string(from: now) else { exclude("not completed"); continue }
            events.append(event)
        }
        let due = events.filter { force || checkpoints[$0.code.uppercased()]?.needsRefresh($0, now: now) != false }
        print("Season \(season) · events found \(list.events.count) · completed event candidates \(events.count) · refreshing \(due.count)")
        for reason in exclusions.keys.sorted() { print("Season \(season) · excluded \(exclusions[reason]!) · \(reason)") }
        var failures = [String]()
        for index in stride(from: 0, to: due.count, by: 10) {
            var updates = [DraftCheckpoint]()
            for event in due[index..<min(index + 10, due.count)] {
                guard let level = DraftFeatures.level(event) else { continue }
                do {
                    let new = try await fetchDraft(event, level: level, season: season)
                    updates.append(new)
                    checkpoints[new.code] = new
                } catch PublicationError.http(let status, let path) where [401, 403, 429].contains(status) {
                    throw PublicationError.http(status, path)
                } catch {
                    print("Draft fetch failed for \(event.code) · \(error)")
                    failures.append(event.code)
                }
            }
            if !updates.isEmpty {
                _ = try await draftRPC(DraftCommand(p_season: season, p_events: updates))
            }
        }
        guard failures.isEmpty else { throw PublicationError.invalidResponse(failures.joined(separator: ",")) }

        var cohorts = [Cohort: [DraftLearning.Sample]]()
        for event in events {
            guard let checkpoint = checkpoints[event.code.uppercased()],
                  let count = checkpoint.captains, let sample = checkpoint.sample else { continue }
            cohorts[Cohort(level: checkpoint.level, captains: count), default: []].append(sample)
        }
        print("Season \(season) · \(cohorts.values.reduce(0) { $0 + $1.count }) usable drafts")
        let samples = cohorts.values.flatMap { $0 }
        for source in DraftLearning.Sample.LabelSource.allCases {
            print("Season \(season) · included \(samples.filter { $0.labelSource == source }.count) · \(source.rawValue) labels")
        }
        return cohorts
    }

    func updateDrafts(requested: Int?, force: Bool) async throws {
        let season = requested ?? 2026
        guard season == 2025 || season == 2026 else {
            throw PublicationError.invalidResponse("unsupported draft season")
        }
        let prior = try await draftSamples(season: 2025, force: force)
        // An explicit DECODE run prepares private checkpoints only.
        guard season == 2026 else { return }
        let cohorts = try await draftSamples(season: season, force: force)
        var snapshots = [DraftSnapshot]()
        for (cohort, samples) in cohorts {
            let earlier = prior[cohort] ?? []
            let history = DraftPublication.snapshots(samples, priorSeason: earlier)
            if let heldOut = samples.first(where: { $0.labelSource == .invitation && $0.code.uppercased() == DraftPublication.holdout }) {
                if let fit = history.last(where: { $0.through < heldOut.start }),
                   let metrics = DraftLearning.evaluate(fit.weights, on: [heldOut]) {
                    print("San Jose held out · fit through \(fit.through) · \(metrics)")
                    for pick in DraftPublication.selectionRanks(heldOut, model: fit) {
                        let bounds = pick.positions
                        let place = bounds.lowerBound == bounds.upperBound
                            ? String(bounds.lowerBound) : "\(bounds.lowerBound)–\(bounds.upperBound)"
                        print("San Jose invitation \(pick.invitation) · actual choice ranked \(place) of \(pick.available) available")
                    }
                } else { print("San Jose held out · insufficient eligible prior data") }
            }
            guard let model = history.last else {
                print("\(cohort) · no validated fit from \(samples.count) BIOBUZZ and \(earlier.count) DECODE events")
                continue
            }
            print("\(cohort) · \(history.count) snapshots · latest \(model.through) · \(model.selected) · \(model.validation)")
            print("Training · \(model.priorEvents) DECODE and \(model.trainingEvents - model.priorEvents) BIOBUZZ events")
            if let current = model.currentOnly { print("BIOBUZZ-only comparison · \(current)") }
            snapshots += history.map { fit in
                DraftSnapshot(season: season, level: cohort.level, captains: cohort.captains,
                              through: fit.through, model: fit)
            }
        }
        guard !snapshots.isEmpty else {
            print("No new draft models met validation criteria")
            return
        }
        for index in stride(from: 0, to: snapshots.count, by: 50) {
            let batch = Array(snapshots[index..<min(index + 50, snapshots.count)])
            _ = try await draftRPC(DraftCommand(p_season: season, p_models: batch))
        }
        let groupedSnapshots = Dictionary(grouping: snapshots) { Cohort(level: $0.level, captains: $0.captains) }
        for (cohort, models) in groupedSnapshots {
            let query = "season=eq.\(season)&level=eq.\(cohort.level)&captains=eq.\(cohort.captains)"
            let rows: [DraftSnapshot] = try await read("/rest/v1/draft_models?\(query)&order=through.desc,published.desc")
            for model in models {
                guard rows.first(where: { $0.through == model.through })?.model.weights == model.model.weights else {
                    throw PublicationError.invalidResponse("draft model unavailable to public reader")
                }
            }
        }
        print("Verified \(snapshots.count) published draft models")
    }
}
