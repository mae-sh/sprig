import AppKit

/// sprig's icon in the menu bar, with its menu. sprig has no Dock icon (`LSUIElement`), so this
/// is the way to quit it.
@MainActor
final class MenuBarIcon: NSObject, NSMenuItemValidation {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let openSearch: () -> Void
    private let openClips: () -> Void
    private let reopenLast: () -> Void
    private let canReopenLast: () -> Bool
    private let openSettings: () -> Void
    private let loginItem: LoginItem

    /// - Parameters:
    ///   - openSearch: shows the Panel on Search.
    ///   - openClips: shows the Panel on the Clipboard history.
    ///   - reopenLast: shows the Panel on the last Conversation.
    ///   - canReopenLast: whether there is one; the item is disabled when there isn't.
    ///   - openSettings: shows the Settings window.
    ///   - loginItem: Launch at login, ticked when it's really on.
    init(
        openSearch: @escaping () -> Void,
        openClips: @escaping () -> Void,
        reopenLast: @escaping () -> Void,
        canReopenLast: @escaping () -> Bool,
        openSettings: @escaping () -> Void,
        loginItem: LoginItem
    ) {
        self.openSearch = openSearch
        self.openClips = openClips
        self.reopenLast = reopenLast
        self.canReopenLast = canReopenLast
        self.openSettings = openSettings
        self.loginItem = loginItem
        super.init()
        let image = NSImage(systemSymbolName: "leaf", accessibilityDescription: "sprig")
        image?.isTemplate = true
        item.button?.image = image
        let menu = NSMenu()
        let search = NSMenuItem(title: "Search", action: #selector(showSearch), keyEquivalent: "")
        search.target = self
        menu.addItem(search)
        let clips = NSMenuItem(title: "Clipboard History", action: #selector(showClips), keyEquivalent: "")
        clips.target = self
        menu.addItem(clips)
        menu.addItem(.separator())
        let reopen = NSMenuItem(title: "Reopen Last Conversation", action: #selector(reopenLastConversation), keyEquivalent: "")
        reopen.target = self
        menu.addItem(reopen)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        menu.addItem(login)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit sprig", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        item.menu = menu
    }

    @objc private func showSearch() {
        openSearch()
    }

    @objc private func showClips() {
        openClips()
    }

    @objc private func reopenLastConversation() {
        reopenLast()
    }

    @objc private func showSettings() {
        openSettings()
    }

    /// Turns launch at login over. When macOS wants the user's approval first, System Settings
    /// opens at Login Items.
    @objc private func toggleLaunchAtLogin() {
        let on = !loginItem.isOn
        loginItem.set(on)
        if on, loginItem.needsApproval { loginItem.openSystemSettings() }
    }

    /// Asked as the menu opens.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(reopenLastConversation):
            return canReopenLast()
        case #selector(toggleLaunchAtLogin):
            loginItem.refresh()
            menuItem.state = loginItem.isOn ? .on : .off
            return true
        default:
            return true
        }
    }
}
