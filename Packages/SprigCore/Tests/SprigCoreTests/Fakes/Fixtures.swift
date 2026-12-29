import Foundation
import Testing

/// The recorded fixtures in Tests/SprigCoreTests/Fixtures. A fixture of the Plan is the CLI's
/// stream-json (NAME.jsonl); one of the API key is the Messages API's HTTP responses (NAME.http).
enum Fixture {
    /// A Plan fixture's lines, one list per turn: each turn ends with its `result` line.
    static func planTurns(_ name: String) throws -> [[String]] {
        var turns: [[String]] = [[]]
        for line in try text(name, extension: "jsonl").split(separator: "\n") {
            turns[turns.count - 1].append(String(line))
            if line.contains(#""type":"result""#) { turns.append([]) }
        }
        return turns.filter { !$0.isEmpty }
    }

    /// A Plan fixture's lines, all its turns' together.
    static func planLines(_ name: String) throws -> [String] {
        try planTurns(name).flatMap { $0 }
    }

    /// An API fixture's exchanges, one per request, in the order they were made.
    ///
    /// The format, as scripts/capture-fixture.sh --api writes it: each response starts with its
    /// status line (`HTTP/1.1 200 OK`), then its headers, a blank line and the body's lines. A
    /// request that got no response is one line, `Error <domain> <code>` (an NSError, such as
    /// `Error NSURLErrorDomain -1009`); the same line after a body's lines is the connection lost
    /// partway. Lines starting with `#` are notes, such as the one
    /// saying a fixture was built by hand.
    static func apiExchanges(_ name: String) throws -> [FakeTransport.Reply] {
        var replies: [FakeTransport.Reply] = []
        var status: Int?
        var headers: [String: String] = [:]
        var body: [String]?
        func finish(failure: (any Error)? = nil) {
            if let status { replies.append(.response(status: status, headers: headers, lines: body ?? [], failure: failure)) }
            status = nil
            headers = [:]
            body = nil
        }
        for line in try text(name, extension: "http").split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("HTTP/") {
                finish()
                status = Int(line.split(separator: " ")[1])
            } else if line.hasPrefix("Error ") {
                let parts = line.split(separator: " ")
                let error = NSError(domain: String(parts[1]), code: Int(parts[2])!)
                if status == nil { replies.append(.failure(error)) }
                finish(failure: error)
            } else if body != nil {
                body!.append(line)
            } else if status != nil {
                if line.isEmpty {
                    body = []
                } else if let colon = line.firstIndex(of: ":") {
                    headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        finish()
        return replies
    }

    private static func text(_ name: String, extension type: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: type, subdirectory: "Fixtures"), "no fixture \(name).\(type)")
        return try String(contentsOf: url, encoding: .utf8)
    }
}
