import Foundation

struct OutreachArchive: Codable {
  let event: FTCEvent
  let checked: Date
  let history: Outreach.History
  let games: [PredictorGame]
  let schedule: [FTCMatch]
  let ranked: [Int]
  let captains: Int?
  let verified: Bool
  let issues: [String]
  var start: String { String(event.dateStart!.prefix(10)) }

  struct Feed: Decodable {
    struct Body: Decodable {
      let selections, alliances: [DraftFeatures.Row]?
      let teams: [Member]?
      let pageTotal: Int?
    }
    struct Member: Decodable { let teamNumber: Int? }
    let season: Int
    let eventCode: String
    let data: Body?
  }

  static func number(_ value: FTCScoreValue?) -> Int? {
    switch value {
    case .number(let n): return Int(exactly: n)
    case .text(let s): return Int(s)
    case .object(let dict): return number(dict["teamNumber"] ?? dict["team"])
    default: return nil
    }
  }

  static func fetch(_ server: Server, event: FTCEvent, year: Int, cached: Self? = nil) async throws -> Self {
    let code = event.code.uppercased()
    let prefix = "/functions/v1/ftc-api?season=\(year)&eventCode=\(code)&resource="
    let selectionIssues = ["alliances", "allianceSelection", "matches&level=playoff"]
    var issues = cached?.issues.filter { issue in
      issue != "no invitation log" && issue != "unverified draft"
        && !selectionIssues.contains(where: { issue == "unsupported \($0)" || issue == "retry \($0)" })
    } ?? []
    func read<T: Decodable>(_ resource: String) async throws -> T? {
      do { return try await server.read(prefix + resource) } catch PublicationError.http(
        let status, _) where [401, 403, 429].contains(status)
      {
        throw PublicationError.http(status, resource)
      } catch PublicationError.http(404, _) { return nil } catch PublicationError.http(400, _) {
        issues.append("unsupported \(resource)")
        return nil
      } catch {
        issues.append("retry \(resource)")
        return nil
      }
    }
    func feed(_ key: String) async throws -> Feed.Body? {
      guard let response: Feed = try await read(key) else { return nil }
      guard response.season == year, response.eventCode.uppercased() == code else {
        throw PublicationError.invalidResponse(code)
      }
      return response.data
    }
    var ranked = cached?.ranked ?? []
    var teams = Set(cached?.history.teams ?? [])
    if cached == nil {
      let rankings: FTCEventRankings? = try await read("rankings")
      guard rankings.map({ $0.season == year && $0.eventCode.uppercased() == code }) ?? true
      else { throw PublicationError.invalidResponse(code) }
      let rows = (rankings?.rankings ?? []).filter { ($0.matchesPlayed ?? 1) > 0 }
      let ordered = rows.sorted { ($0.rank ?? 0) < ($1.rank ?? 0) }
      let ids = ordered.compactMap(\.teamNumber)
      ranked =
        ids.count == rows.count && Set(ids).count == ids.count
          && ordered.enumerated().allSatisfy { $0.element.rank == $0.offset + 1 } ? ids : []
      teams = Set(ids)
    }
    if teams.isEmpty {
      var page = 1
      while let roster = try await feed("eventTeams&page=\(page)") {
        teams.formUnion((roster.teams ?? []).compactMap(\.teamNumber))
        if page >= (roster.pageTotal ?? 1) { break }
        page += 1
      }
    }
    let lineups = try await feed("alliances")?.alliances ?? []
    let log = try await feed("allianceSelection")?.selections ?? []
    var choices = [Outreach.Choice]()
    for row in lineups {
      guard let a = number(row["captain"]), a > 0 else { continue }
      for key in ["round1", "round2", "round3"] {
        guard let b = number(row[key]), b > 0, a != b else { continue }
        teams.formUnion([a, b])
        choices.append(.init(lead: a, team: b, declined: false))
      }
    }
    let count = AllianceDraft.captainCount(season: year, field: ranked.count)
    var verified = false
    if let count,
      let trace = DraftFeatures.replay(ranked: ranked, captains: count, selections: log),
      lineups.isEmpty
        || DraftFeatures.official(lineups, captains: count, participants: Set(ranked))
          == trace.lineups
    {
      verified = true
      choices = trace.invitations.map {
        .init(lead: $0.lead, team: $0.invited, declined: $0.declined, available: $0.available)
      }
    } else {
      // Older, multi-round drafts can supply explicitly attributed invitations.
      // Never treat an incomplete sequence as evidence of negative labels.
      for row in log {
        guard let lead = number(row["captain"]),
          let team = number(row["team"] ?? row["teamNumber"]),
          teams.contains(lead), teams.contains(team), lead != team,
          let action = DraftFeatures.action(row), action == .decline || action == .accept,
          !choices.contains(where: { $0.lead == lead && $0.team == team })
        else { continue }
        choices.append(.init(lead: lead, team: team, declined: action == .decline))
      }
      issues.append(log.isEmpty ? "no invitation log" : "unverified draft")
    }
    var wins = [[Int]]()
    if !choices.isEmpty {
      let playoff: FTCMatchResults? = try await read("matches&level=playoff")
      if let playoff {
        guard playoff.season == year, playoff.eventCode.uppercased() == code,
          playoff.level == .playoff
        else { throw PublicationError.invalidResponse(code) }
        for game in playoff.matches where game.complete {
          let side = game.redWins == true ? "red" : game.blueWins == true ? "blue" : ""
          if !side.isEmpty {
            wins.append(
              (game.teams ?? []).filter { $0.station?.lowercased().hasPrefix(side) == true }
                .compactMap(\.teamNumber))
          }
        }
      }
    }
    var games = cached?.games ?? []
    var schedule = cached?.schedule ?? []
    var offense = cached?.history.offense ?? [:]
    if year >= 2025, cached == nil {
      let matches: FTCMatchResults? = try await read("matches&level=qual")
      let scores: FTCScoreDetails? = try await read("scores&level=qual")
      let plan: FTCEventSchedule? = try await read("schedule&level=qual")
      guard
        matches.map({
          $0.season == year && $0.eventCode.uppercased() == code && $0.level == .qualification
        }) ?? true,
        plan.map({
          $0.season == year && $0.eventCode.uppercased() == code && $0.level == .qualification
        }) ?? true,
        scores.map({
          $0.season == year && $0.eventCode.uppercased() == code && $0.level == .qualification
        }) ?? true
      else { throw PublicationError.invalidResponse(code) }
      schedule = plan?.schedule ?? []
      let collected = PredictorCollection.collect(
        season: year, event: event,
        matches: matches?.matches.filter { $0.level == .qualification } ?? [], observed: nil,
        details: scores.map { [($0, Date.now)] } ?? [])
      games = collected.games.sorted {
        ($0.timing.posted ?? $0.timing.completed ?? .distantFuture, $0.id) < (
          $1.timing.posted ?? $1.timing.completed ?? .distantFuture, $1.id
        )
      }
      teams.formUnion(games.flatMap { $0.red + $0.blue })
      if games.contains(where: { ($0.timing.modified ?? .distantPast) > ($0.timing.posted ?? .distantFuture) }) {
        issues.append("post-time replay may include corrections")
      }
      if games.isEmpty {
        issues.append("no usable qualifications")
      } else {
        let raw = DraftFeatures.estimates(Outreach.ratings(games, season: year), .opr)
        for t in raw.keys { offense[t] = Outreach.percentile(raw, t) }
      }
      if schedule.isEmpty { issues.append("no schedule") }
      if scores?.matchScores.isEmpty != false { issues.append("no breakdown") }
    }
    if ranked.isEmpty && !issues.contains("no complete ranks") { issues.append("no complete ranks") }
    let history = Outreach.History(
      season: year, code: code, end: String((event.dateEnd ?? event.dateStart!).prefix(10)),
      teams: teams.sorted(), choices: choices, offense: offense, playoffWins: wins)
    return Self(
      event: event, checked: .now, history: history, games: games, schedule: schedule,
      ranked: ranked,
      captains: count, verified: verified, issues: issues)
  }
}
