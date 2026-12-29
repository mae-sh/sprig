import Observation
import SprigCore
import os

/// Whether Claude Code is installed and logged in, which the Plan needs, as the setup window shows
/// it. Once it turns ready, the warm process is replaced: one started before the login may hold on
/// to having none.
@MainActor
@Observable
final class ClaudeCodeCheck {
    /// Nil until the first check answers.
    private(set) var status: ClaudeCodeStatus?

    @ObservationIgnored private let plan: PlanBackend
    @ObservationIgnored private var checking = false

    init(plan: PlanBackend) {
        self.plan = plan
    }

    func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let now = await plan.claudeCodeStatus()
        let before = status
        guard now != before else { return }
        status = now
        Logger.app.notice("Claude Code is \(String(describing: now), privacy: .public)")
        if now == .loggedIn, before != nil {
            await plan.replaceWarmProcess()
        }
    }
}
