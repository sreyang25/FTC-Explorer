import Foundation

enum OutreachChecks {
    static func run() throws {
        let rules = AdvancementRules.forSeason(2026)!
        let teams = (1...8).map {
            AllianceStrategy.TeamInput(team: $0, rank: $0,
                skill: .init(mean: 25, deviation: 4, margin: 0.4), matches: 5, eligible: true)
        }
        let trials = 100
        let captain = try AllianceStrategy.simulate(.init(rules: rules, teams: teams, us: 1,
            captains: 2, slots: 2, finalRanks: true, assumeNoAwards: true), trials: trials)
        precondition(captain.captained == trials && captain.options.allSatisfy {
            $0.pickedUs == 0 && $0.offered == 0 && $0.wePicked == $0.paired && $0.attainableAtTurn == trials
        }, "Ability to select is separate from ordinary picks")
        let scouting = captain.outreach()
        precondition(!scouting.isEmpty && scouting.count <= 3 &&
            scouting.allSatisfy { $0.contact(trials: trials) == .scout && $0.wePicked > 0 })
        precondition(scouting.first?.wePicked == captain.options.map(\.wePicked).max())

        let noncaptain = try AllianceStrategy.simulate(.init(rules: rules, teams: teams, us: 8,
            captains: 2, slots: 2, finalRanks: true, assumeNoAwards: true), trials: trials)
        precondition(noncaptain.captained == 0 && noncaptain.options.allSatisfy {
            $0.wePicked == 0 && $0.pickedUs == $0.paired && $0.pickedUs == $0.offered &&
            $0.offered <= $0.captained && $0.captained <= trials
        }, "With every offer accepted, incoming picks equal incoming invitations")
        let first = noncaptain.options.first { $0.id == 1 }!
        let promoted = noncaptain.options.first { $0.id == 3 }!
        precondition(first.captained == trials && first.typicalSeed == 1 && first.promoted == 0)
        precondition(promoted.captained > 0 && promoted.captained == promoted.promoted && promoted.typicalSeed == 2)
        precondition(noncaptain.options.filter { $0.id > 3 }.allSatisfy {
            $0.captained == 0 && $0.typicalSeed == nil && $0.usesAlternatePairing && $0.contact(trials: trials) == nil
        }, "What-if captain turns must never become outreach suggestions")
        precondition(noncaptain.outreach().allSatisfy { $0.offered > 0 })

        let declines = try AllianceStrategy.simulate(.init(rules: rules, teams: teams, us: 8,
            captains: 2, slots: nil, finalRanks: true, declineRate: 1), trials: 10)
        precondition(declines.options.first { $0.id == 1 }?.offered == 10 &&
            declines.options.allSatisfy { $0.pickedUs == 0 } && declines.unpaired == 10,
            "Declined offers are counted separately from alliances formed")
        var example = AllianceStrategy.Option(id: 1)
        example.seeds = [3: 10, 4: 10]
        example.promoted = 20
        example.offered = 20
        precondition(example.contact(trials: trials) == .potential && example.typicalSeed == 3)
        example.promoted = 0
        precondition(example.contact(trials: trials) == .reach)
        example.seeds = [1: trials]
        precondition(example.contact(trials: trials) == .priority && example.contact(trials: 0) == nil)
        print("PASS captain outreach, promotion, draft roles, invitation declines and forced-pair exclusion")
    }
}
