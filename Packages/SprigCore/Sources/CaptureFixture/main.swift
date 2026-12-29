// Records a Conversation with Claude as a SprigCore test fixture, through the very Backend sprig
// uses.
//
// On the Plan it runs PlanBackend with the real process launcher and saves every line the
// session's process printed (OUTPUT.jsonl). The user name is replaced with "user" wherever it
// appears (paths).
//
// With --api it runs APIKeyBackend over URLSession with the key in SPRIG_CAPTURE_API_KEY and saves
// each HTTP response (OUTPUT.http): its status line, the headers sprig or a reader may need, and the
// body's lines (URLSession drops the blank lines between events). A request that got no response,
// or a body cut short, is an `Error <domain> <code>` line. HTTPS_PROXY=http://HOST:PORT sends the requests
// through that proxy.
//
// Usage: capture-fixture [--api] OUTPUT [--model haiku|sonnet|opus] MESSAGE [[--model ...] MESSAGE...]
// Each MESSAGE is one turn, sent on the model named before it. The model defaults to Haiku, the
// lightest on the Plan's limits and the cheapest on a key. On the Plan the process launches on the
// first message's model, so a later --model records a switch.
import Foundation
import SprigCore
import Synchronization

// Show the answer as it arrives, even through a pipe.
setvbuf(stdout, nil, _IOLBF, 0)

let usage = "usage: capture-fixture [--api] OUTPUT [--model haiku|sonnet|opus] MESSAGE [[--model ...] MESSAGE...]"
var arguments = Array(CommandLine.arguments.dropFirst())
let api = arguments.first == "--api"
if api { arguments.removeFirst() }
guard !arguments.isEmpty else {
    print(usage)
    exit(2)
}
let outputPath = arguments.removeFirst()
var model = Model.haiku
var messages: [(text: String, model: Model)] = []
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    guard argument == "--model" else {
        messages.append((argument, model))
        continue
    }
    guard let name = arguments.first, let chosen = Model.allCases.first(where: { $0.id.contains(name) }) else {
        print("unknown model \(arguments.first ?? "(none)")")
        exit(2)
    }
    model = chosen
    arguments.removeFirst()
}
guard let launchModel = messages.first?.model else {
    print(usage)
    exit(2)
}

/// Launches real processes and keeps what each one prints.
final class RecordingLauncher: ProcessLauncher {
    let processes = Mutex<[RecordingProcess]>([])

    func launch(_ configuration: LaunchConfiguration) throws -> any LaunchedProcess {
        let process = RecordingProcess(try SystemProcessLauncher().launch(configuration))
        processes.withLock { $0.append(process) }
        return process
    }
}

final class RecordingProcess: LaunchedProcess {
    let output: AsyncStream<String>
    private let process: any LaunchedProcess
    private let state = Mutex<(used: Bool, lines: [String])>((false, []))

    init(_ process: any LaunchedProcess) {
        self.process = process
        let (output, continuation) = AsyncStream.makeStream(of: String.self)
        self.output = output
        Task {
            for await line in process.output {
                self.state.withLock { $0.lines.append(line) }
                continuation.yield(line)
            }
            continuation.finish()
        }
    }

    /// What it printed, when it was sent anything.
    var printed: [String]? { state.withLock { $0.used ? $0.lines : nil } }

    func write(_ line: String) {
        state.withLock { $0.used = true }
        process.write(line)
    }

    func terminate() { process.terminate() }

    func waitUntilExit() async { await process.waitUntilExit() }
}

/// Sends requests over the network and keeps each response in the fixture's format.
final class RecordingTransport: HTTPTransport {
    /// The headers worth keeping; the rest (the organisation's ID among them) are left out.
    private static func keeps(_ header: String) -> Bool {
        ["content-type", "request-id", "retry-after", "x-should-retry"].contains(header) || header.hasPrefix("anthropic-ratelimit-")
    }

    /// How a fixture says a request failed.
    private static func line(for error: any Error) -> String {
        let error = error as NSError
        return "Error \(error.domain) \(error.code)"
    }

    private let transport: URLSessionTransport
    let lines = Mutex<[String]>([])

    init(session: URLSession) {
        transport = URLSessionTransport(session: session)
    }

    func send(_ request: URLRequest) async throws -> HTTPResponseStream {
        let response: HTTPResponseStream
        do {
            response = try await transport.send(request)
        } catch {
            lines.withLock { $0.append(Self.line(for: error)) }
            throw error
        }
        let reason = HTTPURLResponse.localizedString(forStatusCode: response.status).capitalized
        let headers = response.headers.filter { Self.keeps($0.key) }.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        lines.withLock { $0 += ["HTTP/1.1 \(response.status) \(reason)"] + headers + [""] }
        let body = response.lines
        let recorded = AsyncThrowingStream<String, any Error> { continuation in
            let reading = Task {
                do {
                    for try await line in body {
                        self.lines.withLock { $0.append(line) }
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    if !(error is CancellationError) { self.lines.withLock { $0.append(Self.line(for: error)) } }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
        return HTTPResponseStream(status: response.status, headers: response.headers, lines: recorded)
    }
}

/// The key to record with, from the environment.
struct CaptureKey: APIKeyStore {
    func read() throws -> String? { ProcessInfo.processInfo.environment["SPRIG_CAPTURE_API_KEY"] }
    func save(_ key: String) throws {}
    func delete() throws {}
}

/// URLSession, through HTTPS_PROXY when it's set (URLSession itself only follows the system's
/// proxy settings).
func captureSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    if let proxy = ProcessInfo.processInfo.environment["HTTPS_PROXY"].flatMap(URL.init(string:)), let host = proxy.host() {
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPSEnable as String: true,
            kCFNetworkProxiesHTTPSProxy as String: host,
            kCFNetworkProxiesHTTPSPort as String: proxy.port ?? 80,
        ]
    }
    return URLSession(configuration: configuration)
}

let launcher = RecordingLauncher()
let transport = RecordingTransport(session: captureSession())
let session: any BackendSession
if api {
    guard ProcessInfo.processInfo.environment["SPRIG_CAPTURE_API_KEY"]?.isEmpty == false else {
        print("no API key in SPRIG_CAPTURE_API_KEY")
        exit(2)
    }
    session = await APIKeyBackend(keys: CaptureKey(), transport: transport).openSession()
} else {
    let backend = PlanBackend.live(model: launchModel, launcher: launcher)
    await backend.warmUp()
    session = await backend.openSession()
}
var failed = false
for message in messages {
    print("> [\(message.model.id)] \(message.text)")
    let start = ContinuousClock.now
    var first: Duration?
    for await event in session.send(message.text, model: message.model) {
        switch event {
        case .textDelta(let text):
            if first == nil { first = ContinuousClock.now - start }
            print(text, terminator: "")
        case .finished:
            print("\n[finished; first words after \(first.map { "\($0)" } ?? "none")]")
        case .failed(let problem):
            print("\n[failed: \(problem)]")
            failed = true
        }
    }
}
// Lines that follow a failure, such as the end of a stopped request, land in the fixture too.
try? await Task.sleep(for: .seconds(1))
session.close()
for process in launcher.processes.withLock({ $0 }) { process.terminate() }

let user = NSUserName()
var lines: [String]
if api {
    lines = transport.lines.withLock { $0 }
    let sent = messages.map { "\($0.model.id): \($0.text)" }.joined(separator: " | ")
    if !lines.isEmpty { lines.insert("# Recorded with scripts/capture-fixture.sh --api on \(Date.now.formatted(.iso8601)). \(sent)", at: 0) }
} else {
    lines = launcher.processes.withLock { $0 }.compactMap(\.printed).joined()
        .map { $0.replacingOccurrences(of: user, with: "user") }
}
guard !lines.isEmpty else {
    print(api ? "nothing was sent; no fixture written" : "claude printed nothing; no fixture written")
    exit(1)
}
try (lines.joined(separator: "\n") + "\n").write(toFile: outputPath, atomically: true, encoding: .utf8)
print("wrote \(lines.count) lines to \(outputPath)")
exit(failed ? 1 : 0)
