import Foundation

enum LearningChecks {
    typealias Turn = DraftLearning.Turn
    typealias Sample = DraftLearning.Sample

    private static func season(_ options: [[Double]], _ decision: (Int) -> Int) -> [Sample] {
        (1...24).map { day in
            let date = String(format: "2026-11-%02d", day)
            let turn = Turn(options: options, chosen: decision(day))
            let reverse = Turn(options: Array(options.reversed()), chosen: options.count - 1 - turn.chosen)
            return Sample(code: "TEST\(day)", start: date, end: date, turns: [turn, reverse, turn, reverse])
        }
    }

    static func run() throws {
        let crossed = [[1.0, 0], [0, 1], [0.75, 0.75], [0.2, 0.2]]
        let picks = season(crossed) { _ in 1 }
        guard let opr = DraftLearning.train(picks) else { fatalError("OPR preference should validate") }
        precondition(opr.weights[1] > opr.weights[0] && opr.score(crossed[1]) > opr.score(crossed[0]))
        precondition(opr.trainingTurns == 96 && opr.trainingEvents == 24 && opr.through == "2026-11-24")
        precondition(opr.validation.logLoss < opr.rankOnly.logLoss && opr.validation.top1 == 1)
        precondition(opr.validation.turns == 24 && opr.validation.events == 6 && opr.enriched == nil)
        precondition(opr.validation.brier < opr.rankOnly.brier)
        precondition(opr.validation.calibrationError < 0.5)
        let restored = try JSONDecoder().decode(DraftLearning.Model.self, from: JSONEncoder().encode(opr))
        precondition(restored.weights == DraftLearning.train(Array(picks.reversed()))?.weights)

        let combined = season(crossed) { _ in 2 }
        guard let both = DraftLearning.train(combined) else { fatalError("Rank and OPR together should validate") }
        precondition(both.weights.count == 2 && both.weights.allSatisfy { $0 > 0 })
        precondition(both.validation.top1 > both.rankOnly.top1 && both.validation.top1 > both.oprOnly.top1)

        let rich = [[1.0, 0.0, 0.5, 0.5, 0.5], [0, 1, 0.5, 0.5, 0.5],
                    [0.7, 0.7, 0.5, 0.5, 0.1], [0.68, 0.69, 0.5, 0.5, 0.9], [0.2, 0.2, 0.5, 0.5, 0.5]]
        guard let context = DraftLearning.train(season(rich) { _ in 3 }) else { fatalError("Context should validate") }
        precondition(context.weights.count == 5 && context.weights[4] > 0)
        precondition(context.validation.logLoss < context.combined.logLoss)
        let partial = season([[1, 0], rich[1], rich[2], rich[3]]) { _ in 3 }
        let baseLoss = DraftLearning.evaluate(Array(context.weights.prefix(2)), on: partial)?.logLoss
        precondition(baseLoss != nil && DraftLearning.evaluate(context.weights, on: partial)?.logLoss == baseLoss,
                     "A missing context measurement disables context for the whole turn")

        precondition(DraftLearning.train(season(crossed) { _ in 0 }) == nil, "Rank-only behavior needs no OPR weight")
        precondition(DraftLearning.train(season(crossed) { $0 > 18 ? 0 : 1 }) == nil,
                     "A later reversal in held-out events must reject an apparently useful feature")
        precondition(DraftLearning.train(Array(picks.prefix(8))) == nil)
        precondition(DraftLearning.train(picks + picks) == nil, "Duplicate events cannot support learning")
        let overlaps = picks.map { Sample(code: $0.code, start: $0.start, end: "2026-11-24", turns: $0.turns) }
        precondition(DraftLearning.train(overlaps) == nil, "Overlapping tournaments must not leak across folds")
        let sameDay = picks.map { Sample(code: $0.code, start: "2026-11-24", end: "2026-11-24", turns: $0.turns) }
        precondition(DraftLearning.train(sameDay) == nil)
        let malformed = Sample(code: "BAD", start: "bad-format", end: "bad-format", turns: picks[0].turns)
        precondition(DraftLearning.evaluate(opr.weights, on: [malformed]) == nil)
        precondition(DraftLearning.evaluate([Double.greatestFiniteMagnitude, 1], on: picks) == nil)

        let tied = DraftLearning.evaluate([0, 0], on: picks)
        precondition(tied?.top1 == 0.25 && tied?.top3 == 0.75 && tied?.brier == 0.75 && tied?.calibrationError == 0,
                     "Tied choices get fractional credit, regardless of candidate order")
        precondition(DraftLearning.evaluate([1000, 0], on: picks)?.logLoss.isFinite == true)
        precondition(DraftLearning.train(season([[1.0, 1.0]]) { _ in 0 }) == nil, "Forced picks teach no preference")
        precondition(DraftLearning.train(season([[1.0, 1.0], [0.0, .nan]]) { _ in 0 }) == nil)
        try transferChecks(picks, options: crossed)
        print("PASS conditional draft fitting, sparse context, temporal validation, rank fallback, and probability metrics")
    }

    private static func transferChecks(_ picks: [Sample], options: [[Double]]) throws {
        func decode(_ samples: [Sample]) -> [Sample] {
            samples.map {
                let day = $0.start.replacingOccurrences(of: "2026-", with: "2025-")
                return Sample(code: $0.code, start: day, end: day, turns: $0.turns)
            }
        }
        let previous = decode(picks)
        let early = Array(picks.prefix(8))
        guard let joint = DraftLearning.train(picks, priorSeason: previous),
              let earlyFit = DraftLearning.train(early, priorSeason: previous) else {
            fatalError("A useful DECODE prior should improve both early and mature BIOBUZZ fits")
        }
        precondition(joint.trainingEvents == 48 && joint.priorEvents == 24 && joint.trainingTurns == 192,
                     "Annual reuse of event codes does not remove valid drafts")
        precondition(!joint.bootstrap && joint.through == "2026-11-24")
        precondition(earlyFit.bootstrap && earlyFit.trainingEvents == 32 && earlyFit.priorEvents == 24)
        precondition(earlyFit.validation.events == 4 && earlyFit.validation.turns == 16 && earlyFit.through == "2026-11-08")
        for fit in [joint, earlyFit] {
            guard let current = fit.currentOnly else { fatalError("Missing BIOBUZZ-only comparator") }
            precondition(fit.validation.logLoss < current.logLoss && fit.validation.logLoss < fit.rankOnly.logLoss)
            let data = try JSONEncoder().encode(fit)
            let restored = try JSONDecoder().decode(DraftLearning.Model.self, from: data)
            precondition(restored.priorEvents == fit.priorEvents && restored.bootstrap == fit.bootstrap)
            var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            for key in ["priorEvents", "bootstrap", "currentOnly"] { object.removeValue(forKey: key) }
            let archive = try JSONSerialization.data(withJSONObject: object)
            let legacy = try JSONDecoder().decode(DraftLearning.Model.self, from: archive)
            precondition(legacy.priorEvents == 0 && !legacy.bootstrap && legacy.currentOnly == nil)
        }
        let wrong = decode(season(options) { _ in 0 })
        let rejected = DraftLearning.train(picks, priorSeason: wrong)
        precondition(rejected?.priorEvents == 0 && rejected?.weights == DraftLearning.train(picks)?.weights,
                     "Conflicting DECODE results must leave a validated BIOBUZZ-only fit untouched")
        precondition(DraftLearning.train(early, priorSeason: wrong) == nil)
        precondition(DraftLearning.train(Array(picks.prefix(7)), priorSeason: previous) == nil)
        precondition(DraftLearning.train(early, priorSeason: picks) == nil, "No same-day or future transfer")
        let reversed = Array(season(options) { $0 > 4 ? 0 : 1 }.prefix(8))
        precondition(DraftLearning.train(reversed, priorSeason: previous) == nil,
                     "Disagreement on independent BIOBUZZ confirmation rejects a prior-only bootstrap")
        print("PASS season-specific training, transfer confirmation, early bootstrap, harmful prior rejection and legacy model decoding")
    }
}
