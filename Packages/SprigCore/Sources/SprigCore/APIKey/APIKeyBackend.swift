import Foundation
import Synchronization

/// The API key: requests go straight to the Messages API, billed per token, streamed as
/// Server-Sent Events. No process runs; each Conversation's session holds its messages in memory
/// and sends them all with each request.
public struct APIKeyBackend: Backend {
    private let keys: any APIKeyStore
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date

    /// - Parameters:
    ///   - keys: where the key is read from, at each request, so a key saved since applies.
    ///   - transport: the network.
    ///   - now: the clock, for when a rate limit lifts.
    public init(keys: any APIKeyStore, transport: any HTTPTransport = URLSessionTransport(), now: @escaping @Sendable () -> Date = { .now }) {
        self.keys = keys
        self.transport = transport
        self.now = now
    }

    public func openSession() async -> any BackendSession {
        APIKeySession(keys: keys, transport: transport, now: now)
    }
}

/// A Conversation's session on the API key. The API keeps nothing between requests, so the
/// session keeps the Conversation: the user's messages and the answers' content blocks exactly as
/// they arrived (thinking included, which the API checks), sent again with each new message.
final class APIKeySession: BackendSession {
    /// The answer arriving.
    private struct Answer {
        let id: Int
        let continuation: AsyncStream<BackendEvent>.Continuation
        /// Its content blocks by index, filled in as they stream.
        var blocks: [Int: JSONValue] = [:]
        /// The latest stop reason; with a server-side fallback, only the last one counts.
        var stopReason: String?
        var work: Task<Void, Never>?
    }

    private struct State {
        /// The Conversation so far, user and assistant in turn. A message whose answer failed
        /// isn't kept, so Retry sends it again in its place.
        var messages: [JSONValue] = []
        var answer: Answer?
        var nextID = 0
        var closed = false
    }

    private let keys: any APIKeyStore
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    init(keys: any APIKeyStore, transport: any HTTPTransport, now: @escaping @Sendable () -> Date) {
        self.keys = keys
        self.transport = transport
        self.now = now
    }

    func send(_ message: String, model: Model) -> AsyncStream<BackendEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: BackendEvent.self)
        let started = state.withLock { state -> (id: Int, messages: [JSONValue])? in
            // A Conversation sends one message at a time.
            guard !state.closed, state.answer == nil else { return nil }
            let id = state.nextID
            state.nextID += 1
            state.messages.append(MessagesAPI.userMessage(message))
            state.answer = Answer(id: id, continuation: continuation)
            return (id, state.messages)
        }
        guard let (id, messages) = started else {
            continuation.finish()
            return stream
        }
        continuation.onTermination = { [weak self] termination in
            if case .cancelled = termination { self?.stop(id) }
        }
        let work = Task { [weak self] in
            guard let self else { return }
            await self.answer(id, model: model, messages: messages)
        }
        let stopped = state.withLock { state in
            guard state.answer?.id == id else { return true }
            state.answer?.work = work
            return false
        }
        if stopped { work.cancel() }
        return stream
    }

    func close() {
        let answer = state.withLock { state in
            state.closed = true
            state.messages = []
            defer { state.answer = nil }
            return state.answer
        }
        answer?.work?.cancel()
        answer?.continuation.finish()
    }

    /// The Conversation dropped the answer: the request is cancelled, and the text shown so far
    /// stays in the Conversation as the answer.
    private func stop(_ id: Int) {
        let work = state.withLock { state -> Task<Void, Never>? in
            guard let answer = state.answer, answer.id == id else { return nil }
            state.answer = nil
            if let shown = MessagesAPI.stoppedMessage(answer.blocks) {
                state.messages.append(shown)
            } else {
                state.messages.removeLast()
            }
            return answer.work
        }
        work?.cancel()
    }

    private func answer(_ id: Int, model: Model, messages: [JSONValue]) async {
        let key: String?
        do {
            key = try keys.read()?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return end(id, with: .failed(.other("sprig couldn't read the API key from the Keychain.")))
        }
        guard let key, !key.isEmpty else { return end(id, with: .failed(.apiKeyMissing)) }
        do {
            let response = try await transport.send(MessagesAPI.request(key: key, model: model, messages: messages))
            guard response.status == 200 else {
                var body: [String] = []
                for try await line in response.lines.prefix(200) { body.append(line) }
                let problem = APIProblems.problem(status: response.status, headers: response.headers, body: body.joined(separator: "\n"), now: now())
                return end(id, with: .failed(problem))
            }
            for try await line in response.lines {
                guard let event = MessagesAPI.event(line) else { continue }
                guard handle(event, of: id) else { return }
            }
        } catch {
            // Stopped answers are already over; this one failed on the way.
            return end(id, with: .failed(APIProblems.problem(for: error)))
        }
        // The stream ended before `message_stop`: the connection dropped partway.
        end(id, with: .failed(.offline))
    }

    /// Takes in one event of answer `id`. Returns whether to keep reading.
    private func handle(_ event: MessagesAPI.Event, of id: Int) -> Bool {
        switch event {
        case .blockStart(let index, let block):
            return update(id) { $0.blocks[index] = block } != nil
        case .delta(let index, let delta):
            // Each delta adds to the block's field of the same name; other kinds aren't kept.
            let field: String? = switch delta["type"]?.string {
            case "text_delta": "text"
            case "thinking_delta": "thinking"
            case "signature_delta": "signature"
            default: nil
            }
            let added = field.flatMap { delta[$0]?.string } ?? ""
            guard let continuation = update(id, { answer in
                if let field { answer.blocks[index]?.append(added, at: field) }
            }) else { return false }
            if field == "text", !added.isEmpty { continuation.yield(.textDelta(added)) }
            return true
        case .messageDelta(let stopReason):
            return update(id) { answer in
                if let stopReason { answer.stopReason = stopReason }
            } != nil
        case .messageStop:
            let refused = state.withLock { $0.answer?.id == id && $0.answer?.stopReason == "refusal" }
            end(id, with: refused ? .failed(.refused) : .finished)
            return false
        case .error(let type, let message):
            end(id, with: .failed(APIProblems.problem(type: type, message: message)))
            return false
        }
    }

    /// Changes answer `id` while it's the one arriving. Returns where its events go, or nil once
    /// it isn't arriving any more.
    private func update(_ id: Int, _ change: (inout Answer) -> Void) -> AsyncStream<BackendEvent>.Continuation? {
        state.withLock { state in
            guard state.answer?.id == id else { return nil }
            change(&state.answer!)
            return state.answer?.continuation
        }
    }

    /// Ends answer `id`, unless it was stopped or ended already. A finished answer joins the
    /// Conversation; a failed one takes its message out, so the Conversation stays as it was
    /// before.
    private func end(_ id: Int, with event: BackendEvent) {
        let continuation = state.withLock { state -> AsyncStream<BackendEvent>.Continuation? in
            guard let answer = state.answer, answer.id == id else { return nil }
            state.answer = nil
            if event == .finished, let reply = MessagesAPI.assistantMessage(answer.blocks) {
                state.messages.append(reply)
            } else {
                state.messages.removeLast()
            }
            return answer.continuation
        }
        continuation?.yield(event)
        continuation?.finish()
    }
}
