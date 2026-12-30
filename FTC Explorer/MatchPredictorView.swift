import Charts
import SwiftUI

struct MatchPredictorView: View {
  @State private var size = 2
  @State private var teams: [Team?] = Array(repeating: nil, count: 4)
  @State private var slot: Int?
  @State private var season: Int?
  @State private var load = CompetitionLoad<MatchPrediction>()
  @State private var displayedKey = ""
  private let store = CompetitionStore.shared

  init() {}

  init(season: Int, red: [Team], blue: [Team]) {
    _season = State(initialValue: season)
    _size = State(initialValue: red.count)
    _teams = State(initialValue: [red.first, red.dropFirst().first, blue.first, blue.dropFirst().first])
  }

  private var active: [Int] { size == 1 ? [0, 2] : [0, 1, 2, 3] }
  private var ready: Bool { active.allSatisfy { teams[$0] != nil } }
  private var year: Int? { season ?? store.currentSeason }
  private var key: String { "\(year ?? 0)/\(active.map { teams[$0]?.id ?? 0 })/\(load.retry)" }

  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        Picker("Alliance size", selection: $size) {
          Text("1v1").tag(1)
          Text("2v2").tag(2)
        }.pickerStyle(.segmented)
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .top, spacing: 12) {
            alliance("Red Alliance", 0, .red)
            alliance("Blue Alliance", 2, .blue)
          }
          VStack(spacing: 12) {
            alliance("Red Alliance", 0, .red)
            alliance("Blue Alliance", 2, .blue)
          }
        }
        .padding().background { GlassPanel() }
        if !ready {
          Text(size == 1 ? "Choose one team per alliance." : "Choose two teams per alliance.")
            .foregroundStyle(.secondary)
        } else if displayedKey == key, let prediction = load.value {
          result(prediction)
        } else if displayedKey == key, let error = load.error {
          VStack(spacing: 10) {
            Label("Couldn’t load prediction", systemImage: "exclamationmark.triangle").font(.headline)
            Text(error).foregroundStyle(.secondary)
            Button("Retry") { load.retry += 1 }.buttonStyle(.glass)
          }
          .padding().frame(maxWidth: .infinity).background { GlassPanel() }
        } else {
          ProgressView("Loading match history")
        }
      }.padding().frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
    }
    .background { ExplorerBackdrop() }
    .navigationTitle("Match Predictor")
    .toolbar { SeasonMenu(selection: $season) }
    .task {
      if store.currentSeason == nil { _ = try? await store.events(season: nil) }
    }
    .onChange(of: season) {
      teams = Array(repeating: nil, count: 4)
      slot = nil
    }
    .task(id: key) {
      guard ready else { return }
      let request = key
      let requestedYear = year
      let red = teams[0..<size].compactMap { $0?.id }
      let blue = teams[2..<2 + size].compactMap { $0?.id }
      await load.run(key: request) {
        try await store.prediction(red: red, blue: blue, season: requestedYear)
      }
      if !Task.isCancelled, request == key { displayedKey = request }
    }
    .sheet(isPresented: Binding(get: { slot != nil }, set: { if !$0 { slot = nil } })) {
      if let index = slot {
        PredictorDirectory(season: year,
          used: Set(active.filter { $0 != index }.compactMap { teams[$0]?.id })) { team in
          // Inactive second slots still retain selections when switching sizes.
          for other in teams.indices where other != index && teams[other]?.id == team.id {
            teams[other] = nil
          }
          teams[index] = team
          slot = nil
        }
      }
    }
  }

  private func alliance(_ name: String, _ offset: Int, _ color: Color) -> some View {
    VStack(spacing: 10) {
      Label(name, systemImage: "circle.fill")
        .font(.headline).foregroundStyle(color)
      ForEach(0..<size, id: \.self) { index in
        let team = teams[offset + index]
        Button {
          slot = offset + index
        } label: {
          VStack(spacing: 3) {
            if let team {
              Text("#\(String(team.id))").font(.system(.headline, design: .rounded, weight: .bold)).monospacedDigit()
              Text(team.name).font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
            } else {
              Label("Team \(index + 1)", systemImage: "plus.circle")
                .font(.subheadline.weight(.semibold))
            }
          }
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity, minHeight: 54)
        }
        .buttonStyle(.glass).buttonBorderShape(.roundedRectangle(radius: 16)).tint(color)
        .accessibilityLabel(team.map { "\(name) team \(index + 1), \($0.id), \($0.name)" }
          ?? "\(name) team \(index + 1)")
        .accessibilityHint(team == nil ? "Select a team" : "Replace this team")
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func result(_ prediction: MatchPrediction) -> some View {
    let forecast = prediction.forecast
    let skill = forecast.skills[PredictorEngine.provisionalModel]
    if let skill {
      ProbabilityCard(forecast: skill).id(key)
    } else {
      ContentUnavailableView("TrueSkill unavailable", systemImage: "chart.xyaxis.line",
        description: Text("Each selected team needs an earlier eligible result with a known outcome."))
    }
    if let scores = forecast.scores {
      scoreCard(scores, skill: skill?.outcomes, distribution: forecast.distribution,
        residualCount: forecast.residualCount)
      if let skill, let distribution = forecast.distribution,
        skill.outcomes.disagrees(with: distribution.probabilities,
          threshold: PredictorEngine.disagreementThreshold) {
        VStack(alignment: .leading, spacing: 8) {
          Label("Models disagree", systemImage: "arrow.left.arrow.right").font(.headline)
          Text("TrueSkill learns from match outcomes and skill uncertainty. The score model learns from scoring totals and earlier forecast errors.")
          Text("An alliance’s win probabilities differ by at least \(Int(PredictorEngine.disagreementThreshold * 100)) percentage points.")
            .foregroundStyle(.secondary)
        }
        .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        .padding().background { GlassPanel() }
      }
    } else {
      Text("Estimated scores need eligible history for each selected team.").foregroundStyle(.secondary)
    }
    coverage(prediction, skill: skill)
  }

  private func coverage(_ prediction: MatchPrediction, skill: SkillForecast?) -> some View {
    let output = prediction.forecast
    return VStack(alignment: .leading, spacing: 8) {
      DisclosureGroup {
        VStack(alignment: .leading, spacing: 10) {
          Text("Uses events attended by the selected teams. Loaded \(prediction.loadedEvents) of \(prediction.listedEvents) listed past or current events.")
          Text("Current matchup · Results available by \(prediction.cutoff.formatted(date: .abbreviated, time: .shortened))")
          Text("Classic TrueSkill · Provisional model. Strict historical calibration is unavailable for the saved sample.")
          Text("Posted-time sensitivity analysis is available in the historical replay.")
          Text("\(output.breakdownMatches) matches with verified phase or category data")
          if size == 2 { Text("\(output.residualCount) earlier score forecast errors") }
          if let skill {
            Text("Performance standard deviation: \(skill.deviation, format: .number.precision(.fractionLength(1))) skill units")
          }
          ForEach(active, id: \.self) { i in
            if let team = teams[i] {
              let count = output.experience[team.id, default: 0]
              let surrogates = output.surrogates[team.id, default: 0]
              Text("#\(String(team.id)) · \(count) appearances"
                + (surrogates > 0 ? " (\(surrogates) surrogate)" : "")
                + (count < 5 ? " · sparse history" : ""))
              if let average = prediction.cachedQualAverage[team.id] {
                Text("Best cached event qualification average: \(average, format: .number.precision(.fractionLength(1)))")
                  .foregroundStyle(.secondary)
              }
            }
          }
          if output.unavailableHistory > 0 { Text("\(output.unavailableHistory) matches outside verified coverage") }
          if output.unknownOutcome > 0 {
            Text("\(output.unknownOutcome) score results with an unverified playoff winner")
          }
          ForEach(PredictorExclusion.allCases, id: \.self) { reason in
            if let count = prediction.exclusions[reason] { Text("\(reason.rawValue) · \(count)") }
          }
          if prediction.missingDetails > 0 {
            Text("\(prediction.missingDetails) qualification or playoff breakdown feeds unavailable")
          }
        }.padding(.top, 8)
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Label("Model coverage", systemImage: "chart.bar").font(.headline)
          Text("\(String(prediction.season)) · \(output.events.count) events · \(output.matches) matches")
            .foregroundStyle(.secondary)
        }
      }
      if prediction.loadedEvents < prediction.listedEvents || prediction.missingDetails > 0 {
        Button("Retry incomplete coverage") { load.retry += 1 }.buttonStyle(.glass)
      }
    }
    .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
    .padding().background { GlassPanel() }
  }

  private func scoreColumn(_ side: Alliance, points: Int) -> some View {
    VStack(spacing: 2) {
      Text(side.rawValue).font(.subheadline.weight(.semibold)).foregroundStyle(side.color)
      Text("\(points)").font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
    }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
  }

  private func scoreCard(
    _ scores: PredictorScores, skill: OutcomeProbabilities?,
    distribution: ScoreMarginDistribution?, residualCount: Int
  ) -> some View {
    VStack(spacing: 12) {
      VStack(spacing: 8) {
        Text("Estimated final score").font(.headline)
        HStack(spacing: 0) {
          scoreColumn(.red, points: scores.red)
          Divider().frame(height: 44)
          scoreColumn(.blue, points: scores.blue)
        }
        Text(scores.margin == 0 ? "Projected tie" : "\(scores.margin > 0 ? "Red" : "Blue") leads by \(abs(scores.margin))")
          .font(.subheadline.weight(.medium))
        if size == 1 {
          Text("Experimental 1v1 extrapolation from 2v2 results. Comparable score intervals are unavailable.")
            .foregroundStyle(.secondary)
        }
      }.font(.subheadline)
      if let conflict = skill?.scoreLeaderConflict(expectedMargin: scores.margin) {
        Label {
          Text("TrueSkill favors \(conflict.skill.rawValue). Projected points favor \(conflict.score.rawValue).")
        } icon: {
          Image(systemName: "arrow.left.arrow.right")
        }
        .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
      }
      DisclosureGroup("Scoring breakdown") {
        Text(scores.method.rawValue).font(.subheadline).foregroundStyle(.secondary)
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
          GridRow {
            Text("Category")
            Text("Red").foregroundStyle(.red)
            Text("Blue").foregroundStyle(.blue)
          }.bold()
          ForEach(scores.components.indices, id: \.self) { index in
            let row = scores.components[index]
            GridRow {
              Text(row.name).padding(.leading, row.nested ? 6 : 0)
              Text(row.red.map(String.init) ?? "—")
              Text(row.blue.map(String.init) ?? "—")
            }
            .fontWeight(row.nested ? .regular : .semibold)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(row.name), Red \(row.red.map(String.init) ?? "unavailable"), Blue \(row.blue.map(String.init) ?? "unavailable")")
          }
          GridRow {
            Text("Alliance total")
            Text("\(scores.red)")
            Text("\(scores.blue)")
          }.bold()
        }.font(.caption).padding(.top, 8)
      }
      if size == 2 {
        if let distribution {
          Text("Score-model probabilities").font(.subheadline.bold())
          OutcomeLabels(probabilities: distribution.probabilities)
          MarginChart(expected: scores.margin, distribution: distribution)
        } else {
          Text("Score-model win chances unavailable · \(residualCount) of \(ScoreMarginDistribution.minimumSampleCount) earlier forecast errors")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }.padding().background { GlassPanel() }
  }
}

private struct OutcomeLabels: View {
  let probabilities: OutcomeProbabilities

  var body: some View {
    let percents = probabilities.percentages
    HStack(alignment: .top, spacing: 8) {
      outcome("Blue", percent: percents[0], color: .blue)
      outcome("Draw", percent: percents[1], color: .secondary)
      outcome("Red", percent: percents[2], color: .red)
    }
  }

  private func outcome(_ name: String, percent: Int, color: Color) -> some View {
    VStack(spacing: 2) {
      Text("\(percent)%").font(.system(.title3, design: .rounded, weight: .bold))
        .monospacedDigit().foregroundStyle(color)
      Text(name).font(.subheadline).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(name), \(percent) percent")
  }
}

private struct ProbabilityCard: View {
  let forecast: SkillForecast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var revealed = false
  @State private var selected: Double?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("TrueSkill win probability", systemImage: "waveform.path.ecg").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
      Group {
        switch forecast.outcomes.favorite {
        case .alliance(let side): Text("\(side.rawValue) alliance favored")
        case .draw: Text("Draw favored")
        case .even: Text("Even matchup")
        }
      }.font(.system(.title2, design: .rounded, weight: .bold))
      Chart {
        ForEach(0..<3, id: \.self) { i in
          let limit = max(forecast.margin * 1.1, abs(forecast.mean) + 4 * forecast.deviation)
          let bounds = [-limit, -forecast.margin, forecast.margin, limit]
          ForEach(0...48, id: \.self) { j in
            let x = bounds[i] + (bounds[i + 1] - bounds[i]) * Double(j) / 48
            let tint = [Color.blue, Color.secondary, Color.red][i]
            AreaMark(x: .value("Red performance advantage", x),
              y: .value("Density", SkillForecast.density((x - forecast.mean) / forecast.deviation) / forecast.deviation),
              series: .value("Outcome", i), stacking: .unstacked)
              .foregroundStyle(LinearGradient(colors: [tint.opacity(0.68), tint.opacity(0.10)],
                startPoint: .top, endPoint: .bottom))
            LineMark(x: .value("Red performance advantage", x),
              y: .value("Density", SkillForecast.density((x - forecast.mean) / forecast.deviation) / forecast.deviation),
              series: .value("Alliance", i))
              .foregroundStyle(tint).lineStyle(.init(lineWidth: 2.5, lineCap: .round))
          }
        }
        RuleMark(x: .value("Even performance", 0)).foregroundStyle(.secondary.opacity(0.55)).lineStyle(.init(lineWidth: 1, dash: [3, 4]))
        RuleMark(x: .value("Expected advantage", forecast.mean)).foregroundStyle(.secondary.opacity(0.65)).lineStyle(.init(lineWidth: 1))
          .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
            Text("Expected").font(.caption2)
          }
        if let selected { RuleMark(x: .value("Selected advantage", selected)).foregroundStyle(.primary) }
      }
      .chartYAxis(.hidden).chartXAxis(.hidden).chartXSelection(value: $selected).frame(height: 112)
      .padding(.horizontal, 8).padding(.top, 8)
      .mask(alignment: .leading) {
        GeometryReader { geometry in
          Rectangle().frame(width: (revealed || reduceMotion) ? geometry.size.width : 0)
        }
      }
      .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.65)) { revealed = true } }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("TrueSkill performance distribution")
      .accessibilityValue("Blue win region below the draw band. Red win region above the draw band. Even performance at zero. Expected Red advantage \(forecast.mean.formatted(.number.precision(.fractionLength(1)))) skill units.")
      if let selected {
        Text("Red performance advantage: \(selected, format: .number.precision(.fractionLength(1))) skill units")
          .font(.caption)
      }
      OutcomeLabels(probabilities: forecast.outcomes).frame(maxWidth: .infinity)
    }.padding().background { GlassPanel() }
  }
}

private struct MarginChart: View {
  let expected: Int
  let distribution: ScoreMarginDistribution
  @State private var selected: Int?

  var body: some View {
    DisclosureGroup("Score-margin distribution") {
      Chart {
        ForEach(distribution.masses.keys.sorted(), id: \.self) { margin in
          BarMark(x: .value("Red minus Blue points", margin),
            y: .value("Probability", distribution.masses[margin, default: 0]))
            .foregroundStyle(margin == 0 ? Color.secondary : margin < 0 ? .blue : .red)
        }
        RuleMark(x: .value("Tie", 0)).lineStyle(.init(dash: [3]))
        RuleMark(x: .value("Expected margin", expected))
          .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
            Text("Expected").font(.caption2)
          }
        if let selected { RuleMark(x: .value("Selected margin", selected)) }
      }
      .chartXSelection(value: $selected).frame(height: 145).padding(.vertical)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Score-margin probability distribution")
      .accessibilityValue("Expected Red minus Blue margin \(expected) points. Central 80 percent range \(distribution.central80.lowerBound) to \(distribution.central80.upperBound) points.")
      if let selected {
        Text("\(selected) points · \(distribution.masses[selected, default: 0], format: .percent.precision(.fractionLength(1)))")
      }
      Text("Central 80% range: \(distribution.central80.lowerBound) to \(distribution.central80.upperBound) points")
      Text("Red minus Blue points · \(distribution.sampleCount) earlier forecast errors")
        .foregroundStyle(.secondary)
    }.font(.subheadline)
  }
}
struct PredictorDirectory: View {
  @Environment(\.dismiss) private var dismiss
  let season: Int?
  let used: Set<Int>
  let choose: (Team) -> Void
  @State private var query = ""
  @State private var teams = [Team]()
  @State private var next: Int? = 1
  @State private var fetching = false
  @State private var resolvedSeason: Int?
  @State private var exact: Team?
  @State private var error: String?
  @State private var retry = 0
  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var number: Int? { Int(term.hasPrefix("#") ? String(term.dropFirst()) : term) }
  private var visible: [Team] {
    if let number { return [exact].compactMap { $0 }.filter { $0.id == number } }
    return teams.filter {
      term.isEmpty || $0.name.localizedStandardContains(term)
        || $0.nameFull?.localizedStandardContains(term) == true
    }
  }
  var body: some View {
    NavigationStack {
      List {
        ForEach(visible) { team in
          Button {
            choose(team)
          } label: {
            VStack(alignment: .leading) {
              Text("#\(String(team.id)) · \(team.name)")
              if let avg = team.averageScore { Text("Average score \(avg)").font(.caption) }
            }
          }.disabled(used.contains(team.id))
        }
        if let error {
          Text(error)
          Button("Retry") { retry += 1 }
        } else if fetching {
          ProgressView("Searching teams")
        } else if number == nil, let page = next {
          Button("Load more teams") { Task { await load(page) } }
        } else if visible.isEmpty {
          Text("No matching teams")
        }
      }.competitionList().navigationTitle("Select team").searchable(
        text: $query, prompt: "Name or team number"
      )
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Close", systemImage: "xmark") { dismiss() }
            .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
        }
      }
      .task(id: "\(query)/\(retry)") {
        exact = nil
        error = nil
        fetching = true
        defer { if !Task.isCancelled { fetching = false } }
        do {
          try await Task.sleep(for: .milliseconds(200))
          if let number {
            let year = try await directorySeason()
            let team = try await CompetitionStore.shared.team(number, season: year)
            try Task.checkCancellation()
            exact = team
          } else {
            if let page = next, teams.isEmpty || retry > 0 { await load(page) }
            while !term.isEmpty, error == nil, let page = next {
              try Task.checkCancellation()
              await load(page)
            }
          }
        } catch FTCError.notFound {
          if !Task.isCancelled { exact = nil }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
      }
    }
  }
  private func directorySeason() async throws -> Int {
    if let year = season ?? resolvedSeason ?? CompetitionStore.shared.currentSeason {
      resolvedSeason = year
      return year
    }
    let year = try await CompetitionStore.shared.events(season: nil).season
    try Task.checkCancellation()
    resolvedSeason = year
    return year
  }

  private func load(_ page: Int) async {
    do {
      let year = try await directorySeason()
      let response = try await CompetitionStore.shared.teamPage(page, season: year)
      try Task.checkCancellation()
      guard next == page else { return }
      var seen = Set(teams.map(\.id))
      teams += response.teams.filter { seen.insert($0.id).inserted }
      next = response.pageCurrent < response.pageTotal ? page + 1 : nil
      error = nil
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
