/// The route a request takes to Claude: the Plan or an API key. A Conversation depends only on
/// this interface.
public protocol Backend: Sendable {
    /// A session for one Conversation. It keeps the Conversation's context between sends.
    func openSession() async -> any BackendSession
}

public protocol BackendSession: Sendable {
    /// Sends one message and streams the answer. The stream ends after `finished` or `failed`.
    /// Dropping the stream before then stops the answer.
    func send(_ message: String, model: Model) -> AsyncStream<BackendEvent>
    /// Ends the session and lets go of what it holds.
    func close()
}

public enum BackendEvent: Equatable, Sendable {
    case textDelta(String)
    case finished
    case failed(Problem)
}
