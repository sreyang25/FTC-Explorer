import Foundation
import Supabase

nonisolated struct FTCAPIService: Sendable {
    let client: SupabaseClient

    private struct OutreachRequest: Encodable, Sendable {
        let p_teams: [Int]
        let p_start: String
        let p_final: Bool
        let p_cutoff: Double
    }

    func outreachSnapshot(teams: [Int], start: String, final: Bool, cutoff: Date) async throws -> Outreach.Snapshot? {
        let request = OutreachRequest(p_teams: teams, p_start: start, p_final: final, p_cutoff: cutoff.timeIntervalSince1970)
        let rows: [Outreach.Snapshot] = try await client.rpc("ftc_outreach", params: request).execute().value
        return rows.first
    }

    func draftSnapshot(season: Int, level: String, captains: Int, before day: String,
                       cutoff: Date) async throws -> PublishedDraftModel? {
        let rows: [PublishedDraftModel] = try await client.from("draft_models").select()
            .eq("season", value: season).eq("level", value: level).eq("captains", value: captains)
            .lt("through", value: day).lt("published", value: cutoff.timeIntervalSince1970)
            .order("through", ascending: false).order("published", ascending: false)
            .limit(1).execute().value
        return rows.first
    }

    func fetchRankingPage(season: Int?, metric: RankingMetric) async throws -> RankingPage {
        let query = client.from("world_rankings").select().eq("metric", value: metric.rawValue)
        if let season { _ = query.eq("season", value: season) }
        do {
            let pages: [RankingPage] = try await query.order("season", ascending: false)
                .limit(1).execute().value
            return try RankingPage.publishedPage(pages, season: season, metric: metric)
        } catch let error as PostgrestError {
            throw LeaderboardError.database(code: error.code)
        }
    }

    func fetchRankingSeasons() async throws -> [Int] {
        struct Published: Decodable { let season: Int }
        let seasons: [Published] = try await client.from("world_rankings").select("season")
            .eq("metric", value: "np").order("season", ascending: false).execute().value
        return seasons.map(\.season)
    }

    func fetchTeam(number: Int, season: Int? = nil) async throws -> Team {
        guard number > 0 else { throw FTCError.invalidNumber }
        let response = try await request("teamNumber", value: number, season: season)
        guard let team = response.teams.first(where: { $0.id == number }) else {
            throw FTCError.notFound
        }
        return team
    }

    func fetchTeams(page: Int, season: Int? = nil) async throws -> TeamPage {
        let response = try await request("page", value: page, season: season)
        guard response.pageCurrent == page else { throw FTCError.invalidResponse }
        return response
    }

    private struct Failure: Decodable {
        let status: Int?
        let error: String?
    }

    private func request(_ parameter: String, value: Int, season: Int? = nil) async throws -> TeamPage {
        var query = [URLQueryItem(name: parameter, value: String(value))]
        if let season { query.append(URLQueryItem(name: "season", value: String(season))) }
        let lookup = parameter == "teamNumber"
        do {
            // The SDK supplies apikey and attaches a bearer JWT when a session exists.
            let response: TeamPage = try await client.functions.invoke(
                "ftc-api",
                options: .init(method: .get, query: query)
            )
            guard response.success else { throw FTCError.unavailable }
            guard season == nil || response.season == season else { throw FTCError.invalidResponse }
            return response
        } catch FunctionsError.httpError(let code, let data) {
            switch code {
            case 401, 403: throw FTCError.unauthorized
            case 429: throw FTCError.rateLimited
            default:
                let failure = try? JSONDecoder().decode(Failure.self, from: data)
                if lookup, failure?.error == "Invalid team number" { throw FTCError.invalidNumber }
                if lookup, failure?.status == 404 { throw FTCError.notFound }
                if lookup, failure?.status == 400 { throw FTCError.lookupRejected }
                throw FTCError.unavailable
            }
        } catch is DecodingError {
            throw FTCError.invalidResponse
        } catch FunctionsError.relayError {
            throw FTCError.unavailable
        }
    }
}

nonisolated enum FTCError: LocalizedError {
    case invalidNumber, notFound, lookupRejected, unauthorized, rateLimited, unavailable, invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidNumber: "Enter a valid FTC team number."
        case .notFound: "No team found for that number."
        case .lookupRejected: "FIRST couldn’t look up this team. Check the number or try again."
        case .unauthorized: "Access to FTC teams was denied. Check your Supabase session or app configuration."
        case .rateLimited: "Too many requests. Wait a moment and try again."
        case .unavailable: "The FTC team service is unavailable. Please try again later."
        case .invalidResponse: "Couldn’t read the team data. Please try again later."
        }
    }
}
