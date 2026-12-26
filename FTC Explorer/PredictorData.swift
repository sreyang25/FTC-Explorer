import Foundation

nonisolated struct PredictorGame: Codable, Sendable {
  let season: Int
  let event: String
  let id: String
  let playoff: Bool
  let start: Double
  let posted: Double
  let available: Double
  let red, blue: [Int]
  let redPoints, bluePoints, result: Int
  let redFields, blueFields: [String: Int]

  static func collect(season: Int, event: FTCEvent, matches: [FTCMatch], details: [FTCScoreDetails])
    -> [Self]
  {
    guard let zone = event.timezone.flatMap(TimeZone.init(identifier:)) else { return [] }
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = zone
    parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    func timestamp(_ text: String?) -> Double? {
      guard let text else { return nil }
      if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) {
        return date.timeIntervalSince1970
      }
      guard let date = parser.date(from: String(text.prefix(19))) else { return nil }
      let digits = text.dropFirst(19).dropFirst().prefix(while: { $0.isNumber })
      return date.timeIntervalSince1970 + (Double("0." + digits) ?? 0)
    }
    let groups = Dictionary(grouping: matches) {
      "\($0.tournamentLevel ?? "")/\($0.series ?? 0)/\($0.matchNumber ?? -1)"
    }
    return groups.compactMap { key, rows in
      guard rows.count == 1, let row = rows.first, let level = row.level, row.matchNumber != nil,
        let r = row.scoreRedFinal, let b = row.scoreBlueFinal, min(r, b) >= 0,
        let start = timestamp(row.actualStartTime), let posted = timestamp(row.postResultTime),
        posted >= start
      else { return nil }
      let players = row.teams ?? []
      guard players.allSatisfy({ $0.noShow != true && $0.dq != true && $0.onField != false }),
        Set(players.compactMap(\.station).map { $0.lowercased() }) == [
          "red1", "red2", "blue1", "blue2",
        ],
        players.count == 4
      else { return nil }
      let red = row.members(.red).compactMap(\.teamNumber)
      let blue = row.members(.blue).compactMap(\.teamNumber)
      guard Set(red + blue).count == 4, (red + blue).allSatisfy({ $0 > 0 }) else { return nil }
      let breakdown = details.first {
        $0.level == level && $0.season == season
          && $0.eventCode.caseInsensitiveCompare(event.code) == .orderedSame
      }
      .flatMap { row.breakdown(in: $0) }
      func fields(_ side: Alliance, _ total: Int, _ foul: Int?) -> [String: Int] {
        let candidates = (breakdown?.alliances ?? []).filter {
          guard case .text(let name) = $0["alliance"],
            name.lowercased() == side.rawValue.lowercased()
          else { return false }
          if let marker = $0["team"] { guard case .number(0) = marker else { return false } }
          return true
        }
        var fields = [String: Int]()
        if candidates.count == 1, let alliance = candidates.first,
          case .number(let value) = alliance["totalPoints"], value == Double(total)
        {
          for (key, _) in EventRatings.componentFields(season: season) {
            if case .number(let value) = alliance[key], let points = Int(exactly: value),
              points >= 0
            {
              fields[key] = points
            }
          }
        }
        if let foul, (0...total).contains(foul) { fields["awardedFouls"] = foul }
        return fields
      }
      guard !(row.redWins == true && row.blueWins == true) else { return nil }
      let outcome = row.redWins == true ? 1 : row.blueWins == true ? -1 : (r - b).signum()
      return Self(
        season: season, event: event.code.uppercased(), id: event.code.uppercased() + "/" + key,
        playoff: level == .playoff, start: start, posted: posted,
        available: max(posted, timestamp(row.modifiedOn) ?? posted),
        red: red, blue: blue, redPoints: r, bluePoints: b, result: outcome,
        redFields: fields(.red, r, row.scoreBlueFoul),
        blueFields: fields(.blue, b, row.scoreRedFoul))
    }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
  }
}

nonisolated extension PredictorGame {
  // Conservative replay of the latest snapshot: a revised record enters
  // the prefix only after its last modification. Season is part of the key.
  static func prefix(_ games: [Self], season: Int, before cutoff: Double, postedOnly: Bool = false)
    -> [Self]
  {
    games.filter { $0.season == season && (postedOnly ? $0.posted : $0.available) < cutoff }
  }
}
