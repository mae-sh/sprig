import SprigCore
import Synchronization

/// A Backend that answers each send with the next scripted list of events. A script that doesn't
/// end in `finished` or `failed` leaves the answer streaming until the Conversation stops it, or
/// until `continueAnswer` sends the rest. It records what was sent, which answers were stopped and whether the session was closed.
final class ScriptedBackend: Backend {
    struct Send: Equatable {
        var message: String
        var model: Model
    }

    private struct State {
        var scripts: [[BackendEvent]]
        var sessionsOpened = 0
        var sends: [Send] = []
        var stopped = 0
        var closed = 0
        /// The answer still streaming, if any.
        var arriving: AsyncStream<BackendEvent>.Continuation?
    }

    private let state: Mutex<State>

    init(_ scripts: [BackendEvent]...) {
        state = Mutex(State(scripts: scripts))
    }

    var sessionsOpened: Int { state.withLock { $0.sessionsOpened } }
    var sends: [Send] { state.withLock { $0.sends } }
    /// Answers whose stream the Conversation dropped before they ended.
    var stopped: Int { state.withLock { $0.stopped } }
    var closed: Int { state.withLock { $0.closed } }

    /// Sends more of the answer that is still streaming, ending it on `finished` or `failed`.
    func continueAnswer(_ events: [BackendEvent]) {
        guard let continuation = state.withLock({ $0.arriving }) else { return }
        Self.yield(events, to: continuation)
    }

    private static func yield(_ events: [BackendEvent], to continuation: AsyncStream<BackendEvent>.Continuation) {
        for event in events { continuation.yield(event) }
        switch events.last {
        case .finished, .failed: continuation.finish()
        default: break
        }
    }

    func openSession() async -> any BackendSession {
        state.withLock { $0.sessionsOpened += 1 }
        return Session(backend: self)
    }

    private struct Session: BackendSession {
        let backend: ScriptedBackend

        func send(_ message: String, model: Model) -> AsyncStream<BackendEvent> {
            let script = backend.state.withLock { state in
                state.sends.append(Send(message: message, model: model))
                return state.scripts.isEmpty ? [] : state.scripts.removeFirst()
            }
            let (stream, continuation) = AsyncStream.makeStream(of: BackendEvent.self)
            let backend = backend
            continuation.onTermination = { termination in
                if case .cancelled = termination { backend.state.withLock { $0.stopped += 1 } }
            }
            backend.state.withLock { $0.arriving = continuation }
            ScriptedBackend.yield(script, to: continuation)
            return stream
        }

        func close() {
            backend.state.withLock { $0.closed += 1 }
        }
    }
}
