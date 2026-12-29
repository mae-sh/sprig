import AppKit
import SprigCore
import os

/// The real Fixes: Claude Code's install page, Terminal running its login, sprig's Settings and
/// System Settings.
@MainActor
final class SystemFixes: Fixes {
    static let installPage = URL(string: "https://code.claude.com/docs/en/setup")!

    private let plan: PlanBackend
    /// Opens sprig's Settings; set at launch. While it's nil the fix isn't offered.
    var openSettings: (() -> Void)?

    init(plan: PlanBackend) {
        self.plan = plan
    }

    /// Whether sprig can carry out `fix` now.
    func canPerform(_ fix: Fix) -> Bool {
        fix != .openSettings || openSettings != nil
    }

    func perform(_ fix: Fix) {
        Logger.app.notice("fix: \(fix.title, privacy: .public)")
        switch fix {
        case .installClaudeCode: NSWorkspace.shared.open(Self.installPage)
        case .logIn: Task { await logIn() }
        case .openSettings: openSettings?()
        case .openAccessibilitySettings: AccessibilityPermission.request()
        // Stays in the Panel: PanelState sends the message again.
        case .retry: break
        }
    }

    /// Opens Terminal running `claude auth login`, through a script file Terminal opens and runs.
    private func logIn() async {
        let claude = await plan.claudeExecutable()?.path
        let command = claude.map { "'" + $0.replacingOccurrences(of: "'", with: #"'\''"#) + "'" } ?? "claude"
        let script = """
            #!/bin/sh
            # Written by sprig to log in to Claude Code, so sprig can use your Claude plan.
            # The Plan's login, not an API key.
            unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL
            exec \(command) auth login

            """
        let file = FileManager.default.temporaryDirectory.appending(path: "sprig-claude-login.command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            _ = try await NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            Logger.app.error("couldn't open Terminal to log in: \(error.localizedDescription, privacy: .public)")
        }
    }
}
