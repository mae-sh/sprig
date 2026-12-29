import Foundation
import SprigCore
import Synchronization

/// Stands in for the network: answers each request with the next scripted reply and keeps every
/// request it was sent.
final class FakeTransport: HTTPTransport {
    enum Reply: Sendable {
        /// A response; header names in lowercase. Its body ends with `failure` when the
        /// connection is lost partway, and `staysOpen` keeps it arriving until the request is
        /// cancelled, as an answer in progress does.
        case response(status: Int, headers: [String: String], lines: [String], failure: (any Error)? = nil, staysOpen: Bool = false)
        /// No response: the request failed on the way.
        case failure(any Error)
    }

    private let state: Mutex<(replies: [Reply], requests: [URLRequest])>

    init(_ replies: [Reply] = []) {
        state = Mutex((replies, []))
    }

    /// The requests sent, oldest first.
    var requests: [URLRequest] { state.withLock { $0.requests } }

    /// The JSON bodies of the requests sent, oldest first.
    var bodies: [[String: Any]] {
        requests.compactMap { $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    }

    /// Queues more replies.
    func queue(_ replies: [Reply]) {
        state.withLock { $0.replies += replies }
    }

    func send(_ request: URLRequest) async throws -> HTTPResponseStream {
        let reply = state.withLock { state -> Reply? in
            state.requests.append(request)
            return state.replies.isEmpty ? nil : state.replies.removeFirst()
        }
        switch reply {
        case nil:
            throw URLError(.cannotConnectToHost)
        case .failure(let error):
            throw error
        case .response(let status, let headers, let lines, let failure, let staysOpen):
            let (stream, continuation) = AsyncThrowingStream.makeStream(of: String.self)
            for line in lines { continuation.yield(line) }
            if let failure {
                continuation.finish(throwing: failure)
            } else if !staysOpen {
                continuation.finish()
            }
            return HTTPResponseStream(status: status, headers: headers, lines: stream)
        }
    }
}

/// Keeps the API key in memory, so tests never touch the Keychain. Counts the reads.
final class MemoryKeyStore: APIKeyStore {
    private let state: Mutex<(key: String?, reads: Int)>

    init(_ key: String? = nil) {
        state = Mutex((key, 0))
    }

    /// How often the key was read.
    var reads: Int { state.withLock { $0.reads } }
    var key: String? { state.withLock { $0.key } }

    func read() throws -> String? {
        state.withLock { state in
            state.reads += 1
            return state.key
        }
    }

    func save(_ key: String) throws {
        state.withLock { $0.key = key }
    }

    func delete() throws {
        state.withLock { $0.key = nil }
    }
}
