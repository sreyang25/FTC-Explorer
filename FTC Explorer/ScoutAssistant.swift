import Foundation
import Observation

enum ExplorerTab { case home, explore, compete, ask, team }

@MainActor @Observable
final class ScoutAssistant {
    struct Model {
        var availability: () -> String? = { ScoutModel.unavailable }
        var plan: (String, ScoutConversation, Int) async throws -> ScoutRequest = ScoutModel.request
        var explain: (ScoutTurn, ScoutConversation, (String) -> Void) async throws -> (String, String?) = ScoutModel.explain
    }

    nonisolated struct Limits {
        var planning: Duration = .seconds(8)
        var lookup: Duration = .seconds(20)
        var summary: Duration = .seconds(8)
    }

    private enum Route {
        case model
        case lookup(ScoutRequest)
        case worldLeader(ScoutTools.WorldLeader)
    }

    private struct Submission {
        let turn: ScoutTurn
        let myTeam: Int
        let route: Route
        let conversation: ScoutConversation
    }

    private struct ActiveRequest {
        let id = UUID()
        let submission: Submission
        var turn: ScoutTurn
        var status: String
        var resolvedContext: ScoutContext?
    }

    var tab = ExplorerTab.home
    var companionAnswer: ((String, ScoutContext) -> ScoutTurn?)?
    var draft = ""
    private(set) var chat = ScoutConversation()
    private(set) var conversations: [ScoutConversation] = []
    var pending: ScoutTurn? { active?.turn }
    var status: String? { active?.status }
    var canRetry: Bool { active == nil && retrySubmission != nil }
    private(set) var unavailable: String?
    private(set) var error: String?
    private(set) var historyError: String?

    private let history: ScoutHistory
    private let model: Model
    private let limits: Limits
    private var active: ActiveRequest?
    private var retrySubmission: Submission?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    private var historyLoaded = false

    init(history: ScoutHistory = ScoutHistory(), model: Model? = nil, limits: Limits = Limits()) {
        let model = model ?? Model()
        self.history = history
        self.model = model
        self.limits = limits
        unavailable = model.availability()
        do {
            conversations = try history.load()
            historyLoaded = true
        } catch {
            historyError = "Saved chats couldn’t be opened. New conversations are available for this session."
        }
    }

    func refreshAvailability() {
        unavailable = model.availability()
    }

    func open(_ context: ScoutContext) {
        select(ScoutConversation(context: context))
        tab = .ask
    }

    func select(_ conversation: ScoutConversation) {
        stop()
        error = nil
        draft = ""
        chat = conversation
    }

    func delete(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        if id == chat.id { select(ScoutConversation()) }
        persist()
    }

    private func persist() {
        guard historyLoaded else { return }
        do {
            try history.save(conversations)
            historyError = nil
        } catch {
            historyError = "Couldn’t save changes to chat history on this device."
        }
    }

    func stop() {
        if let question = pending?.question { draft = question }
        clearActive()
        retrySubmission = nil
    }

    private func clearActive() {
        active = nil
        task?.cancel()
        task = nil
        deadline?.cancel()
        deadline = nil
    }

    private func directLookup(_ text: String) -> ScoutRequest? {
        let ids = text.split { $0.isWhitespace || $0 == "," }.map(String.init)
        guard (1...4).contains(ids.count), ids.allSatisfy({ id in
            let digits = id.hasPrefix("#") ? id.dropFirst() : id[...]
            return digits.allSatisfy(\.isNumber) && (1...99999).contains(Int(digits) ?? 0)
        }) else { return nil }
        return ScoutRequest(tools: [.performance], teams: ids)
    }

    func submit(_ text: String, myTeam: Int, lookup: ScoutRequest? = nil) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, pending == nil else { return }
        guard question.count <= 800 else {
            retrySubmission = nil
            error = "Please shorten your question to 800 characters."
            return
        }
        if lookup == nil, let answer = companionAnswer?(question, chat.context) {
            draft = ""
            retrySubmission = nil
            error = nil
            chat.turns.append(answer)
            conversations.removeAll { $0.id == chat.id }
            conversations.insert(chat, at: 0)
            persist()
            return
        }
        let route: Route
        if let lookup {
            route = .lookup(lookup)
        } else if let leader = ScoutTools.WorldLeader(question) {
            route = .worldLeader(leader)
        } else if let direct = directLookup(question) {
            route = .lookup(direct)
        } else if unavailable == nil {
            route = .model
        } else {
            retrySubmission = nil
            error = "Chat is unavailable. Try a worldwide nOPR question or enter up to four team numbers."
            return
        }
        start(Submission(turn: ScoutTurn(question: question), myTeam: myTeam, route: route, conversation: chat))
    }

    func retry() {
        guard active == nil, let submission = retrySubmission else { return }
        start(submission)
    }

    private func start(_ submission: Submission) {
        retrySubmission = nil
        error = nil
        draft = ""
        let request = ActiveRequest(submission: submission, turn: submission.turn, status: "Starting…")
        active = request
        task = Task { [weak self] in
            await self?.run(request)
        }
    }

    private func beginStage(_ status: String, id: UUID, limit: Duration, timeout: String) {
        active?.status = status
        deadline?.cancel()
        // A separate watchdog releases the UI even if an SDK call ignores cancellation.
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: limit) } catch { return }
            guard !Task.isCancelled, let self, self.active?.id == id else { return }
            self.fail(timeout, id: id)
        }
    }

    private func run(_ attempt: ActiveRequest) async {
        let id = attempt.id
        let submission = attempt.submission
        let question = submission.turn.question
        let conversation = submission.conversation
        let tools = ScoutTools()
        guard active?.id == id else { return }
        do {
            if case let .worldLeader(lookup) = submission.route {
                beginStage("Checking world rankings…", id: id, limit: limits.lookup,
                           timeout: "World rankings took too long to load.")
                let (context, answer, sources) = try await tools.worldLeader(lookup) { context, answer, sources in
                    guard self.active?.id == id else { return }
                    self.active?.turn.answer = answer
                    self.active?.turn.sources = sources
                    self.active?.resolvedContext = context
                }
                guard active?.id == id else { return }
                active?.turn.answer = answer
                active?.turn.sources = sources
                active?.resolvedContext = context
                finish(id: id)
                return
            }

            let request: ScoutRequest
            let summarize: Bool
            if case let .lookup(lookup) = submission.route {
                request = lookup
                summarize = false
            } else {
                beginStage("Reading your question…", id: id, limit: limits.planning,
                           timeout: "Ask took too long to read your question.")
                do {
                    request = try await model.plan(question, conversation, submission.myTeam)
                    summarize = true
                } catch {
                    guard active?.id == id else { return }
                    refreshAvailability()
                    fail("Ask couldn’t read this question. Try again or rephrase it.", id: id)
                    return
                }
            }
            guard active?.id == id else { return }
            beginStage("Looking up scouting data…", id: id, limit: limits.lookup,
                       timeout: "The scouting data took too long to load.")
            let (context, sources) = try await tools.lookup(request, question: question, chat: conversation,
                                                            myTeam: submission.myTeam) { message in
                if self.active?.id == id { self.active?.status = message }
            }
            guard active?.id == id else { return }
            active?.resolvedContext = context
            active?.turn.sources = sources
            if summarize, let turn = active?.turn {
                beginStage("Reviewing the evidence…", id: id, limit: limits.summary,
                           timeout: "The summary took too long. The sources are available below the question.")
                do {
                    let (answer, next) = try await model.explain(turn, conversation) { answer in
                        if self.active?.id == id { self.active?.turn.answer = answer }
                    }
                    guard active?.id == id else { return }
                    if answer.isEmpty {
                        fail("Ask couldn’t verify a summary against these sources.", id: id)
                        return
                    }
                    active?.turn.answer = answer
                    active?.turn.followUp = next
                } catch {
                    fail("The summary couldn’t be completed. The sources are available below the question.", id: id)
                    return
                }
            }
            finish(id: id)
        } catch let clarification as ScoutClarification {
            guard active?.id == id else { return }
            active?.turn.answer = clarification.message
            finish(id: id)
        } catch {
            fail(error.localizedDescription, id: id)
        }
    }

    private func fail(_ message: String, id: UUID) {
        guard let request = active, request.id == id else { return }
        if request.turn.sources.isEmpty {
            draft = request.turn.question
        } else {
            save(request)
        }
        error = message
        retrySubmission = request.submission
        clearActive()
    }

    private func finish(id: UUID) {
        guard let request = active, request.id == id else { return }
        save(request)
        clearActive()
    }

    private func save(_ request: ActiveRequest) {
        if let context = request.resolvedContext { chat.context = context }
        if let index = chat.turns.firstIndex(where: { $0.id == request.turn.id }) {
            chat.turns[index] = request.turn
        } else {
            chat.turns.append(request.turn)
        }
        conversations.removeAll { $0.id == chat.id }
        conversations.insert(chat, at: 0)
        persist()
    }
}
