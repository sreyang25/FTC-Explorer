enum DraftPublication {
    static let holdout = "USCANOSJQ"

    // Event codes can recur in different seasons. Never merge the two lists.
    // Each backfill includes only prior events finished before the BIOBUZZ
    // block and current events completed through that version's date.
    static func snapshots(_ samples: [DraftLearning.Sample],
                          priorSeason: [DraftLearning.Sample] = []) -> [DraftLearning.Model] {
        let training = samples.filter { $0.labelSource == .invitation && $0.code.uppercased() != holdout }
        guard let first = training.map(\.start).min() else { return [] }
        let earlier = priorSeason.filter { $0.labelSource == .invitation && $0.end < first }
        return Set(training.map(\.end)).sorted().compactMap { day in
            guard let fit = DraftLearning.train(training.filter { $0.end <= day }, priorSeason: earlier),
                  fit.through == day else { return nil }
            return fit
        }
    }

    // The test event's actual invitations are compared with the choices
    // available at each turn. Preserve ties instead of ranking by input order.
    struct SelectionRank {
        let invitation: Int
        let positions: ClosedRange<Int>
        let available: Int
    }

    static func selectionRanks(_ sample: DraftLearning.Sample, model: DraftLearning.Model) -> [SelectionRank] {
        guard model.through < sample.start else { return [] }
        return sample.turns.enumerated().compactMap { index, turn in
            guard turn.options.indices.contains(turn.chosen) else { return nil }
            let width = turn.hasContext ? 5 : 2
            let scores = turn.options.map { model.score(Array($0.prefix(width))) }
            guard scores.allSatisfy(\.isFinite) else { return nil }
            let actual = scores[turn.chosen]
            let best = 1 + scores.filter { $0 > actual }.count
            let worst = scores.filter { $0 >= actual }.count
            return SelectionRank(invitation: index + 1, positions: best...worst, available: scores.count)
        }
    }
}
