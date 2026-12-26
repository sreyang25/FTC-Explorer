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
nonisolated struct StrategyEventData: Sendable {
    struct Allocation: Sendable, Equatable {
        let slots: Int
        let destination: String?
    }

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
