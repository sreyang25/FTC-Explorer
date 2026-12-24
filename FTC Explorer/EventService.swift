import Foundation
import Supabase

nonisolated extension FTCAPIService {
    func fetchEvents(season: Int? = nil, teamNumber: Int? = nil) async throws -> FTCEventList {
        try await competition("events", season: season, teamNumber: teamNumber)
    }

    func fetchSchedule(eventCode: String, level: TournamentLevel = .qualification,
                       season: Int? = nil) async throws -> FTCEventSchedule {
        try await competition("schedule", season: season, eventCode: eventCode, level: level)
    }

    func fetchMatches(eventCode: String, level: TournamentLevel? = nil,
                      season: Int? = nil) async throws -> FTCMatchResults {
        try await competition("matches", season: season, eventCode: eventCode, level: level)
    }

    func fetchScores(eventCode: String, level: TournamentLevel,
                     season: Int? = nil) async throws -> FTCScoreDetails {
        try await competition("scores", season: season, eventCode: eventCode, level: level)
    }

    func fetchRankings(eventCode: String, season: Int? = nil) async throws -> FTCEventRankings {
        try await competition("rankings", season: season, eventCode: eventCode)
    }

    private func competition<Result: Decodable & Sendable>(
        _ resource: String, season: Int?, teamNumber: Int? = nil,
        eventCode: String? = nil, level: TournamentLevel? = nil
    ) async throws -> Result {
        var query = [URLQueryItem(name: "resource", value: resource)]
        if let season {
            guard (2019...9999).contains(season) else { throw FTCCompetitionError.invalidRequest }
            query.append(URLQueryItem(name: "season", value: String(season)))
        }
        if let teamNumber {
            guard (1...99999).contains(teamNumber) else { throw FTCError.invalidNumber }
            query.append(URLQueryItem(name: "teamNumber", value: String(teamNumber)))
        }
        if let eventCode {
            guard eventCode.range(of: #"\A[A-Za-z0-9]{3,32}\z"#, options: .regularExpression) != nil
            else { throw FTCCompetitionError.invalidRequest }
            query.append(URLQueryItem(name: "eventCode", value: eventCode))
        }
        if let level {
            query.append(URLQueryItem(name: "level", value: level.rawValue))
        }
        do {
            try Task.checkCancellation()
            return try await client.functions.invoke("ftc-api", options: .init(method: .get, query: query))
        } catch FunctionsError.httpError(let status, _) {
            switch status {
            case 400: throw FTCCompetitionError.invalidRequest
            case 401, 403: throw FTCCompetitionError.accessDenied
            case 404: throw FTCCompetitionError.notFound
            case 429: throw FTCError.rateLimited
            case 504: throw URLError(.timedOut)
            default: throw FTCCompetitionError.unavailable
            }
        } catch is DecodingError {
            throw FTCCompetitionError.invalidResponse
        } catch FunctionsError.relayError {
            throw FTCCompetitionError.unavailable
        }
    }
}

nonisolated enum FTCCompetitionError: LocalizedError {
    case invalidRequest, accessDenied, notFound, unavailable, invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidRequest: "Check the season, event code and tournament level."
        case .accessDenied: "Access to FTC competition data was denied."
        case .notFound: "No competition data was found for this event and season."
        case .unavailable: "Competition data is temporarily unavailable. Please try again later."
        case .invalidResponse: "Couldn’t read the competition data."
        }
    }
}
