import Foundation

nonisolated enum TournamentLevel: String, Codable, Sendable {
    case qualification = "qual"
    case playoff
}

nonisolated struct FTCEventList: Codable, Sendable {
    let season: Int
    let events: [FTCEvent]
}

nonisolated struct FTCEvent: Codable, Sendable {
    let eventId: String?
    let code: String
    let name: String?
    let divisionCode: String?
    let typeName: String?
    let regionCode: String?
    let leagueCode: String?
    let venue: String?
    let city: String?
    let stateprov: String?
    let country: String?
    let timezone: String?
    // FIRST supplies local timestamps without a UTC offset.
    let dateStart: String?
    let dateEnd: String?
}

nonisolated struct FTCEventSchedule: Codable, Sendable {
    let season: Int
    let eventCode: String
    let level: TournamentLevel
    let schedule: [FTCMatch]
}

nonisolated struct FTCMatchResults: Codable, Sendable {
    let season: Int
    let eventCode: String
    let level: TournamentLevel?
    let matches: [FTCMatch]
}

// Hybrid schedules and results share a match identity. Scheduled matches may
// have no results yet, and the results feed omits scheduled start times.
nonisolated struct FTCMatch: Codable, Equatable, Sendable {
    let tournamentLevel: String?
    let series: Int?
    let matchNumber: Int?
    let description: String?
    let startTime: String?
    let actualStartTime: String?
    let actualEndTime: String?
    let forfeit: Bool?
    let redForfeit: Bool?
    let blueForfeit: Bool?
    let postResultTime: String?
    let modifiedOn: String?
    let videoURL: String?
    let scoreRedFinal: Int?
    let scoreBlueFinal: Int?
    let scoreRedFoul: Int?
    let scoreBlueFoul: Int?
    let scoreRedAuto: Int?
    let scoreBlueAuto: Int?
    let redWins: Bool?
    let blueWins: Bool?
    let teams: [FTCMatchTeam]?
}

nonisolated struct FTCMatchTeam: Codable, Equatable, Sendable {
    let teamNumber: Int?
    let teamName: String?
    let station: String?
    let surrogate: Bool?
    let noShow: Bool?
    let dq: Bool?
    let onField: Bool?
}

nonisolated struct FTCScoreDetails: Codable, Sendable {
    let season: Int
    let eventCode: String
    let level: TournamentLevel
    let matchScores: [FTCMatchScore]
}

nonisolated struct FTCMatchScore: Codable, Equatable, Sendable {
    let matchLevel: String?
    let matchSeries: Int?
    let matchNumber: Int?
    let randomization: Int?
    let alliances: [[String: FTCScoreValue]]?
}

// Each season has different scoring fields, including nested arrays and objects.
nonisolated enum FTCScoreValue: Codable, Equatable, Sendable {
    case number(Double), flag(Bool), text(String), array([Self]), object([String: Self]), null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else if let text = try? value.decode(String.self) { self = .text(text) }
        else if let array = try? value.decode([Self].self) { self = .array(array) }
        else { self = .object(try value.decode([String: Self].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .number(let number): try value.encode(number)
        case .flag(let flag): try value.encode(flag)
        case .text(let text): try value.encode(text)
        case .array(let array): try value.encode(array)
        case .object(let object): try value.encode(object)
        case .null: try value.encodeNil()
        }
    }
}

nonisolated struct FTCEventRankings: Codable, Sendable {
    let season: Int
    let eventCode: String
    let rankings: [FTCRanking]
}

nonisolated struct FTCRanking: Codable, Sendable {
    let teamNumber: Int?
    let teamName: String?
    let rank: Int?
    let wins: Int?
    let losses: Int?
    let ties: Int?
    let dq: Int?
    let matchesPlayed: Int?
    let matchesCounted: Int?
    let qualAverage: Double?
    let sortOrder1: Double?
    let sortOrder2: Double?
    let sortOrder3: Double?
    let sortOrder4: Double?
    let sortOrder5: Double?
    let sortOrder6: Double?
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
