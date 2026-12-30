import Foundation

/// The phone and the offline replay use the same prefix, feature order and scoring code.
nonisolated enum Outreach {
  struct Choice: Codable, Sendable {
    let lead, team: Int
    let declined: Bool
    // Nil for published lineups without a verified invitation trace.
    var available: [Int]?
  }
  struct History: Codable, Sendable {
    let season: Int
    let code, end: String
    let teams: [Int]
    let choices: [Choice]
    var offense: [Int: Double] = [:]
    var playoffWins: [[Int]] = []
  }
  struct Stump: Codable, Equatable, Sendable {
    let column: Int
    let threshold, left, right: Double
  }
  struct Model: Codable, Equatable, Sendable {
    let version: Int
    let final: Bool
    let variant: String
    let intercept: Double
    let weights: [Double]
    let trees: [Stump]
    func probability(_ x: [Double]) -> Double? {
      guard version == 1, weights.count == x.count, x.count == width else { return nil }
      var z = intercept
      for i in x.indices { z += x[i] * weights[i] }
      for tree in trees {
        guard x.indices.contains(tree.column) else { return nil }
        z += x[tree.column] <= tree.threshold ? tree.left : tree.right
      }
      return z.isFinite ? 1 / (1 + exp(-z)) : nil
    }
  }
  struct Snapshot: Codable, Sendable {
    let model: Model
    let through: String
    let published: Double
    let history: [History]
  }
  struct Catalog: Codable, Sendable {
    let models: [Model]
    let through: String
    let published: Double
    let history: [History]

    func snapshot(teams: [Int], start: String, final: Bool, cutoff: Date) -> Snapshot? {
      guard through < start, published < cutoff.timeIntervalSince1970,
        let model = models.first(where: { $0.final == final && $0.version == 1 && $0.weights.count == width })
      else { return nil }
      let field = Set(teams)
      return Snapshot(model: model, through: through, published: published, history: history.filter {
        $0.end < start && !field.isDisjoint(with: $0.teams)
      })
    }
  }

  static let bundledCatalog: Catalog? = {
    guard let url = Bundle.main.url(forResource: "OutreachSnapshot", withExtension: "json"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return try? JSONDecoder().decode(Catalog.self, from: data)
  }()

  struct Replay: Codable, Sendable {
    let models: [Model]
    let through: String
    let trainingEvents: Int
  }

  static let bundledReplay: Replay? = {
    guard let url = Bundle.main.url(forResource: "OutreachReplay", withExtension: "json"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return try? JSONDecoder().decode(Replay.self, from: data)
  }()

  struct Prediction: Identifiable, Sendable {
    let id: Int
    let probability: Double
    let previous: Int
  }
  struct Pair: Hashable, Sendable {
    let lead, team: Int
  }
  struct Field: Sendable {
    let season, captains: Int
    let start, region, type: String
    let teams: [Int]
    let finalRanks: [Int: Int]?
    let games: [PredictorGame]
    // Lineups only. A hybrid schedule also contains future results.
    let remaining: [[Int]]

    func candidates(for team: Int) -> [Int] {
      teams.filter { lead in
        guard lead != team else { return false }
        guard let finalRanks else { return true }
        // Higher remaining seeds lead first. A team already selected cannot be invited again.
        return (finalRanks[lead] ?? Int.max) < (finalRanks[team] ?? 0)
      }
    }
  }

  static func schedule(_ matches: [FTCMatch], played: Set<Int>) -> [[Int]] {
    matches.compactMap { match in
      guard let n = match.matchNumber, !played.contains(n), let teams = match.teams else {
        return nil
      }
      let ids = teams.sorted { ($0.station ?? "").lowercased() < ($1.station ?? "").lowercased() }
        .compactMap(\.teamNumber)
      return ids.count == 4 && Set(ids).count == 4 ? ids : nil
    }
  }

  static func ratings(_ games: [PredictorGame], season: Int) -> EventRatingSamples {
    EventRatings.selectionSamples(
      season: season, lineups: games.flatMap { [$0.red, $0.blue] },
      own: games.flatMap { [Double($0.redPoints), Double($0.bluePoints)] },
      opposing: games.flatMap { [Double($0.bluePoints), Double($0.redPoints)] },
      components: games.flatMap { [$0.redComponents, $0.blueComponents] })
  }

  static func percentile(_ values: [Int: Double], _ team: Int) -> Double {
    guard let value = values[team], values.count > 1 else { return 0.5 }
    return values.values.reduce(0.0) { $0 + ($1 < value ? 1 : $1 == value ? 0.5 : 0) }
      / Double(values.count)
  }

  // 2 ranks, 2 OPRs, 28 performance/context, 3 history windows, competition.
  static let base = 32, window = 9, width = base + 3 * window + 2
  static func columns(_ variant: String) -> [Int] {
    switch variant {
    case "A": return [0, 1]
    case "B": return Array(0..<4)
    case "D", "E", "F", "G":
      let offset = base + (variant == "D" ? 0 : variant == "E" ? 1 : 2) * window
      return Array(0..<base) + Array(offset..<(offset + window))
        + (variant == "G" ? [width - 2, width - 1] : [])
    default: return Array(0..<base)
    }
  }

  struct Relations {
    var shared = 0, accepted = 0, declined = 0, opportunities = 0, wins = 0
    var expected = 0.0, recent = 0.0
    var seasons = Set<Int>()
    var preference: Double { (Double(accepted + declined) - expected) / Double(opportunities + 3) }
  }

  static func relationships(_ f: Field, _ history: [History]) -> [Pair: Relations] {
    var result = [Pair: Relations]()
    let field = Set(f.teams)
    for event in history where event.end < f.start && event.season <= f.season {
      let present = event.teams.filter(field.contains)
      for a in present {
        for b in present where b != a {
          result[Pair(lead: a, team: b), default: .init()].shared += 1
        }
      }
      for choice in event.choices where field.contains(choice.lead) {
        if let available = choice.available, !available.isEmpty {
          // Strength-only reference over the actual opportunity set.
          let mass = available.map { exp(4 * (event.offense[$0] ?? 0.5)) }
          let total = mass.reduce(0, +)
          for (team, weight) in zip(available, mass) where field.contains(team) {
            let key = Pair(lead: choice.lead, team: team)
            result[key, default: .init()].opportunities += 1
            result[key, default: .init()].expected += weight / total
          }
        }
        guard field.contains(choice.team) else { continue }
        let key = Pair(lead: choice.lead, team: choice.team)
        var r = result[key] ?? Relations()
        if choice.available == nil { r.opportunities += 1 }
        if choice.declined { r.declined += 1 } else { r.accepted += 1 }
        r.seasons.insert(event.season)
        r.wins += event.playoffWins.filter { $0.contains(key.lead) && $0.contains(key.team) }.count
        let days =
          (try? Date.ISO8601FormatStyle().year().month().day().parse(f.start)
            .timeIntervalSince(Date.ISO8601FormatStyle().year().month().day().parse(event.end)))
          ?? 0
        r.recent = max(r.recent, exp(-days / (365 * 86400)))
        result[key] = r
      }
    }
    return result
  }

  struct Features {
    let field: Field
    let ranks: [Int: Int]
    let stats: [Int: [Double]]
    let draftTeams: [AllianceStrategy.TeamInput]
    let windows: [[Pair: Relations]]
    var led = [Int: Double](), offers = [Pair: Double](), open = [Pair: Double]()

    init(_ f: Field, history: [History]) throws {
      guard !f.teams.isEmpty, Set(f.teams).count == f.teams.count else {
        throw FTCCompetitionError.invalidRequest
      }
      field = f
      let prior = history.filter { $0.end < f.start && $0.season <= f.season }.sorted {
        ($0.end, $0.code) < ($1.end, $1.code)
      }
      windows = [f.season, 2025, 2023].map { year in
        Outreach.relationships(f, prior.filter { $0.season >= year })
      }
      let games = f.games.sorted(by: PredictorGame.ordered)
      let ratings = Outreach.ratings(games, season: f.season)
      let opr = DraftFeatures.estimates(ratings, .opr)
      let auto = DraftFeatures.estimates(ratings, .component("autoPoints"))
      let tele = DraftFeatures.estimates(ratings, .component("teleopPoints"))
      var scores = [Int: [Double]]()
      var wins = [Int: Double]()
      for g in games {
        for (ids, points, against) in [
          (g.red, g.redPoints, g.bluePoints), (g.blue, g.bluePoints, g.redPoints),
        ] {
          for t in ids {
            scores[t, default: []].append(Double(points))
            wins[t, default: 0] += points == against ? 0.5 : points > against ? 1 : 0
          }
        }
      }
      let outcomes = games.filter { $0.result != nil && $0.start.isFinite }
      let performance = prior.filter { $0.season >= 2025 }
      var skill = [Int: SkillForecast]()
      var form = [Int: Double]()
      var projected = [Int: Double]()
      for t in f.teams {
        let old = performance.compactMap { $0.offense[t] }
        form[t] = (old.reduce(0, +) + 1) / Double(old.count + 2)
        if let last = outcomes.last {
          skill[t] = PredictorSkill.forecast(
            outcomes,
            red: [t], blue: [], at: last.start, model: .classic)
        }
        projected[t] = (wins[t, default: 0] + form[t]!) / Double((scores[t]?.count ?? 0) + 1)
      }
      var future = [Int: [Double]]()
      for match in f.remaining where match.count == 4 {
        for i in match.indices {
          let sign = i < 2 ? 1.0 : -1.0
          let delta = match.enumerated().reduce(0.0) {
            $0 + ($1.offset < 2 ? sign : -sign) * (projected[$1.element] ?? 0.5)
          }
          future[match[i], default: []].append(1 / (1 + exp(-2 * delta)))
        }
      }
      var values = [Int: [Double]]()
      for t in f.teams {
        let points = scores[t] ?? []
        let n = Double(max(1, points.count))
        let mean = points.reduce(0, +) / n
        let sd = sqrt(points.reduce(0) { $0 + pow($1 - mean, 2) } / n)
        let schedule = future[t] ?? []
        projected[t] = (projected[t]! * n + schedule.reduce(0, +)) / (n + Double(schedule.count))
        let s = skill[t]
        values[t] = [
          percentile(opr, t), percentile(auto, t), percentile(tele, t),
          1 / (1 + sd / max(1, mean)), SkillForecast.cdf(((s?.mean ?? 25) - 25) / 8),
          (s?.deviation ?? 10) / 10, form[t]!, projected[t]!, Double(points.count) / 8,
          Double(schedule.count) / 8,
        ]
      }
      stats = values
      let ordered = f.teams.sorted { (projected[$0]!, -$0) > (projected[$1]!, -$1) }
      let order =
        f.finalRanks
        ?? Dictionary(
          uniqueKeysWithValues: ordered.enumerated().map { ($0.element, $0.offset + 1) })
      ranks = order
      let inputs = f.teams.map { t in
        AllianceStrategy.TeamInput(
          team: t, rank: order[t] ?? 0, remaining: future[t]?.count ?? 0,
          skill: skill[t], opr: opr[t], autoOPR: auto[t], teleopOPR: tele[t],
          matches: scores[t]?.count ?? 0)
      }
      draftTeams = inputs
      let trials = 48
      let unit = 1 / Double(trials)
      var leaders = [Int: Double]()
      var selected = [Pair: Double]()
      var available = [Pair: Double]()
      _ = try AllianceStrategy.simulate(
        .init(
          rules: AdvancementRules(), teams: inputs, us: ordered[0],
          captains: f.captains, slots: nil, finalRanks: f.finalRanks != nil,
          simulateAdvancement: false),
        trials: trials
      ) { result in
        var taken = Set<Int>()
        for row in result.alliances {
          leaders[row.lead, default: 0] += unit
          taken.insert(row.lead)
          for t in f.teams where !taken.contains(t) {
            available[Pair(lead: row.lead, team: t), default: 0] += unit
          }
          if let partner = row.partner {
            selected[Pair(lead: row.lead, team: partner), default: 0] += unit
            taken.insert(partner)
          }
        }
      }
      led = leaders
      offers = selected
      open = available
    }

    func vector(_ key: Pair) -> [Double] {
      let a = key.lead
      let b = key.team
      let p = stats[a]!
      let q = stats[b]!
      let count = Double(field.teams.count)
      var x = [1 - Double(ranks[a]! - 1) / count, 1 - Double(ranks[b]! - 1) / count, p[0], q[0]]
      x += p.dropFirst()
      x += q.dropFirst()
      x += [
        abs(p[1] - p[2] - q[1] + q[2]), led[a] ?? 0, open[key] ?? 0, offers[key] ?? 0,
        count / 64, Double(field.season - 2025),
      ]
      let level = AdvancementRules.EventLevel(field.type)
      x += [
        level == .entry ? 1 : 0, level == .regional ? 1 : 0,
        level == .superQualifier ? 1 : 0, field.region.uppercased().hasPrefix("US") ? 1 : 0,
      ]
      for history in windows {
        let r = history[key] ?? Relations()
        let reverse = history[Pair(lead: b, team: a)] ?? Relations()
        x += [
          log1p(Double(r.shared)), log1p(Double(r.accepted)), log1p(Double(r.declined)),
          Double(r.seasons.count), r.recent, r.preference, reverse.preference,
          log1p(Double(r.wins)), log1p(Double(r.opportunities)),
        ]
      }
      let others = field.teams.filter { $0 != a && $0 != b }
      x.append(others.map { windows[2][Pair(lead: a, team: $0)]?.preference ?? 0 }.max() ?? 0)
      x.append(others.map { windows[2][Pair(lead: $0, team: b)]?.preference ?? 0 }.max() ?? 0)
      return x
    }
  }

  struct DraftForecast: Sendable {
    let lineups: [AllianceDraft.Lineup]
    let finalRanks: Bool
    let trials: Int
    let frequency: Int
    let replayThrough: String?
  }

  @concurrent static func forecastDraft(
    _ snapshot: Snapshot, field: Field, absent: Set<Int>, cutoff: Date
  ) async throws -> DraftForecast? {
    guard snapshot.through < field.start, snapshot.published < cutoff.timeIntervalSince1970
    else { return nil }
    return try forecastDraft(snapshot.model, field: field, absent: absent,
                             history: snapshot.history, replayThrough: nil)
  }

  @concurrent static func forecastDraft(
    _ replay: Replay, field: Field, history: [History], absent: Set<Int>
  ) async throws -> DraftForecast? {
    guard replay.through < field.start,
      let model = replay.models.first(where: { $0.final == (field.finalRanks != nil) })
    else { return nil }
    return try forecastDraft(model, field: field, absent: absent,
                             history: history, replayThrough: replay.through)
  }

  private static func forecastDraft(
    _ model: Model, field: Field, absent: Set<Int>, history: [History], replayThrough: String?
  ) throws -> DraftForecast? {
    guard model.final == (field.finalRanks != nil),
      field.teams.filter({ !absent.contains($0) }).count >= 2 * field.captains
    else { return nil }
    let features = try Features(field, history: history)
    guard let first = field.teams.first,
      features.draftTeams.filter({ !absent.contains($0.team) && $0.matches >= 3 }).count
        >= max(4, field.captains)
    else { return nil }

    var weights = [Int: [Int: Double]]()
    for lead in field.teams {
      for team in field.teams where team != lead {
        guard let probability = model.probability(features.vector(.init(lead: lead, team: team)))
        else { return nil }
        // Use the model's probabilities as relative choice weights. The draft
        // engine restricts the choices to teams still available on that turn.
        weights[lead, default: [:]][team] = log(max(Double.ulpOfOne, probability))
      }
    }

    let trials = 300
    var scenarios = [[AllianceDraft.Lineup]]()
    var scenarioCounts = [[AllianceDraft.Lineup]: Int]()
    var lineupCounts = [AllianceDraft.Lineup: Int]()
    // The simulator's tracked team does not affect the draft. All picks are
    // sampled from the model's weights, so the forecast is independent of it.
    _ = try AllianceStrategy.simulate(
      .init(rules: AdvancementRules(), teams: features.draftTeams, us: first,
            captains: field.captains, slots: nil, absent: absent,
            finalRanks: field.finalRanks != nil, simulateAdvancement: false),
      trials: trials, choiceLogWeights: weights
    ) { draft in
      let lineups = draft.alliances
      if scenarioCounts[lineups] == nil { scenarios.append(lineups) }
      scenarioCounts[lineups, default: 0] += 1
      for lineup in lineups { lineupCounts[lineup, default: 0] += 1 }
    }
    func support(_ scenario: [AllianceDraft.Lineup]) -> (Int, Int) {
      (scenarioCounts[scenario, default: 0],
       scenario.reduce(0) { $0 + lineupCounts[$1, default: 0] })
    }
    guard let lineups = scenarios.max(by: { support($0) < support($1) }) else { return nil }
    return DraftForecast(lineups: lineups, finalRanks: field.finalRanks != nil, trials: trials,
                         frequency: scenarioCounts[lineups, default: 0], replayThrough: replayThrough)
  }

  static func predict(_ snapshot: Snapshot, field: Field, us: Int, cutoff: Date) throws
    -> [Prediction]
  {
    guard snapshot.through < field.start, snapshot.published < cutoff.timeIntervalSince1970,
      snapshot.model.final == (field.finalRanks != nil), field.teams.contains(us),
      field.games.filter({ ($0.red + $0.blue).contains(us) }).count >= 3
    else { return [] }
    let features = try Features(field, history: snapshot.history)
    return field.candidates(for: us).compactMap { lead -> Prediction? in
      let pair = Pair(lead: lead, team: us)
      guard let probability = snapshot.model.probability(features.vector(pair)) else { return nil }
      return Prediction(
        id: lead, probability: probability, previous: features.windows[2][pair]?.accepted ?? 0)
    }.sorted { ($0.probability, -$0.id) > ($1.probability, -$1.id) }
  }
}
