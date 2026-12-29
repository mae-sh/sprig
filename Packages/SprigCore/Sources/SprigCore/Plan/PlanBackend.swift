import Foundation

/// The Plan: the user's Claude subscription, reached through the Claude Code CLI. It keeps one
/// `claude -p` process warm, so an answer's first words arrive in about a second instead of the
/// five a cold start takes. Each Conversation gets the warm process for its session, and the next
/// one starts warming. A warm process that exits, or that idles past a maximum age, is replaced
/// without the user noticing. Cooling down ends every process, the sessions' included.
public actor PlanBackend: Backend {
    /// The variables that would make the CLI bill an API key or another endpoint instead of the Plan.
    static let apiVariables: Set<String> = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL"]

    /// Whether the process must not see `variable`. Besides the API variables, that's what a
    /// Claude Code session sets for the programs it runs (`CLAUDECODE`, `CLAUDE_CODE_…`,
    /// `CLAUDE_EFFORT`), which reach sprig when it's started from one. `CLAUDE_CONFIG_DIR` stays:
    /// it says where the user's login lives.
    static func isStripped(_ variable: String) -> Bool {
        apiVariables.contains(variable) || (variable.hasPrefix("CLAUDE") && variable != "CLAUDE_CONFIG_DIR")
    }

    private let launcher: any ProcessLauncher
    private let model: Model
    private let environment: [String: String]
    private let workingDirectory: URL
    private let locateClaude: @Sendable () async -> ClaudeLocation?
    private let maxIdleAge: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var claude: ClaudeLocation?
    /// The process ready for the next session.
    private var warm: (any LaunchedProcess)?
    /// Tells warm processes apart, so news about one handed out or replaced is ignored.
    private var warmID = 0
    /// Retires the warm process when it reaches the maximum idle age.
    private var idleTimer: Task<Void, Never>?
    /// Whether a warm process that exited was already replaced since the last session opened. A
    /// second one that exits isn't, so a CLI that can't stay up isn't relaunched over and over.
    private var replacedAfterExit = false
    /// Whether a process is kept warm: not while the API key is the Backend.
    private var keepsWarm = true
    /// The sessions handed out and not yet let go of, so cooling down can end them.
    private var sessions: [OpenSession] = []

    private struct OpenSession {
        weak var session: PlanSession?
    }

    /// - Parameters:
    ///   - model: the model processes launch with.
    ///   - environment: the environment to launch from, usually sprig's own.
    ///   - workingDirectory: an empty folder of sprig's for the CLI to run in.
    ///   - maxIdleAge: how long a process may wait warm before it's replaced with a new one, so
    ///     sessions start on a recent process (and on the CLI version installed now).
    ///   - sleep: waits out the idle age; tests stand in for the clock.
    ///   - locateClaude: finds the CLI; asked until it does.
    public init(
        launcher: any ProcessLauncher,
        model: Model = .sonnet,
        environment: [String: String],
        workingDirectory: URL,
        maxIdleAge: Duration = .seconds(60 * 60),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        locateClaude: @escaping @Sendable () async -> ClaudeLocation?
    ) {
        self.launcher = launcher
        self.model = model
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.maxIdleAge = maxIdleAge
        self.sleep = sleep
        self.locateClaude = locateClaude
    }

    /// The Plan as sprig runs it on this Mac.
    public static func live(model: Model = .sonnet, launcher: any ProcessLauncher = SystemProcessLauncher()) -> PlanBackend {
        PlanBackend(
            launcher: launcher,
            model: model,
            environment: ProcessInfo.processInfo.environment,
            workingDirectory: URL.applicationSupportDirectory.appending(path: "sprig/Plan", directoryHint: .isDirectory),
            locateClaude: { await ClaudeLocator.locate() }
        )
    }

    /// Starts the warm process, unless one is ready, and keeps one warm from now on.
    public func warmUp() async {
        keepsWarm = true
        guard warm == nil, let claude = await location() else { return }
        if warm == nil, keepsWarm { keepWarm(claude) }
    }

    /// Stops keeping a process warm and ends every process, as when the API key becomes the
    /// Backend: the one ready, and those of sessions already open, whose answers and later
    /// messages then fail with `backendChanged`. `warmUp()` starts keeping one warm again.
    public func coolDown() {
        keepsWarm = false
        takeWarm()?.terminate()
        for open in sessions { open.session?.end(because: .backendChanged(to: .apiKey)) }
        sessions = []
    }

    /// Replaces the warm process with a new one, as after the user logs in to Claude Code: a
    /// process started before then may hold on to having no login. Does nothing while cooled
    /// down.
    public func replaceWarmProcess() async {
        guard keepsWarm else { return }
        takeWarm()?.terminate()
        await warmUp()
    }

    public func openSession() async -> any BackendSession {
        guard let claude = await location() else {
            return FailedSession(problem: .claudeCodeMissing)
        }
        // Nothing below suspends, so no other call can take the warm process in between.
        replacedAfterExit = false
        let process: any LaunchedProcess
        if let warm = takeWarm() {
            process = warm
        } else {
            do {
                process = try launch(claude)
            } catch {
                // Gone since it was found, perhaps moved by an update: look again next time.
                self.claude = nil
                return FailedSession(problem: .claudeCodeMissing)
            }
        }
        if keepsWarm { keepWarm(claude) }
        let session = PlanSession(process: process, model: model) { [weak self] problem in
            guard problem == .claudeCodeLoggedOut else { return }
            Task { await self?.distrustWarmProcess() }
        }
        sessions.removeAll { $0.session == nil }
        sessions.append(OpenSession(session: session))
        return session
    }

    /// Launches the warm process and watches it, so it's replaced when it exits or idles too
    /// long.
    private func keepWarm(_ claude: ClaudeLocation) {
        guard let process = try? launch(claude) else { return }
        warmID += 1
        let id = warmID
        warm = process
        idleTimer = Task { [weak self, sleep, maxIdleAge] in
            do { try await sleep(maxIdleAge) } catch { return }
            await self?.retire(id, exited: false)
        }
        Task { [weak self] in
            await process.waitUntilExit()
            await self?.retire(id, exited: true)
        }
    }

    /// The warm process, which then isn't watched any more.
    private func takeWarm() -> (any LaunchedProcess)? {
        idleTimer?.cancel()
        idleTimer = nil
        defer { warm = nil }
        return warm
    }

    /// Replaces warm process `id` when it exited or reached the maximum idle age, if it's still
    /// the warm one.
    private func retire(_ id: Int, exited: Bool) async {
        guard id == warmID, warm != nil else { return }
        if exited {
            _ = takeWarm()
            guard !replacedAfterExit else { return }
            replacedAfterExit = true
        } else {
            takeWarm()?.terminate()
        }
        guard keepsWarm else { return }
        await warmUp()
    }

    /// A session found Claude Code logged out. The warm process started under the same login, so
    /// the next session gets one launched after the user has logged in.
    private func distrustWarmProcess() {
        takeWarm()?.terminate()
    }

    /// Whether Claude Code is installed and logged in, for the setup window. It asks
    /// `claude auth status` in the warm process's environment, so an API key elsewhere on the Mac
    /// can't make it look ready.
    public func claudeCodeStatus() async -> ClaudeCodeStatus {
        guard let claude = await location() else { return .missing }
        var check = configuration(claude)
        check.arguments = ["auth", "status", "--json"]
        let process: any LaunchedProcess
        do {
            process = try launcher.launch(check)
        } catch {
            self.claude = nil
            return .missing
        }
        // It answers in a fraction of a second; one that hangs counts as no answer.
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            process.terminate()
        }
        var printed: [String] = []
        for await line in process.output { printed.append(line) }
        timeout.cancel()
        return ClaudeCodeStatus(authStatus: printed.joined(separator: "\n"))
    }

    /// The `claude` binary, when sprig can find it: the Log In fix runs it in Terminal.
    public func claudeExecutable() async -> URL? {
        await location()?.executable
    }

    private func location() async -> ClaudeLocation? {
        if let claude { return claude }
        let found = await locateClaude()
        if claude == nil { claude = found }
        return claude
    }

    private func launch(_ claude: ClaudeLocation) throws -> any LaunchedProcess {
        try launcher.launch(configuration(claude))
    }

    func configuration(_ claude: ClaudeLocation) -> LaunchConfiguration {
        var environment = environment.filter { !Self.isStripped($0.key) }
        if let searchPath = claude.searchPath { environment["PATH"] = searchPath }
        return LaunchConfiguration(
            executable: claude.executable,
            arguments: [
                "-p",
                "--input-format", "stream-json",
                "--output-format", "stream-json",
                "--verbose",
                "--include-partial-messages",
                // A plain assistant: no tools, no MCP servers, none of the user's Claude Code
                // settings or instructions. Never --bare: it skips the Plan's login.
                "--tools", "",
                "--strict-mcp-config",
                "--setting-sources", "",
                "--no-chrome",
                "--no-session-persistence",
                "--system-prompt", Prompt.system,
                "--model", model.id,
                "--effort", "low",
            ],
            environment: environment,
            workingDirectory: workingDirectory
        )
    }
}

/// Whether the Plan is ready to use, as the setup window shows it.
public enum ClaudeCodeStatus: Equatable, Sendable {
    case missing
    case loggedOut
    /// Logged in with a Claude subscription: the Plan.
    case loggedIn
    /// Logged in some other way, such as with an Anthropic Console account, which bills API usage
    /// per token. Logging in with the Claude plan is the fix.
    case loggedInWithoutPlan

    /// Reads `claude auth status --json`. Only a `claude.ai` login is the Plan. Anything but a
    /// login it can read counts as logged out, since logging in is then the fix to offer.
    init(authStatus json: String) {
        struct Status: Decodable {
            var loggedIn: Bool
            var authMethod: String?
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: Data(json.utf8)), status.loggedIn else {
            self = .loggedOut
            return
        }
        self = status.authMethod == "claude.ai" ? .loggedIn : .loggedInWithoutPlan
    }
}
