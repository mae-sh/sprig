import AppKit
import KeyboardShortcuts
import Observation
import SprigCore
import os

/// Whether macOS keeps the Search hotkey for itself, as it does with ⌘Space until Spotlight's
/// shortcut is turned off. Only the user can do that, in System Settings.
@MainActor
@Observable
final class SpotlightHotkey {
    private(set) var isTaken = SpotlightHotkey.read()

    private static func read() -> Bool {
        KeyboardShortcuts.Name.searchHotkey.shortcut?.isTakenBySystem == true
    }

    /// Looks again. Once the hotkey is free, sprig claims it anew: macOS may have turned it down
    /// before.
    func check() {
        let now = Self.read()
        guard now != isTaken else { return }
        isTaken = now
        Logger.app.notice("the Search hotkey is \(now ? "taken by macOS" : "free", privacy: .public)")
        if !now {
            KeyboardShortcuts.disable(.searchHotkey)
            KeyboardShortcuts.enable(.searchHotkey)
        }
    }

    /// Opens System Settings at Keyboard, where Keyboard Shortcuts… is.
    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }
}
