import Observation
import ServiceManagement
import os

/// Launch at login, through the system's login-item service (`SMAppService`). macOS keeps this, not
/// sprig's settings: it is the truth about whether sprig opens at login, and the user can change it
/// in System Settings, so it's read again whenever the menu or Settings shows it.
@MainActor
@Observable
final class LoginItem {
    private(set) var isOn = false
    /// macOS wants the user to allow sprig in System Settings › General › Login Items.
    private(set) var needsApproval = false
    /// Why the last change didn't take, if it didn't.
    private(set) var warning: String?

    init() {
        refresh()
    }

    func refresh() {
        let status = SMAppService.mainApp.status
        isOn = status == .enabled
        needsApproval = status == .requiresApproval
    }

    func set(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            warning = nil
        } catch {
            warning = "macOS said no: \(error.localizedDescription)"
            Logger.app.error("couldn't turn launch at login \(on ? "on" : "off", privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        refresh()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
