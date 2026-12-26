import Foundation

enum PredictorChecks {
  static func run(_ recorded: [PredictorGame]) throws {
    try dataChecks()
    try engineChecks()
    try recordedChecks(recorded)
  }

  private static func time(_ hours: Double) -> Date { Date(timeIntervalSince1970: hours * 3600) }

  private static func lineup(_ red: [Int], _ blue: [Int]) -> [PredictorPlayer] {
    ["red1", "red2", "blue1", "blue2"].enumerated().map {
      .init(team: (red + blue)[$0.offset], station: $0.element, surrogate: $0.offset == 0)
    }
  }

  private static func game(_ index: Int, result: Int = 1, season: Int = 2026,
                           event: String = "CHECK") -> PredictorGame {
    let first = index % 4 + 1
    let second = (index + index / 4) % 4 + 5
    let red = [first, second]
    let blue = [(first + index / 4) % 4 + 1, (second + index / 11) % 4 + 5]
    let opponent = [blue[0] == first ? first % 4 + 1 : blue[0],
      blue[1] == second ? second % 4 + 5 : blue[1]]
    let rotating = index.isMultiple(of: 5)
      ? lineup([red[0], opponent[0]], [red[1], opponent[1]]) : lineup(red, opponent)
    return .init(id: .init(season: season, event: event, level: .qualification,
      series: 0, number: index), eventName: event,
      timing: .init(start: time(Double(index)), completed: time(Double(index) + 0.02),
        posted: time(Double(index) + 0.04), modified: time(Double(index) + 0.05),
        observed: time(Double(index) + 0.06)),
      players: rotating, redPoints: 60 + 10 * result, bluePoints: 60, result: result,
      redFoulsAwarded: 0, blueFoulsAwarded: 0, breakdownObserved: time(Double(index) + 0.07),
      redComponents: ["autoPoints": 15, "autoLeavePoints": 5, "teleopPoints": 40 + 10 * result],
      blueComponents: ["autoPoints": 15, "autoLeavePoints": 5, "teleopPoints": 40])
  }

  private static func dataChecks() throws {
    let zone = "America/Los_Angeles"
    let date = PredictorTimestamp.parse("2026-11-21T16:27:16.698", timezone: zone)
    let utc = PredictorTimestamp.parse("2026-11-22T00:27:16.698Z", timezone: nil)
    precondition(date != nil && abs(date!.timeIntervalSince(utc!)) < 1e-6)
    precondition(PredictorTimestamp.parse("2026-11-22T00:27:16Z", timezone: nil) != nil)
    precondition(PredictorTimestamp.parse("2026-11-21T16:27:16", timezone: nil) == nil)
    precondition(PredictorTimestamp.parse("2026-11-01T01:30:00", timezone: zone) == nil)
    precondition(PredictorTimestamp.parse("2026-03-08T02:30:00", timezone: zone) == nil)

    let decoder = JSONDecoder()
    let event = try decoder.decode(FTCEvent.self, from: Data(
      #"{"code":"EVENT","name":"Fixture","timezone":"America/Los_Angeles"}"#.utf8))
    let valid = #"{"tournamentLevel":"PLAYOFF","series":1,"matchNumber":1,"actualStartTime":"2026-11-21T12:00:00","postResultTime":"2026-11-21T12:04:00","redWins":true,"scoreRedFinal":40,"scoreBlueFinal":40,"teams":[{"station":"Red1","teamNumber":1,"surrogate":true},{"station":"Red2","teamNumber":5},{"station":"Blue1","teamNumber":2},{"station":"Blue2","teamNumber":6}]}"#
    let otherSeries = valid.replacingOccurrences(of: "\"series\":1", with: "\"series\":2")
    let differentResult = valid.replacingOccurrences(of: "\"scoreRedFinal\":40", with: "\"scoreRedFinal\":80")
    let fixtures = [valid, valid, otherSeries,
      valid.replacingOccurrences(of: "\"series\":1", with: "\"series\":3")
        .replacingOccurrences(of: "\"teamNumber\":6", with: "\"teamNumber\":2"),
      valid.replacingOccurrences(of: "\"series\":1", with: "\"series\":4")
        .replacingOccurrences(of: "\"redWins\":true", with: "\"redWins\":true,\"forfeit\":true"),
      valid.replacingOccurrences(of: "\"series\":1", with: "\"series\":5")
        .replacingOccurrences(of: "\"surrogate\":true", with: "\"dq\":true"),
      valid.replacingOccurrences(of: "\"series\":1", with: "\"series\":6")
        .replacingOccurrences(of: "\"surrogate\":true", with: "\"noShow\":true"),
      valid.replacingOccurrences(of: "\"series\":1", with: "\"series\":7")
        .replacingOccurrences(of: "\"scoreRedFinal\":40", with: "\"scoreRedFinal\":null"),
      valid.replacingOccurrences(of: "\"series\":1", with: "\"series\":8"),
      differentResult.replacingOccurrences(of: "\"series\":1", with: "\"series\":8")]
    let rows = try fixtures.map { try decoder.decode(FTCMatch.self, from: Data($0.utf8)) }
    let details = try decoder.decode(FTCScoreDetails.self, from: Data(
      #"{"season":2026,"eventCode":"EVENT","level":"playoff","matchScores":[{"matchLevel":"PLAYOFF","matchSeries":1,"matchNumber":1,"alliances":[{"alliance":"Red","totalPoints":40,"autoPoints":9,"autoHivePoints":9}]},{"matchLevel":"PLAYOFF","matchSeries":2,"matchNumber":1,"alliances":[{"alliance":"Red","totalPoints":40,"autoPoints":5,"autoHivePoints":10}]}]}"#.utf8))
    let collection = PredictorCollection.collect(season: 2026, event: event,
      matches: rows, observed: nil, details: [(details, nil)])
    precondition(collection.games.count == 2 && collection.exclusions.count == 6)
    precondition(collection.games[0].result == 1 && collection.games[0].players.contains { $0.surrogate })
    precondition(collection.games[0].redComponents["autoHivePoints"] == 9)
    precondition(collection.games[1].redComponents["autoHivePoints"] == nil)
    precondition(collection.games[1].redComponents["autoPoints"] == 5)
    precondition(collection.games[0].timing.available(in: .strict) == nil)
    let unresolved = try decoder.decode(FTCMatch.self, from: Data(
      valid.replacingOccurrences(of: "\"redWins\":true,", with: "").utf8))
    let official = try decoder.decode(FTCEventSchedule.self, from: Data(
      ("{\"season\":2026,\"eventCode\":\"EVENT\",\"level\":\"playoff\",\"schedule\":[" + valid + "]}").utf8))
    let receipt = PredictorTimestamp.parse("2026-11-22T00:10:00Z", timezone: nil)!
    let joined = PredictorCollection.collect(season: 2026, event: event, matches: [unresolved],
      observed: receipt.addingTimeInterval(-1), details: [], playoffSchedule: (official, receipt))
    precondition(joined.games.first?.visible(before: receipt).result == nil)
    precondition(joined.games.first?.visible(before: receipt.addingTimeInterval(1)).result == 1)
    print("PASS synthetic normalization, exclusion, official playoff winner, surrogate, DST and timestamp checks")
  }

  private static func engineChecks() throws {
    let one = game(1)
    let r = one.red, b = one.blue
    let empty = PredictorSkill.forecast([], red: [r[0]], blue: [b[0]], at: one.start, model: .classic)
    let win = PredictorSkill.forecast([one], red: [r[0]], blue: [b[0]], at: one.start, model: .classic)
    let margin = PredictorSkill.drawMargin(ties: 0, count: 0, players: 4)
    let variance: Double = pow(25.0 / 3, 2)
    let deviation = sqrt(4 * (variance + pow(25.0 / 6, 2)))
    let v = SkillForecast.density(margin / deviation) / SkillForecast.cdf(-margin / deviation)
    precondition(abs(win.mean - 2 * variance * v / deviation) < 1e-8 && win.deviation < empty.deviation)
    var draw = one
    draw.result = 0
    let drawn = PredictorSkill.forecast([draw], red: [r[0]], blue: [b[0]], at: one.start, model: .classic)
    precondition(abs(drawn.mean) < 1e-12 && drawn.deviation < empty.deviation)
    var loss = one
    loss.result = -1
    let lost = PredictorSkill.forecast([loss], red: [r[0]], blue: [b[0]], at: one.start, model: .classic)
    precondition(abs(lost.mean + win.mean) < 1e-10 && abs(lost.deviation - win.deviation) < 1e-10)
    let symmetric = SkillForecast(mean: 1000, deviation: 1, margin: 0.1)
    for outcome in [-1, 0, 1] {
      let correction = symmetric.correction(outcome)
      precondition(correction.0.isFinite && (0...1).contains(correction.1))
      let reverse = SkillForecast(mean: -1000, deviation: 1, margin: 0.1).correction(-outcome)
      precondition(abs(correction.0 + reverse.0) < 1e-10)
    }
    let extreme = SkillForecast(mean: -20, deviation: 1, margin: 0).correction(1)
    precondition(abs(extreme.0 - 20.0497530685) < 1e-6)
    precondition(abs(extreme.1 - 0.9975367384) < 1e-6)

    let rows = (1...88).map { game($0, result: $0 % 7 == 0 ? 0 : $0.isMultiple(of: 3) ? -1 : 1) }
    let target = game(89)
    let request = PredictionRequest(season: 2026, red: target.red, blue: target.blue,
      cutoff: time(89), target: target.id)
    func predict(_ rows: [PredictorGame], _ request: PredictionRequest) throws -> PredictorForecast {
      try PredictorEngine.forecast(rows, request: request, models: SkillCandidate.allCases, baselines: true)
    }
    let clean = try predict(rows, request)
    precondition(clean.matches == 88 && clean.residualCount >= 12 && clean.opr != nil)
    precondition(clean.distribution != nil && clean.scores != nil)
    precondition(abs(clean.distribution!.mean - Double(clean.scores!.margin)) < 1e-9)
    precondition(clean.skills.count == SkillCandidate.allCases.count)
    precondition(clean.surrogates.values.reduce(0, +) == rows.count)
    func assertSame(_ first: PredictorForecast, _ second: PredictorForecast) {
      precondition(first.skills == second.skills && first.scores == second.scores)
      precondition(first.distribution == second.distribution && first.marginErrors == second.marginErrors)
      precondition(first.opr == second.opr && first.experience == second.experience)
    }

    var changedTarget = target
    changedTarget.result = -1
    changedTarget.redPoints = 500
    changedTarget.timing = game(3).timing  // Even an erroneously early target cannot enter.
    let toCompare = [
      [target], [changedTarget], [game(93, result: -1)], [game(95, event: "FUTURE")],
      [game(4, season: 2025)]
    ]
    for addition in toCompare { assertSame(clean, try predict(rows + addition, request)) }
    var unrelated = game(80, event: "FUTURE")
    unrelated.players = lineup([21, 22], [23, 24])
    var futureAttendance = request
    futureAttendance.attendance = [.init(season: 2026, team: target.red[0],
      event: "FUTURE", observed: time(90))]
    assertSame(clean, try predict(rows + [unrelated, game(95, event: "FUTURE")], futureAttendance))
    var verifiedAttendance = futureAttendance
    verifiedAttendance.attendance = [.init(season: 2026, team: target.red[0],
      event: "FUTURE", observed: time(88))]
    let expanded = try predict(rows + [unrelated], verifiedAttendance)
    precondition(expanded.matches == clean.matches + 1)
    let before = rows.map { source in
      var copy = source
      copy.redComponents = [:]
      copy.blueComponents = [:]
      return copy
    }
    let laterDetails = rows.map { source in
      var copy = source
      copy.breakdownObserved = time(90)
      copy.redComponents["autoLeavePoints"] = 99
      return copy
    }
    assertSame(try predict(before, request), try predict(laterDetails, request))

    var lateCorrection = rows[30]
    lateCorrection.redPoints = 750
    lateCorrection.result = 1
    lateCorrection.timing.modified = time(91)
    lateCorrection.timing.observed = time(92)
    assertSame(clean, try predict(rows + [lateCorrection], request))
    var equalCutoff = game(90)
    equalCutoff.timing = .init(start: time(88.9), observed: time(89))
    assertSame(clean, try predict(rows + [equalCutoff], request))
    var unknown = game(90)
    unknown.timing = .init(start: time(88.8), posted: time(88.9))
    assertSame(clean, try predict(rows + [unknown], request))
    var posted = request
    posted.mode = .postedTime
    let postedOutput = try predict(rows + [unknown], posted)
    precondition(postedOutput.matches == clean.matches + 1)

    let frozen = try PredictorEngine.forecast(rows, request: request, penalty: 18,
      penaltyEffectiveFrom: request.cutoff)
    let tuned = try PredictorEngine.forecast(rows, request: request, penalty: 18)
    precondition(frozen.scores == tuned.scores && frozen.marginErrors == clean.marginErrors)
    precondition(tuned.marginErrors != clean.marginErrors)
    let mirror = try predict(rows, .init(season: request.season, red: request.blue,
      blue: request.red, cutoff: request.cutoff, target: request.target))
    for model in SkillCandidate.allCases {
      let left = clean.skills[model]!.probabilities
      let right = mirror.skills[model]!.probabilities
      precondition(abs(left[0] - right[2]) < 1e-9 && abs(left[1] - right[1]) < 1e-9)
      precondition(clean.skills[model]!.percentages.reduce(0, +) == 100)
    }
    precondition(clean.distribution?.probabilities.percentages.reduce(0, +) == 100)
    let ordered = try predict(rows, .init(season: request.season, red: request.red.reversed(),
      blue: request.blue.reversed(), cutoff: request.cutoff, target: request.target))
    precondition(ordered.skills == clean.skills && ordered.scores == clean.scores)
    precondition(mirror.scores?.red == clean.scores?.blue && mirror.scores?.blue == clean.scores?.red)
    precondition(abs(mirror.distribution!.probabilities.values[2]
      - clean.distribution!.probabilities.values[0]) < 1e-10)

    let individual = try predict(rows, .init(season: 2026, red: [target.red[0]],
      blue: [target.blue[0]], cutoff: request.cutoff, target: request.target))
    precondition(individual.scores != nil && individual.distribution == nil && individual.skills[.classic] != nil)
    let noHistory = try predict([], request)
    precondition(noHistory.skills.isEmpty && noHistory.scores == nil)

    var missingFoul = rows[0]
    missingFoul.blueFoulsAwarded = nil
    missingFoul.redPoints += 30
    let fallback = try predict([missingFoul] + Array(rows.dropFirst()), request)
    precondition(clean.scores?.method == .foulSplit && fallback.scores?.method == .final)
    precondition(fallback.scores?.components.contains { $0.name == "Awarded foul points" } == false)
    missingFoul.redPoints += 800
    let dominant = try predict([missingFoul] + Array(rows.dropFirst()), request)
    precondition(dominant.scores?.red != fallback.scores?.red || dominant.scores?.blue != fallback.scores?.blue)
    let alteredLeaves = rows.map { game in
      var altered = game
      altered.redComponents["autoLeavePoints"] = 3
      return altered
    }
    let alternate = try predict(alteredLeaves, request)
    precondition(alternate.scores?.red == clean.scores?.red && alternate.scores?.blue == clean.scores?.blue)
    precondition(alternate.scores?.components.first { $0.name == "Autonomous total" }
      == clean.scores?.components.first { $0.name == "Autonomous total" })
    let parts = clean.scores!.components
    precondition(parts.filter { !$0.nested }.compactMap(\.red).reduce(0, +) == clean.scores?.red)
    precondition(parts.filter { !$0.nested }.compactMap(\.blue).reduce(0, +) == clean.scores?.blue)
    precondition(parts.compactMap(\.red).allSatisfy { $0 >= 0 })
    precondition(parts.first { $0.name == "Autonomous park" }?.red == nil)
    precondition(parts.filter { $0.nested && $0.name.hasPrefix("Autonomous") }.compactMap(\.red).reduce(0, +)
      == parts.first { $0.name == "Autonomous total" }?.red)

    let skew = ScoreMarginDistribution(expected: 1, errors: [-2, -2, -2, 6], minimum: 4)!
    precondition(skew.mean == 1 && skew.probabilities.values[0] > skew.probabilities.values[2])
    let fractional = ScoreMarginDistribution(expected: 0.25, errors: [0, 0], minimum: 2)!
    precondition(fractional.masses == [0: 0.75, 1: 0.25] && fractional.mean == 0.25)
    let screenshot = OutcomeProbabilities(blue: 0.21, draw: 0.01, red: 0.78)
    let screenshotConflict = screenshot.scoreLeaderConflict(expectedMargin: 65 - 67)
    precondition(screenshotConflict?.skill == .red && screenshotConflict?.score == .blue)
    precondition(screenshot.scoreLeaderConflict(expectedMargin: 2) == nil)
    precondition(screenshot.scoreLeaderConflict(expectedMargin: 0) == nil)
    let reversed = OutcomeProbabilities(blue: 0.78, draw: 0.01, red: 0.21)
    precondition(reversed.scoreLeaderConflict(expectedMargin: 2)?.score == .red)
    let even = OutcomeProbabilities(blue: 0.495, draw: 0.01, red: 0.495)
    precondition(even.scoreLeaderConflict(expectedMargin: 2) == nil)
    let drawFavorite = OutcomeProbabilities(blue: 0.20, draw: 0.60, red: 0.20)
    precondition(drawFavorite.scoreLeaderConflict(expectedMargin: -2) == nil)
    let classic = OutcomeProbabilities(blue: 0.25, draw: 0, red: 0.75)
    precondition(classic.disagrees(with: .init(blue: 0.5, draw: 0, red: 0.5), threshold: 0.25))
    precondition(classic.disagrees(with: .init(blue: 0.1, draw: 0.4, red: 0.5), threshold: 0.25))
    precondition(classic.disagrees(with: skew.probabilities, threshold: 0.25))
    precondition(!classic.disagrees(with: .init(blue: 0.49, draw: 0, red: 0.51), threshold: 0.25))
    let wide = ScoreMarginDistribution(expected: 2, errors: [-100, 100], minimum: 2)!
    precondition(!wide.probabilities.disagrees(with: .init(blue: 0.51, draw: 0, red: 0.49), threshold: 0.25))
    print("PASS synthetic engine leakage, future details, OPR, TrueSkill, scoring, distribution and disagreement checks")
  }

  private static func recordedChecks(_ recorded: [PredictorGame]) throws {
    guard let target = recorded.first(where: {
      $0.event == "USCANOSJQ" && $0.playoff && $0.id.series == 2 && $0.id.number == 1
    }), let cutoff = target.timing.start else { return }
    let request = PredictionRequest(season: target.season, red: target.red, blue: target.blue,
      cutoff: cutoff, mode: .postedTime, target: target.id)
    let base = try PredictorEngine.forecast(recorded, request: request, baselines: true)
    var changed = target
    changed.redPoints = 1000
    changed.result = 1
    changed.timing.posted = cutoff.addingTimeInterval(-1)
    let modified = try PredictorEngine.forecast(recorded + [changed], request: request, baselines: true)
    precondition(base.skills == modified.skills && base.scores == modified.scores && base.opr == modified.opr)
    // Simulate the app receiving the saved event after play, with the screenshot's
    // alliance orientation. There are no verified observations before those games.
    let event = recorded.filter { $0.season == target.season && $0.event == target.event }
    let receipt = event.compactMap { $0.timing.modified ?? $0.timing.posted }.max()?
      .addingTimeInterval(1) ?? cutoff.addingTimeInterval(86400)
    let observed = event.map { game in
      var game = game
      game.timing.observed = receipt
      return game
    }
    let current = try PredictorEngine.forecast(observed, request: .init(season: target.season,
      red: target.blue, blue: target.red, cutoff: receipt.addingTimeInterval(1)))
    precondition(current.distribution == nil)
    let conflict = current.scores.flatMap { scores in
      current.skills[.classic]?.outcomes.scoreLeaderConflict(expectedMargin: scores.margin)
    }
    precondition(conflict?.skill == .red && conflict?.score == .blue)
    print("PASS saved event reproduces opposing score and TrueSkill leads without a score distribution")
    print("PASS saved historical target-result invariance")
  }
}
