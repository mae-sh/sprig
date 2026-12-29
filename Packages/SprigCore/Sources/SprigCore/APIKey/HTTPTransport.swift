import Foundation

/// A response as it starts: its status and headers, then its body a line at a time as it arrives.
public struct HTTPResponseStream: Sendable {
    public var status: Int
    /// Header names in lowercase.
    public var headers: [String: String]
    /// The body's lines. Ending the iteration early cancels the request.
    public var lines: AsyncThrowingStream<String, any Error>

    public init(status: Int, headers: [String: String], lines: AsyncThrowingStream<String, any Error>) {
        self.status = status
        self.headers = headers
        self.lines = lines
    }
}

/// Sends HTTP requests. The API-key Backend reaches the Messages API only through it, so tests
/// can stand in for the network.
public protocol HTTPTransport: Sendable {
    /// Sends `request` and returns once the response starts. Throws a `URLError` when no response
    /// comes.
    func send(_ request: URLRequest) async throws -> HTTPResponseStream
}

/// The network, through URLSession.
public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponseStream {
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for case let (name as String, value as String) in response.allHeaderFields {
            headers[name.lowercased()] = value
        }
        let request = bytes.task
        let lines = AsyncThrowingStream<String, any Error> { continuation in
            let reading = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reading.cancel()
                request.cancel()
            }
        }
        return HTTPResponseStream(status: response.statusCode, headers: headers, lines: lines)
    }
}
