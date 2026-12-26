import Foundation

struct Snapshot: Decodable {
  let event: FTCEvent
  let season: Int
  let matches: [FTCMatch]
  let details: [FTCScoreDetails]
  // Optional UTC observation times for archives with per-feed provenance.
  let resultsObserved: Double?
  let detailsObserved: [String: Double]?
  let playoffSchedule: FTCEventSchedule?
  let playoffScheduleObserved: Double?

  var collection: PredictorCollection {
    PredictorCollection.collect(season: season, event: event, matches: matches,
      observed: resultsObserved.map(Date.init(timeIntervalSince1970:)),
      details: details.map { feed in
        (feed, detailsObserved?[feed.level.rawValue].map(Date.init(timeIntervalSince1970:)))
      }, playoffSchedule: playoffSchedule.flatMap { schedule in
        playoffScheduleObserved.map { (schedule, Date(timeIntervalSince1970: $0)) }
      })
  }
}

private struct Prediction {
  var outcomes: OutcomeProbabilities? = nil
  var points: [Double]? = nil
  var interval: ClosedRange<Int>? = nil
}

private struct Evaluation {
  var outcomeN = 0, scoreN = 0, intervalN = 0, covered = 0
  var correct = 0.0, brier = 0.0, loss = 0.0, scoreError = 0.0
  var marginError = 0.0, signedError = 0.0
  var bins = [Int: (sum: Double, wins: Int, n: Int)]()
  var predicted = [0.0, 0, 0], observed = [0, 0, 0]

  mutating func add(_ prediction: Prediction, game: PredictorGame) {
    if let probabilities = prediction.outcomes?.values, let result = game.result {
      let outcome = result + 1
      let best = probabilities.max() ?? 0
      if best - probabilities[outcome] < 1e-12 {
        correct += 1 / Double(probabilities.filter { best - $0 < 1e-12 }.count)
      }
      outcomeN += 1
      loss -= log(max(1e-15, probabilities[outcome]))
      for i in probabilities.indices {
        let truth = i == outcome ? 1 : 0
        brier += pow(probabilities[i] - Double(truth), 2)
        predicted[i] += probabilities[i]
        observed[i] += truth
        let key = 10 * i + min(4, Int(probabilities[i] * 5))
        var bin = bins[key, default: (0, 0, 0)]
        bin.sum += probabilities[i]
        bin.wins += truth
        bin.n += 1
        bins[key] = bin
      }
    }
    if let points = prediction.points {
      let r = points[0] - Double(game.redPoints)
      let b = points[1] - Double(game.bluePoints)
      scoreN += 1
      scoreError += (abs(r) + abs(b)) / 2
      marginError += abs(r - b)
      signedError += r - b
    }
    if let interval = prediction.interval {
      intervalN += 1
      if interval.contains(game.redPoints - game.bluePoints) { covered += 1 }
    }
  }

  func value(_ total: Double, _ n: Int) -> String {
    n == 0 ? "—" : String(format: "%.3f", total / Double(n))
  }

  var summary: String {
    [String(outcomeN), value(correct, outcomeN), value(brier, outcomeN), value(loss, outcomeN),
     String(scoreN), value(scoreError, scoreN), value(marginError, scoreN), value(signedError, scoreN),
     value(-signedError, scoreN), "\(covered)/\(intervalN)"].joined(separator: " ")
  }

  var calibration: String {
    guard outcomeN > 0 else { return "" }
    let totals = zip(predicted, observed).map { value($0.0, outcomeN) + "/" + value(Double($0.1), outcomeN) }
    let detail = bins.keys.sorted().compactMap { key -> String? in
      guard let bin = bins[key] else { return nil }
      return "\(key):\(bin.n)/\(value(bin.sum, bin.n))/\(value(Double(bin.wins), bin.n))"
    }
    return "frequency B/D/R \(totals.joined(separator: " ")) | calibration \(detail.joined(separator: " "))"
  }
}

private struct ReplayFold {
  let rows: [PredictorGame]
  let targets: [PredictorGame]
  let mode: PredictorAvailability

  func request(_ game: PredictorGame) -> PredictionRequest {
    .init(season: game.season, red: game.red, blue: game.blue,
      cutoff: game.timing.start ?? .distantPast, mode: mode, target: game.id)
  }

  func run() throws {
    guard targets.count >= 5,
      let trainEnd = targets[targets.count * 60 / 100].timing.start,
      let freeze = targets[targets.count * 80 / 100].timing.start else {
      if let season = rows.first?.season {
        print("\(season) \(mode.rawValue) | insufficient ordered targets (\(targets.count))")
      }
      return
    }
    let train = targets.filter { ($0.timing.start ?? .distantPast) < trainEnd }
    let development = targets.filter {
      guard let start = $0.timing.start else { return false }
      return start >= trainEnd && start < freeze
    }
    let heldout = targets.filter { ($0.timing.start ?? .distantPast) >= freeze }
    let models = SkillCandidate.allCases
    let penalties = [6.0, 2, 18]
    // A development label can tune the model only if that exact version was
    // available by freeze. The latest export is still useful for evaluation.
    let known = development.filter {
      $0.timing.available(in: mode).map { $0 < freeze } == true
    }
    var tuning = [Double: Evaluation]()
    var oprErrors = [Double]()
    var classicDev = [SkillCandidate: Evaluation]()
    for game in known {
      for penalty in penalties {
        let forecast = try PredictorEngine.forecast(rows, request: request(game),
          models: penalty == 6 ? models : [], penalty: penalty, components: false,
          residuals: false, baselines: penalty == 6)
        tuning[penalty, default: Evaluation()].add(
          .init(points: forecast.scores.map { [Double($0.red), Double($0.blue)] }), game: game)
        if let points = forecast.opr {
          oprErrors.append(Double(game.redPoints - game.bluePoints) - (points[0] - points[1]))
        }
        for (model, skill) in forecast.skills {
          classicDev[model, default: Evaluation()].add(.init(outcomes: skill.outcomes), game: game)
        }
      }
    }
    let penalty = penalties.filter { tuning[$0, default: Evaluation()].scoreN >= 5 }.min {
      let l = tuning[$0, default: Evaluation()]
      let r = tuning[$1, default: Evaluation()]
      return l.marginError / Double(l.scoreN) < r.marginError / Double(r.scoreN)
    } ?? 6
    let commonDev = known.filter { $0.result != nil }.count
    let devWinner = commonDev >= 20 ? models.filter { classicDev[$0]?.outcomeN == commonDev }.min {
      guard let l = classicDev[$0], let r = classicDev[$1] else { return false }
      return (l.loss, l.brier, $0.rawValue) < (r.loss, r.brier, $1.rawValue)
    } : nil
    let names = models.map(\.rawValue) + ["Score margin", "Replay blend", "OPR", "Alliance mean", "Frequencies"]
    var metrics = [String: Evaluation]()
    var denominators = [String: Int]()
    var margins = [Double]()
    var residualSizes = [Int]()
    var breakdownSizes = [Int]()
    for game in heldout {
      let output = try PredictorEngine.forecast(rows, request: request(game), models: models,
        penalty: penalty, penaltyEffectiveFrom: freeze, components: false, baselines: true)
      residualSizes.append(output.residualCount)
      breakdownSizes.append(output.breakdownMatches)
      margins.append(contentsOf: output.marginErrors)
      let minExperience = (game.red + game.blue).map { output.experience[$0, default: 0] }.min() ?? 0
      let groups = ["all", game.id.level.rawValue,
        minExperience < 5 ? "experience 0–4" : minExperience < 15 ? "experience 5–14" : "experience 15+"]
      var predictions = output.skills.mapValues { Prediction(outcomes: $0.outcomes) }
        .reduce(into: [String: Prediction]()) { $0[$1.key.rawValue] = $1.value }
      predictions["Score margin"] = .init(outcomes: output.distribution?.probabilities,
        points: output.scores.map { [Double($0.red), Double($0.blue)] },
        interval: output.distribution?.central80)
      if let classic = output.skills[.classic]?.outcomes.values,
        let score = output.distribution?.probabilities.values {
        predictions["Replay blend"] = .init(outcomes: .init(blue: classic[0] + score[0],
          draw: classic[1] + score[1], red: classic[2] + score[2]))
      }
      if let points = output.opr {
        let expected = points[0] - points[1]
        let distribution = ScoreMarginDistribution(expected: expected, errors: oprErrors, minimum: 3)
        predictions["OPR"] = .init(outcomes: distribution?.probabilities, points: points,
          interval: distribution?.central80)
      }
      predictions["Alliance mean"] = .init(points: output.historicalMean.map { [$0, $0] })
      predictions["Frequencies"] = .init(outcomes: output.frequencies)

      for group in groups {
        denominators[group, default: 0] += 1
        for name in names {
          let forecast = predictions[name] ?? Prediction()
          metrics["\(group) | \(name)", default: Evaluation()].add(forecast, game: game)
        }
      }
      for baseline in ["OPR", "Alliance mean", "Frequencies"] {
        guard let reference = predictions[baseline] else { continue }
        for candidate in models.map(\.rawValue) + ["Score margin", "Replay blend"] {
          guard let forecast = predictions[candidate] else { continue }
          let commonOutcome = forecast.outcomes != nil && reference.outcomes != nil
          let commonScore = forecast.points != nil && reference.points != nil
          guard commonOutcome || commonScore else { continue }
          let prefix = "paired | \(candidate) vs \(baseline)"
          metrics[prefix + " candidate", default: Evaluation()].add(.init(
            outcomes: commonOutcome ? forecast.outcomes : nil, points: commonScore ? forecast.points : nil),
            game: game)
          metrics[prefix + " baseline", default: Evaluation()].add(.init(
            outcomes: commonOutcome ? reference.outcomes : nil, points: commonScore ? reference.points : nil),
            game: game)
        }
      }
    }
    print("\n\(targets[0].season) \(mode == .strict ? "STRICT" : "POSTED-TIME SENSITIVITY")",
      "train/development/held out \(train.count)/\(development.count)/\(heldout.count)",
      "| unavailable official held-out outcomes \(heldout.filter { $0.result == nil }.count)")
    print("Development labels available by freeze \(known.count)/\(development.count)",
      "| penalty \(penalty) | OPR development residuals \(oprErrors.count)",
      "| development outcome selection \(devWinner?.rawValue ?? "insufficient support")")
    print("Stratum attempted", denominators.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
    print("Held-out residual sample sizes", residualSizes, "| raw calibration residual mean",
      Evaluation().value(margins.reduce(0, +), margins.count))
    print("Verified component matches per held-out prefix", breakdownSizes)
    print("OutcomeN accuracy Brier logLoss scoreN scoreMAE marginMAE signedMarginError residualBias intervalCovered/N")
    for key in metrics.keys.sorted() {
      guard let evaluation = metrics[key] else { continue }
      print(key, evaluation.summary)
      if key.hasPrefix("all |"), !evaluation.calibration.isEmpty { print("  ", evaluation.calibration) }
    }
  }
}

@main enum Replay {
  static func main() throws {
    let input = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let snapshots = try JSONDecoder().decode([Snapshot].self, from: input)
    let collections = snapshots.map(\.collection)
    let games = collections.flatMap(\.games)
    try PredictorChecks.run(games)
    let exclusions = collections.reduce(into: [PredictorExclusion: Int]()) {
      $0.merge($1.exclusions, uniquingKeysWith: +)
    }
    print("Normalized", games.count, "of", snapshots.reduce(0) { $0 + $1.matches.count },
      "| exclusions", exclusions.sorted { $0.key.rawValue < $1.key.rawValue })
    for season in Set(games.map(\.season)).sorted() {
      let rows = games.filter { $0.season == season }
      let targets = Dictionary(grouping: rows, by: \.id).values.compactMap { versions in
        versions.filter { !$0.timing.indeterminate && $0.timing.start != nil }.max {
          ($0.timing.observed ?? .distantPast) < ($1.timing.observed ?? .distantPast)
        }
      }.sorted(by: PredictorGame.ordered)
      for mode in PredictorAvailability.allCases {
        try ReplayFold(rows: rows, targets: targets, mode: mode).run()
      }
    }
    let auditID = PredictorMatchID(season: 2026, event: "USCANOSJQ", level: .playoff, series: 2, number: 1)
    if let target = games.first(where: { $0.id == auditID }),
      Set(target.red) == [20373, 18715], Set(target.blue) == [22994, 7641],
      target.redPoints == 58, target.bluePoints == 76, let cutoff = target.timing.start {
      for mode in PredictorAvailability.allCases {
        let output = try PredictorEngine.forecast(games, request: .init(season: 2026,
          red: target.red, blue: target.blue, cutoff: cutoff, mode: mode, target: auditID), baselines: true)
        print("Audit \(mode.rawValue) | matches \(output.matches) | Blue",
          output.skills[.classic].map { String(format: "%.2f%%", $0.probabilities[0] * 100) } ?? "unavailable",
          "| Red–Blue score", output.scores.map { "\($0.red)–\($0.blue)" } ?? "unavailable",
          "| residuals \(output.residualCount)")
      }
    } else {
      print("Audit target unavailable in this snapshot")
    }
  }
}
