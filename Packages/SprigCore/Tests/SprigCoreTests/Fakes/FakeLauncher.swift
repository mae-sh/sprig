import Foundation
import SprigCore
import Synchronization

/// Launches fake `claude` processes and keeps every one it launched, in order.
final class FakeLauncher: ProcessLauncher {
    private let processes = Mutex<[FakeProcess]>([])
    /// Called with each new process, before it is handed out, to script its replies.
    private let script: @Sendable (FakeProcess) -> Void
    private let failsToLaunch: Bool

    /// - Parameter failsToLaunch: every launch throws, as when the binary has gone.
    init(failsToLaunch: Bool = false, script: @escaping @Sendable (FakeProcess) -> Void = { _ in }) {
        self.failsToLaunch = failsToLaunch
        self.script = script
    }

    struct LaunchFailed: Error {}

    var launched: [FakeProcess] { processes.withLock { $0 } }

    func launch(_ configuration: LaunchConfiguration) throws -> any LaunchedProcess {
        if failsToLaunch { throw LaunchFailed() }
        let process = FakeProcess(configuration: configuration)
        script(process)
        processes.withLock { $0.append(process) }
        return process
    }
}

/// A fake `claude -p` process. It records what is written to it and, for each user message,
/// prints the next scripted reply.
final class FakeProcess: LaunchedProcess {
    let configuration: LaunchConfiguration
    let output: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation

    private struct State {
        var written: [String] = []
        var replies: [[String]] = []
        var terminated = false
        var exited = false
        var exitWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    init(configuration: LaunchConfiguration) {
        self.configuration = configuration
        (output, continuation) = AsyncStream.makeStream(of: String.self)
    }

    /// Lines written to the process's standard input.
    var written: [String] { state.withLock { $0.written } }
    var isTerminated: Bool { state.withLock { $0.terminated } }

    /// The JSON objects written to standard input.
    var writtenObjects: [[String: Any]] {
        written.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    /// Queues the lines to print in answer to the next user message.
    func reply(_ lines: [String]) {
        state.withLock { $0.replies.append(lines) }
    }

    /// Prints lines now.
    func print(_ lines: [String]) {
        for line in lines { continuation.yield(line) }
    }

    /// Ends the output, as when the process exits.
    func exit() {
        continuation.finish()
        let waiters = state.withLock { state in
            state.exited = true
            defer { state.exitWaiters = [] }
            return state.exitWaiters
        }
        waiters.forEach { $0.resume() }
    }

    func waitUntilExit() async {
        await withCheckedContinuation { continuation in
            let exited = state.withLock { state in
                if !state.exited { state.exitWaiters.append(continuation) }
                return state.exited
            }
            if exited { continuation.resume() }
        }
    }

    func write(_ line: String) {
        let reply = state.withLock { state -> [String] in
            state.written.append(line)
            let isUserMessage = line.contains(#""type":"user""#)
            return isUserMessage && !state.replies.isEmpty ? state.replies.removeFirst() : []
        }
        print(reply)
    }

    func terminate() {
        state.withLock { $0.terminated = true }
        exit()
    }
}
