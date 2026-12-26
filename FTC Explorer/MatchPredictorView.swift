import Charts
import SwiftUI

struct MatchPredictorView: View {
  @State private var size = 2
  @State private var teams: [Team?] = Array(repeating: nil, count: 4)
  @State private var slot: Int?
  @State private var season: Int?
  @State private var load = CompetitionLoad<MatchPrediction>()
  @State private var displayedKey = ""
  private var active: [Int] { size == 1 ? [0, 2] : [0, 1, 2, 3] }
  private var ready: Bool { active.allSatisfy { teams[$0] != nil } }
  private var key: String { "\(season ?? 0)/\(active.map { teams[$0]?.id ?? 0 })/\(load.retry)" }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 16) {
          Picker("Alliance size", selection: $size) {
            Text("1v1").tag(1)
            Text("2v2").tag(2)
          }.pickerStyle(.segmented)
          HStack(alignment: .top, spacing: 12) {
            alliance("Red", 0, .red)
            alliance("Blue", 2, .blue)
          }.padding().background { GlassPanel() }
          if !ready {
            Text("Choose \(size == 1 ? "one team" : "two teams") per alliance to compare.")
              .foregroundStyle(.secondary)
          } else if displayedKey == key, let p = load.value {
            result(p)
          } else if displayedKey == key, let error = load.error {
            Text(error)
            Button("Retry") { load.retry += 1 }
          } else {
            ProgressView("Loading match history")
          }
        }.padding()
      }.background { ExplorerBackdrop() }
        .navigationTitle("Match Predictor")
        .toolbar { SeasonMenu(selection: $season) }
        .task {
          if CompetitionStore.shared.currentSeason == nil {
            _ = try? await CompetitionStore.shared.events(season: nil)
          }
        }
        .onChange(of: season) { teams = Array(repeating: nil, count: 4) }
        .task(id: key) {
          let request = key
          guard ready else { return }
          let red = Array(teams[0..<size]).compactMap { $0?.id }
          let blue = Array(teams[2..<2 + size]).compactMap { $0?.id }
          await load.run(key: request) {
            try await CompetitionStore.shared.prediction(red: red, blue: blue, season: season)
          }
          if !Task.isCancelled { displayedKey = request }
        }
        .sheet(isPresented: Binding(get: { slot != nil }, set: { if !$0 { slot = nil } })) {
          if let index = slot {
            PredictorDirectory(
              season: season, used: Set(active.filter { $0 != index }.compactMap { teams[$0]?.id })
            ) { team in
              for other in teams.indices where other != index && teams[other]?.id == team.id {
                teams[other] = nil
              }
              teams[index] = team
              slot = nil
            }
          }
        }
    }
  }
  private func alliance(_ name: String, _ offset: Int, _ color: Color) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(name, systemImage: "circle.fill").font(.headline).foregroundStyle(color)
      ForEach(0..<size, id: \.self) { i in
        Button {
          slot = offset + i
        } label: {
          VStack(alignment: .leading) {
            Text(teams[offset + i].map { "#\($0.id)" } ?? "Select team").bold()
            if let team = teams[offset + i] { Text(team.name).font(.caption).lineLimit(2) }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }.buttonStyle(.bordered).tint(color)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  @ViewBuilder private func result(_ p: MatchPrediction) -> some View {
    let minimum = active.map { p.experience[teams[$0]?.id ?? 0, default: 0] }.min() ?? 0
    if minimum > 0 {
      ProbabilityCard(forecast: p.forecast, players: size * 2)
      if let scores = p.scores {
        if size == 1 {
          DisclosureGroup("Experimental 1v1 scores") { scoreCard(scores) }.padding().background {
            GlassPanel()
          }
          Text("Estimated from 2v2 history. Individual score accuracy is unverified.").font(
            .footnote)
        } else {
          scoreCard(scores).padding().background { GlassPanel() }
          MarginChart(expected: scores.red - scores.blue, errors: p.marginErrors)
        }
      }
    } else {
      Text("Insufficient match history for one or more selected teams.").font(.headline)
    }
    VStack(alignment: .leading, spacing: 6) {
      Text(minimum < 5 ? "Limited team experience" : "Model coverage").font(.headline)
      Text("Experimental forecast · classic TrueSkill").font(.caption)
      Text("The validation sample is too small to establish calibration.").font(.caption)
      Text(
        "\(String(p.season)) · \(p.loaded) of \(p.events) past events loaded · \(p.matches) eligible matches"
      )
      ForEach(active, id: \.self) { i in
        if let team = teams[i] {
          Text("#\(team.id) · \(p.experience[team.id,default:0]) appearances")
        }
      }
      if p.excluded > 0 { Text("\(p.excluded) completed matches excluded") }
      if p.loaded < p.events || p.missingDetails > 0 {
        Button("Retry incomplete coverage") { load.retry += 1 }
      }
    }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding().background {
      GlassPanel()
    }
  }
  private func scoreCard(_ scores: PredictorScores) -> some View {
    VStack(spacing: 10) {
      Text("Estimated final score").font(.headline)
      Text("Red \(scores.red)  –  \(scores.blue) Blue").font(.title2.bold())
      Text("Expected Red − Blue margin: \(scores.red-scores.blue) points").font(.subheadline)
      DisclosureGroup("Estimated scoring breakdown") {
        Grid(alignment: .leading) {
          GridRow {
            Text("Category")
            Text("Red")
            Text("Blue")
          }.bold()
          ForEach(scores.components.indices, id: \.self) { i in
            let row = scores.components[i]
            GridRow {
              Text(row.name)
                .fontWeight(row.name.hasSuffix(" total") ? .bold : .regular)
                .padding(
                  .leading,
                  row.name.hasPrefix("Autonomous") || row.name.hasPrefix("TeleOp")
                    ? (row.name.hasSuffix(" total") ? 0 : 8) : 0)
              Text("\(row.red)")
              Text("\(row.blue)")
            }
          }
          GridRow {
            Text("Alliance total")
            Text("\(scores.red)")
            Text("\(scores.blue)")
          }.bold()
        }.font(.caption).padding(.top, 8)
      }
    }
  }
}

private struct ProbabilityCard: View {
  let forecast: SkillForecast
  let players: Int
  @State private var selected: Double?
  var body: some View {
    let percentages = forecast.percentages
    let fav = forecast.probabilities.firstIndex(of: forecast.probabilities.max()!)!
    VStack(spacing: 8) {
      Text("Win probability").font(.headline)
      Text("\(percentages[fav])%").font(.system(.largeTitle, design: .rounded, weight: .bold))
      Text(
        percentages[0] == percentages[2] && fav != 1
          ? "Even matchup" : ["Blue alliance favored", "Draw favored", "Red alliance favored"][fav])
      Chart {
        ForEach(0..<3, id: \.self) { i in
          let limit = abs(forecast.mean) + 4 * forecast.deviation
          let bounds = [-limit, -forecast.margin, forecast.margin, limit]
          ForEach(0...40, id: \.self) { j in
            let x = bounds[i] + (bounds[i + 1] - bounds[i]) * Double(j) / 40
            AreaMark(
              x: .value("Red performance advantage", x),
              y: .value(
                "Density",
                SkillForecast.density((x - forecast.mean) / forecast.deviation) / forecast.deviation
              ), series: .value("Outcome", i), stacking: .unstacked
            )
            .foregroundStyle([Color.blue, Color.secondary, Color.red][i].opacity(0.55))
          }
        }
        RuleMark(x: .value("Even performance", 0)).lineStyle(.init(lineWidth: 1, dash: [3]))
          .annotation(position: .top) { Text("Even").font(.caption2) }
        if let selected { RuleMark(x: .value("Selected advantage", selected)) }
      }.chartYAxis(.hidden).chartXAxis(.hidden).chartXSelection(value: $selected).frame(height: 120)
        .padding(.top)
      if let selected {
        Text(
          "Performance advantage: \(selected,format:.number.precision(.fractionLength(1))) skill units"
        ).font(.caption)
      }
      HStack {
        Text("Blue \(percentages[0])%")
        Spacer()
        Text("Draw \(percentages[1])%")
        Spacer()
        Text("Red \(percentages[2])%")
      }.font(.subheadline.bold())
      let skillSD = sqrt(
        max(
          0, forecast.deviation * forecast.deviation - Double(players) * pow(PredictorSkill.beta, 2)
        ))
      let crossesZero = abs(forecast.mean) <= 1.645 * skillSD
      Text(
        crossesZero
          ? "Skill uncertainty leaves either alliance ahead."
          : "The 90% skill interval favors the leading alliance."
      )
      .font(.caption).foregroundStyle(.secondary)
    }.padding().background { GlassPanel() }
  }
}

private struct PredictorDirectory: View {
  let season: Int?
  let used: Set<Int>
  let choose: (Team) -> Void
  @State private var query = ""
  @State private var teams = [Team]()
  @State private var next: Int? = 1
  @State private var fetching = false
  @State private var exact: Team?
  @State private var error: String?
  @State private var retry = 0
  private var number: Int? { Int(query.trimmingCharacters(in: .whitespaces)) }
  private var visible: [Team] {
    if let number { return [exact].compactMap { $0 }.filter { $0.id == number } }
    return teams.filter {
      query.isEmpty || $0.name.localizedStandardContains(query)
        || $0.nameFull?.localizedStandardContains(query) == true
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
              Text("#\(team.id) · \(team.name)")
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
      .task(id: "\(query)/\(retry)") {
        exact = nil
        error = nil
        fetching = true
        defer { if !Task.isCancelled { fetching = false } }
        do {
          try await Task.sleep(for: .milliseconds(200))
          if let number {
            let year: Int
            if let resolved = season ?? CompetitionStore.shared.currentSeason {
              year = resolved
            } else {
              year = try await CompetitionStore.shared.events(season: nil).season
            }
            let team = try await CompetitionStore.shared.team(number, season: year)
            try Task.checkCancellation()
            exact = team
          } else {
            if let page = next, teams.isEmpty || retry > 0 { await load(page) }
            while !query.isEmpty, visible.isEmpty, error == nil, let page = next {
              try Task.checkCancellation()
              await load(page)
            }
          }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
      }
    }
  }
  private func load(_ page: Int) async {
    do {
      let response = try await CompetitionStore.shared.teamPage(page, season: season)
      try Task.checkCancellation()
      guard next == page else { return }
      var seen = Set(teams.map(\.id))
      teams += response.teams.filter { seen.insert($0.id).inserted }
      next = page < response.pageTotal ? page + 1 : nil
      error = nil
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}

private struct MarginChart: View {
  let expected: Int
  let errors: [Double]
  @State private var selected: Double?
  var body: some View {
    DisclosureGroup("Score margin distribution") {
      if errors.count >= 12 {
        let samples = errors.map { Int($0) + expected }
        let width = max(1, Int(ceil(Double(samples.max()! - samples.min()! + 1) / 12)))
        let bins = Dictionary(grouping: samples) { Int(floor(Double($0) / Double(width))) * width }
        Chart {
          ForEach(bins.keys.sorted(), id: \.self) { start in
            BarMark(
              xStart: .value("From", start), xEnd: .value("To", start + width),
              y: .value("Matches", bins[start]!.count)
            )
            .foregroundStyle(start < 0 ? Color.blue : Color.red)
          }
          RuleMark(x: .value("Tie", 0)).lineStyle(.init(dash: [3]))
          RuleMark(x: .value("Expected margin", expected)).annotation(position: .top) {
            Text("Expected").font(.caption2)
          }
        }.chartXSelection(value: $selected).frame(height: 125).padding(.vertical)
        if let selected {
          let start = Int(floor(selected / Double(width))) * width
          Text(
            "\(start) to \(start+width-1) points · \(bins[start]?.count ?? 0) historical residuals")
        }
        Text("Red minus Blue points · \(errors.count) earlier forecast errors").font(.caption)
      } else {
        Text("Insufficient earlier forecast errors for a score range (\(errors.count) of 12).")
          .font(.subheadline)
      }
    }.padding().background { GlassPanel() }
  }
}
