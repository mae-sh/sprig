import Foundation
import Synchronization

/// Launches real processes.
public struct SystemProcessLauncher: ProcessLauncher {
    public init() {}

    public func launch(_ configuration: LaunchConfiguration) throws -> any LaunchedProcess {
        try SystemProcess(configuration)
    }
}

/// A running child process, its standard input and output piped to sprig. Its standard error is
/// discarded.
final class SystemProcess: LaunchedProcess {
    let output: AsyncStream<String>
    private let process: Process
    private let input: FileHandle
    private let exit = ExitSignal()

    init(_ configuration: LaunchConfiguration) throws {
        try FileManager.default.createDirectory(at: configuration.workingDirectory, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = configuration.executable
        process.arguments = configuration.arguments
        process.environment = configuration.environment
        process.currentDirectoryURL = configuration.workingDirectory
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // A write after the process has gone would otherwise raise SIGPIPE and end sprig.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let exit = exit
        process.terminationHandler = { _ in exit.signal() }
        try process.run()
        self.process = process
        input = stdin.fileHandleForWriting
        // Not FileHandle.bytes: its reads share one serial queue, so the warm process, which
        // prints nothing until it's sent a message, would block every other process's output.
        let (output, continuation) = AsyncStream.makeStream(of: String.self)
        self.output = output
        let lines = LineSplitter()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                if let last = lines.finish() { continuation.yield(last) }
                continuation.finish()
                return
            }
            for line in lines.split(data) { continuation.yield(line) }
        }
    }

    func write(_ line: String) {
        try? input.write(contentsOf: Data((line + "\n").utf8))
    }

    func terminate() {
        try? input.close()
        if process.isRunning { process.terminate() }
    }

    func waitUntilExit() async {
        await exit.wait()
    }
}

/// Something that happens once, such as a process exiting, that any number of tasks can wait for.
final class ExitSignal: Sendable {
    private let state = Mutex<(happened: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    func signal() {
        let waiting = state.withLock { state in
            state.happened = true
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let happened = state.withLock { state in
                if !state.happened { state.waiting.append(continuation) }
                return state.happened
            }
            if happened { continuation.resume() }
        }
    }
}

/// Cuts output into lines as it arrives in arbitrary pieces.
private final class LineSplitter: Sendable {
    private let pending = Mutex(Data())

    /// The lines `data` completes.
    func split(_ data: Data) -> [String] {
        pending.withLock { pending in
            pending.append(data)
            var lines: [String] = []
            while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                lines.append(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...end)
            }
            return lines
        }
    }

    /// What's left after the output ends, if anything.
    func finish() -> String? {
        pending.withLock { pending in
            defer { pending = Data() }
            return pending.isEmpty ? nil : String(decoding: pending, as: UTF8.self)
        }
    }
}
