import Foundation

nonisolated struct AdvancementRules: Sendable {
    static func forSeason(_ year: Int) -> Self? { year == 2026 ? .init() : nil }

    enum Selection: Sendable {
        case lead(Int), accepted(Int)
    }

    enum PlayoffPlace: Sendable {
        case winner, finalist, third, fourth, divisionFinalist, divisionThird, other
    }

    enum Award: String, CaseIterable, Sendable {
        case inspire, think, connect, reach, sustain, design, innovate, control, judgesChoice
    }

    enum EventLevel: Sendable {
        case entry, superQualifier, regional, other, unknown

        init(_ type: String?) {
            switch type?.lowercased() {
            case "qt", "lt", "qualifier", "qualifying tournament", "league tournament", "league tournament - regional":
                self = .entry
            case "sqt", "super qualifier", "super qualifying tournament": self = .superQualifier
            case "rcmp", "regional championship", "championship tournament", "cmp": self = .regional
            case "lm", "league meet", "scrimmage", "offseason", "off-season", "non-advancing": self = .other
            default: self = .unknown
            }
        }
    }

    func captainCount(qualificationTeams: Int) -> Int? {
        AllianceDraft.captainCount(season: 2026, field: qualificationTeams)
    }

    // Section 4.1.1. Bisection evaluates the inverse error function on its
    // bounded domain. Handle rank 1 explicitly to avoid rounding 16 up.
    func qualification(rank: Int, field: Int) -> Int? {
        guard field > 0, (1...field).contains(rank) else { return nil }
        if rank == 1 { return 16 }
        let alpha = 1.07
        func inverseErf(_ value: Double) -> Double {
            var low = -4.0, high = 4.0
            for _ in 0..<50 {
                let middle = (low + high) / 2
                if erf(middle) < value { low = middle } else { high = middle }
            }
            return (low + high) / 2
        }
        let numerator = Double(field - 2 * rank + 2)
        let points = 7 * inverseErf(numerator / (alpha * Double(field))) / inverseErf(1 / alpha) + 9
        return Int(ceil(points - 1e-10))
    }

    func selection(_ role: Selection?) -> Int {
        switch role {
        case .lead(let seed), .accepted(let seed): (1...8).contains(seed) ? 21 - seed : 0
        case nil: 0
        }
    }

    func playoff(_ place: PlayoffPlace) -> Int {
        switch place {
        case .winner: 40
        case .finalist: 20
        case .third, .divisionFinalist: 10
        case .fourth, .divisionThird: 5
        case .other: 0
        }
    }

    // Optional awards are only scored when an official result supplies them.
    func award(_ award: Award, place: Int, field: Int,
               homeRegion: Bool, previousEntryInspireWin: Bool = false) -> Int? {
        guard (4...64).contains(field), (1...3).contains(place) else { return nil }
        if award == .inspire {
            guard homeRegion, place != 1 || !previousEntryInspireWin,
                  field >= [4, 11, 21][place - 1] else { return nil }
            return [60, 30, 15][place - 1]
        }
        if award == .judgesChoice { return place == 1 ? 12 : nil }
        guard place == 1 || field >= (place == 2 ? 21 : 41) else { return nil }
        return [12, 6, 3][place - 1]
    }

    func eligibleEntry(
        event: FTCEvent, homeRegion: String?, entryHistory: [FTCEvent]?, alreadyAdvanced: Bool?
    ) -> Bool? {
        guard let homeRegion, !homeRegion.isEmpty, let region = event.regionCode, !region.isEmpty else { return nil }
        if region.caseInsensitiveCompare(homeRegion) != .orderedSame || alreadyAdvanced == true { return false }
        guard let alreadyAdvanced, !alreadyAdvanced else { return nil }
        guard EventLevel(event.typeName) == .entry else {
            switch EventLevel(event.typeName) {
            case .regional, .superQualifier: return true
            case .other: return false
            case .entry, .unknown: return nil
            }
        }
        guard let entryHistory, let date = event.dateStart else { return nil }
        var earlier = Set<String>()
        let day = String(date.prefix(10))
        for prior in entryHistory where prior.code.uppercased() != event.code.uppercased() {
            guard let start = prior.dateStart else { return nil }
            let priorDay = String(start.prefix(10))
            guard priorDay <= day else { continue }
            switch EventLevel(prior.typeName) {
            case .entry:
                guard priorDay < day else { return nil }
                earlier.insert(prior.code.uppercased())
            case .unknown: return nil
            default: break
            }
        }
        return earlier.count < 3
    }
}

nonisolated struct AdvancementStanding: Sendable, Equatable {
    let team: Int
    let qualification, selection, playoff, awards: Int
    var tiebreak: [Double]? = nil

    var total: Int { qualification + selection + playoff + awards }

    private var sortingPoints: [Int] { [total, awards, playoff, selection, qualification] }

    // Compare a single hypothetical total against a fixed eligible field.
    // The same ordered criteria apply as in the full standings.
    func position(against rivals: [Self], awardPoints: Int) -> ClosedRange<Int> {
        let own = [total - awards + awardPoints, awardPoints, playoff, selection, qualification]
        var rank = 1, unresolved = 0
        for rival in rivals where rival.team != team {
            let other = rival.sortingPoints
            if own != other {
                if own.lexicographicallyPrecedes(other) { rank += 1 }
            } else if let a = tiebreak, let b = rival.tiebreak, a.count == 4, b.count == 4, a != b {
                if a.lexicographicallyPrecedes(b) { rank += 1 }
            } else {
                unresolved += 1
            }
        }
        return rank...(rank + unresolved)
    }

    // Retain rank bounds when the recorded tiebreaks cannot settle the order.
    static func rankBounds(_ standings: [Self], eligible: Set<Int>) -> [Int: ClosedRange<Int>] {
        let ordered = standings.filter { eligible.contains($0.team) }.sorted {
            $1.sortingPoints.lexicographicallyPrecedes($0.sortingPoints)
        }
        var result: [Int: ClosedRange<Int>] = [:]
        var start = 0
        while start < ordered.count {
            let points = ordered[start].sortingPoints
            let end = ordered[start...].firstIndex { $0.sortingPoints != points } ?? ordered.endIndex
            let ties = ordered[start..<end]
            for team in ties {
                var ahead = start, unresolved = 0
                for competitor in ties where competitor.team != team.team {
                    if let other = competitor.tiebreak, let own = team.tiebreak, other.count == 4, own.count == 4,
                       other != own {
                        if own.lexicographicallyPrecedes(other) { ahead += 1 }
                    } else {
                        unresolved += 1
                    }
                }
                result[team.team] = (ahead + 1)...(ahead + unresolved + 1)
            }
            start = end
        }
        return result
    }

    static func positions(_ standings: [Self], eligible: Set<Int>, slots: Int?) -> (certain: Set<Int>, possible: Set<Int>)? {
        guard let slots, slots >= 0 else { return nil }
        let bounds = rankBounds(standings, eligible: eligible)
        return (Set(bounds.filter { $0.value.upperBound <= slots }.keys),
            Set(bounds.filter { $0.value.lowerBound <= slots }.keys))
    }
}
