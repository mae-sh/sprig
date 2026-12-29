import Synchronization

/// A Conversation's session on the Plan: its own `claude -p` process, which keeps the
/// Conversation's context between messages. Closing the session ends the process.
final class PlanSession: BackendSession {
    static let quitMessage = "Claude Code quit unexpectedly."

    private struct Turn {
        let id: Int
        /// Nil once the answer was stopped or failed: the rest of it is dropped.
        var continuation: AsyncStream<BackendEvent>.Continuation?
        /// Whether any of the answer's text has arrived.
        var hasText = false
    }

    private struct State {
        /// Messages sent whose answers haven't ended, oldest first. The CLI answers in order, and
        /// ends every answer, even an interrupted one, with a result.
        var turns: [Turn] = []
        var nextID = 0
        var ended = false
        /// Why the session ended, when it wasn't closed or the process didn't quit by itself:
        /// what the answer arriving then, and every later message, fails with.
        var endedBecause: Problem?
        /// The model the process answers on.
        var model: Model
        /// The failure the turn in progress's synthetic assistant message named, if any.
        var assistantError: String?
        /// Whether Claude declined the turn in progress.
        var refused = false
        /// The latest rate-limit report. The CLI reports only changes, so it can be from an
        /// earlier turn.
        var rateLimit: StreamJSON.RateLimit?
    }

    private let process: any LaunchedProcess
    private let state: Mutex<State>
    /// Told about each answer that fails with a Problem.
    private let onProblem: @Sendable (Problem) -> Void

    /// - Parameters:
    ///   - model: the model the process launched with.
    ///   - onProblem: told about each answer that fails with a Problem.
    init(process: any LaunchedProcess, model: Model, onProblem: @escaping @Sendable (Problem) -> Void = { _ in }) {
        self.process = process
        self.onProblem = onProblem
        state = Mutex(State(model: model))
        let output = process.output
        Task { [weak self] in
            for await line in output {
                guard let self else { return }
                self.handle(line)
            }
            self?.processEnded()
        }
    }

    deinit {
        process.terminate()
    }

    /// Sends on `model`, switching the process to it first when it's on another one. The
    /// Conversation's context survives the switch.
    func send(_ message: String, model: Model) -> AsyncStream<BackendEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: BackendEvent.self)
        let sending: (id: Int, switches: Bool)? = state.withLock { state in
            guard !state.ended else { return nil }
            let id = state.nextID
            state.nextID += 1
            state.turns.append(Turn(id: id, continuation: continuation))
            defer { state.model = model }
            return (id, state.model != model)
        }
        guard let (id, switches) = sending else {
            let problem = state.withLock { $0.endedBecause } ?? .other(Self.quitMessage)
            continuation.yield(.failed(problem))
            continuation.finish()
            return stream
        }
        continuation.onTermination = { [weak self] termination in
            if case .cancelled = termination { self?.stop(id) }
        }
        if switches { process.write(StreamJSON.setModel(model, id: "model-\(id)")) }
        process.write(StreamJSON.userMessage(message))
        return stream
    }

    func close() {
        let turns = state.withLock { state in
            state.ended = true
            defer { state.turns = [] }
            return state.turns
        }
        process.terminate()
        for turn in turns { turn.continuation?.finish() }
    }

    /// Ends the session from outside the Conversation, as when the API key becomes the Backend:
    /// the process ends, and the answer arriving, if any, and every later message fail with
    /// `problem`. Does nothing to a session already closed.
    func end(because problem: Problem) {
        let turns = state.withLock { state -> [Turn] in
            guard !state.ended else { return [] }
            state.ended = true
            state.endedBecause = problem
            defer { state.turns = [] }
            return state.turns
        }
        process.terminate()
        for turn in turns {
            turn.continuation?.yield(.failed(problem))
            turn.continuation?.finish()
        }
    }

    /// Drops the rest of an answer and, when the CLI is working on it, interrupts it.
    private func stop(_ id: Int) {
        let interrupt = state.withLock { state -> Bool in
            guard let index = state.turns.firstIndex(where: { $0.id == id }) else { return false }
            state.turns[index].continuation = nil
            return index == 0 && !state.ended
        }
        if interrupt { process.write(StreamJSON.interrupt(id: "stop-\(id)")) }
    }

    private func handle(_ line: String) {
        guard let output = StreamJSON.parse(line) else { return }
        switch output {
        case .text(let text):
            let continuation = state.withLock { state in
                guard !state.turns.isEmpty else { return AsyncStream<BackendEvent>.Continuation?.none }
                state.turns[0].hasText = true
                return state.turns[0].continuation
            }
            continuation?.yield(.textDelta(text))
        case .assistantError(let error):
            state.withLock { $0.assistantError = error }
        case .refusal:
            state.withLock { $0.refused = true }
        case .rateLimit(let report):
            state.withLock { $0.rateLimit = report }
        case .retry(let retry):
            giveUpIfNeeded(retry)
        case .result(let result):
            let (turn, problem) = state.withLock { state in
                defer {
                    state.assistantError = nil
                    state.refused = false
                }
                let problem = PlanProblems.problem(for: result, assistantError: state.assistantError, refused: state.refused, rateLimit: state.rateLimit)
                return (state.turns.isEmpty ? nil : state.turns.removeFirst(), problem)
            }
            turn?.continuation?.yield(problem.map { .failed($0) } ?? .finished)
            turn?.continuation?.finish()
            if let problem, turn?.continuation != nil { onProblem(problem) }
        }
    }

    /// The CLI retries a failed request up to ten times, for about three minutes when offline, and
    /// starts the answer again from the beginning each time. sprig waits out one retry before any
    /// text, then fails the answer with what went wrong and stops the request, so the user sees
    /// the problem in a second or two and can retry.
    private func giveUpIfNeeded(_ retry: StreamJSON.Retry) {
        let failed = state.withLock { state -> (Int, AsyncStream<BackendEvent>.Continuation?, Problem)? in
            guard let turn = state.turns.first, turn.continuation != nil, turn.hasText || retry.attempt >= 2 else { return nil }
            state.turns[0].continuation = nil
            return (turn.id, turn.continuation, PlanProblems.problem(for: retry, rateLimit: state.rateLimit))
        }
        guard let (id, continuation, problem) = failed else { return }
        process.write(StreamJSON.interrupt(id: "stop-\(id)"))
        continuation?.yield(.failed(problem))
        continuation?.finish()
        onProblem(problem)
    }

    private func processEnded() {
        let turns = state.withLock { state in
            let closed = state.ended
            state.ended = true
            defer { state.turns = [] }
            return closed ? [] : state.turns
        }
        for turn in turns {
            turn.continuation?.yield(.failed(.other(Self.quitMessage)))
            turn.continuation?.finish()
        }
    }
}

/// A session whose process couldn't be started: every message fails with the same problem.
struct FailedSession: BackendSession {
    let problem: Problem

    func send(_ message: String, model: Model) -> AsyncStream<BackendEvent> {
        AsyncStream { continuation in
            continuation.yield(.failed(problem))
            continuation.finish()
        }
    }

    func close() {}
}
