import Foundation

nonisolated struct FTCSelectionEnvelope<Value: Decodable & Sendable>: Decodable, Sendable {
    let season: Int
    let eventCode: String
    let data: Value?
}

nonisolated struct FTCAdvancementAllocation: Decodable, Sendable {
    let advancesTo: String?
    let slots: Int?
    let advancement: [FTCAdvancementEntry]?
}

nonisolated struct FTCAdvancementSource: Decodable, Sendable {
    let advancedFrom: String?
    let advancement: [FTCAdvancementEntry]?
}

nonisolated struct FTCAdvancementEntry: Decodable, Sendable {
    let team: Int?
    let slot: Int?
    let status: String?
    let declined: Bool?

    var occupied: Bool {
        guard let team, team > 0, let slot, slot > 0, declined == false else { return false }
        // These are the filtered event and destination feeds. Ignore an
        // explicitly skipped or declined record even if it has a team and slot.
        let value = status?.uppercased() ?? ""
        return !["SKIP", "DECLIN", "INELIGIB", "WAITLIST", "ALREADY", "UNQUALIF"]
            .contains { value.contains($0) }
    }
}

nonisolated struct FTCAdvancementPoints: Decodable, Sendable {
    let team: Int
    let points: [Double]?

    // FIRST orders the tuple by BIOBUZZ Table 4-2.
    var standing: AdvancementStanding? {
        guard let points, points.count >= 5,
              let total = Int(exactly: points[0]),
              let awards = Int(exactly: points[1]), [0, 3, 6, 12, 15, 30, 60].contains(awards),
              let playoff = Int(exactly: points[2]), [0, 5, 10, 20, 40].contains(playoff),
              let selection = Int(exactly: points[3]), selection >= 0, selection <= 20,
              let qualification = Int(exactly: points[4]), qualification >= 0, qualification <= 16,
              total == awards + playoff + selection + qualification else { return nil }
        let tiebreak = points.count >= 9 ? Array(points[5..<9]) : nil
        return .init(team: team, qualification: qualification, selection: selection,
            playoff: playoff, awards: awards, tiebreak: tiebreak)
    }
}

nonisolated struct FTCStrategyRoster: Decodable, Sendable {
    struct Member: Decodable, Sendable {
        let teamNumber: Int
        let homeRegion: String?
    }

    let teams: [Member]?
    let pageCurrent, pageTotal: Int?
}

nonisolated struct FTCAllianceInvitations: Decodable, Sendable {
    let selections: [[String: FTCScoreValue]]?
}
nonisolated struct FTCOfficialAlliances: Decodable, Sendable {
    let alliances: [[String: FTCScoreValue]]?
}

nonisolated struct StrategyEventData: Sendable {
    struct Allocation: Sendable, Equatable {
        let slots: Int
        let destination: String?
    }

    var predictions: [Outreach.Prediction] = []
    var history = TournamentHistory()
    var actualAlliances: [AllianceDraft.Lineup]?
    let ranks: [Int: FTCRanking]
    let allocation: Allocation?
    let captains: Int?
    let teams: [AllianceStrategy.TeamInput]
    let finalRanks: Bool
    let division: Bool
    let standingsConflict: Bool
    let historicalInvitations: Int
    let observedDeclineRate: Double?
    let currentInvitationCount: Int?
    let currentAdvancers: Set<Int>?

    static func publishedAllocation(_ html: String) -> Allocation? {
        let text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;|&#160;", with: " ", options: .regularExpression)
        let patterns = [#"\b(\d{1,3})\s+teams?\s+advances?\s+to\b"#,
            #"Advancing\s+to\s+FIRST\s+Championship\s+(?:&|&amp;)\s+Premier\s+Events\s+(\d{1,3})\s+total\s+teams"#]
        let counts = patterns.compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
            .flatMap { $0.matches(in: text, range: NSRange(text.startIndex..., in: text)) }
            .compactMap { Range($0.range(at: 1), in: text).flatMap { Int(text[$0]) } }
        guard counts.count == 1, let slots = counts.first, slots <= 128 else { return nil }
        return .init(slots: slots, destination: nil)
    }
}

nonisolated enum StrategyDataScope {
    static func includes(observed: Date, cutoff: Date, permitCurrent: Bool) -> Bool {
        permitCurrent || observed < cutoff
    }
}

nonisolated struct FTCAwards: Decodable, Sendable {
    let awards: [FTCAward]?
}

nonisolated struct FTCAward: Decodable, Sendable, Hashable {
    enum Group: String, CaseIterable {
        case inspire = "Inspire", judged = "Judged awards", alliance = "Tournament alliances", other = "Other recognition"
    }
    let name: String
    let teamNumber: Int?
    let person: String?
    let teamName: String?

    private enum CodingKeys: String, CodingKey {
        case name, teamNumber, person, teamName, fullTeamName
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? "Award"
        teamNumber = try values.decodeIfPresent(Int.self, forKey: .teamNumber)
        person = try values.decodeIfPresent(String.self, forKey: .person)
        teamName = try values.decodeIfPresent(String.self, forKey: .teamName)
            ?? values.decodeIfPresent(String.self, forKey: .fullTeamName)
    }

    var judged: AdvancementRules.Award? {
        guard person?.isEmpty != false else { return nil }
        let key = name.lowercased().filter(\.isLetter)
        return AdvancementRules.Award.allCases.first { key.hasPrefix($0.rawValue.lowercased() + "award") }
    }

    var place: Int {
        let lower = name.lowercased()
        if lower.contains("2nd") || lower.contains("second") { return 2 }
        if lower.contains("3rd") || lower.contains("third") { return 3 }
        return 1
    }

    var group: Group {
        if let judged { return judged == .inspire ? .inspire : .judged }
        return name.localizedCaseInsensitiveContains("alliance") ? .alliance : .other
    }
}

/// Models are immutable snapshots. Both the last training date and the
/// server publication time must precede their respective boundaries.
nonisolated struct PublishedDraftModel: Decodable, Sendable {
    let season: Int
    let level: String
    let captains: Int
    let through: String
    let published: Double
    let model: DraftLearning.Model

    func eligible(season year: Int, level format: String, captains count: Int, before day: String, cutoff: Date) -> Bool {
        season == year && level == format && captains == count && through == model.through &&
            through.count == 10 && through < day && published > 0 && published < cutoff.timeIntervalSince1970 &&
            [2, 5].contains(model.weights.count) && model.weights.allSatisfy { $0.isFinite && abs($0) < 1_000 } &&
            model.weights[1] > 0 && model.validation.events >= 4 && model.validation.turns >= 16 &&
            model.validation.logLoss < model.rankOnly.logLoss
    }
}
