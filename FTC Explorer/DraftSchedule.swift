import Foundation

/// Refit without both sides of the match being described. The other games
/// have already passed the same observation cutoff as the draft analysis.
nonisolated struct DraftSchedule: Sendable {
    let oprRank: Int?
    let partnerOPR, opponentOPR: Double?
    let samples, matches: Int

    init(model: AllianceSelection, team: Int, field: Set<Int>) throws {
        let games = model.eventQualificationGames(model.selectedEvent)
        let ratings = DraftFeatures.estimates(model.ratings, .opr)
        if let ours = ratings[team], Set(ratings.keys) == field {
            oprRank = 1 + ratings.values.filter { $0 > ours + 1e-6 }.count
        } else {
            oprRank = nil
        }
        var partners: [Double] = [], opponents: [Double] = []
        var appearances = 0
        for game in games where game.red.contains(team) || game.blue.contains(team) {
            try Task.checkCancellation()
            appearances += 1
            let otherGames = games.filter { $0.id != game.id }
            let samples = EventRatings.selectionSamples(season: model.season,
                lineups: otherGames.flatMap { [$0.red, $0.blue] },
                own: otherGames.flatMap { [Double($0.redPoints), Double($0.bluePoints)] },
                opposing: otherGames.flatMap { [Double($0.bluePoints), Double($0.redPoints)] },
                components: Array(repeating: [:], count: otherGames.count * 2))
            let opr = DraftFeatures.estimates(samples, .opr)
            let red = game.red.contains(team)
            let rivals = (red ? game.blue : game.red).compactMap { opr[$0] }
            guard let ally = (red ? game.red : game.blue).first(where: { $0 != team }),
                  let partner = opr[ally], rivals.count == 2 else { continue }
            partners.append(partner)
            opponents += rivals
        }
        matches = appearances
        samples = partners.count
        partnerOPR = partners.isEmpty ? nil : partners.reduce(0, +) / Double(partners.count)
        opponentOPR = opponents.isEmpty ? nil : opponents.reduce(0, +) / Double(opponents.count)
    }
}
