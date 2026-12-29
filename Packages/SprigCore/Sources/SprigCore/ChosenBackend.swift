import Synchronization

/// The Backend the user chose in Settings, which each new Conversation goes through. With the
/// Plan chosen, the API key is never read; with the API key chosen, no Claude Code process runs,
/// not even the last Conversation's.
@MainActor
public final class ChosenBackend: Backend {
    private let settings: Settings
    private let plan: PlanBackend
    private let apiKey: any Backend
    /// The choice, for API-key sessions to check before each request, off the main actor.
    private let apiKeyChosen: Flag

    public init(settings: Settings, plan: PlanBackend, apiKey: any Backend) {
        self.settings = settings
        self.plan = plan
        self.apiKey = apiKey
        apiKeyChosen = Flag(settings.backend == .apiKey)
    }

    /// The Backend new Conversations take.
    public var choice: BackendChoice { settings.backend }

    /// Gets the chosen Backend ready at launch: the Plan's warm process, when the Plan is chosen.
    public func start() async {
        await apply()
    }

    /// Makes `choice` the Backend from the next Conversation on, keeps it in Settings, and starts
    /// or stops the Plan's warm process to suit.
    public func choose(_ choice: BackendChoice) async {
        settings.backend = choice
        await apply()
    }

    private func apply() async {
        let choice = settings.backend
        apiKeyChosen.isOn = choice == .apiKey
        switch choice {
        case .plan: await plan.warmUp()
        case .apiKey: await plan.coolDown()
        }
    }

    public func openSession() async -> any BackendSession {
        switch settings.backend {
        case .plan:
            return await plan.openSession()
        case .apiKey:
            let session = await apiKey.openSession()
            return APIKeyOnlySession(session) { [apiKeyChosen] in apiKeyChosen.isOn }
        }
    }
}

/// A yes or no that any thread can read.
private final class Flag: Sendable {
    private let value: Mutex<Bool>

    init(_ isOn: Bool) {
        value = Mutex(isOn)
    }

    var isOn: Bool {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// A session on the API key that sends nothing once the Plan is chosen, so the key is never
/// billed while the Plan is the Backend.
private struct APIKeyOnlySession: BackendSession {
    let session: any BackendSession
    let apiKeyChosen: @Sendable () -> Bool

    init(_ session: any BackendSession, apiKeyChosen: @escaping @Sendable () -> Bool) {
        self.session = session
        self.apiKeyChosen = apiKeyChosen
    }

    func send(_ message: String, model: Model) -> AsyncStream<BackendEvent> {
        guard apiKeyChosen() else { return FailedSession(problem: .backendChanged(to: .plan)).send(message, model: model) }
        return session.send(message, model: model)
    }

    func close() {
        session.close()
    }
}
