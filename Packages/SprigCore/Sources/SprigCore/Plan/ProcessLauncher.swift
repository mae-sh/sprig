import Foundation

/// Starts processes. PlanBackend launches `claude` through it, so tests can stand in for the CLI.
public protocol ProcessLauncher: Sendable {
    func launch(_ configuration: LaunchConfiguration) throws -> any LaunchedProcess
}

/// Everything about how a process is started.
public struct LaunchConfiguration: Equatable, Sendable {
    public var executable: URL
    public var arguments: [String]
    /// The whole environment; nothing else is inherited.
    public var environment: [String: String]
    public var workingDirectory: URL

    public init(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
    }
}

/// A running process that takes lines on its standard input and prints lines on its standard
/// output.
public protocol LaunchedProcess: Sendable {
    /// The lines the process prints, without their line breaks. Ends when the process closes its
    /// output, as it does when it exits. Read by one reader only.
    var output: AsyncStream<String> { get }
    /// Writes `line` and a line break to the process's standard input.
    func write(_ line: String)
    func terminate()
    /// Returns once the process has exited, at once if it already has.
    func waitUntilExit() async
}
