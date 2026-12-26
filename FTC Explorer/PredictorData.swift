import Foundation

nonisolated enum PredictorAvailability: String, CaseIterable, Sendable {
  case strict
  case postedTime
}

nonisolated struct PredictorMatchID: Hashable, Codable, Sendable, Comparable {
  let season: Int
  let event: String
  let level: TournamentLevel
  let series: Int
  let number: Int

  static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.season, lhs.event, lhs.level.rawValue, lhs.series, lhs.number)
      < (rhs.season, rhs.event, rhs.level.rawValue, rhs.series, rhs.number)
  }
}

nonisolated struct PredictorTiming: Codable, Equatable, Sendable {
  var start: Date?
  var completed: Date?
  var posted: Date?
  var modified: Date?
  var observed: Date?
  var indeterminate = false
  var unknownModification = false

  func available(in mode: PredictorAvailability) -> Date? {
    guard !indeterminate, let start else { return nil }
    let time = mode == .strict ? observed : posted
    guard let time, time > start, completed.map({ $0 <= time }) ?? true else { return nil }
    if mode == .strict, unknownModification || [posted, modified].compactMap({ $0 }).contains(where: { $0 > time }) {
      return nil
    }
    return time
  }
}

nonisolated struct PredictorPlayer: Codable, Equatable, Sendable {
  let team: Int
  let station: String
  var surrogate = false
}

nonisolated struct PredictorGame: Codable, Equatable, Sendable {
  let id: PredictorMatchID
  var eventName: String
  var timing: PredictorTiming
  var players: [PredictorPlayer]
  var redPoints: Int
  var bluePoints: Int
  var result: Int?
  var officialRedWins: Bool?
  var officialBlueWins: Bool?
  var outcomeObserved: Date? = nil
  var redFoulsAwarded: Int?
  var blueFoulsAwarded: Int?
  var breakdown: FTCMatchScore?
  var breakdownObserved: Date?
  var redComponents: [String: Int] = [:]
  var blueComponents: [String: Int] = [:]
  var redAuto, blueAuto: Int?

  var season: Int { id.season }
  var event: String { id.event }
  var playoff: Bool { id.level == .playoff }
  var start: Double { timing.start?.timeIntervalSince1970 ?? -.infinity }
  var red: [Int] { players.filter { $0.station.hasPrefix("red") }.map(\.team).sorted() }
  var blue: [Int] { players.filter { $0.station.hasPrefix("blue") }.map(\.team).sorted() }
  var redFields: [String: Int] { fields(redComponents, foul: redFoulsAwarded) }
  var blueFields: [String: Int] { fields(blueComponents, foul: blueFoulsAwarded) }

  private func fields(_ points: [String: Int], foul: Int?) -> [String: Int] {
    var result = points
    result["awardedFouls"] = foul
    return result
  }

  func visible(before cutoff: Date) -> Self {
    var game = self
    if let outcomeObserved, outcomeObserved >= cutoff {
      game.result = nil
      game.officialRedWins = nil
      game.officialBlueWins = nil
      game.outcomeObserved = nil
    }
    guard let breakdownObserved, breakdownObserved < cutoff,
      timing.posted.map({ breakdownObserved >= $0 }) ?? true,
      timing.modified.map({ breakdownObserved >= $0 }) ?? true,
      timing.start.map({ breakdownObserved > $0 }) == true
    else {
      game.breakdown = nil
      game.breakdownObserved = nil
      game.redComponents = [:]
      game.blueComponents = [:]
      return game
    }
    return game
  }

  static func ordered(_ lhs: Self, _ rhs: Self) -> Bool {
    (lhs.start, lhs.id) < (rhs.start, rhs.id)
  }
}

nonisolated enum PredictorExclusion: String, CaseIterable, Sendable {
  case incomplete = "Invalid or incomplete result"
  case lineup = "Ambiguous lineup"
  case forfeit = "Forfeit"
  case disqualified = "Disqualification"
  case noShow = "No-show or off-field team"
  case conflict = "Conflicting match records"
}

nonisolated struct PredictorCollection: Sendable {
  var games: [PredictorGame] = []
  var exclusions: [PredictorExclusion: Int] = [:]

  static func collect(
    season: Int, event: FTCEvent, matches: [FTCMatch], observed: Date?,
    details: [(FTCScoreDetails, Date?)], playoffSchedule: (FTCEventSchedule, Date)? = nil
  ) -> Self {
    var output = Self()
    var grouped = [PredictorMatchID: [FTCMatch]]()
    for match in matches {
      guard let level = match.level, let number = match.matchNumber, number > 0,
        (match.series ?? 0) >= 0, level != .playoff || match.series != nil
      else {
        output.exclusions[.incomplete, default: 0] += 1
        continue
      }
      let id = PredictorMatchID(season: season, event: event.code.uppercased(), level: level,
        series: match.series ?? 0, number: number)
      if grouped[id]?.contains(match) != true { grouped[id, default: []].append(match) }
    }

    for (id, rows) in grouped {
      guard rows.count == 1, let row = rows.first else {
        output.exclusions[.conflict, default: 0] += 1
        continue
      }
      if let exclusion = exclusion(for: row) {
        output.exclusions[exclusion, default: 0] += 1
        continue
      }
      guard let red = row.scoreRedFinal, let blue = row.scoreBlueFinal else { continue }
      let clocks = [row.actualStartTime, row.actualEndTime, row.postResultTime, row.modifiedOn]
      let parsed = clocks.map { PredictorTimestamp.parse($0, timezone: event.timezone) }
      let start = parsed[0], completed = parsed[1], posted = parsed[2], modified = parsed[3]
      let malformed = zip(clocks.prefix(3), parsed.prefix(3)).contains { $0 != nil && $1 == nil }
      let badOrder = start.map { first in
        [completed, posted].compactMap { $0 }.contains { $0 <= first }
      } ?? false
      let timing = PredictorTiming(start: start, completed: completed, posted: posted,
        modified: modified, observed: observed,
        indeterminate: malformed || badOrder || (completed.flatMap { end in posted.map { $0 < end } } ?? false),
        unknownModification: row.modifiedOn != nil && modified == nil)
      let players = (row.teams ?? []).compactMap { member -> PredictorPlayer? in
        guard let team = member.teamNumber, let station = member.station?.lowercased() else { return nil }
        return .init(team: team, station: station, surrogate: member.surrogate == true)
      }.sorted { $0.station < $1.station }
      let feeds = details.filter {
        $0.0.level == id.level && $0.0.season == season && $0.0.eventCode.uppercased() == id.event
      }
      let detail = feeds.count == 1 ? feeds.first : nil
      let breakdown = detail.flatMap { row.breakdown(in: $0.0) }
      func validPoints(_ value: Int?, total: Int) -> Int? {
        value.flatMap { (0...total).contains($0) ? $0 : nil }
      }
      var redWins = row.redWins, blueWins = row.blueWins
      var outcomeObserved: Date?
      if red == blue, id.level == .playoff, redWins != true, blueWins != true,
        let (schedule, receipt) = playoffSchedule, schedule.season == season,
        schedule.eventCode.uppercased() == id.event, schedule.level == .playoff,
        let start, receipt > start, posted.map({ receipt >= $0 }) ?? true,
        modified.map({ receipt >= $0 }) ?? true {
        let candidates = schedule.schedule.filter { scheduled in
          scheduled.level == id.level && scheduled.series == id.series && scheduled.matchNumber == id.number
        }
        if candidates.count == 1, let scheduled = candidates.first,
          exclusion(for: scheduled) == nil, scheduled.scoreRedFinal == red, scheduled.scoreBlueFinal == blue,
          scheduled.members(.red).compactMap(\.teamNumber).sorted() == players.filter({ $0.station.hasPrefix("red") }).map(\.team).sorted(),
          scheduled.members(.blue).compactMap(\.teamNumber).sorted() == players.filter({ $0.station.hasPrefix("blue") }).map(\.team).sorted(),
          scheduled.redWins == true || scheduled.blueWins == true {
          redWins = scheduled.redWins
          blueWins = scheduled.blueWins
          outcomeObserved = receipt
        }
      }
      let outcome: Int?
      if redWins == true { outcome = 1 }
      else if blueWins == true { outcome = -1 }
      else if red != blue || id.level == .qualification { outcome = (red - blue).signum() }
      else { outcome = nil }
      output.games.append(PredictorGame(id: id, eventName: event.name ?? event.code, timing: timing,
        players: players, redPoints: red, bluePoints: blue, result: outcome,
        officialRedWins: redWins, officialBlueWins: blueWins, outcomeObserved: outcomeObserved,
        redFoulsAwarded: validPoints(row.scoreBlueFoul, total: red),
        blueFoulsAwarded: validPoints(row.scoreRedFoul, total: blue),
        breakdown: breakdown, breakdownObserved: breakdown == nil ? nil : detail?.1,
        redComponents: components(breakdown, side: .red, total: red, season: season),
        blueComponents: components(breakdown, side: .blue, total: blue, season: season),
        redAuto: validPoints(row.scoreRedAuto, total: red), blueAuto: validPoints(row.scoreBlueAuto, total: blue)))
    }
    output.games.sort(by: PredictorGame.ordered)
    return output
  }

  private static func exclusion(for row: FTCMatch) -> PredictorExclusion? {
    let teams = row.teams ?? []
    if row.redForfeit == true || row.blueForfeit == true || row.forfeit == true { return .forfeit }
    if teams.contains(where: { $0.dq == true }) { return .disqualified }
    if teams.contains(where: { $0.noShow == true || $0.onField == false }) { return .noShow }
    guard let red = row.scoreRedFinal, let blue = row.scoreBlueFinal, min(red, blue) >= 0,
      !(row.redWins == true && row.blueWins == true) else { return .incomplete }
    let stations = Set(teams.compactMap { $0.station?.lowercased() })
    let ids = Set(teams.compactMap(\.teamNumber))
    guard teams.count == 4, stations == ["red1", "red2", "blue1", "blue2"],
      ids.count == 4, ids.allSatisfy({ $0 > 0 }) else { return .lineup }
    return nil
  }

  private static func components(
    _ score: FTCMatchScore?, side: Alliance, total: Int, season: Int
  ) -> [String: Int] {
    let rows = (score?.alliances ?? []).filter {
      guard case .text(let label) = $0["alliance"],
        label.caseInsensitiveCompare(side.rawValue) == .orderedSame else { return false }
      return $0["team"] == nil || $0["team"] == .number(0)
    }
    guard rows.count == 1, let row = rows.first, row["totalPoints"] == .number(Double(total)) else {
      return [:]
    }
    var values = [String: Int]()
    for (key, _) in EventRatings.componentFields(season: season) {
      if case .number(let number) = row[key], let points = Int(exactly: number), points >= 0 {
        values[key] = points
      }
    }
    for phase in ["auto", "teleop"] {
      let leaves = values.filter { $0.key.hasPrefix(phase) && $0.key != phase + "Points" }
      guard let subtotal = values[phase + "Points"],
        leaves.values.reduce(0.0, { $0 + Double($1) }) <= Double(subtotal) else {
        for key in leaves.keys { values.removeValue(forKey: key) }
        continue
      }
    }
    return values
  }
}

nonisolated enum PredictorTimestamp {
  static func parse(_ value: String?, timezone: String?) -> Date? {
    guard let value else { return nil }
    for fractional in [true, false] {
      if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: fractional).parse(value),
        value.hasSuffix("Z") || value.dropFirst(19).contains("+") || value.dropFirst(19).contains("-")
      { return date }
    }
    guard let timezone, let zone = TimeZone(identifier: timezone),
      value.range(of: #"\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?\z"#,
        options: .regularExpression) != nil else { return nil }
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = zone
    parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    parser.isLenient = false
    let whole = String(value.prefix(19))
    guard let parsed = parser.date(from: whole), parser.string(from: parsed) == whole else { return nil }
    let offset = zone.secondsFromGMT(for: parsed)
    for sample in [-86400.0, 86400.0] {
      let neighbor = zone.secondsFromGMT(for: parsed.addingTimeInterval(sample))
      if neighbor != offset,
        parser.string(from: parsed.addingTimeInterval(Double(offset - neighbor))) == whole { return nil }
    }
    let fraction = Double("0" + String(value.dropFirst(19))) ?? 0
    return parsed.addingTimeInterval(fraction)
  }
}
