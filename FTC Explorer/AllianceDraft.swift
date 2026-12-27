import Foundation

nonisolated struct AllianceDraft {
    // DECODE and BIOBUZZ §13.7.1, Table 13-2. Single-division,
    // one-round tournaments only. Advancement scoring stays season-specific.
    static func captainCount(season: Int, field: Int) -> Int? {
        guard season == 2025 || season == 2026 else { return nil }
        switch field {
        case 4...10: return 2
        case 11...20: return 4
        case 21...40: return 6
        case 41...64: return 8
        default: return nil
        }
    }

    struct Lineup: Sendable, Equatable {
        let number, lead: Int
        let partner: Int?
        var teams: [Int] { [lead] + [partner].compactMap { $0 } }
    }

    struct Result: Sendable {
        let alliances: [Lineup]
        let ourTurn: Int?
        let optionsAtOurTurn: Set<Int>
        let declined: Set<Int>
        let invitingCaptains: Set<Int>

        func lineup(for team: Int) -> Lineup? {
            alliances.first { $0.lead == team || $0.partner == team }
        }
    }

    static func run(
        ranked: [Int], captains: Int, absent: Set<Int> = [], us: Int,
        choose: (Int, [Int]) -> Int?, accepts: (Int, Int) -> Bool
    ) -> Result {
        var leads = Array(ranked.filter { !absent.contains($0) }.prefix(max(0, captains)))
        var selected = Set<Int>(), declined = Set<Int>()
        var alliances: [Lineup] = []
        var invitingCaptains = Set<Int>()
        var ourTurn: Int?, optionsAtOurTurn: Set<Int> = []
        var turn = 0
        while turn < leads.count {
            let lead = leads[turn]
            let preceding = Set(leads.prefix(turn + 1))
            var options = ranked.filter {
                !absent.contains($0) && !preceding.contains($0) && !selected.contains($0) && !declined.contains($0)
            }
            if lead == us {
                ourTurn = turn + 1
                optionsAtOurTurn = Set(options)
            }
            var partner: Int?
            while !options.isEmpty, let invited = choose(lead, options),
                  let index = options.firstIndex(of: invited) {
                if invited == us { invitingCaptains.insert(lead) }
                if accepts(lead, invited) {
                    selected.insert(invited)
                    partner = invited
                    if let promoted = leads.firstIndex(of: invited) {
                        leads.remove(at: promoted)
                        if let replacement = ranked.first(where: {
                            !leads.contains($0) && !selected.contains($0) && !absent.contains($0) && !declined.contains($0)
                        }) { leads.append(replacement) }
                    }
                    break
                }
                declined.insert(invited)
                options.remove(at: index)
            }
            alliances.append(.init(number: turn + 1, lead: lead, partner: partner))
            turn += 1
        }
        return .init(alliances: alliances, ourTurn: ourTurn, optionsAtOurTurn: optionsAtOurTurn, declined: declined,
            invitingCaptains: invitingCaptains)
    }
}

nonisolated struct SelectionRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &+ 0x9e3779b97f4a7c15
        var value = state
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        return value ^ (value >> 31)
    }
}

nonisolated enum BioBuzzBracket {
    // Each entry refers to a seed or the winner / loser of
    // a prior match. Tables 13-3 to 13-6 and Section 13.7.2.
    private enum Side { case seed(Int), winner(Int), loser(Int) }
    private struct Round {
        let left, right: Side
        let elimination: AdvancementRules.PlayoffPlace?
        init(_ left: Side, _ right: Side, _ elimination: AdvancementRules.PlayoffPlace? = nil) {
            self.left = left
            self.right = right
            self.elimination = elimination
        }
    }

    static func play(
        captains: Int, win: (Int, Int) -> Int
    ) -> [Int: AdvancementRules.PlayoffPlace] {
        let rounds: [Round]
        let finalists: (Side, Side)
        switch captains {
        case 2:
            rounds = []; finalists = (.seed(1), .seed(2))
        case 4:
            rounds = [
                .init(.seed(1), .seed(4)), .init(.seed(2), .seed(3)),
                .init(.loser(2), .loser(1), .fourth), .init(.winner(1), .winner(2)),
                .init(.winner(3), .loser(4), .third)
            ]
            finalists = (.winner(4), .winner(5))
        case 6:
            rounds = [
                .init(.seed(4), .seed(5)), .init(.seed(3), .seed(6)),
                .init(.seed(1), .winner(1)), .init(.seed(2), .winner(2)),
                .init(.loser(2), .loser(3), .other), .init(.loser(1), .loser(4), .other),
                .init(.winner(3), .winner(4)), .init(.winner(5), .winner(6), .fourth),
                .init(.loser(7), .winner(8), .third)
            ]
            finalists = (.winner(7), .winner(9))
        case 8:
            rounds = [
                .init(.seed(1), .seed(8)), .init(.seed(4), .seed(5)),
                .init(.seed(2), .seed(7)), .init(.seed(3), .seed(6)),
                .init(.loser(1), .loser(2), .other), .init(.loser(3), .loser(4), .other),
                .init(.winner(1), .winner(2)), .init(.winner(3), .winner(4)),
                .init(.winner(6), .loser(7), .other), .init(.winner(5), .loser(8), .other),
                .init(.winner(7), .winner(8)), .init(.winner(9), .winner(10), .fourth),
                .init(.winner(12), .loser(11), .third)
            ]
            finalists = (.winner(11), .winner(13))
        default: return [:]
        }
        var results: [(winner: Int, loser: Int)] = []
        var placement: [Int: AdvancementRules.PlayoffPlace] = [:]
        func resolve(_ reference: Side) -> Int {
            switch reference {
            case .seed(let seed): seed
            case .winner(let match): results[match - 1].winner
            case .loser(let match): results[match - 1].loser
            }
        }
        for round in rounds {
            let left = resolve(round.left), right = resolve(round.right)
            let winner = win(left, right)
            let loser = winner == left ? right : left
            results.append((winner, loser))
            if let place = round.elimination { placement[loser] = place }
        }
        let left = resolve(finalists.0), right = resolve(finalists.1)
        let first = win(left, right)
        let champion: Int
        if captains == 2 {
            // Both alliances enter the finals with zero losses.
            let second = win(left, right)
            champion = first == second ? first : win(left, right)
        } else {
            // The lower-bracket finalist enters with one loss. If it
            // wins the first final, both alliances now have one loss.
            champion = first == left ? left : win(left, right)
        }
        placement[champion] = .winner
        placement[champion == left ? right : left] = .finalist
        return placement
    }
}
