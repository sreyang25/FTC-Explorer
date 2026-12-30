import Foundation

enum PublicationError: Error {
    case configuration, invalidResponse(String), noResults, http(Int, String)
}

private final class DirectRequests: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct Server: Sendable {
    private let session = URLSession(configuration: .ephemeral, delegate: DirectRequests(), delegateQueue: nil)
    private let base = ProjectEndpoint.url
    private let token: String

    init(readOnly: Bool = false) throws {
        if readOnly { token = ""; return }
        guard let token = ProcessInfo.processInfo.environment["RANKINGS_PUBLISHER_TOKEN"],
              token.count == 64, token.allSatisfy(\.isHexDigit)
        else { throw PublicationError.configuration }
        self.token = token
    }

    func send(_ path: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL,
              url.host == base.host else { throw PublicationError.configuration }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue(ProjectEndpoint.publishableKey, forHTTPHeaderField: "apikey")
        if let body {
            guard !token.isEmpty, ["/rest/v1/rpc/ftc_publish", "/rest/v1/rpc/ftc_publish_drafts",
                                    "/rest/v1/rpc/ftc_publish_outreach"].contains(path)
            else { throw PublicationError.configuration }
            request.setValue(token, forHTTPHeaderField: "x-ftc-publisher")
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for attempt in 0...2 {
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (200...299).contains(status) { return data }
                if status != 429 && status < 500 || attempt == 2 {
                    throw PublicationError.http(status, path)
                }
            } catch is URLError where attempt < 2 {}
            try await Task.sleep(for: .seconds(2 << attempt))
        }
        throw PublicationError.invalidResponse(path)
    }

    func read<T: Decodable>(_ path: String) async throws -> T {
        try JSONDecoder().decode(T.self, from: await send(path))
    }

    private struct Command: Encodable {
        let p_season: Int
        var p_offset: Int?
        var p_events: [EventResult]?
        var p_rankings: [RankingPage]?
    }

    private func publish(_ command: Command) async throws -> Data {
        try await send("/rest/v1/rpc/ftc_publish", body: JSONEncoder().encode(command))
    }

    func qualifications(_ code: String, season: Int) async throws -> ([FTCMatch], FTCScoreDetails?) {
        guard code.range(of: #"\A[A-Z0-9]{3,32}\z"#, options: .regularExpression) != nil
        else { throw PublicationError.invalidResponse(code) }
        let path = "/functions/v1/ftc-api?season=\(season)&eventCode=\(code)&level=qual&resource="
        let results: FTCMatchResults
        do {
            results = try await read(path + "matches")
        } catch PublicationError.http(404, _) {
            return ([], nil)
        }
        guard results.season == season, results.eventCode.uppercased() == code,
              results.level == .qualification else { throw PublicationError.invalidResponse(code) }
        let played = results.matches.contains { $0.level == .qualification && $0.complete }
        var breakdown: FTCScoreDetails?
        if played && EventRatings.supportsComponents(season: season) {
            do {
                let scores: FTCScoreDetails = try await read(path + "scores")
                guard scores.season == season, scores.eventCode.uppercased() == code,
                      scores.level == .qualification else { throw PublicationError.invalidResponse(code) }
                breakdown = scores
            } catch PublicationError.http(404, _) {
                // FIRST may publish match results before the component breakdown.
            }
        }
        return (results.matches, breakdown)
    }

    func fetch(_ code: String, season: Int) async throws -> EventResult {
        let (matches, breakdown) = try await qualifications(code, season: season)
        let samples = await EventRatings.worldwideSamples(season: season, eventCode: code,
                                                         matches: matches, breakdown: breakdown)
        return EventResult(season: season, code: code, checked: .now, samples: samples)
    }

    func update(requested: Int?, force: Bool) async throws {
        let suffix = requested.map { "&season=\($0)" } ?? ""
        let list: FTCEventList = try await read("/functions/v1/ftc-api?resource=events" + suffix)
        let season = list.season
        guard requested == nil || requested == season else { throw PublicationError.invalidResponse("season") }
        var prior = [String: EventResult]()
        while true {
            let data = try await publish(Command(p_season: season, p_offset: prior.count))
            let page = try JSONDecoder().decode([EventResult].self, from: data)
            if page.isEmpty { break }
            for item in page {
                guard item.season == season, prior.updateValue(item, forKey: item.code) == nil
                else { throw PublicationError.invalidResponse("checkpoint") }
            }
        }
        var seen = Set<String>()
        let events = list.events.filter { $0.eligibleForRankings && seen.insert($0.code.uppercased()).inserted }
        let now = Date.now
        let due = events.filter { force || $0.needsUpdate(prior[$0.code.uppercased()], now: now) }
        print("Season \(season) — refreshing \(due.count) of \(events.count) events")
        var failed = [String]()
        for start in stride(from: 0, to: due.count, by: 20) {
            let batch = due[start..<min(start + 20, due.count)]
            var updates = [EventResult]()
            for event in batch {
                let code = event.code.uppercased()
                do {
                    let result = try await fetch(code, season: season)
                    if let old = prior[code], old.estimates.contains(where: { key, values in
                        !values.isEmpty && result.estimates[key, default: []].isEmpty
                    }) { throw PublicationError.invalidResponse(code) }
                    updates.append(result)
                    prior[code] = result
                } catch PublicationError.http(let status, let path) where [401, 403, 429].contains(status) {
                    throw PublicationError.http(status, path)
                } catch {
                    print("Could not update \(code): \(error)")
                    failed.append(code)
                }
            }
            if !updates.isEmpty {
                _ = try await publish(Command(p_season: season, p_events: updates))
            }
            print("Checked \(start + batch.count) of \(due.count) events, \(failed.count) failed")
        }
        // Never replace a world field with a partially fetched season. Successful
        // events are checkpointed so the next job can resume after a failure.
        guard failed.isEmpty else { throw PublicationError.invalidResponse(failed.joined(separator: ",")) }
        let results = events.compactMap { prior[$0.code.uppercased()] }
        let pages = EventResult.publish(results, season: season, at: .now)
        guard pages.contains(where: { $0.metric == .np && !$0.rows.isEmpty }) else {
            throw PublicationError.noResults
        }
        guard pages.allSatisfy({ $0.valid(for: season, metric: $0.metric) })
        else { throw PublicationError.invalidResponse("invalid leaderboard") }
        _ = try await publish(Command(p_season: season, p_rankings: pages))
        // Verify the same public read the app uses, without the publisher token.
        let visible: [RankingPage] = try await read(
            "/rest/v1/world_rankings?season=eq.\(season)&metric=eq.np&limit=1")
        let np = try RankingPage.publishedPage(visible, season: season, metric: .np)
        guard let expected = pages.first(where: { $0.metric == .np }),
              abs(np.published - expected.published) < 0.001, np.rows.count == expected.rows.count
        else { throw PublicationError.invalidResponse("publication not visible to app") }
        print("Published \(season) — \(pages.map { "\($0.metric.rawValue) \($0.rows.count)" })")
    }
}

@main
struct Publisher {
    static func main() async throws {
        setbuf(stdout, nil)
        let env = ProcessInfo.processInfo.environment
        let input = env["RANKING_SEASON"] ?? ""
        let season = Int(input)
        guard input.isEmpty || (2019...9999).contains(season ?? 0) else { throw PublicationError.configuration }
        #if OUTREACH_PUBLISHER
        try await OutreachTraining.run(env)
        #elseif DRAFT_PUBLISHER
        try await Server().updateDrafts(requested: season, force: env["REBUILD"] == "true")
        #else
        try await Server().update(requested: season, force: env["REBUILD"] == "true")
        #endif
    }
}
