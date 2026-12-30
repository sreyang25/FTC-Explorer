import Foundation

enum OutreachTraining {
  typealias Fit = OutreachFit
  struct Coverage: Codable {
    let season: Int
    let code: String
    var status: String
    var teams = 0, choices = 0, games = 0
    var issues = [String]()
  }
  struct Report: Codable {
    var metrics = [String: Fit.Metrics]()
    var byRegion = [String: [String: Fit.Metrics]]()
    var repeatPairs = [String: Fit.Metrics]()
    var tuning = [String: Fit.Metrics]()
    var selected: String?
    var through: String?
    var status = "Insufficient verified invitation dates"
  }

  static func save<T: Encodable>(_ data: T, _ url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(data).write(to: url, options: .atomic)
  }

  static func collect(_ year: Int, _ root: URL, force: Bool) async throws {
    let server = try Server(readOnly: true)
    let list: FTCEventList = try await server.read(
      "/functions/v1/ftc-api?season=\(year)&resource=events")
    guard list.season == year, !list.events.isEmpty else { throw PublicationError.noResults }
    let groups = Dictionary(grouping: list.events) { $0.code.uppercased() }
    let directory = root.appendingPathComponent(String(year))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var inventory = [Coverage]()
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.isLenient = false
    for code in groups.keys.sorted() {
      let items = groups[code]!
      var entry = Coverage(season: year, code: code, status: "missing dates or invalid code")
      defer { inventory.append(entry) }
      guard let event = items.first, let start = event.dateStart,
        code.range(of: #"^[A-Z0-9]{3,32}$"#, options: .regularExpression) != nil
      else { continue }
      if items.count > 1 { entry.issues.append("duplicate listings: \(items.count)") }
      formatter.timeZone =
        event.timezone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: -43200)
      let end = String((event.dateEnd ?? start).prefix(10))
      guard formatter.date(from: end) != nil, formatter.date(from: String(start.prefix(10))) != nil,
        String(start.prefix(10)) <= end
      else { continue }
      guard end < formatter.string(from: .now) else {
        entry.status = "not completed"
        continue
      }
      let file = directory.appendingPathComponent(code + ".json")
      let cached = (try? Data(contentsOf: file)).flatMap {
        try? JSONDecoder().decode(OutreachArchive.self, from: $0)
      }
      var record: OutreachArchive
      if let cached, !force, cached.history.end == end, cached.event.dateStart == event.dateStart,
        !cached.issues.contains(where: {
          $0.hasPrefix("retry") || $0 == "unsupported allianceSelection" || $0 == "unsupported alliances"
        }),
        Date.now.timeIntervalSince(cached.checked) < (cached.verified || year < 2025 ? 14 : 3)
          * 86400
      {
        record = cached
      } else {
        do {
          let reusable = cached.flatMap { record in
            !force && record.history.end == end && record.event.dateStart == event.dateStart
              && record.issues.contains("unsupported allianceSelection")
              && !record.issues.contains(where: { $0.hasPrefix("retry") })
              ? record : nil
          }
          record = try await OutreachArchive.fetch(server, event: event, year: year, cached: reusable)
          try save(record, file)
        } catch PublicationError.http(let status, let path) where [401, 403, 429].contains(status) {
          throw PublicationError.http(status, path)
        } catch {
          entry.status = "fetch failed"
          entry.issues.append(String(describing: error))
          continue
        }
      }
      entry.status = record.verified ? "verified" : "history"
      entry.teams = record.history.teams.count
      entry.choices = record.history.choices.count
      entry.games = record.games.count
      entry.issues += record.issues
      if inventory.count % 50 == 0 { print(year, inventory.count, "of", groups.count) }
    }
    try save(inventory, directory.appendingPathComponent("inventory.json"))
  }

  static func queries(_ a: OutreachArchive, final: Bool, history: [Outreach.History]) throws -> [Fit
    .Query]
  {
    guard a.verified, let count = a.captains else { return [] }
    let h = a.history
    let ranks = Dictionary(
      uniqueKeysWithValues: a.ranked.enumerated().map { ($0.element, $0.offset + 1) })
    var checkpoints = [Int: [Int]]()
    for t in a.ranked {
      let appearances = a.games.indices.filter { (a.games[$0].red + a.games[$0].blue).contains(t) }
      let index = appearances.count < 3 ? 0 : final ? a.games.count : appearances[2] + 1
      checkpoints[index, default: []].append(t)
    }
    var result = [Fit.Query]()
    for n in checkpoints.keys.sorted() {
      let prefix = Array(a.games.prefix(n))
      let ids = Set(prefix.map(\.id.number))
      let remaining = final ? [] : Outreach.schedule(a.schedule, played: ids)
      let teams =
        final
        ? a.ranked.sorted()
        : Set(prefix.flatMap { $0.red + $0.blue } + remaining.flatMap { $0 }).sorted()
      let projectedCount =
        final ? count : AllianceDraft.captainCount(season: h.season, field: teams.count)
      let region = a.event.regionCode ?? "unknown"
      var features: Outreach.Features?
      let cutoff = prefix.last.flatMap { $0.timing.posted ?? $0.timing.completed }
      let chronological = prefix.allSatisfy { game in
        guard let cutoff, !game.timing.indeterminate,
          let posted = game.timing.posted ?? game.timing.completed
        else { return false }
        // FIRST may bulk-update every row overnight. Replay by posted time, as in
        // the historical predictor. This is not a record of what the app observed.
        return posted <= cutoff
      }
      if n > 0, let projectedCount, final || (chronological && !remaining.isEmpty) {
        let f = Outreach.Field(
          season: h.season, captains: projectedCount, start: a.start, region: region,
          type: a.event.typeName ?? "", teams: teams, finalRanks: final ? ranks : nil,
          games: prefix, remaining: remaining)
        features = try Outreach.Features(f, history: history)
      }
      for t in checkpoints[n]! {
        let actual = Set(h.choices.filter { $0.team == t }.map(\.lead))
        var options = [Fit.Example]()
        if let features {
          for lead in features.field.candidates(for: t) {
            options.append(
              .init(
                lead: lead, x: features.vector(.init(lead: lead, team: t)),
                hit: actual.contains(lead)))
          }
        }
        let repeated = history.contains { event in
          event.end < a.start
            && event.choices.contains { $0.team == t && actual.contains($0.lead) && !$0.declined }
        }
        result.append(
          .init(
            event: "\(h.season)/\(h.code)", start: a.start, end: h.end, region: region,
            team: t, invited: !actual.isEmpty, repeatPair: repeated, options: options))
      }
    }
    return result
  }

  static func train(_ rows: [Fit.Query], final: Bool, output: URL) throws -> Outreach.Model? {
    let days = Set(rows.map(\.start)).sorted()
    let stage = final ? "final" : "third"
    var report = Report()
    let file = output.appendingPathComponent(stage + ".json")
    guard days.count >= 5 else {
      try save(report, file)
      return nil
    }
    let validation = days[days.count / 2]
    let test = days[days.count * 3 / 4]
    let tuning = rows.filter { $0.start >= validation && $0.end < test }
    let held = rows.filter { $0.start >= test }
    let development = rows.filter { $0.end < test }
    let variants = ["A", "B", "C", "D", "E", "F", "G"]
    var tuned = [String: [Fit.Result]]()
    // Walk forward in two date blocks. No event straddling a boundary can train that fold.
    let middle = days[(days.count / 2 + days.count * 3 / 4) / 2]
    for day in Set([validation, middle]).sorted() {
      let training = rows.filter { $0.end < day }
      let checking = tuning.filter { $0.start >= day && (day == middle || $0.start < middle) }
      guard !checking.isEmpty else { continue }
      for variant in variants {
        for trees in [false, true] {
          if let fit = Fit.fit(training, final: final, variant: variant, boosted: trees) {
            tuned[variant + (trees ? "-trees" : ""), default: []] += Fit.evaluate(checking, fit)
          }
        }
      }
    }
    report.tuning = tuned.mapValues { Fit.Metrics($0) }
    let baseline = Fit.Metrics(Fit.evaluate(tuning, nil))
    report.tuning["simulation"] = baseline
    let eligible = tuned.keys.sorted().filter {
      tuned[$0]!.count == tuning.count && Fit.Metrics(tuned[$0]!).improves(baseline)
    }
    let winner = eligible.max { left, right in
      let l = Fit.Metrics(tuned[left]!)
      let r = Fit.Metrics(tuned[right]!)
      return (l.first + l.three, l.first, -l.brier) < (r.first + r.three, r.first, -r.brier)
    }
    report.selected = winner
    report.through = rows.map(\.end).max()
    report.status = "No improvement over simulation"
    var confirmed = false
    for name in ["simulation"] + tuned.keys.sorted() {
      let fit =
        name == "simulation"
        ? nil
        : Fit.fit(
          development, final: final, variant: String(name.prefix(1)),
          boosted: name.hasSuffix("-trees"))
      if fit == nil && name != "simulation" { continue }
      let scores = Fit.evaluate(held, fit)
      let metrics = Fit.Metrics(scores, intervals: true)
      report.metrics[name] = metrics
      report.byRegion[name] = Dictionary(grouping: scores, by: \.region).mapValues {
        Fit.Metrics($0)
      }
      report.repeatPairs[name] = Fit.Metrics(scores.filter(\.repeatPair))
      if name == winner || name == "simulation" {
        try save(scores, output.appendingPathComponent(stage + "-" + name + "-predictions.json"))
      }
      print(
        stage, name, "events", metrics.events, "recipients", metrics.recipients, "top1",
        metrics.first, "top3", metrics.three)
      if name == winner, metrics.events >= 6, metrics.recipients >= 30,
        metrics.improves(report.metrics["simulation"]!)
      {
        confirmed = true
        report.status =
          metrics.first > 0.8 && metrics.three > 0.8 ? "Above target" : "Improved, below target"
      }
    }
    try save(report, file)
    guard confirmed, let winner else { return nil }
    return Fit.fit(
      rows, final: final, variant: String(winner.prefix(1)), boosted: winner.hasSuffix("-trees"))
  }

  static func repairCachedEvents(in root: URL) async throws {
    let server = try Server(readOnly: true)
    let decoder = JSONDecoder()
    for year in 2023...2026 {
      let directory = root.appendingPathComponent(String(year))
      let inventory = directory.appendingPathComponent("inventory.json")
      var entries = try decoder.decode([Coverage].self, from: Data(contentsOf: inventory))
      for i in entries.indices where entries[i].issues.contains(where: { $0.hasPrefix("retry ") }) {
        let code = entries[i].code
        let file = directory.appendingPathComponent(code + ".json")
        let cached = try decoder.decode(OutreachArchive.self, from: Data(contentsOf: file))
        print("Retrying", year, code)
        let record = try await OutreachArchive.fetch(server, event: cached.event, year: year)
        guard !record.issues.contains(where: { $0.hasPrefix("retry ") || $0.hasPrefix("unsupported alliance") })
        else { throw PublicationError.invalidResponse("Incomplete event refresh: \(year)/\(code)") }
        try save(record, file)
        entries[i].status = record.verified ? "verified" : "history"
        entries[i].teams = record.history.teams.count
        entries[i].choices = record.history.choices.count
        entries[i].games = record.games.count
        entries[i].issues = entries[i].issues.filter { $0.hasPrefix("duplicate listings:") } + record.issues
        try save(entries, inventory)
      }
    }
  }

  static func verifyPublication(_ models: [Outreach.Model], history: [Outreach.History]) async throws {
    let dateFormat = Date.ISO8601FormatStyle().year().month().day()
    guard let through = history.map(\.end).max(),
      let date = try? dateFormat.parse(through),
      let team = history.first(where: { !$0.teams.isEmpty })?.teams.first
    else { throw PublicationError.invalidResponse("Missing publication history") }
    let start = date.addingTimeInterval(86_400).formatted(dateFormat)
    let cutoff = Date.now.timeIntervalSince1970
    let server = try Server(readOnly: true)
    for model in models {
      let path = "/rest/v1/rpc/ftc_outreach?p_teams=%7B\(team)%7D&p_start=\(start)"
        + "&p_final=\(model.final)&p_cutoff=\(cutoff)"
      let result: [Outreach.Snapshot] = try await server.read(path)
      guard let snapshot = result.first, snapshot.model == model, snapshot.through == through,
        snapshot.published < cutoff, !snapshot.history.isEmpty,
        snapshot.history.allSatisfy({ $0.end < start && $0.teams.contains(team) })
      else { throw PublicationError.invalidResponse("Published outreach model was not returned by the app API") }
    }
  }

  static func buildReplay(
    for target: OutreachArchive, labeled: [OutreachArchive], history: [Outreach.History], output: URL
  ) async throws {
    let prior = labeled.filter { $0.history.end < target.start }
    guard let through = prior.map(\.history.end).max(), let captains = target.captains
    else { throw PublicationError.noResults }

    var models = [Outreach.Model]()
    for final in [false, true] {
      var rows = [Fit.Query]()
      for event in prior {
        let teams = Set(event.ranked)
        let earlier = history.filter { $0.end < event.start && !teams.isDisjoint(with: $0.teams) }
        rows += try queries(event, final: final, history: earlier)
      }
      // Refit the architecture used by the corresponding production model.
      guard let fit = Fit.fit(rows, final: final, variant: final ? "G" : "F", boosted: final)
      else { throw PublicationError.noResults }
      models.append(fit)
    }

    let replay = Outreach.Replay(models: models, through: through, trainingEvents: prior.count)
    let field = Outreach.Field(
      season: target.history.season, captains: captains, start: target.start,
      region: target.event.regionCode ?? "", type: target.event.typeName ?? "",
      teams: target.ranked.sorted(),
      finalRanks: Dictionary(uniqueKeysWithValues: zip(target.ranked, 1...target.ranked.count)),
      games: target.games, remaining: [])
    guard let forecast = try await Outreach.forecastDraft(replay, field: field, history: history, absent: [])
    else { throw PublicationError.invalidResponse("Historical replay did not yield a draft") }
    print("Historical replay through", through, "from", prior.count, "verified events")
    for lineup in forecast.lineups {
      print("Alliance", lineup.number, "captain", lineup.lead, "partner", lineup.partner ?? 0)
    }
    try save(replay, output.appendingPathComponent("OutreachReplay.json"))
  }

  struct Batch: Encodable {
    let p_run: UUID
    let p_history: [Outreach.History]
    let p_models: [Outreach.Model]
    let p_count: Int
  }
  static func run(_ env: [String: String]) async throws {
    let root = URL(
      fileURLWithPath: env["OUTREACH_CACHE"] ?? NSTemporaryDirectory() + "ftc-outreach-v1")
    if env["REPAIR_OUTREACH_CACHE"] == "true" {
      try await repairCachedEvents(in: root)
      return
    }
    let output = env["OUTREACH_REPORT"].map { URL(fileURLWithPath: $0) }
      ?? root.appendingPathComponent("report")
    let publisher = env["PUBLISH_OUTREACH"] == "true" ? try Server() : nil
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    if env["OFFLINE"] != "true" {
      for year in 2023...2026 {
        if let requested = env["COLLECT_SEASON"], requested != String(year) { continue }
        try await collect(year, root, force: env["REBUILD"] == "true")
      }
      if env["COLLECT_SEASON"] != nil { return }
    }
    var history = [Outreach.History]()
    var labeled = [OutreachArchive]()
    var coverage = [Coverage]()
    let decoder = JSONDecoder()
    for year in 2023...2026 {
      let dir = root.appendingPathComponent(String(year))
      let list = try decoder.decode(
        [Coverage].self, from: Data(contentsOf: dir.appendingPathComponent("inventory.json")))
      let loaded = try list.filter { ["verified", "history"].contains($0.status) }.map {
        try decoder.decode(
          OutreachArchive.self,
          from: Data(contentsOf: dir.appendingPathComponent($0.code + ".json")))
      }
      let parents = Set(loaded.compactMap { $0.event.divisionCode?.uppercased() })
      for var entry in list {
        if parents.contains(entry.code),
          let parent = loaded.first(where: { $0.history.code == entry.code })
        {
          let children = loaded.filter { $0.event.divisionCode?.uppercased() == entry.code }
          let ids = Set(children.flatMap { $0.history.teams })
          if Set(parent.history.teams).isSubset(of: ids),
            parent.history.choices.allSatisfy({ pick in
              children.contains {
                $0.history.choices.contains { $0.team == pick.team && $0.lead == pick.lead }
              }
            })
          {
            entry.status = "aggregate covered by divisions"
          }
        }
        coverage.append(entry)
      }
      let included = Set(
        coverage.filter { $0.season == year && ["verified", "history"].contains($0.status) }.map(
          \.code))
      for a in loaded where included.contains(a.history.code) {
        history.append(a.history)
        if a.verified { labeled.append(a) }
      }
      print(
        year, "listed", list.count, "loaded", included.count, "verified",
        loaded.filter(\.verified).count)
    }
    if let selected = env["OUTREACH_REPLAY_EVENT"] {
      guard let target = labeled.first(where: { "\($0.history.season)/\($0.history.code)" == selected })
      else { throw PublicationError.invalidResponse("Historical replay event not found: \(selected)") }
      try await buildReplay(for: target, labeled: labeled, history: history, output: output)
      return
    }
    try save(coverage, output.appendingPathComponent("coverage.json"))
    var models = [Outreach.Model]()
    for final in [false, true] {
      var rows = [Fit.Query]()
      for a in labeled {
        let teams = Set(a.ranked)
        let prior = history.filter { $0.end < a.start && !teams.isDisjoint(with: $0.teams) }
        rows += try queries(a, final: final, history: prior)
      }
      if let model = try train(rows, final: final, output: output) { models.append(model) }
    }
    try save(models, output.appendingPathComponent("models.json"))
    guard let server = publisher, !models.isEmpty else { return }
    guard
      !coverage.contains(where: {
        $0.status == "fetch failed" || $0.issues.contains { $0.hasPrefix("retry") }
      })
    else {
      throw PublicationError.invalidResponse("Incomplete collection. Retry before publishing.")
    }
    let run = UUID()
    for index in stride(from: 0, to: history.count, by: 100) {
      let end = min(history.count, index + 100)
      let batch = Batch(
        p_run: run, p_history: Array(history[index..<end]),
        p_models: end == history.count ? models : [], p_count: history.count)
      _ = try await server.send(
        "/rest/v1/rpc/ftc_publish_outreach", body: JSONEncoder().encode(batch))
    }
    try await verifyPublication(models, history: history)
    print("Published and verified", models.count, "outreach models", run)
  }
}
