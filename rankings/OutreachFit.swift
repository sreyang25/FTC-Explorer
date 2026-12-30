import Foundation

enum OutreachFit {
  struct Example {
    let lead: Int
    let x: [Double]
    let hit: Bool
  }
  struct Query {
    let event, start, end, region: String
    let team: Int
    let invited, repeatPair: Bool
    let options: [Example]
  }

  // Penalized logistic regression with diagonal curvature and a conservative
  // simultaneous step. Boosted variants fit Newton residuals with depth-one trees.
  static func fit(_ queries: [Query], final: Bool, variant: String, boosted: Bool) -> Outreach
    .Model?
  {
    let rows = queries.flatMap(\.options)
    let positives = rows.filter(\.hit).count
    guard positives > 0, positives < rows.count else { return nil }
    let cols = Outreach.columns(variant)
    let data = cols.map { col in rows.map { $0.x[col] } }
    let n = Double(rows.count)
    let means = data.map { $0.reduce(0, +) / n }
    var bias = log(Double(positives) / (n - Double(positives)))
    var weights = Array(repeating: 0.0, count: Outreach.width)
    var scores = Array(repeating: bias, count: rows.count)
    var trees = [Outreach.Stump]()
    var g = scores
    var h = scores
    for step in 0..<(boosted ? 36 : 24) {
      for i in scores.indices {
        let p = 1 / (1 + exp(-scores[i]))
        g[i] = (rows[i].hit ? 1 : 0) - p
        h[i] = p * (1 - p)
      }
      let gradient = g.reduce(0, +)
      let curvature = h.reduce(0, +)
      if step < 24 {
        let rate = min(0.25, 3 / Double(cols.count))
        let change = rate * gradient / (curvature + 1)
        bias += change
        for i in scores.indices { scores[i] += change }
        for (j, col) in cols.enumerated() {
          let x = data[j]
          let mean = means[j]
          var slope = -4 * weights[col]
          var scale = 4.0
          for i in x.indices {
            let v = x[i] - mean
            slope += g[i] * v
            scale += h[i] * v * v
          }
          let delta = rate * slope / scale
          weights[col] += delta
          bias -= delta * mean
          for i in x.indices { scores[i] += delta * (x[i] - mean) }
        }
      } else {
        var gain = 0.0
        var best: Outreach.Stump?
        for (j, col) in cols.enumerated() {
          let x = data[j]
          var gs = [Double](repeating: 0, count: 32)
          var hs = gs
          for i in x.indices {
            let bin = min(31, max(0, Int(ceil(x[i] * 16))))
            gs[bin] += g[i]
            hs[bin] += h[i]
          }
          var l = 0.0
          var v = 0.0
          for b in 0..<31 {
            l += gs[b]
            v += hs[b]
            let r = gradient - l
            let w = curvature - v
            guard v > 1 && w > 1 else { continue }
            let score = l * l / (v + 4) + r * r / (w + 4)
            if score > gain {
              gain = score
              best = .init(
                column: col, threshold: Double(b) / 16, left: 0.25 * l / (v + 4),
                right: 0.25 * r / (w + 4))
            }
          }
        }
        guard let best else { break }
        trees.append(best)
        for i in rows.indices {
          scores[i] += rows[i].x[best.column] <= best.threshold ? best.left : best.right
        }
      }
    }
    return .init(
      version: 1, final: final, variant: variant, intercept: bias, weights: weights, trees: trees)
  }

  struct Result: Codable {
    let event, region: String
    let team: Int
    let invited, repeatPair: Bool
    let leads: [Int]
    let probabilities: [Double]
    let first, three: Bool
    let brier: Double
  }
  static func evaluate(_ queries: [Query], _ model: Outreach.Model?) -> [Result] {
    queries.map { q in
      let scored = q.options.compactMap { row -> (Example, Double)? in
        guard let p = model?.probability(row.x) ?? (model == nil ? row.x[25] : nil) else {
          return nil
        }
        return (row, p)
      }
      let top = scored.filter { $0.1 > 0 }.sorted { ($0.1, -$0.0.lead) > ($1.1, -$1.0.lead) }
        .prefix(3)
      return Result(
        event: q.event, region: q.region, team: q.team, invited: q.invited,
        repeatPair: q.repeatPair,
        leads: top.map { $0.0.lead }, probabilities: top.map { $0.1 },
        first: top.first?.0.hit == true, three: top.contains { $0.0.hit },
        brier: scored.reduce(0) { $0 + pow($1.1 - ($1.0.hit ? 1 : 0), 2) }
          / Double(max(1, scored.count)))
    }
  }

  struct Metrics: Codable {
    let events, recipients, nonRecipients, falsePositives, covered, total: Int
    let first, three, brier: Double
    let firstInterval, threeInterval: [Double]
    init(_ rows: [Result], intervals: Bool = false) {
      let positive = rows.filter(\.invited)
      total = rows.count
      recipients = positive.count
      nonRecipients = total - recipients
      falsePositives = rows.filter { !$0.invited && !$0.leads.isEmpty }.count
      covered = rows.filter { !$0.leads.isEmpty }.count
      first = Double(positive.filter(\.first).count) / Double(max(1, recipients))
      three = Double(positive.filter(\.three).count) / Double(max(1, recipients))
      brier = rows.reduce(0) { $0 + $1.brier } / Double(max(1, total))
      let groups = Dictionary(grouping: rows, by: \.event)
      events = groups.count
      var one = [Double]()
      var top = [Double]()
      if intervals && groups.count > 1 {
        let blocks = groups.keys.sorted().map { key -> [Int] in
          let block = groups[key]!.filter(\.invited)
          return [block.count, block.filter(\.first).count, block.filter(\.three).count]
        }
        var random = SelectionRandom(state: 12345)
        for _ in 0..<500 {
          var a = 0
          var b = 0
          var c = 0
          for _ in blocks {
            let v = blocks.randomElement(using: &random)!
            a += v[0]
            b += v[1]
            c += v[2]
          }
          if a > 0 {
            one.append(Double(b) / Double(a))
            top.append(Double(c) / Double(a))
          }
        }
      }
      func bounds(_ values: [Double]) -> [Double] {
        let sorted = values.sorted()
        return sorted.isEmpty ? [] : [sorted[sorted.count / 40], sorted[sorted.count * 39 / 40]]
      }
      firstInterval = bounds(one)
      threeInterval = bounds(top)
    }
    func improves(_ base: Self) -> Bool {
      recipients > 0 && first >= base.first && three >= base.three
        && (first > base.first || three > base.three) && brier <= base.brier
    }
  }
}
