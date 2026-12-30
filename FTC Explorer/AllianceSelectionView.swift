import Charts
import SwiftUI

struct AllianceSelectionView: View {
    @State private var season: Int?
    @State private var search = ""
    @State private var events = CompetitionLoad<FTCEventList>()

    var body: some View {
        List {
            if let listing = events.value {
                let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
                let filtered = listing.events.filter { $0.matchesSearch(term) }.sorted {
                    ($0.dateStart ?? "", $0.code) > ($1.dateStart ?? "", $1.code)
                }
                if filtered.isEmpty {
                    ContentUnavailableView("No matching events", systemImage: "calendar")
                        .listRowBackground(Color.clear)
                }
                ForEach(filtered, id: \.code) { event in
                    NavigationLink {
                        EventDetailView(event: event, season: listing.season, selection: true)
                    } label: {
                        EventLabel(event: event)
                    }
                    .glassRow(interactive: true)
                }
            } else {
                LoadStatus(state: events, message: "Loading events…")
            }
        }
        .competitionList()
        .navigationTitle("Alliance Selection")
        .toolbar { SeasonMenu(selection: $season) }
        .searchable(text: $search, prompt: "Event name, location or code")
        .task(id: "\(season ?? 0)/\(events.retry)") {
            await events.run(key: String(season ?? 0)) {
                try await CompetitionStore.shared.events(season: season)
            }
        }
    }
}

struct SelectionWorkspace: View {
    enum Page: String, CaseIterable { case strategy = "Strategy", partners = "Partners", compare = "Compare", simulator = "Simulator" }
    enum TeamSlot: Hashable, Identifiable {
        case anchor, opponent(Int), matchup(Alliance, Int)
        var id: Self { self }
        var title: String {
            switch self {
            case .anchor: "My team"
            case .opponent(let slot): "Opponent team \(slot + 1)"
            case .matchup(let side, let slot): "\(side.rawValue) team \(slot + 1)"
            }
        }
    }

    let event: FTCEvent
    let season: Int
    @State private var snapshot = CompetitionLoad<SelectionSnapshot>()
    @State private var model = CompetitionLoad<AllianceSelection>()
    @State private var page: Page
    @State private var slot: TeamSlot?
    @State private var anchor: Int?
    @State private var comparison: Set<Int> = []
    @State private var comparisonOpponent: [Int?] = [nil, nil]
    @State private var unavailable: Set<Int> = []
    @State private var lineup = AllianceLineup()
    @State private var includePrior = false
    @State private var strategySlots = ""
    @State private var strategySource = CompetitionLoad<StrategyEventData>()
    @State private var strategyObjective = AllianceStrategyView.Objective.likely
    @State private var assumeNoAwards = false
    @State private var assumeUnknownEligible = true
    @State private var declineSensitivity = false
    @State private var eligibilityOverrides: [Int: Bool] = [:]
    @State private var directoryNames: [Int: String] = [:]
    @State private var selectedMode: SelectionTiming.Mode?
    @State private var customCutoff: Date?
    @State private var target: PredictorMatchID?

    let active: Bool
    let offline: EventSnapshot?
    @State private var showingSettings = false
    @State private var resultsFirst: Bool?

    init(event: FTCEvent, season: Int, active: Bool, team: Int? = nil, offline: EventSnapshot? = nil, unavailable: Set<Int> = []) {
        self.offline = offline
        _unavailable = State(initialValue: unavailable)
        self.active = active
        self.event = event
        self.season = season
        _anchor = State(initialValue: team)
        _resultsFirst = State(initialValue: team == nil ? nil : false)
        _page = State(initialValue: AdvancementRules.forSeason(season) == nil ? .partners : .strategy)
    }

    var body: some View {
        List {
            if let data = snapshot.value {
                if let offline {
                    Text("Saved \(offline.updated.formatted()) · Event-only simulation. Eligibility, award outcomes and invitation history are unavailable.").font(.footnote).glassRow()
                }
                Picker("Alliance selection tools", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                if let engine = currentModel(data) {
                    switch page {
                    case .partners:
                        partners(data, engine: engine)
                    case .strategy:
                        let published = mode(data) == .published
                        if published && offline == nil {
                            Picker("Strategy section", selection: Binding(get: { resultsFirst ?? (data.timing.defaultMode == .published) },
                                set: { resultsFirst = $0 })) {
                                Text("Performances").tag(true)
                                Text("Selection Helper").tag(false)
                            }.pickerStyle(.segmented).listRowBackground(Color.clear)
                        }
                        if offline == nil && published && (resultsFirst ?? (data.timing.defaultMode == .published)) {
                            TournamentPerformances(event: event, season: season, name: { title($0, in: data) }) { number in
                                if anchor != number { comparison.removeAll() }
                                anchor = number
                                clearComparisonOpponent(number)
                                resultsFirst = false
                            }.id(data.loadedAt)
                        } else {
                            anchorRow(data, engine: engine)
                            if anchor == nil && offline == nil {
                                let permitCurrent = published || (activeTarget(data) == nil
                                    && customCutoff == nil && data.timing.decisionLimit == data.loadedAt)
                                EventDraftForecastCard(name: { title($0, in: data) }) {
                                    try await CompetitionStore.shared.draftPreview(event: event, season: season,
                                        snapshot: data, analysis: engine, absent: unavailable, permitCurrent: permitCurrent)
                                }
                                .id("\(analysisKey)/\(permitCurrent)/\(unavailable.sorted())")
                            }
                        }
                        if let anchor, !published || !(resultsFirst ?? (data.timing.defaultMode == .published)) {
                            AllianceStrategyView(event: event, season: season, snapshot: data, analysis: engine,
                                team: anchor, absent: unavailable,
                                permitCurrent: mode(data) == .published || (activeTarget(data) == nil
                                    && customCutoff == nil && data.timing.decisionLimit == data.loadedAt),
                                name: { title($0, in: data) }, source: strategySource,
                                objective: $strategyObjective, overrideSlots: $strategySlots,
                                compared: comparison, toggleCompare: { number in
                                    if comparison.remove(number) == nil {
                                        comparison.insert(number)
                                        clearComparisonOpponent(number)
                                    }
                                }, assumeNoAwards: $assumeNoAwards, assumeUnknownEligible: $assumeUnknownEligible,
                                declineSensitivity: $declineSensitivity, eligibilityOverrides: $eligibilityOverrides)
                                .id("\(anchor)/\(data.loadedAt.timeIntervalSinceReferenceDate)/\(engine.cutoff.timeIntervalSinceReferenceDate)")
                        }
                    case .compare:
                        compare(data, engine: engine)
                    case .simulator:
                        simulator(data, engine: engine)
                    }
                } else if let error = model.error {
                    VStack(alignment: .leading) {
                        Text(error)
                        Button("Retry analysis") { model.retry += 1 }
                    }
                    .glassRow()
                } else {
                    ProgressView("Analyzing visible qualifications…").glassRow()
                }
            } else {
                LoadStatus(state: snapshot, message: includePrior ? "Loading event and season history…" : "Loading event data…")
            }
        }
        .competitionList()
        .toolbar {
            if active {
                Button("Prediction settings", systemImage: "slider.horizontal.3") { showingSettings = true }
            }
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                List {
                    EventLabel(event: event).glassRow()
                    if let data = snapshot.value { settings(data) }
                    if offline == nil { Button("Refresh data", systemImage: "arrow.clockwise") {
                        showingSettings = false
                        snapshot.retry += 1
                    } }
                }.competitionList().navigationTitle("Prediction settings")
                    .toolbar { Button("Done") { showingSettings = false } }
            }
        }
        .sheet(item: $slot) { selected in
            if let data = snapshot.value {
                let picked = selectedTeam(selected)
                SelectionTeamPicker(title: selected.title, teams: data.teams.map(resolvedTeam), current: picked,
                    excluded: excludedTeams(for: selected),
                    evidence: currentModel(data)?.evidence ?? [:]) { team in
                    switch selected {
                    case .anchor:
                        if anchor != team { comparison.removeAll() }
                        anchor = team
                        clearComparisonOpponent(team)
                    case .opponent(let index):
                        comparisonOpponent[index] = team
                    case .matchup(let side, let index):
                        lineup.replace(side, slot: index, with: team)
                    }
                    slot = nil
                }
            }
        }
        .task(id: "\(includePrior)/\(snapshot.retry)") {
            await snapshot.run(key: "\(includePrior)/\(snapshot.retry)") {
                if let offline { return offline.savedSelection() }
                return try await CompetitionStore.shared.selectionSnapshot(event: event, season: season, includePrior: includePrior)
            }
        }
        .task(id: snapshot.value?.loadedAt) {
            guard offline == nil, let data = snapshot.value else { return }
            await resolveNames(for: data.teams)
        }
        .onChange(of: analysisKey) {
            // Never retain tournament feeds across snapshot or cutoff changes.
            strategySource = CompetitionLoad<StrategyEventData>()
        }
        .task(id: analysisKey) {
            guard let data = snapshot.value else { return }
            let date = effectiveCutoff(data)
            let excluded = activeTarget(data)
            await model.run(key: analysisKey) {
                try await AllianceSelection.prepare(data.checkpoints, season: season, event: event.code,
                    cutoff: date, target: excluded, snapshotDate: data.loadedAt)
            }
        }
    }

    private var analysisKey: String {
        guard let data = snapshot.value else { return "" }
        return "\(data.loadedAt.timeIntervalSinceReferenceDate)/\(effectiveCutoff(data).timeIntervalSinceReferenceDate)/\(String(describing: activeTarget(data)))/\(model.retry)"
    }

    private func mode(_ data: SelectionSnapshot) -> SelectionTiming.Mode {
        selectedMode ?? data.timing.defaultMode
    }

    private func activeTarget(_ data: SelectionSnapshot) -> PredictorMatchID? {
        mode(data) == .decision ? target : nil
    }

    private func effectiveCutoff(_ data: SelectionSnapshot) -> Date {
        let start = data.targets.first { $0.id == activeTarget(data) }?.start
        return data.timing.cutoff(for: mode(data), decisionTime: customCutoff, matchStart: start)
    }

    private func currentModel(_ data: SelectionSnapshot) -> AllianceSelection? {
        guard let model = model.value, model.cutoff == effectiveCutoff(data), model.target == activeTarget(data),
              model.snapshotDate == data.loadedAt else { return nil }
        return model
    }

    private func selectedTeam(_ slot: TeamSlot) -> Int? {
        switch slot {
        case .anchor: anchor
        case .opponent(let index): comparisonOpponent[index]
        case .matchup(let side, let index): (side == .red ? lineup.red : lineup.blue)[index]
        }
    }

    private func clearComparisonOpponent(_ team: Int?) {
        if let team, let index = comparisonOpponent.firstIndex(of: team) { comparisonOpponent[index] = nil }
    }

    private func excludedTeams(for slot: TeamSlot) -> Set<Int> {
        switch slot {
        case .anchor:
            return []
        case .opponent(let index):
            return comparison.union([anchor, comparisonOpponent[1 - index]].compactMap { $0 })
        case .matchup:
            return Set((lineup.red + lineup.blue).compactMap { $0 })
                .subtracting([selectedTeam(slot)].compactMap { $0 })
        }
    }

    private func resolveNames(for teams: [SelectionTeam]) async {
        let missing = teams.filter { $0.name == nil && directoryNames[$0.id] == nil }
        for batch in stride(from: 0, to: missing.count, by: 4) {
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: Team?.self) { tasks in
                for entry in missing[batch..<min(batch + 4, missing.count)] {
                    tasks.addTask { try? await CompetitionStore.shared.team(entry.id, season: season) }
                }
                for await team in tasks {
                    if let team, !Task.isCancelled { directoryNames[team.id] = team.name }
                }
            }
        }
    }

    private func resolvedTeam(_ team: SelectionTeam) -> SelectionTeam {
        .init(id: team.id, name: team.name ?? directoryNames[team.id])
    }

    private func title(_ number: Int?, in data: SelectionSnapshot) -> String {
        guard let number else { return "Choose team" }
        return data.teams.first { $0.id == number }.map(resolvedTeam)?.title ?? "Team \(number)"
    }

    private func settings(_ data: SelectionSnapshot) -> some View {
        DisclosureGroup {
            Toggle("Include earlier events this season", isOn: $includePrior).disabled(offline != nil)
            Picker("Data scope", selection: Binding(
                get: { mode(data) },
                set: { selectedMode = $0 }
            )) {
                ForEach(SelectionTiming.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if mode(data) == .decision {
                Toggle("Set decision time", isOn: Binding(
                    get: { customCutoff != nil },
                    set: { customCutoff = $0 ? data.timing.decisionLimit.addingTimeInterval(-60) : nil }
                ))
                if customCutoff != nil {
                    DatePicker("Decision time", selection: Binding(
                        get: { min(customCutoff ?? data.timing.decisionLimit, data.timing.decisionLimit) },
                        set: { customCutoff = $0 }
                    ), in: ...data.timing.decisionLimit, displayedComponents: [.date, .hourAndMinute])
                }
                if !data.targets.isEmpty {
                    Picker("Exclude qualification match", selection: $target) {
                        Text("Hypothetical").tag(PredictorMatchID?.none)
                        ForEach(data.targets) { match in Text(match.label).tag(Optional(match.id)) }
                    }
                }
                Text("Uses results the app had received before the decision or selected match. For a historical selection, enter the actual decision time.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Reviews qualification results published by FIRST at the time of this snapshot.")
                    .foregroundStyle(.secondary)
            }
            if let engine = currentModel(data) {
                Text("\(engine.matches) usable qualification matches · \(engine.events.count) events · \(engine.breakdownMatches) with both score breakdowns")
                if data.exclusions > 0 {
                    Text("\(data.exclusions) incomplete, conflicting, or invalid qualification records omitted from the fetched feeds.")
                }
            }
            ForEach(data.issues, id: \.self) { Text($0) }
            Text("Teams come from published schedules, results, and standings. Confirm draft eligibility at the event.")
                .foregroundStyle(.secondary)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Prediction data").font(.headline)
                Text(mode(data).rawValue + " · " + effectiveCutoff(data).formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .glassRow(interactive: true)
    }

    private func anchorRow(_ data: SelectionSnapshot, engine: AllianceSelection) -> some View {
        Button {
            slot = .anchor
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent("My team", value: title(anchor, in: data))
                if let anchor, page != .strategy {
                    SelectionEvidence(evidence: engine.evidence[anchor])
                }
            }
            .contentShape(Rectangle())
        }
        .glassRow(interactive: true)
    }

    @ViewBuilder
    private func partners(_ data: SelectionSnapshot, engine: AllianceSelection) -> some View {
        if data.teams.isEmpty {
            ContentUnavailableView("No teams published", systemImage: "person.2",
                description: Text("Refresh after FIRST publishes the event schedule or standings."))
                .listRowBackground(Color.clear)
        } else {
            anchorRow(data, engine: engine)
            if let anchor {
                let ranking = engine.ranking(anchor: anchor, candidates: data.teams.map(\.id).filter { !unavailable.contains($0) })
                Section("Partner rankings") {
                    if ranking.first?.score != nil {
                        Text("Scoring and compatibility estimates. Open Strategy for draft availability and advancement.")
                            .font(.footnote).foregroundStyle(.secondary).glassRow()
                    }
                    if ranking.isEmpty { Text("No available candidates.").glassRow() }
                    if engine.matches == 0 {
                        if mode(data) == .decision {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("The app has no qualification results recorded before this cutoff.")
                                Button("Review published results") { selectedMode = .published }
                                    .buttonStyle(.glass)
                            }
                            .glassRow()
                        } else {
                            Text("No usable published qualification results are available in this snapshot.").glassRow()
                        }
                    }
                    ForEach(ranking) { item in
                        DisclosureGroup {
                            SelectionRecommendationDetails(item: item, evidence: engine.evidence[item.id], ratings: engine.ratings, season: season)
                            Button(comparison.contains(item.id) ? "Remove from comparison" : "Add to comparison") {
                                if comparison.remove(item.id) == nil {
                                    comparison.insert(item.id)
                                    clearComparisonOpponent(item.id)
                                }
                            }
                            .buttonStyle(.glass)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                LabeledContent(title(item.id, in: data), value: item.score.map { "\($0.formatted(.number.precision(.fractionLength(0)))) / 100" } ?? "Unrated")
                                Text("Projected score \(selectionPoints(item.expected)) · \(compatibilitySummary(item))")
                                    .font(.caption).foregroundStyle(.secondary)
                                SelectionEvidence(evidence: engine.evidence[item.id])
                            }
                        }
                        .glassRow(interactive: true)
                        .swipeActions {
                            Button("Unavailable", systemImage: "person.crop.circle.badge.minus") {
                                unavailable.insert(item.id)
                                comparison.remove(item.id)
                            }.tint(.orange)
                        }
                    }
                }
                DisclosureGroup("How rankings work") {
                    Text("Projected points contribute 45% of the index, autonomous and TeleOp category coverage contribute 22.5% each, and scoring predictability contributes 10% when earlier forecasts support it. Missing evidence leaves its share neutral. Fewer than eight matches for either team pull the index toward 50.")
                    Text("The index is a decision aid. Close recommendation values and small projected point differences can reflect match variability. Pair adjustments use repeated results with different opponents and teammates.")
                    Text("OPR, DPR and observed score variation provide context. DPR describes opponent scoring associated with lineups and cannot isolate defense.")
                }
                .glassRow()
                if !unavailable.isEmpty {
                    DisclosureGroup("Unavailable partners (\(unavailable.count))") {
                        ForEach(unavailable.sorted(), id: \.self) { team in
                            Button("Restore \(title(team, in: data))") { unavailable.remove(team) }
                        }
                    }
                    .glassRow()
                }
            }
        }
    }

    @ViewBuilder
    private func compare(_ data: SelectionSnapshot, engine: AllianceSelection) -> some View {
        anchorRow(data, engine: engine)
        if let anchor, !comparison.isEmpty {
            let items = engine.ranking(anchor: anchor, candidates: Array(comparison))
            Section("Common opponent") {
                teamButton(.opponent(0), data: data)
                teamButton(.opponent(1), data: data)
            }
            let opponent = comparisonOpponent.compactMap { $0 }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        let forecast = opponent.count == 2
                            ? engine.matchup(red: [anchor, item.id], blue: opponent) : nil
                        let phases = forecast?.scores.components.filter {
                            $0.name == "Autonomous total" || $0.name == "TeleOp total"
                        }.map { ($0.name, $0.red) } ?? engine.neutralPhases([anchor, item.id])
                        VStack(alignment: .leading, spacing: 12) {
                            Text(title(item.id, in: data)).font(.headline)
                            if item.expected != nil || forecast != nil {
                                Text(forecast == nil ? "Neutral-opponent projection" : "Against selected opponent")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            LabeledContent("Recommendation", value: item.score?.formatted(.number.precision(.fractionLength(0))) ?? "Unrated")
                            LabeledContent("Projected points", value: selectionPoints(forecast?.scores.red ?? item.expected))
                            ForEach(phases, id: \.0) { phase in
                                LabeledContent(phase.0, value: selectionPoints(phase.1))
                            }
                            LabeledContent("Win chance vs. opponent",
                                value: forecast?.probabilities.map { "\($0.percentages[2])%" } ?? "Unavailable")
                            LabeledContent("80% score range", value: forecast?.redScores.map { selectionRange($0.central80) }
                                ?? item.expected.flatMap { engine.neutralRange($0).map(selectionRange) } ?? "Unavailable")
                            SelectionEvidence(evidence: engine.evidence[item.id])
                            SelectionRecommendationDetails(item: item, evidence: engine.evidence[item.id], ratings: engine.ratings, season: season)
                        }
                        .font(.subheadline)
                        .padding(16)
                        .frame(width: 278, alignment: .leading)
                        .glassEffect(.regular, in: .rect(cornerRadius: 20))
                    }
                }
                .padding(.vertical, 8)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            Text("Projected points use neutral opponent effects when a valid matchup estimate is unavailable. Overlapping ranges make small score differences hard to distinguish. A range requires recorded pre-match prediction errors.")
                .font(.footnote).foregroundStyle(.secondary).glassRow()
        } else {
            Text("Open candidates in Partner Rankings and add them to compare.")
                .glassRow()
        }
    }

    @ViewBuilder
    private func simulator(_ data: SelectionSnapshot, engine: AllianceSelection) -> some View {
        Picker("Alliance size", selection: Binding(get: { lineup.count }, set: { lineup.resize($0) })) {
            Text("2v2").tag(2)
            Text("1v1 Experimental").tag(1)
        }.pickerStyle(.segmented).glassRow()
        if lineup.count == 1 {
            Text("Experimental 1v1 extrapolates from 2v2 qualification matches. Score ranges and distributions require actual matches at the chosen alliance size.")
                .font(.footnote).glassRow()
        }
        ForEach(Alliance.allCases, id: \.self) { side in
            Section("\(side.rawValue) alliance") {
                ForEach(0..<lineup.count, id: \.self) { index in
                    teamButton(.matchup(side, index), data: data)
                }
            }
        }
        if let sides = lineup.matchup {
            if let forecast = engine.matchup(red: sides.red, blue: sides.blue) {
                SelectionMatchupView(forecast: forecast)
            } else {
                Text("Forecast unavailable. The model needs at least eight usable games and three appearances with at least two distinct partners for each selected team.")
                    .glassRow()
            }
        } else {
            Text("Choose a different team for each open slot to simulate the matchup.").glassRow()
        }
    }

    private func teamButton(_ selected: TeamSlot, data: SelectionSnapshot) -> some View {
        Button {
            slot = selected
        } label: {
            LabeledContent(selected.title, value: title(selectedTeam(selected), in: data))
                .contentShape(Rectangle())
        }
        .glassRow(interactive: true)
    }

    private func compatibilitySummary(_ item: AllianceSelection.Recommendation) -> String {
        let categories = (item.auto?.filled.count ?? 0) + (item.teleop?.filled.count ?? 0)
        if categories > 0 { return "\(categories) complementary categories" }
        return item.auto == nil && item.teleop == nil ? "Coverage unavailable" : "See category coverage"
    }
}

private struct SelectionTeamPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    let title: String
    let teams: [SelectionTeam]
    let current: Int?
    let excluded: Set<Int>
    let evidence: [Int: AllianceSelection.Evidence]
    let select: (Int?) -> Void

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = teams.filter { !excluded.contains($0.id) && (query.isEmpty || $0.title.localizedStandardContains(query)) }
        NavigationStack {
            List {
                if current != nil && query.isEmpty {
                    Button("Clear team") { select(nil) }.glassRow()
                }
                ForEach(matches) { team in
                    Button {
                        select(team.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            if team.id == current { Label(team.title, systemImage: "checkmark") }
                            else { Text(team.title) }
                            SelectionEvidence(evidence: evidence[team.id])
                        }
                        .contentShape(Rectangle())
                    }
                    .glassRow(interactive: true)
                }
                if matches.isEmpty {
                    Text(query.isEmpty ? "No teams available." : "No matching teams.").glassRow()
                }
            }
            .competitionList()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Team name or number")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct SelectionEvidence: View {
    let evidence: AllianceSelection.Evidence?

    var body: some View {
        Text("\(evidence?.matches ?? 0) matches · \(evidence?.events.count ?? 0) events · \(evidence?.breakdowns ?? 0) breakdowns")
            .font(.caption).foregroundStyle(.secondary)
    }
}

private struct SelectionRecommendationDetails: View {
    let item: AllianceSelection.Recommendation
    let evidence: AllianceSelection.Evidence?
    let ratings: EventRatingSamples
    let season: Int

    var body: some View {
        LabeledContent("Scoring index · 45%", value: index(item.strength))
        coverage("Autonomous coverage · 22.5%", item.auto)
        coverage("TeleOp coverage · 22.5%", item.teleop)
        LabeledContent("Scoring predictability · 10%", value: index(item.consistency))
        if item.score != nil {
            LabeledContent("Experience weight", value: item.confidence.formatted(.percent.precision(.fractionLength(0))))
        }
        LabeledContent("Matches together", value: String(item.sharedMatches))
        LabeledContent("Modeled scoring pair adjustment", value: item.pairAdjustment.map {
            "\($0.formatted(.number.precision(.fractionLength(1)))) pt"
        } ?? "Unavailable")
        DisclosureGroup("Observed scores and event ratings") {
            LabeledContent("Average alliance score", value: measured(evidence?.average))
            LabeledContent("Alliance score deviation", value: measured(evidence?.deviation))
            LabeledContent("OPR", value: rating(.opr))
            LabeledContent("DPR", value: rating(.dpr))
            ForEach(EventRatings.componentFields(season: season), id: \.key) { field in
                LabeledContent(field.label + " OPR", value: rating(.component(field.key)))
            }
        }
    }

    private func measured(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(1))) ?? "Unavailable"
    }

    private func rating(_ metric: RatingMetric) -> String {
        guard case .points(let points) = ratings[metric]?[item.id]?.outcome else { return "Unavailable" }
        return points.formatted(.number.precision(.fractionLength(1)))
    }

    private func index(_ value: Double?) -> String {
        value.map { ($0 * 100).formatted(.number.precision(.fractionLength(0))) + " / 100" } ?? "Unavailable"
    }

    @ViewBuilder
    private func coverage(_ title: String, _ evidence: AllianceSelection.Coverage?) -> some View {
        LabeledContent(title, value: index(evidence?.rating))
        if let evidence {
            if !evidence.filled.isEmpty {
                Text("Complementary in " + evidence.filled.joined(separator: ", ")).font(.caption)
            }
            if !evidence.overlap.isEmpty {
                Text("Shared strengths in " + evidence.overlap.joined(separator: ", ")).font(.caption)
            }
        }
    }
}

private struct SelectionMatchupView: View {
    let forecast: AllianceSelection.Matchup

    var body: some View {
        Section("Matchup forecast") {
            LabeledContent("Red score", value: String(forecast.scores.red)).glassRow()
            LabeledContent("Blue score", value: String(forecast.scores.blue)).glassRow()
            LabeledContent("Expected red minus blue", value: forecast.scores.margin.formatted()).glassRow()
            if let chance = forecast.probabilities?.percentages {
                LabeledContent("TrueSkill outcomes", value: "Red \(chance[2])% · Draw \(chance[1])% · Blue \(chance[0])%")
                    .glassRow()
            } else {
                Text("Outcome probabilities unavailable.").glassRow()
            }
            if let margin = forecast.margin {
                LabeledContent("80% score difference range", value: selectionRange(margin.central80)).glassRow()
                DisclosureGroup("Score distributions") {
                    distribution("Red minus blue", margin)
                    if let red = forecast.redScores { distribution("Red points", red) }
                    if let blue = forecast.blueScores { distribution("Blue points", blue) }
                    Text("These distributions use \(margin.sampleCount) recorded pre-match forecasts. TrueSkill probabilities come from a separate outcome model.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .glassRow(interactive: true)
            } else {
                Text("80% ranges and distributions are unavailable for this matchup.").glassRow()
            }
            DisclosureGroup("Scoring breakdown estimates") {
                Text(forecast.scores.method.rawValue).font(.caption).foregroundStyle(.secondary)
                if !forecast.scores.components.contains(where: { !$0.name.contains("Unallocated") && ($0.red != nil || $0.blue != nil) && $0.name != "Awarded foul points" }) {
                    Text("Autonomous and TeleOp breakdowns are unavailable.").font(.caption)
                }
                ForEach(forecast.scores.components, id: \.name) { field in
                    LabeledContent(field.name,
                        value: "Red \(selectionPoints(field.red)) · Blue \(selectionPoints(field.blue))")
                        .padding(.leading, field.nested ? 12 : 0)
                }
            }
            .glassRow(interactive: true)
        }
    }

    private func distribution(_ title: String, _ distribution: ScoreMarginDistribution) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(title, value: selectionRange(distribution.central80) + " central 80%")
            Chart(distribution.masses.keys.sorted(), id: \.self) { points in
                BarMark(x: .value("Points", points), y: .value("Probability", distribution.masses[points, default: 0]))
            }
            .chartYAxis { AxisMarks(format: FloatingPointFormatStyle<Double>.Percent()) }
            .frame(height: 115)
            .accessibilityLabel(title + " distribution")
        }
        .padding(.vertical, 5)
    }
}

private func selectionPoints(_ value: Int?) -> String { value.map(String.init) ?? "Unavailable" }

private func selectionRange(_ range: ClosedRange<Int>) -> String { "\(range.lowerBound) to \(range.upperBound)" }


private struct EventDraftForecastCard: View {
    let name: (Int) -> String
    let load: () async throws -> CompetitionStore.DraftPreview
    @State private var state = CompetitionLoad<CompetitionStore.DraftPreview>()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Most likely alliance selection", systemImage: "person.2.badge.plus")
                .font(.headline)
            switch state.value {
            case .forecast(let forecast):
                let stage = forecast.finalRanks ? "Final standings" : "Qualifications so far"
                Text(forecast.replayThrough == nil ? "Trained model · \(stage)" : "Historical replay · \(stage)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let through = forecast.replayThrough {
                    Text("Training data through \(through)").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(forecast.lineups, id: \.number) { lineup in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Alliance \(lineup.number)").font(.subheadline.bold())
                        Text("Captain · \(name(lineup.lead))").font(.subheadline)
                        if let partner = lineup.partner {
                            Text("Partner · \(name(partner))").font(.subheadline)
                        }
                    }
                }
                Text("This full draft appeared in \(forecast.frequency) of \(forecast.trials) model simulations. The forecast assumes invitations are accepted.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .unavailable(let message):
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            case nil:
                if let error = state.error {
                    Text(error).font(.subheadline).foregroundStyle(.secondary)
                    Button("Retry forecast") { state.retry += 1 }
                } else {
                    ProgressView("Forecasting the draft…")
                }
            }
        }
        .glassRow()
        .task(id: state.retry) {
            await state.run { try await load() }
        }
    }
}
