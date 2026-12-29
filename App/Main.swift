import AppKit
import KeyboardShortcuts
import SprigCore
import os

@main
@MainActor
enum Main {
    static func main() {
        let app = NSApplication.shared
        #if DEBUG
        if let shot = LookShot.requested {
            let look = LookDelegate(shot: shot)
            app.delegate = look
            withExtendedLifetime(look) { app.run() }
            return
        }
        #endif
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let plan = PlanBackend.live()
    private let settings = Settings()
    /// The Plan or the API key, as chosen in Settings.
    private let backend: ChosenBackend
    private let loginItem = LoginItem()
    private let panel: PanelController
    private let accessibility = AccessibilityPermission()
    private let claudeCode: ClaudeCodeCheck
    private let spotlight = SpotlightHotkey()
    private let folders = FolderAccess()
    private let clipHistory = ClipHistory()
    private let clipboard: ClipboardWatcher
    private let setup: SetupWindow
    private let settingsWindow: SettingsWindow
    private var menuBarIcon: MenuBarIcon?

    override init() {
        let fixes = SystemFixes(plan: plan)
        let apiKeys = KeychainAPIKeyStore()
        backend = ChosenBackend(settings: settings, plan: plan, apiKey: APIKeyBackend(keys: apiKeys))
        claudeCode = ClaudeCodeCheck(plan: plan)
        clipboard = ClipboardWatcher(history: clipHistory, settings: settings)
        let textBridge = SystemTextBridge()
        panel = PanelController(
            backend: backend,
            textBridge: textBridge,
            settings: settings,
            accessibility: accessibility,
            fixes: fixes,
            search: SearchState(desktop: MacDesktop(), finder: SpotlightFileFinder(), settings: settings, usage: UsageLog()),
            clips: ClipListState(history: clipHistory, paster: textBridge),
            watcher: clipboard
        )
        setup = SetupWindow(
            accessibility: accessibility,
            spotlight: spotlight,
            folders: folders,
            claudeCode: claudeCode,
            fixes: fixes,
            backend: backend
        )
        let settingsWindow = SettingsWindow(
            settings: settings,
            loginItem: loginItem,
            backend: backend,
            apiKeys: apiKeys,
            spotlight: spotlight,
            folders: folders,
            clipboard: clipboard,
            clipHistory: clipHistory
        )
        self.settingsWindow = settingsWindow
        // The plan limit's and the API key's problems offer Settings, to switch the Backend.
        fixes.openSettings = { settingsWindow.show() }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBarIcon = MenuBarIcon(
            openSearch: { [weak self] in self?.panel.toggleSearch() },
            openClips: { [weak self] in self?.panel.toggleClips() },
            reopenLast: { [weak self] in self?.panel.reopenLast() },
            canReopenLast: { [weak self] in self?.panel.canReopenLast ?? false },
            openSettings: { [weak self] in self?.settingsWindow.show() },
            loginItem: loginItem
        )
        accessibility.start()
        clipboard.start()
        panel.prepare()
        folders.recheck()
        if setup.isNeeded { setup.show() }
        // On the Plan, so the first Ask's process is already running. It ends with sprig: its
        // input closes. On the API key, no process runs.
        Task { [backend] in await backend.start() }
        Logger.app.notice("backend: \(self.backend.choice.rawValue, privacy: .public)")
        // The Plan needs Claude Code installed and logged in; the setup window offers the fix.
        if backend.choice == .plan {
            Task { [claudeCode, setup] in
                await claudeCode.check()
                if claudeCode.status != .loggedIn { setup.show() }
            }
        }
        // On the press, as Spotlight opens, not on the release.
        KeyboardShortcuts.onKeyDown(for: .mainHotkey) { [weak self] in self?.panel.open() }
        KeyboardShortcuts.onKeyDown(for: .searchHotkey) { [weak self] in self?.panel.toggleSearch() }
        KeyboardShortcuts.onKeyDown(for: .clipsHotkey) { [weak self] in self?.panel.toggleClips() }
        // Each Action's own hotkey, inactive until the user records one in Settings.
        for action in settings.actions.all {
            let id = action.id
            KeyboardShortcuts.onKeyDown(for: .action(id)) { [weak self] in self?.panel.open(running: id) }
        }
        Logger.app.notice("sprig started")
    }
}

extension KeyboardShortcuts.Name {
    /// Opens the Panel. ⌥Space until the user records another one.
    static let mainHotkey = Self("mainHotkey", initial: .init(.space, modifiers: [.option]))

    /// Opens the Panel on Search. ⌘Space until the user records another one; macOS keeps that for
    /// Spotlight until its shortcut is turned off (SpotlightHotkey).
    static let searchHotkey = Self("searchHotkey", initial: .init(.space, modifiers: [.command]))

    /// Opens the Panel on the Clipboard history. None until the user records one.
    static let clipsHotkey = Self("clipsHotkey")

    /// The Action hotkey for the Action `id`, which runs it straight away on the Selection. None
    /// until the user records one. Kept by the Action's id, which survives renames.
    static func action(_ id: Action.ID) -> Self {
        Self("actionHotkey-\(id.rawValue)")
    }
}

extension Logger {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "app.sprig"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let panel = Logger(subsystem: subsystem, category: "panel")
    static let search = Logger(subsystem: subsystem, category: "search")
    static let selection = Logger(subsystem: subsystem, category: "selection")
}
