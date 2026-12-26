import Foundation

enum PredictorChecks {
  static func run(_ recorded: [PredictorGame]) throws {
    let game = recorded[0]
    func fixture(_ i: Int, result: Int, season: Int = 2026) -> PredictorGame {
      let red = [1, i % 5 + 3]
      let blue = [2, (i + 2) % 5 + 3]
      return .init(
        season: season, event: "CHECK", id: "CHECK/\(i)", playoff: false, start: Double(i) * 3600,
        posted: Double(i) * 3600 + 120, available: Double(i) * 3600 + 120,
        red: red, blue: blue, redPoints: 50 + 20 * result, bluePoints: 50, result: result,
        redFields: ["autoPoints": 10, "teleopPoints": 40 + 20 * result, "awardedFouls": 0],
        blueFields: ["autoPoints": 10, "teleopPoints": 40, "awardedFouls": 0])
    }
    let first = fixture(1, result: 1)
    let rows = (1...32).map { fixture($0, result: $0 % 7 == 0 ? 0 : 1) }
    let cutoff = fixture(33, result: 0)
    let before = PredictorGame.prefix(rows, season: 2026, before: cutoff.start)
    let after = PredictorGame.prefix(
      rows + [
        fixture(33, result: -1), fixture(34, result: 1), fixture(2, result: -1, season: 2025),
      ], season: 2026, before: cutoff.start)
    precondition(before.map(\.id) == after.map(\.id))
    precondition(opr(before, target: cutoff) == opr(after, target: cutoff))
    // Use an identifiable, real qualification design for the OPR regression.
    let actual = recorded.filter { $0.season == game.season }
    let target = actual.last!
    let prefix = PredictorGame.prefix(actual, season: target.season, before: target.start, postedOnly: true)
    let baseline = opr(prefix, target: target)
    precondition(baseline != nil)
    let augmented = actual + [target, target]
    precondition(opr(PredictorGame.prefix(augmented, season: target.season, before: target.start, postedOnly: true), target: target) == baseline)
    for model in SkillCandidate.allCases {
      func predict(_ games: [PredictorGame]) -> SkillForecast {
        PredictorSkill.forecast(games, red: [1], blue: [2], at: cutoff.start, model: model)
      }
      let prior = predict([])
      let win = predict([first])
      let draw = predict([fixture(1, result: 0)])
      precondition(abs(prior.mean) < 1e-9 && win.mean > 0 && abs(draw.mean) < 1e-8)
      precondition(predict(before).probabilities == predict(after).probabilities)
      precondition(predict(before).percentages.reduce(0, +) == 100)
      if model == .classic {
        let margin = PredictorSkill.drawMargin(ties: 0, count: 0, players: 4)
        let variance: Double = pow(25.0 / 3, 2)
        let sd = sqrt(4 * (variance + pow(25.0 / 6, 2)))
        let v = SkillForecast.density(margin / sd) / SkillForecast.cdf(-margin / sd)
        precondition(abs(win.mean - 2 * variance * v / sd) < 1e-8)
        precondition(win.deviation < prior.deviation)
      }
    }
    for result in [-1, 0, 1] {
      let moments = SkillForecast(mean: 1000, deviation: 1, margin: 0.1).correction(result)
      precondition(moments.0.isFinite && (0...1).contains(moments.1))
    }
    precondition(PredictorScores.calculate([], red: game.red, blue: game.blue) == nil)
    print(
      "Passed sparse, extensive, 1v1, draw, extreme-tail, season, future-result and OPR cutoff checks"
    )
  }
}
