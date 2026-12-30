import Foundation

enum OutreachChecks {
    static func run() throws {
        let rules = AdvancementRules.forSeason(2026)!
        let teams = (1...8).map {
            AllianceStrategy.TeamInput(team: $0, rank: $0,
                skill: .init(mean: 25, deviation: 4, margin: 0.4), matches: 5, eligible: true)
        }
        let trials = 100
        let captain = try AllianceStrategy.simulate(.init(rules: rules, teams: teams, us: 1,
            captains: 2, slots: 2, finalRanks: true, assumeNoAwards: true), trials: trials)
        precondition(captain.captained == trials && captain.options.allSatisfy {
            $0.pickedUs == 0 && $0.offered == 0 && $0.wePicked == $0.paired && $0.attainableAtTurn == trials
        }, "Ability to select is separate from ordinary picks")
        let scouting = captain.scouting()
        precondition(!scouting.isEmpty && scouting.count <= 3 &&
            scouting.allSatisfy { $0.contact(trials: trials) == .scout && $0.wePicked > 0 })
        precondition(scouting.first?.wePicked == captain.options.map(\.wePicked).max())

        let noncaptain = try AllianceStrategy.simulate(.init(rules: rules, teams: teams, us: 8,
            captains: 2, slots: 2, finalRanks: true, assumeNoAwards: true), trials: trials)
        precondition(noncaptain.captained == 0 && noncaptain.options.allSatisfy {
            $0.wePicked == 0 && $0.pickedUs == $0.paired && $0.pickedUs == $0.offered &&
            $0.offered <= $0.captained && $0.captained <= trials
        }, "With every offer accepted, incoming picks equal incoming invitations")
        let first = noncaptain.options.first { $0.id == 1 }!
        let promoted = noncaptain.options.first { $0.id == 3 }!
        precondition(first.captained == trials && first.typicalSeed == 1 && first.promoted == 0)
        precondition(promoted.captained > 0 && promoted.captained == promoted.promoted && promoted.typicalSeed == 2)
        precondition(noncaptain.options.filter { $0.id > 3 }.allSatisfy {
            $0.captained == 0 && $0.typicalSeed == nil && $0.usesAlternatePairing && $0.contact(trials: trials) == nil
        }, "What-if captain turns must never become outreach suggestions")
        precondition(noncaptain.incoming().allSatisfy { $0.offered > 0 })

        let declines = try AllianceStrategy.simulate(.init(rules: rules, teams: teams, us: 8,
            captains: 2, slots: nil, finalRanks: true, declineRate: 1), trials: 10)
        precondition(declines.options.first { $0.id == 1 }?.offered == 10 &&
            declines.options.allSatisfy { $0.pickedUs == 0 } && declines.unpaired == 10,
            "Declined offers are counted separately from alliances formed")
        var example = AllianceStrategy.Option(id: 1)
        example.seeds = [3: 10, 4: 10]
        example.promoted = 20
        example.offered = 20
        precondition(example.contact(trials: trials) == .potential && example.typicalSeed == 3)
        example.promoted = 0
        precondition(example.contact(trials: trials) == .reach)
        example.seeds = [1: trials]
        precondition(example.contact(trials: trials) == .priority && example.contact(trials: 0) == nil)
        print("PASS captain outreach, promotion, draft roles, invitation declines and forced-pair exclusion")
    }
}

extension OutreachChecks {
  static func learning(_ games: [PredictorGame]) async throws {
    let field = Outreach.Field(
      season: 2026, captains: 2, start: "2026-12-01", region: "USCA", type: "QT",
      teams: Array(1...8), finalRanks: Dictionary(uniqueKeysWithValues: (1...8).map { ($0, $0) }),
      games: games, remaining: [])
    let past = Outreach.History(
      season: 2023, code: "EARLY", end: "2024-03-01", teams: field.teams,
      choices: [.init(lead: 1, team: 4, declined: false), .init(lead: 2, team: 4, declined: true)],
      playoffWins: [[1, 4]])
    let future = Outreach.History(
      season: 2026, code: "LATER", end: field.start, teams: field.teams,
      choices: [.init(lead: 3, team: 4, declined: false)])
    let features = try Outreach.Features(field, history: [future, past])
    let pair = Outreach.Pair(lead: 1, team: 4)
    precondition(features.windows[0].isEmpty && features.windows[1].isEmpty)
    precondition(features.windows[2][pair]?.accepted == 1 && features.windows[2][pair]?.wins == 1)
    precondition(features.windows[2][.init(lead: 2, team: 4)]?.declined == 1)
    precondition(features.windows[2][.init(lead: 4, team: 1)]?.accepted == 0)
    precondition(features.windows[2][.init(lead: 3, team: 4)]?.accepted == 0)
    precondition(field.candidates(for: 4) == [1, 2, 3])
    let x = features.vector(pair)
    precondition(x.count == Outreach.width && x.allSatisfy(\.isFinite))
    let options = field.candidates(for: 4).map { lead in
      OutreachFit.Example(
        lead: lead, x: features.vector(.init(lead: lead, team: 4)), hit: lead == 1)
    }
    let query = OutreachFit.Query(
      event: "TEST", start: field.start, end: field.start, region: field.region,
      team: 4, invited: true, repeatPair: true, options: options)
    let missing = OutreachFit.Query(
      event: "TEST", start: field.start, end: field.start, region: field.region,
      team: 5, invited: true, repeatPair: false, options: [])
    for variant in ["A", "B", "C", "D", "E", "F", "G"] {
      guard
        let model = OutreachFit.fit(
          Array(repeating: query, count: 32), final: true, variant: variant, boosted: true)
      else { fatalError("Expected training fit") }
      let offline = OutreachFit.evaluate([query, missing], model)
      let metrics = OutreachFit.Metrics(offline)
      precondition(metrics.recipients == 2 && metrics.first == 0.5 && metrics.three == 0.5)
      let snapshot = Outreach.Snapshot(
        model: model, through: "2026-11-30", published: 10, history: [past, future])
      let decoded = try JSONDecoder().decode(
        Outreach.Snapshot.self, from: JSONEncoder().encode(snapshot))
      let live = try Outreach.predict(
        decoded, field: field, us: 4, cutoff: Date(timeIntervalSince1970: 11))
      precondition(
        live.map(\.id) == offline[0].leads && live.map(\.probability) == offline[0].probabilities)
      let early = try Outreach.predict(
        decoded, field: field, us: 4, cutoff: Date(timeIntervalSince1970: 10))
      precondition(early.isEmpty)
    }
    var weights = Array(repeating: 0.0, count: Outreach.width)
    weights[Outreach.base + 2 * Outreach.window + 1] = 100
    let weighted = Outreach.Model(version: 1, final: true, variant: "G",
                                 intercept: -50, weights: weights, trees: [])
    let draftSnapshot = Outreach.Snapshot(
      model: weighted, through: "2026-11-30", published: 10, history: [past])
    let predictionTime = Date(timeIntervalSince1970: 11)
    let forecast = try await Outreach.forecastDraft(
      draftSnapshot, field: field, absent: [8], cutoff: predictionTime)
    precondition(forecast?.lineups.first == .init(number: 1, lead: 1, partner: 4))
    let picked = forecast?.lineups.flatMap(\.teams) ?? []
    precondition(picked.count == 4 && Set(picked).count == 4 && !picked.contains(8))
    let tooEarly = try await Outreach.forecastDraft(
      draftSnapshot, field: field, absent: [], cutoff: Date(timeIntervalSince1970: 10))
    precondition(tooEarly == nil)
    let replay = Outreach.Replay(models: [weighted], through: "2026-11-30", trainingEvents: 12)
    let historical = try await Outreach.forecastDraft(
      replay, field: field, history: [past, future], absent: [8])
    precondition(historical?.lineups == forecast?.lineups)
    precondition(historical?.replayThrough == "2026-11-30")
    let overlapping = Outreach.Replay(models: [weighted], through: field.start, trainingEvents: 12)
    let rejected = try await Outreach.forecastDraft(
      overlapping, field: field, history: [past], absent: [])
    precondition(rejected == nil)
    print("PASS whole-draft forecast uses trained pair weights, exclusions, and event cutoffs")

    let asset = URL(fileURLWithPath: "FTC Explorer/OutreachSnapshot.json")
    let catalog = try JSONDecoder().decode(Outreach.Catalog.self, from: Data(contentsOf: asset))
    precondition(catalog.models.count == 2 && catalog.models.contains { !$0.final } && catalog.models.contains { $0.final })
    precondition(Set(catalog.history.map(\.season)) == Set(2023...2026))
    guard let choice = catalog.history.first(where: { !$0.choices.isEmpty })?.choices.first else {
      fatalError("Bundled relationship history is missing")
    }
    let cutoff = Date(timeIntervalSince1970: catalog.published + 1)
    let dateFormat = Date.ISO8601FormatStyle().year().month().day()
    let start = try dateFormat.parse(catalog.through).addingTimeInterval(86_400).formatted(dateFormat)
    let teams = [choice.lead, choice.team]
    for final in [false, true] {
      let snapshot = catalog.snapshot(teams: teams, start: start, final: final, cutoff: cutoff)
      precondition(snapshot?.model.final == final)
      precondition(snapshot?.model.probability(Array(repeating: 0, count: Outreach.width)) != nil)
      precondition(snapshot?.history.contains { $0.choices.contains {
        $0.lead == choice.lead && $0.team == choice.team
      }} == true)
      precondition(snapshot?.history.allSatisfy { !Set(teams).isDisjoint(with: $0.teams) } == true)
      precondition(catalog.snapshot(teams: teams, start: catalog.through, final: final, cutoff: cutoff) == nil)
      precondition(catalog.snapshot(
        teams: teams, start: start, final: final, cutoff: Date(timeIntervalSince1970: catalog.published)
      ) == nil)
    }
    print("PASS bundled outreach models, relationship history, and eligibility for both stages")
    print(
      "PASS directional history, strict cutoffs, missing recommendations and app/trainer parity")
  }
}
