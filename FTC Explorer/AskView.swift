import SwiftUI

struct AskButton: View {
    @Environment(ScoutAssistant.self) private var assistant
    let context: ScoutContext

    var body: some View {
        Button("Ask about this", systemImage: "sparkles") {
            assistant.open(context)
        }.labelStyle(.iconOnly)
    }
}

struct AskView: View {
    @Environment(ScoutAssistant.self) private var assistant
    @Environment(\.scenePhase) private var phase
    @AppStorage("scoutingTeam") private var myTeam = 0
    @State private var history = false
    @State private var choosingTeam = false
    @State private var position = ScrollPosition()
    @State private var followsLatest = true
    @State private var userScrolling = false
    @FocusState private var typing: Bool

    private var context: ScoutContext { assistant.chat.context }
    private var lastID: UUID? { assistant.pending?.id ?? assistant.chat.turns.last?.id }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if let warning = assistant.historyError { notice(warning) }
                if assistant.chat.turns.isEmpty && assistant.pending == nil && assistant.error == nil {
                    introduction
                }
                ForEach(assistant.chat.turns.filter { $0.id != assistant.pending?.id }) { turn in
                    ScoutExchange(turn: turn)
                }
                if let pending = assistant.pending {
                    ScoutExchange(turn: pending, status: assistant.status)
                } else if let error = assistant.error {
                    VStack(alignment: .leading, spacing: 8) {
                        notice(error)
                        if assistant.canRetry {
                            Button("Retry", systemImage: "arrow.clockwise") {
                                resumeFollowing()
                                assistant.retry()
                            }.buttonStyle(.bordered)
                        }
                    }
                } else if let next = assistant.chat.turns.last?.followUp, assistant.unavailable == nil {
                    suggestion(next)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 14)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollPosition($position)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self, of: isNearBottom) { _, nearBottom in
            if userScrolling { followsLatest = nearBottom }
        }
        .onScrollPhaseChange { _, phase, context in
            if phase == .tracking || phase == .interacting || phase == .decelerating {
                userScrolling = true
            } else if phase == .idle, userScrolling {
                followsLatest = isNearBottom(context.geometry)
                userScrolling = false
            }
        }
        .onAppear {
            assistant.refreshAvailability()
            if lastID != nil { scrollToLatest() }
        }
        .onChange(of: lastID) { scrollToLatest() }
        .onChange(of: assistant.pending?.answer) { scrollToLatest() }
        .onChange(of: assistant.pending?.sources.map(\.id)) { scrollToLatest() }
        .onChange(of: assistant.chat.turns.count) { scrollToLatest() }
        .onChange(of: assistant.error) { scrollToLatest() }
        .overlay(alignment: .bottom) {
            if !followsLatest, lastID != nil {
                Button("Jump to latest", systemImage: "arrow.down") {
                    withAnimation(.easeInOut(duration: 0.22)) { resumeFollowing() }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .padding(.bottom, 5)
            }
        }
        .background(.background)
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .navigationTitle("Ask FTC Explorer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Chat history", systemImage: "clock.arrow.circlepath") { history = true }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("New chat", systemImage: "square.and.pencil") { assistant.open(ScoutContext()) }
            }
        }
        .sheet(isPresented: $history) { ScoutHistoryView() }
        .sheet(isPresented: $choosingTeam) {
            PredictorDirectory(season: context.season, used: []) { team in
                choosingTeam = false
                assistant.draft += assistant.draft.isEmpty ? "#\(team.id)" : " #\(team.id)"
                typing = true
            }
        }
        .onChange(of: phase) {
            if phase == .active { assistant.refreshAvailability() }
        }
    }

    private func notice(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func isNearBottom(_ geometry: ScrollGeometry) -> Bool {
        geometry.contentSize.height - geometry.visibleRect.maxY < 88
    }

    private func scrollToLatest() {
        if followsLatest && !userScrolling { position.scrollTo(edge: .bottom) }
    }

    private func resumeFollowing() {
        userScrolling = false
        followsLatest = true
        scrollToLatest()
    }

    private var introduction: some View {
        VStack(spacing: 18) {
            Image(systemName: "sparkles")
                .font(.largeTitle).foregroundStyle(.indigo)
            Text(assistant.unavailable == nil ? "What do you want to scout?" : "Look up scouting data")
                .font(.title2.bold()).multilineTextAlignment(.center)
            if assistant.unavailable == nil {
                ForEach(prompts, id: \.self) { question in suggestion(question) }
            } else {
                Text("Enter a team number for a performance summary or compare up to four teams separated by spaces.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                suggestion("Which FTC team is best nOPR?")
                if context.match != nil {
                    direct("View this match", tool: context.match?.complete == true ? .matches : .schedule)
                }
                if context.event != nil {
                    direct("Event details", tool: .event)
                    direct("Qualification standings", tool: .standings)
                    if context.match == nil { direct("Match results", tool: .matches) }
                }
                if !context.teams.isEmpty { direct("Team performance", tool: .performance) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
    }

    private var prompts: [String] {
        if let match = context.match {
            return [match.complete ? "Break down this match for me." : "Predict this matchup.",
                    "Who leads this event?", "Which teams won awards here?"]
        }
        if let team = context.teams.first {
            return ["How is Team \(team) performing?", "Show their recent matches.",
                    context.event == nil ? "What is their world ranking?" : "Who would be a good partner for them here?"]
        }
        if context.event != nil {
            return ["Who leads this event?", "Show the latest match results.", "Which awards have been announced?"]
        }
        if let s = CompanionStore.shared.active, myTeam > 0 {
            if s.next(myTeam) != nil { return ["Who should we scout first?", "What if we lose our next match?", "Show me our next partner’s autonomous runs."] }
            return ["Which robot upgrade would help?", "Why did we lose matches we were expected to win?", "Show me saved clips."]
        }
        return [myTeam > 0 ? "How is Team \(myTeam) performing this season?" : "Which FTC team is best nOPR?",
                "Compare Teams 11115 and 16021 this season.", "How should I use OPR when scouting partners?"]
    }

    private func suggestion(_ question: String) -> some View {
        Button {
            typing = false
            resumeFollowing()
            assistant.submit(question, myTeam: myTeam)
        } label: {
            HStack(spacing: 14) {
                Text(question).multilineTextAlignment(.leading).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.right").foregroundStyle(.indigo)
            }
            .padding(14)
            .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 16))
        }.buttonStyle(.plain)
    }

    private func direct(_ label: String, tool: ScoutLookup) -> some View {
        Button(label) {
            resumeFollowing()
            assistant.submit(label, myTeam: myTeam, lookup: .init(tools: [tool], teams: []))
        }.buttonStyle(.bordered)
    }

    private var composer: some View {
        @Bindable var assistant = assistant
        return VStack(spacing: 8) {
            if let reason = assistant.unavailable {
                HStack {
                    Text(reason).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check again") { assistant.refreshAvailability() }.font(.footnote.bold())
                }
            }
            if !context.label.isEmpty {
                Text(context.label).font(.caption.bold()).foregroundStyle(.secondary)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 10) {
                Menu {
                    Button("Choose a team", systemImage: "person.2") { choosingTeam = true }
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Add to question")
                .disabled(assistant.pending != nil)
                TextField("Ask a scouting question", text: $assistant.draft, axis: .vertical)
                    .lineLimit(1...5).padding(.vertical, 10).focused($typing).foregroundStyle(.primary)
                    .disabled(assistant.pending != nil)
                let running = assistant.pending != nil
                let empty = assistant.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button {
                    if running { assistant.stop() } else { send() }
                } label: {
                    Image(systemName: running ? "stop.fill" : "arrow.up")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.indigo.opacity(!running && empty ? 0.35 : 1), in: .circle)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel(running ? "Stop response" : "Send question")
                .disabled(!running && empty)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.indigo)
            .padding(5)
            .background(.regularMaterial, in: .rect(cornerRadius: 26))
            .overlay { RoundedRectangle(cornerRadius: 26).strokeBorder(.quaternary) }
        }
        .frame(maxWidth: 680)
        .padding(.horizontal).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    private func send() {
        typing = false
        resumeFollowing()
        assistant.submit(assistant.draft, myTeam: myTeam)
    }
}

private struct ScoutExchange: View {
    let turn: ScoutTurn
    var status: String?
    @State private var expandedSources = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(turn.question).textSelection(.enabled)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.indigo.opacity(0.12), in: .rect(cornerRadius: 20))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 38)
            if !turn.answer.isEmpty {
                Text(turn.answer).textSelection(.enabled).lineSpacing(3)
            }
            if let status {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if !turn.sources.isEmpty {
                if turn.sources.count == 1 || turn.answer.isEmpty {
                    sourceCards
                } else {
                    DisclosureGroup(isExpanded: $expandedSources) {
                        VStack(spacing: 8) { sourceCards }.padding(.top, 6)
                    } label: {
                        Label("Sources (\(turn.sources.count))", systemImage: "link")
                            .font(.subheadline.weight(.medium))
                    }
                }
            }
        }
        .id(turn.id)
    }

    private var sourceCards: some View {
        ForEach(Array(turn.sources.enumerated()), id: \.element.id) { index, source in
            ScoutSourceCard(source: source, number: index + 1)
        }
    }
}

private struct ScoutSourceCard: View {
    let source: ScoutEvidence
    let number: Int

    var body: some View {
        if let destination = source.destination {
            NavigationLink { detail(destination) } label: { content }.buttonStyle(.plain)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("[\(number)] \(source.kind.rawValue) · \(String(source.season))")
                    .font(.caption.bold()).foregroundStyle(.indigo)
                Spacer()
                if source.destination != nil {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }
            }
            Text(source.title).font(.headline)
            ForEach(source.details.indices, id: \.self) { index in
                Text(source.details[index]).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
    }

    @ViewBuilder
    private func detail(_ route: ScoutEvidence.Destination) -> some View {
        switch route {
        case .clip(let event, let id):
            if let clip = CompanionStore.shared.notebook.clips["\(source.season)/\(event.uppercased())"]?.first(where: { $0.id == id }) {
                ClipPlayer(clip:clip)
            } else { ContentUnavailableView("Clip unavailable", systemImage:"film") }
        case .scenarios(let event):
            if let s = CompanionStore.shared.library["\(source.season)/\(event.uppercased())"] {
                StandingsLab(snapshot:s)
            } else { ContentUnavailableView("Event unavailable",systemImage:"calendar") }
        case .intelligence(let team):
            IntelligenceView(robot:team,season:source.season)
        case .team(let team):
            LinkedTeamView(number: team, season: source.season)
        case .event(let event):
            EventDetailView(event: event, season: source.season)
        case .awards(let event):
            EventDetailView(event: event, season: source.season, awards: true)
        case .match(let event, let match):
            MatchDetailView(event: event, season: source.season, match: match)
        case .selection(let event, let team):
            SelectionWorkspace(event: event, season: source.season, active: true, team: team)
                .navigationTitle(event.code)
        case .prediction(let red, let blue):
            ScoutPredictionDetail(season: source.season, red: red, blue: blue)
        case .rankings(let metric):
            RankingsView(season: source.season, metric: metric)
        }
    }
}

private struct ScoutPredictionDetail: View {
    let season: Int
    let red: [Int]
    let blue: [Int]
    @State private var state = CompetitionLoad<[Team]>()

    var body: some View {
        if let teams = state.value {
            MatchPredictorView(season: season, red: Array(teams.prefix(red.count)), blue: Array(teams.suffix(blue.count)))
        } else {
            LoadStatus(state: state, message: "Loading teams…")
                .task(id: state.retry) {
                    await state.run {
                        var teams = [Team]()
                        for id in red + blue {
                            teams.append(try await CompetitionStore.shared.team(id, season: season))
                        }
                        return teams
                    }
                }
        }
    }
}

private struct ScoutHistoryView: View {
    @Environment(ScoutAssistant.self) private var assistant
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if assistant.conversations.isEmpty {
                    ContentUnavailableView("No saved chats", systemImage: "bubble.left.and.bubble.right")
                }
                ForEach(assistant.conversations) { chat in
                    Button {
                        dismiss()
                        assistant.select(chat)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(chat.turns.first?.question ?? "Chat").font(.headline).lineLimit(2)
                            if let date = chat.turns.last?.date {
                                Text(date.formatted()).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.glassRow(interactive: true)
                }
                .onDelete { offsets in
                    let ids = offsets.map { assistant.conversations[$0].id }
                    for id in ids { assistant.delete(id) }
                }
            }
            .competitionList()
            .navigationTitle("Chat history")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
