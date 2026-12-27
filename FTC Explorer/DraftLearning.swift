import Foundation

/// Frozen estimate for an optional accepted-pair scenario. Reproduce the
/// coefficients with AcceptedDraftChecks. This outcome includes the effects
/// of unrecorded declines, so do not simulate a second decline process.
nonisolated struct AcceptedPartnerFit: Sendable {
    private init() {}
    static let weights = [2.0530662128063306, 2.4221314257479136]
    static let fittedAt = Date(timeIntervalSince1970: 1_798_389_312)

    static func eligible(season: Int, event: FTCEvent, captains: Int?, cutoff: Date) -> Self? {
        guard season == 2026, captains == 4, cutoff > fittedAt,
              event.code.uppercased().hasPrefix("US"), (event.divisionCode ?? "").isEmpty,
              ["qt", "qualifier", "qualifying tournament"].contains(event.typeName?.lowercased() ?? ""),
              let start = event.dateStart,
              let day = try? Date.ISO8601FormatStyle().year().month().day().parse(String(start.prefix(10))),
              day > fittedAt else { return nil }
        return Self()
    }
}

/// One observation is a choice among the robots still available at a draft turn.
/// Inputs are field-relative [qualification rank, OPR] and, when complete for
/// the whole turn, [phase specialization, consistency, compatibility].
nonisolated struct DraftLearning {
    struct Turn: Codable, Sendable {
        let options: [[Double]]
        let chosen: Int

        var hasContext: Bool { options.allSatisfy { $0.count == 5 } }
    }

    struct Sample: Codable, Sendable {
        let code, start, end: String
        let turns: [Turn]
        let labelSource: LabelSource

        enum LabelSource: String, Codable, CaseIterable, Sendable { case invitation, acceptedAlliance }

        init(code: String, start: String, end: String, turns: [Turn],
             labelSource: LabelSource = .invitation) {
            self.code = code; self.start = start; self.end = end; self.turns = turns
            self.labelSource = labelSource
        }

        private enum CodingKeys: String, CodingKey { case code, start, end, turns, labelSource }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            code = try values.decode(String.self, forKey: .code)
            start = try values.decode(String.self, forKey: .start)
            end = try values.decode(String.self, forKey: .end)
            turns = try values.decode([Turn].self, forKey: .turns)
            labelSource = try values.decodeIfPresent(LabelSource.self, forKey: .labelSource) ?? .invitation
        }
    }

    struct Metrics: Codable, Sendable {
        let events, turns: Int
        let logLoss, top1, top3: Double
        /// Top-choice calibration error over ten confidence bins. Brier is the
        /// sum of squared errors across candidates, averaged over draft turns.
        let calibrationError, brier: Double
    }

    struct Model: Codable, Sendable {
        let weights: [Double]
        let selected, through: String
        let trainingEvents, trainingTurns: Int
        // Diagnostics evaluate the frozen development fits on the last block.
        // Only the deployed coefficients are refit using all earlier history.
        let validation, rankOnly, oprOnly, combined: Metrics
        let enriched: Metrics?
        // Optional storage lets already-published single-season snapshots decode.
        fileprivate let priorCount: Int?
        fileprivate let startedFromPrior: Bool?
        var priorEvents: Int { priorCount ?? 0 }
        var bootstrap: Bool { startedFromPrior ?? false }
        let currentOnly: Metrics?

        enum CodingKeys: String, CodingKey {
            case weights, selected, through, trainingEvents, trainingTurns
            case validation, rankOnly, oprOnly, combined, enriched, currentOnly
            case priorCount = "priorEvents"
            case startedFromPrior = "bootstrap"
        }

        /// A utility, not a probability. Compare within one captain's pool.
        /// Use the two-feature prefix for every candidate if context is partial.
        func score(_ features: [Double]) -> Double {
            DraftLearning.utility(weights, features)
        }
    }

    /// Exclude forced choices and ambiguous events. Repeated event codes must
    /// never appear on both sides of a chronological split.
    private static func usable(_ samples: [Sample]) -> [Sample] {
        let grouped = Dictionary(grouping: samples) { $0.code.uppercased() }
        let format = Date.ISO8601FormatStyle().year().month().day()
        func validDay(_ value: String) -> Bool {
            guard value.count == 10, let date = try? format.parse(value) else { return false }
            return format.format(date) == value
        }
        return grouped.values.compactMap { group -> Sample? in
            guard group.count == 1, let sample = group.first, !sample.code.isEmpty,
                  validDay(sample.start), validDay(sample.end), sample.start <= sample.end,
                  sample.turns.allSatisfy({ turn in
                      turn.options.indices.contains(turn.chosen) && turn.options.allSatisfy {
                          ($0.count == 2 || $0.count == 5) && $0.allSatisfy { (0...1).contains($0) }
                      }
                  }) else { return nil }
            let choices = sample.turns.filter { $0.options.count > 1 }
            guard !choices.isEmpty else { return nil }
            return Sample(code: sample.code, start: sample.start, end: sample.end, turns: choices,
                          labelSource: sample.labelSource)
        }.sorted { ($0.start, $0.code) < ($1.start, $1.code) }
    }

    static func utility(_ weights: [Double], _ features: [Double]) -> Double {
        var score = 0.0
        for j in 0..<min(weights.count, features.count) { score += weights[j] * features[j] }
        return score
    }

    private static func softmax(_ scores: [Double]) -> (probabilities: [Double], logNormalizer: Double) {
        let peak = scores.max() ?? 0
        let shifted = scores.map { exp($0 - peak) }
        let total = shifted.reduce(0, +)
        return (shifted.map { $0 / total }, peak + log(total))
    }

    // Newton steps for conditional logit with a unit L2 penalty. The observed
    // information is the sum of within-pool feature covariances plus identity.
    // A bounded step prevents separation in a small or highly correlated field
    // from producing large jumps. There is no team ID, intercept or pick index.
    static func fit(_ turns: [Turn], active: [Int], initial: [Double] = [0, 0]) -> [Double] {
        var weights = initial
        let n = active.count
        for _ in 0..<64 {
            var gradient = active.map { -weights[$0] }
            var information = Array(repeating: Array(repeating: 0.0, count: n), count: n)
            for i in 0..<n { information[i][i] = 1 }
            for turn in turns {
                let scores = turn.options.map { utility(weights, $0) }
                let probabilities = softmax(scores).probabilities
                var mean = [Double](repeating: 0, count: n)
                for (features, probability) in zip(turn.options, probabilities) {
                    for i in 0..<n {
                        let weighted = probability * features[active[i]]
                        mean[i] += weighted
                        for j in 0..<n { information[i][j] += weighted * features[active[j]] }
                    }
                }
                for i in 0..<n {
                    gradient[i] += turn.options[turn.chosen][active[i]] - mean[i]
                    for j in 0..<n { information[i][j] -= mean[i] * mean[j] }
                }
            }
            // Positive definite systems of at most three free coefficients.
            for i in 0..<n {
                let pivot = information[i][i]
                for j in i..<n { information[i][j] /= pivot }
                gradient[i] /= pivot
                for k in 0..<n where k != i {
                    let factor = information[k][i]
                    for j in i..<n { information[k][j] -= factor * information[i][j] }
                    gradient[k] -= factor * gradient[i]
                }
            }
            let size = gradient.reduce(0.0) { $0 + abs($1) }
            if size < 1e-7 { break }
            for i in 0..<n { weights[active[i]] += gradient[i] / max(1, size) }
        }
        return weights
    }

    static func evaluate(_ weights: [Double], on samples: [Sample]) -> Metrics? {
        let events = usable(samples)
        guard !events.isEmpty, weights.count == 2 || weights.count == 5,
              weights.allSatisfy({ $0.isFinite && abs($0) <= 1e6 }) else { return nil }
        return audit(weights, on: events).metrics
    }

    private struct Audit {
        let metrics: Metrics
        let eventLoss: [Double]

        // Drafts in the same event share robots. Use paired differences by
        // event rather than treating each rejected robot as an independent trial.
        func improves(on other: Audit) -> Bool {
            let differences = zip(other.eventLoss, eventLoss).map(-)
            let count = Double(differences.count)
            let gain = differences.reduce(0, +) / count
            let variance = differences.reduce(0) { $0 + pow($1 - gain, 2) } / (count - 1)
            return metrics.logLoss < other.metrics.logLoss && gain > max(1e-6, sqrt(variance / count))
        }
    }

    private static func audit(_ weights: [Double], on events: [Sample]) -> Audit {
        var turns = 0, loss = 0.0, brier = 0.0, first = 0.0, three = 0.0
        var bins = [Double](repeating: 0, count: 10), losses: [Double] = []
        for event in events {
            var sum = 0.0
            for turn in event.turns {
                let applicable = turn.hasContext ? weights : Array(weights.prefix(2))
                let scores = turn.options.map { utility(applicable, $0) }
                let (probability, logNormalizer) = softmax(scores)
                let actual = scores[turn.chosen]
                sum += logNormalizer - actual
                // Fractional credit avoids manufacturing skill from the input
                // order when several candidates have exactly the same utility.
                let ahead = scores.filter { $0 > actual }.count
                let tied = scores.filter { $0 == actual }.count
                let hit = ahead == 0 ? 1 / Double(tied) : 0
                first += hit
                three += Double(min(tied, max(0, 3 - ahead))) / Double(tied)
                let confidence = probability.max() ?? 0
                bins[min(9, Int(confidence * 10))] += hit - confidence
                for (index, p) in probability.enumerated() {
                    brier += pow(p - (index == turn.chosen ? 1 : 0), 2)
                }
                turns += 1
            }
            losses.append(sum / Double(event.turns.count))
            loss += sum
        }
        let n = Double(turns)
        let metrics = Metrics(events: events.count, turns: turns, logLoss: loss / n,
            top1: first / n, top3: three / n,
            calibrationError: bins.reduce(0.0) { $0 + abs($1) } / n, brier: brier / n)
        return Audit(metrics: metrics, eventLoss: losses)
    }

    private enum Variant: String {
        case rank = "Rank"
        case opr = "OPR"
        case both = "Rank + OPR"
        case context = "Rank + OPR + context"
    }

    /// Evaluate a single training pool on two fixed BIOBUZZ blocks. The first
    /// selects the feature set. The second only confirms the frozen choice.
    private struct Candidate {
        let variant: Variant
        let tune, test, rank, opr, joint: Audit
        let rich: Audit?
        let confirmed: Bool

        init(turns: [Turn], tuning: [Sample], testing: [Sample]) {
            let rankWeights = fit(turns, active: [0])
            let oprWeights = fit(turns, active: [1])
            let jointWeights = fit(turns, active: [0, 1])
            let reference = audit(rankWeights, on: tuning)
            let single = audit(oprWeights, on: tuning)
            let both = audit(jointWeights, on: tuning)
            var choice = Variant.rank, best = reference
            if oprWeights[1] > 0, single.improves(on: reference) {
                choice = .opr
                best = single
            }
            if jointWeights[1] > 0, both.improves(on: reference), both.improves(on: best) {
                choice = .both
                best = both
            }

            // Hold the base fit fixed. Incomplete fields always use its prefix.
            let complete = turns.filter(\.hasContext)
            if complete.count >= 32, jointWeights[1] > 0 {
                let coefficients = fit(complete, active: [2, 3, 4], initial: jointWeights + [0, 0, 0])
                let adjusted = audit(coefficients, on: tuning)
                if both.improves(on: reference), adjusted.improves(on: both), adjusted.improves(on: best) {
                    choice = .context
                    best = adjusted
                }
                rich = audit(coefficients, on: testing)
            } else {
                rich = nil
            }
            variant = choice
            tune = best
            rank = audit(rankWeights, on: testing)
            opr = audit(oprWeights, on: testing)
            joint = audit(jointWeights, on: testing)
            switch choice {
            case .rank: test = rank
            case .opr: test = opr
            case .both: test = joint
            case .context: test = rich ?? joint
            }
            let contextOK = choice != .context || (joint.improves(on: rank) && test.improves(on: joint))
            confirmed = choice != .rank && contextOK && test.improves(on: rank)
        }
    }

    private static func refit(_ variant: Variant, using turns: [Turn]) -> [Double] {
        let weights = fit(turns, active: variant == .opr ? [1] : [0, 1])
        guard variant == .context else { return weights }
        return fit(turns.filter(\.hasContext), active: [2, 3, 4], initial: weights + [0, 0, 0])
    }

    /// Cohorts are restricted to one tournament level, bracket size and
    /// historical cutoff by the publisher. Deduplicate each season separately
    /// because the same event code commonly recurs the following season.
    static func train(_ samples: [Sample], priorSeason: [Sample] = []) -> Model? {
        let events = usable(samples)
        guard events.count >= 8 else { return nil }
        let earlier = usable(priorSeason).filter { $0.end < events[0].start }
        let priorTurns = earlier.flatMap(\.turns)
        let currentTurns = events.flatMap(\.turns)
        let tuneDay = events[events.count / 2].start
        let testDay = events[events.count * 3 / 4].start
        let training = events.filter { $0.end < tuneDay }
        let development = events.filter { $0.start >= tuneDay && $0.end < testDay }
        let final = events.filter { $0.start >= testDay }
        let turns = training.flatMap(\.turns)

        func enough(_ batch: [Sample]) -> Bool {
            batch.count >= 4 && batch.reduce(0) { $0 + $1.turns.count } >= 16
        }
        let bootstrap = training.count < 8 || turns.count < 32 || !enough(development) || !enough(final)
        // If there is too little BIOBUZZ history for a three-way split, fit on
        // DECODE alone and reserve *two* later BIOBUZZ blocks to validate it.
        let tuning = bootstrap ? training : development
        let testing = bootstrap ? events.filter { $0.start >= tuneDay } : final
        guard enough(tuning), enough(testing) else { return nil }

        func snapshot(_ candidate: Candidate, prior: Bool, comparison: Audit? = nil) -> Model? {
            guard candidate.confirmed else { return nil }
            let all = prior ? priorTurns + currentTurns : currentTurns
            let weights = refit(candidate.variant, using: all)
            guard weights[1] > 0 else { return nil }
            let count = prior ? earlier.count : 0
            return Model(weights: weights, selected: candidate.variant.rawValue,
                through: events.map(\.end).max() ?? "", trainingEvents: events.count + count, trainingTurns: all.count,
                validation: candidate.test.metrics, rankOnly: candidate.rank.metrics, oprOnly: candidate.opr.metrics,
                combined: candidate.joint.metrics, enriched: candidate.rich?.metrics,
                priorCount: count, startedFromPrior: bootstrap, currentOnly: comparison?.metrics)
        }

        let current = bootstrap ? nil : Candidate(turns: turns, tuning: tuning, testing: testing)
        if earlier.count >= 8, priorTurns.count >= 32 {
            let pool = bootstrap ? priorTurns : priorTurns + turns
            let transfer = Candidate(turns: pool, tuning: tuning, testing: testing)
            if transfer.confirmed {
                if let current {
                    // Adding DECODE must improve both stages on identical dates
                    // over the best BIOBUZZ-only feature set chosen on tuning.
                    if transfer.tune.improves(on: current.tune), transfer.test.improves(on: current.test),
                       transfer.test.improves(on: current.rank),
                       let model = snapshot(transfer, prior: true, comparison: current.test) { return model }
                } else {
                    // Compare the DECODE-only development fit to a provisional
                    // same-feature fit from the first BIOBUZZ block. Neither
                    // uses a result from the second block for training.
                    let sameSeason = audit(refit(transfer.variant, using: turns), on: testing)
                    let rank = audit(fit(turns, active: [0]), on: testing)
                    guard transfer.test.improves(on: sameSeason), transfer.test.improves(on: rank) else { return nil }
                    return snapshot(transfer, prior: true, comparison: sameSeason)
                }
            }
        }
        guard let current else { return nil }
        return snapshot(current, prior: false)
    }
}
