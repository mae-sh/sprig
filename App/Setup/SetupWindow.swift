import AppKit
import SprigCore
import SwiftUI

/// The setup window. It opens on the first launch and on every launch without the Accessibility
/// permission or, on the Plan, a logged-in Claude Code, says why sprig needs them, and offers the
/// fix for each. It also opens once for what Search needs: its hotkey, which macOS keeps for
/// Spotlight, and the folders macOS protects. While it's open it looks at the permission once a second and at Claude Code every
/// few seconds, so a switch turned on in System Settings or a login in Terminal shows here at once.
/// With the API key as the Backend, Claude Code isn't needed, so its step is left out.
@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    private let accessibility: AccessibilityPermission
    private let spotlight: SpotlightHotkey
    private let folders: FolderAccess
    private let claudeCode: ClaudeCodeCheck
    private let fixes: SystemFixes
    private let backend: ChosenBackend
    private var window: NSWindow?
    private var timer: Timer?
    private var ticks = 0

    /// Set once the window has been closed, so a later launch with the permission skips it.
    private static let seenKey = "setupSeen"
    /// The same, for the steps about Search, which came later.
    private static let searchSeenKey = "searchSetupSeen"

    init(
        accessibility: AccessibilityPermission,
        spotlight: SpotlightHotkey,
        folders: FolderAccess,
        claudeCode: ClaudeCodeCheck,
        fixes: SystemFixes,
        backend: ChosenBackend
    ) {
        self.accessibility = accessibility
        self.spotlight = spotlight
        self.folders = folders
        self.claudeCode = claudeCode
        self.fixes = fixes
        self.backend = backend
    }

    var isNeeded: Bool {
        let defaults = UserDefaults.standard
        return !defaults.bool(forKey: Self.seenKey) || !accessibility.isTrusted
            || (spotlight.isTaken || folders.state != .allowed) && !defaults.bool(forKey: Self.searchSeenKey)
    }

    func show() {
        accessibility.check()
        spotlight.check()
        if backend.choice == .plan { Task { await claudeCode.check() } }
        let window = self.window ?? make()
        self.window = window
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// `claude auth status` starts a process, so Claude Code is asked every third second, and only
    /// until it's ready. The folders are looked at as often.
    private func tick() {
        accessibility.check()
        spotlight.check()
        ticks += 1
        if ticks % 3 == 0 { folders.recheck() }
        if ticks % 3 == 0, backend.choice == .plan, claudeCode.status != .loggedIn {
            Task { await claudeCode.check() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        UserDefaults.standard.set(true, forKey: Self.searchSeenKey)
        window?.delegate = nil
        window = nil
    }

    private func make() -> NSWindow {
        let view = SetupView(accessibility: accessibility, spotlight: spotlight, folders: folders, claudeCode: claudeCode, fixes: fixes, backend: backend) { [weak self] in
            self?.window?.close()
        }
        let content = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: content)
        window.title = "Set up sprig"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Sized to the content first, so it opens in the middle of the screen.
        window.setContentSize(content.view.fittingSize)
        window.center()
        return window
    }
}

private struct SetupView: View {
    let accessibility: AccessibilityPermission
    let spotlight: SpotlightHotkey
    let folders: FolderAccess
    let claudeCode: ClaudeCodeCheck
    let fixes: SystemFixes
    let backend: ChosenBackend
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "leaf")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                Text("Welcome to sprig")
                    .font(.title.bold())
            }
            Text("Press ⌘Space to open apps and files and ask Claude. Press ⌥Space to work with the text you've selected, in any app.")
            Text("To read what you've selected, and to paste answers and rewrites back, sprig needs the Accessibility permission. It uses it only when you press a sprig hotkey. Without it, sprig still answers the questions you type.")
            status
            if !accessibility.isTrusted {
                Button("Allow Accessibility…") { AccessibilityPermission.request() }
                    .buttonStyle(.glassProminent)
                Text("Turn on sprig in System Settings › Privacy & Security › Accessibility; this window notices within a second. If sprig is on the list already but still isn't allowed, select it, remove it with −, and allow it again.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Divider()
            if spotlight.isTaken {
                problemLabel("Spotlight is still using ⌘Space.")
                Button("Open Keyboard Settings") { SpotlightHotkey.openSettings() }
                    .buttonStyle(.glassProminent)
                Text("Click Keyboard Shortcuts…, choose Spotlight, and turn off Show Spotlight search. You can also pick another hotkey in sprig's Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Label("The Search hotkey is ready.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.headline)
            }
            if folders.state == .allowed {
                Label("Search finds files in all your folders.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.headline)
            } else {
                problemLabel("Search can't see all your files yet.")
                FolderAccessButton(folders: folders)
                    .buttonStyle(.glassProminent)
                Text("macOS asks once each for Desktop, Documents, Downloads and iCloud Drive. sprig only looks up file names there.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Divider()
            if backend.choice == .plan {
                Text("sprig answers through your Claude plan, using Claude Code, so it costs nothing extra. Claude Code has to be installed and logged in.")
                claudeCodeStatus
                claudeCodeFix
            } else {
                Text("sprig answers through your API key, as chosen in Settings, so Claude Code isn't needed.")
            }
            HStack {
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(28)
        .padding(.top, 8)
        .frame(width: 480)
    }

    @ViewBuilder private var claudeCodeStatus: some View {
        switch claudeCode.status {
        case nil:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking Claude Code…")
            }
            .foregroundStyle(.secondary)
            .font(.headline)
        case .missing:
            problemLabel("Claude Code isn't installed.")
        case .loggedOut:
            problemLabel("Claude Code is installed but logged out.")
        case .loggedInWithoutPlan:
            problemLabel("Claude Code is logged in without a Claude plan, so it would bill an API account.")
        case .loggedIn:
            Label("Claude Code is installed and logged in.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.headline)
        }
    }

    @ViewBuilder private var claudeCodeFix: some View {
        switch claudeCode.status {
        case .missing:
            Button(Fix.installClaudeCode.title) { fixes.perform(.installClaudeCode) }
                .buttonStyle(.glassProminent)
            Text("Follow the install page, then log in. This window notices within a few seconds.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .loggedOut, .loggedInWithoutPlan:
            Button(Fix.logIn.title) { fixes.perform(.logIn) }
                .buttonStyle(.glassProminent)
            Text("Terminal opens and runs claude auth login. Log in with your Claude account there; this window notices within a few seconds.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case nil, .loggedIn:
            EmptyView()
        }
    }

    private func problemLabel(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle.fill")
            .foregroundStyle(.orange)
            .font(.headline)
    }

    private var status: some View {
        Label(
            accessibility.isTrusted ? "Accessibility is allowed." : "Accessibility isn't allowed yet.",
            systemImage: accessibility.isTrusted ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        )
        .foregroundStyle(accessibility.isTrusted ? .green : .orange)
        .font(.headline)
    }
}
