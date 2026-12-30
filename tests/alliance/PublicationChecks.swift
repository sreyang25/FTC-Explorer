import Foundation

enum PublicationChecks {
    static func run() throws {
        let season = (1...24).map { day -> DraftLearning.Sample in
            let date = String(format: "2026-11-%02d", day)
            let options = [[1.0, 0], [0, 1], [0.75, 0.75], [0.2, 0.2]]
            let choice = DraftLearning.Turn(options: options, chosen: 1)
            return .init(code: "TEST\(day)", start: date, end: date, turns: Array(repeating: choice, count: 4))
        }
        let models = DraftPublication.snapshots(season)
        let accepted = season.map {
            DraftLearning.Sample(code: $0.code, start: $0.start, end: $0.end, turns: $0.turns, labelSource: .acceptedAlliance)
        }
        precondition(DraftPublication.snapshots(accepted).isEmpty, "Accepted-only events are not invitation logs")
        let days = models.map(\.through)
        precondition(days.count > 1 && days == Set(days).sorted(), "Backfill at most once per day")
        let held = DraftLearning.Sample(code: "uscanosjq", start: "2026-11-21", end: "2026-11-21", turns: season[0].turns)
        let repeated = DraftPublication.snapshots(Array(season.reversed()) + [held])
        precondition(repeated.map(\.weights) == models.map(\.weights))
        precondition(repeated.last?.trainingEvents == season.count, "San Jose is held out even in later versions")
        let trimmed = DraftPublication.snapshots(Array(season.prefix(20)))
        precondition(trimmed.map(\.weights) == models.filter { $0.through < held.start }.map(\.weights),
                     "Later drafts cannot change backfilled coefficients")
        precondition(DraftPublication.snapshots(Array(season.prefix(7))).isEmpty, "No sparse model publication")
        let decode = season.map { item -> DraftLearning.Sample in
            let day = item.start.replacingOccurrences(of: "2026", with: "2025")
            return .init(code: item.code, start: day, end: day, turns: item.turns)
        }
        precondition(DraftPublication.snapshots([], priorSeason: decode).isEmpty, "No DECODE-only publication")
        let early = Array(season.prefix(8))
        let transfer = DraftPublication.snapshots(early, priorSeason: decode)
        precondition(transfer.last?.priorEvents == decode.count, "Repeated event codes remain distinct across seasons")
        precondition(transfer.allSatisfy { $0.through >= early[0].start && $0.validation.events <= early.count },
                     "Prior events contribute only to training")
        let late = DraftLearning.Sample(code: "TOOLATE", start: "2026-10-12", end: early[0].start, turns: season[0].turns)
        let corrected = DraftPublication.snapshots(early + [held], priorSeason: decode + [late])
        precondition(corrected.map(\.weights) == transfer.map(\.weights), "Exclude overlapping prior-season tournaments")
        let replay = DraftPublication.selectionRanks(held, model: trimmed.last!)
        precondition(replay.count == 4 && replay[0].invitation == 1 && replay[0].available == 4
            && replay[0].positions == 1...1, "Report the selected robot’s rank in the actual pool")
        precondition(DraftPublication.selectionRanks(held, model: models.last!).isEmpty,
                     "The holdout cannot be evaluated with later coefficients")
        let ambiguous = DraftLearning.Turn(options: [[0, 1], [0, 1], [1, 0]], chosen: 1)
        let paired = DraftLearning.Sample(code: "TIED", start: held.start, end: held.end, turns: [ambiguous])
        precondition(DraftPublication.selectionRanks(paired, model: trimmed.last!).first?.positions == 1...2,
                     "Tied candidates share a position range")
        print("PASS two-season draft publication, choice ranks, holdout exclusion and date invariance")
    }
}
