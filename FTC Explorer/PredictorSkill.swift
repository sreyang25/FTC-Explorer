import Foundation

nonisolated struct SkillForecast: Equatable, Sendable {
  let mean, deviation, margin: Double
  static func cdf(_ x: Double) -> Double { erfc(-x / sqrt(2)) / 2 }
  static func density(_ x: Double) -> Double { exp(-x * x / 2) / sqrt(2 * .pi) }
  var outcomes: OutcomeProbabilities {
    let lower = (-margin - mean) / deviation
    let upper = (margin - mean) / deviation
    let blue = Self.cdf(lower)
    let red = Self.cdf(-upper)
    let draw = lower > 0 ? Self.cdf(-lower) - Self.cdf(-upper) : Self.cdf(upper) - blue
    return .init(blue: blue, draw: draw, red: red)
  }
  var probabilities: [Double] { outcomes.values }
  var percentages: [Int] { outcomes.percentages }

  // Conditional standard-normal mean and reduction in variance.
  func correction(_ result: Int) -> (Double, Double) {
    if result != 0 {
      let boundary = (margin - Double(result) * mean) / deviation
      if boundary > 7 {
        let (mean, reduction) = Self.tailMoments(from: boundary, to: .infinity)
        return (Double(result) * mean, reduction)
      }
      let v = Self.density(boundary) / Self.cdf(-boundary)
      return (Double(result) * v, min(1, max(0, v * (v - boundary))))
    }

    let lower = (-margin - mean) / deviation
    let upper = (margin - mean) / deviation
    if lower > 5 { return Self.tailMoments(from: lower, to: upper) }
    if upper < -5 {
      let (mean, reduction) = Self.tailMoments(from: -upper, to: -lower)
      return (-mean, reduction)
    }
    if upper - lower < 1e-4 { return ((lower + upper) / 2, 1) }
    let mass = outcomes.values[1]
    let v = (Self.density(lower) - Self.density(upper)) / mass
    return (v, min(1, max(0, v * v
      + (upper * Self.density(upper) - lower * Self.density(lower)) / mass)))
  }

  // Integrate the conditional density relative to its value at the boundary.
  // Working in scaled offsets avoids both CDF underflow and cancellation in variance.
  private static func tailMoments(from lower: Double, to upper: Double) -> (Double, Double) {
    let scale = max(1, lower)
    let extent = min(40, (upper - lower) * scale)
    guard extent > 0 else { return (lower, 1) }
    let count = 2 * max(8, Int(ceil(extent * 8)))
    let step = extent / Double(count)
    var mass = 0.0, first = 0.0, second = 0.0
    for i in 0...count {
      let x = Double(i) * step
      let offset = x / scale
      let weight = (i == 0 || i == count ? 1.0 : i.isMultiple(of: 2) ? 2.0 : 4.0)
        * exp(-lower * offset - offset * offset / 2)
      mass += weight
      first += weight * offset
      second += weight * offset * offset
    }
    let mean = first / mass
    return (lower + mean, min(1, max(0, 1 - (second / mass - mean * mean))))
  }
}

nonisolated enum SkillCandidate: String, CaseIterable {
  case classic, margin, phases, categories, experience, consistency, temporal, forward
}

// Gaussian expectation propagation on a chain of skill states per team.
// Each outcome contributes a Gaussian site per participant. Backward messages
// carry only observations inside the caller's already-truncated prefix.
nonisolated enum PredictorSkill {
  static let beta = 25.0 / 6
  static func drift(_ days: Double, temporal: Bool) -> Double {
    temporal ? 0.25 * max(0, days) : pow(25.0 / 300, 2)
  }
  struct Gaussian {
    var precision = 0.0, weighted = 0.0
    init() {}
    init(_ mean: Double, _ variance: Double) {
      precision = 1 / variance
      weighted = mean / variance
    }
    var mean: Double { weighted / precision }
    var variance: Double { 1 / precision }
    static func + (l: Self, r: Self) -> Self {
      var g = l
      g.precision += r.precision
      g.weighted += r.weighted
      return g
    }
    func diffuse(_ noise: Double) -> Self { precision > 0 ? Self(mean, variance + noise) : self }
  }
  static func forecast(
    _ rows: [PredictorGame], red: [Int], blue: [Int], at date: Double, model: SkillCandidate
  ) -> SkillForecast {
    let games = rows.sorted(by: PredictorGame.ordered)
    switch model {
    case .phases, .categories, .experience, .consistency:
      return componentForecast(games, red: red, blue: blue, at: date, model: model)
    default: break
    }
    let temporal = model == .temporal || model == .forward
    let n = games.count * 4
    var sites = Array(repeating: Gaussian(), count: n)
    var forward = sites
    var backward = sites
    var previous = [Int?](repeating: nil, count: n)
    var last = [Int: Int]()
    for (i, g) in games.enumerated() {
      for (j, t) in (g.red + g.blue).enumerated() {
        previous[i * 4 + j] = last.updateValue(i * 4 + j, forKey: t)
      }
    }
    let prior = Gaussian(25, pow(25.0 / 3, 2))
    func noise(_ i: Int, _ j: Int) -> Double {
      drift((games[i / 4].start - games[j / 4].start) / 86400, temporal: temporal)
    }
    let passes = model == .temporal ? 12 : 1
    var threshold = 0.1
    for _ in 0..<passes {
      var ties = 0
      var sumSquares = 0.0
      var largestChange = 0.0
      for (i, g) in games.enumerated() {
        let indices = Array(i * 4..<i * 4 + 4)
        for k in indices {
          forward[k] = previous[k].map { (forward[$0] + sites[$0]).diffuse(noise(k, $0)) } ?? prior
        }
        let cavity = indices.map { forward[$0] + backward[$0] }
        let mean = cavity[0].mean + cavity[1].mean - cavity[2].mean - cavity[3].mean
        // Smoothed earlier tie frequency, mapped to a performance draw margin.
        threshold = drawMargin(ties: ties, count: i, players: 4)
        let variance = cavity.reduce(4 * beta * beta) { $0 + $1.variance }
        let prediction = SkillForecast(mean: mean, deviation: sqrt(variance), margin: threshold)
        var (v, w) = prediction.correction(g.result ?? 0)
        if model == .margin, g.result == (g.redPoints - g.bluePoints).signum() {
          // Continuous alliance margin replaces the ordinal observation.
          // Scale points from earlier margins only, with a weak scale prior.
          let scale = sqrt((4 * 2500 + sumSquares) / Double(4 + i)) / (2 * beta)
          v = (Double(g.redPoints - g.bluePoints) / scale - mean) / sqrt(variance)
          w = 1
        }
        for (j, k) in indices.enumerated() {
          let c = cavity[j]
          let sign = j < 2 ? 1.0 : -1
          let posterior = Gaussian(
            c.mean + sign * c.variance * v / sqrt(variance),
            max(1e-8, c.variance * (1 - c.variance * w / variance)))
          var site = Gaussian()
          site.precision = max(0, posterior.precision - c.precision)
          site.weighted = posterior.weighted - c.weighted
          largestChange = max(largestChange, abs(site.weighted - sites[k].weighted))
          sites[k] = site
        }
        ties += g.result == 0 ? 1 : 0
        sumSquares += pow(Double(g.redPoints - g.bluePoints), 2)
      }
      if passes == 1 || largestChange < 1e-6 { break }
      for k in (0..<n).reversed() {
        if let p = previous[k] { backward[p] = (backward[k] + sites[k]).diffuse(noise(k, p)) }
      }
    }
    var mean = 0.0
    var variance = 0.0
    for (i, t) in (red + blue).enumerated() {
      let skill =
        last[t].map {
          (forward[$0] + sites[$0]).diffuse(
            drift((date - games[$0 / 4].start) / 86400, temporal: temporal))
        } ?? prior
      mean += (i < red.count ? 1 : -1) * skill.mean
      variance += skill.variance + beta * beta
    }
    return SkillForecast(
      mean: mean, deviation: sqrt(variance),
      margin: drawMargin(
        ties: games.filter { $0.result == 0 }.count, count: games.count,
        players: red.count + blue.count))
  }
  static func drawMargin(ties: Int, count: Int, players: Int) -> Double {
    let rate = (Double(ties) + 0.5) / (Double(count) + 20)
    var lo = 0.0
    var hi = 5.0
    for _ in 0..<22 {
      let mid = (lo + hi) / 2
      if 2 * SkillForecast.cdf(mid) - 1 < rate { lo = mid } else { hi = mid }
    }
    return (lo + hi) / 2 * beta * sqrt(Double(players))
  }
}

nonisolated extension PredictorSkill {
  // A vector of Gaussian scoring skills per team, observed through alliance
  // differences. All dimensions share the lineup and can have correlated
  // innovations. Estimate variance of their SUM directly from prior errors,
  // which includes the cross-component covariance terms.
  fileprivate static func componentForecast(
    _ games: [PredictorGame], red: [Int], blue: [Int], at date: Double, model: SkillCandidate
  ) -> SkillForecast {
    let leaves = EventRatings.componentFields(season: games.first?.season ?? 0).map(\.key)
    let keys =
      model == .categories
      ? leaves.filter { !["autoPoints", "teleopPoints"].contains($0) }
      : ["autoPoints", "teleopPoints"]
    let fields = keys + ["awardedFouls"]
    let dimension = fields.count + 1
    var skill = [Int: [Double]]()
    var uncertainty = [Int: [Double]]()
    var appearances = [Int: Int]()
    var scatter = 4.0 * 2500
    var count = 4
    var squaredErrors = [Int: Double]()
    let zero = Array(repeating: 0.0, count: dimension)
    let prior = Array(repeating: 1.0, count: dimension)
    func state(_ team: Int, _ field: Int) -> Double { skill[team]?[field] ?? 0 }
    func variance(_ team: Int, _ field: Int) -> Double { uncertainty[team]?[field] ?? 1 }
    func means(_ a: [Int], _ b: [Int]) -> [Double] {
      (0..<dimension).map { j in
        a.reduce(0) { $0 + state($1, j) } - b.reduce(0) { $0 + state($1, j) }
      }
    }
    for game in games {
      let ids = game.red + game.blue
      let expected = means(game.red, game.blue)
      // For incomplete detail use only the final-margin variant for this
      // candidate's entire prefix. A missing leaf is never a measured zero.
      guard fields.allSatisfy({ game.redFields[$0] != nil && game.blueFields[$0] != nil }) else {
        return forecast(games, red: red, blue: blue, at: date, model: .margin)
      }
      let total = Double(game.redPoints - game.bluePoints)
      var observation = fields.map { Double(game.redFields[$0]! - game.blueFields[$0]!) }
      observation.append(total - observation.reduce(0, +))
      let error = total - expected.reduce(0, +)
      scatter += error * error
      count += 1
      for j in 0..<dimension {
        // Sparse phase/category skills shrink to zero. Awarded fouls
        // have a weaker robot-specific prior than earned game points.
        let noise = j == fields.count - 1 || j == dimension - 1 ? 12.0 : 4.0
        let denom = ids.reduce(noise) { $0 + variance($1, j) }
        for (i, team) in ids.enumerated() {
          let old = variance(team, j)
          let gain = old / denom
          skill[team, default: zero][j] +=
            (i < 2 ? 1.0 : -1.0) * gain * (observation[j] - expected[j])
          let drift =
            model == .experience ? 0.08 / Double(1 + appearances[team, default: 0]) : 0.001
          uncertainty[team, default: prior][j] = old * (1 - gain) + drift
        }
      }
      for team in ids {
        appearances[team, default: 0] += 1
        squaredErrors[team, default: 0] += error * error
      }
    }
    let ids = red + blue
    let meanVariance = ids.reduce(0.0) { $0 + variance($1, 0) }
    let global = scatter / Double(count)
    let noise: Double
    if model == .consistency {
      noise =
        ids.reduce(0.0) { sum, team in
          sum + (8 * global + squaredErrors[team, default: 0])
            / Double(8 + appearances[team, default: 0])
        } / Double(ids.count)
    } else {
      noise = global
    }
    return SkillForecast(
      mean: means(red, blue).reduce(0, +),
      deviation: sqrt(max(1, noise) * (1 + meanVariance / Double(ids.count))), margin: 0.5)
  }
}
