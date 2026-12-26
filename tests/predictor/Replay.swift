import Foundation

struct Snapshot: Decodable {
  let event: FTCEvent
  let season: Int
  let matches: [FTCMatch]
  let details: [FTCScoreDetails]
}

struct Evaluation {
  var count = 0, correct = 0.0
  var brier = 0.0, loss = 0.0, score = 0.0, margin = 0.0
  var scores = 0
  var bins = [Int: (sum: Double, wins: Int, n: Int)]()
  mutating func add(_ probabilities: [Double], game: PredictorGame, points: [Double]?) {
    count += 1
    let outcome = game.result + 1
    let maxP = probabilities.max()!
    // Fractional credit is the expected accuracy under uniform argmax tie breaking.
    if maxP - probabilities[outcome] < 1e-12 {
      correct += 1 / Double(probabilities.filter { maxP - $0 < 1e-12 }.count)
    }
    loss -= log(max(1e-15, probabilities[outcome]))
    for i in probabilities.indices {
      let truth = i == outcome ? 1 : 0
      brier += pow(probabilities[i] - Double(truth), 2)
      let key = 10 * i + min(4, Int(probabilities[i] * 5))
      var bin = bins[key, default: (0, 0, 0)]
      bin.sum += probabilities[i]
      bin.wins += truth
      bin.n += 1
      bins[key] = bin
    }
    if let points {
      let r = points[0] - Double(game.redPoints)
      let b = points[1] - Double(game.bluePoints)
      scores += 1
      score += (abs(r) + abs(b)) / 2
      margin += abs(r - b)
    }
  }
  var summary: String {
    let n = Double(count)
    let mae =
      scores > 0
      ? String(format: "%.2f %.2f", score / Double(scores), margin / Double(scores)) : "— —"
    return String(format: "%d %.3f %.3f %.3f ", count, Double(correct) / n, brier / n, loss / n)
      + mae
  }
}

func opr(_ prefix: [PredictorGame], target: PredictorGame) -> [Double]? {
  var estimates = [Int: Double]()
  var counts = [Int: Int]()
  for group in Dictionary(grouping: prefix.filter { !$0.playoff }, by: \.event).values {
    let lineups = group.flatMap { [$0.red, $0.blue] }
    let points = group.flatMap { [Double($0.redPoints), Double($0.bluePoints)] }
    let teams = Set(lineups.joined()).sorted()
    guard lineups.count >= teams.count else { continue }
    let matrix = teams.flatMap { t in lineups.map { $0.contains(t) ? 1.0 : 0.0 } }
    guard
      let fit = RatingLeastSquares.solve(
        matrix: matrix, rows: lineups.count, columns: teams.count, observations: points, targets: 1)?
        .first
    else { continue }
    for (i, t) in teams.enumerated() {
      let n = lineups.filter { $0.contains(t) }.count
      estimates[t, default: 0] += Double(n) * fit[i]
      counts[t, default: 0] += n
    }
  }
  guard (target.red + target.blue).allSatisfy({ counts[$0] != nil }) else { return nil }
  return [target.red, target.blue].map { side in
    side.reduce(0) { $0 + estimates[$1]! / Double(counts[$1]!) }
  }
}

@main enum Replay {
  static func main() throws {
    let input = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let snapshots = try JSONDecoder().decode([Snapshot].self, from: input)
    let games = snapshots.flatMap {
      PredictorGame.collect(
        season: $0.season, event: $0.event, matches: $0.matches, details: $0.details)
    }
    try PredictorChecks.run(games)
    print("Eligible", games.count, "of", snapshots.reduce(0) { $0 + $1.matches.count })
    for year in Set(games.map(\.season)).sorted() {
      let rows = games.filter { $0.season == year }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
      for strict in [true, false] {
        var metrics = [String: Evaluation]()
        let train = rows[Int(Double(rows.count) * 0.6)].start
        let test = rows[Int(Double(rows.count) * 0.8)].start
        var devOPRErrors = [Double]()
        for g in rows where g.start >= train {
          let earlier = PredictorGame.prefix(
            rows, season: year, before: g.start, postedOnly: !strict)
          let sides = Set(g.red + g.blue)
          let events = Set(
            earlier.filter { !sides.isDisjoint(with: $0.red + $0.blue) }.map(\.event)
          ).union([g.event])
          let prefix = earlier.filter { events.contains($0.event) }
          let phase = g.start < test ? "dev" : "test"
          let experience = sides.map { t in prefix.filter { ($0.red + $0.blue).contains(t) }.count }
            .min()!
          let groups = [
            phase, phase + (g.playoff ? "/playoff" : "/qual"),
            phase + (experience < 5 ? "/0-4" : experience < 15 ? "/5-14" : "/15+"),
          ]
          func add(_ name: String, _ p: [Double], _ pts: [Double]? = nil) {
            for group in groups {
              metrics[group + " " + name, default: Evaluation()].add(p, game: g, points: pts)
            }
          }
          let scores = PredictorScores.calculate(
            prefix, red: g.red, blue: g.blue, components: false)
          let baseline = opr(prefix, target: g)
          for model in SkillCandidate.allCases {
            let forecast = PredictorSkill.forecast(
              prefix, red: g.red, blue: g.blue, at: g.start, model: model)
            precondition(
              forecast.percentages.reduce(0, +) == 100
                && abs(forecast.probabilities.reduce(0, +) - 1) < 1e-10)
            add(
              model.rawValue, forecast.probabilities,
              scores.map { [Double($0.red), Double($0.blue)] })
            if baseline != nil { add("paired-" + model.rawValue, forecast.probabilities) }
          }
          let average =
            Double(prefix.reduce(0) { $0 + $1.redPoints + $1.bluePoints })
            / Double(max(1, 2 * prefix.count))
          add(
            "frequency+mean",
            (-1...1).map { outcome in
              Double(1 + prefix.filter { $0.result == outcome }.count) / Double(3 + prefix.count)
            }, prefix.isEmpty ? nil : [average, average])
          if let baseline {
            let margin = baseline[0] - baseline[1]
            let sd = sqrt((2500 + devOPRErrors.reduce(0, +)) / Double(1 + devOPRErrors.count))
            add(
              "OPR", SkillForecast(mean: margin, deviation: sd, margin: 0.5).probabilities, baseline
            )
            if phase == "dev" {
              devOPRErrors.append(pow(margin - Double(g.redPoints - g.bluePoints), 2))
            }
          }
        }
        print(
          "\n", year, strict ? "STRICT" : "POSTED-TIME SENSITIVITY", "dev/test starts", train, test)
        print("split model N accuracy Brier logLoss scoreMAE marginMAE")
        for key in metrics.keys.sorted() {
          let m = metrics[key]!
          print(key, m.summary)
          if key.hasPrefix("test ") {
            print(
              "calibration (class/bin, N, predicted, observed)",
              m.bins.keys.sorted().map { k in
                let b = m.bins[k]!
                return String(
                  format: "%d:%d/%.3f/%.3f", k, b.n, b.sum / Double(b.n),
                  Double(b.wins) / Double(b.n))
              }.joined(separator: " "))
          }
        }
      }
      let last = rows.last!
      for model in SkillCandidate.allCases {
        for size in 1...2 {
          let r = Array(last.red.prefix(size))
          let b = Array(last.blue.prefix(size))
          let f = PredictorSkill.forecast(
            rows, red: r, blue: b, at: last.start + 86400, model: model)
          let mirror = PredictorSkill.forecast(
            rows, red: b, blue: r, at: last.start + 86400, model: model)
          precondition(
            abs(f.probabilities[0] - mirror.probabilities[2]) < 1e-8
              && f.percentages.reduce(0, +) == 100)
          let scores = PredictorScores.calculate(rows, red: r, blue: b)!
          let totals = scores.components.filter {
            ["Autonomous total", "TeleOp total", "Awarded foul points", "Unallocated"].contains(
              $0.name)
          }
          precondition(
            totals.reduce(0) { $0 + $1.red } == scores.red
              && totals.reduce(0) { $0 + $1.blue } == scores.blue)
        }
      }
    }
  }
}
