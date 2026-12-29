import AppKit
import ApplicationServices
import Observation
import os

/// Whether sprig has the Accessibility permission, which reading the Selection and putting text
/// back both need. It's read again when macOS says the Accessibility list changed, and whenever
/// `check()` is called.
@MainActor
@Observable
final class AccessibilityPermission {
    private(set) var isTrusted = AXIsProcessTrusted()

    /// macOS posts this whenever an app is added to or removed from the Accessibility list.
    private static let listChanged = Notification.Name("com.apple.accessibility.api")
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    func start() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: Self.listChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.listChanged() }
        }
    }

    func check() {
        let now = AXIsProcessTrusted()
        guard now != isTrusted else { return }
        isTrusted = now
        Logger.app.notice("Accessibility is \(now ? "allowed" : "not allowed", privacy: .public)")
    }

    /// The list can change a moment before `AXIsProcessTrusted` gives the new answer, so look
    /// again shortly after.
    private func listChanged() {
        check()
        Task {
            for delay in [300, 1000] {
                try? await Task.sleep(for: .milliseconds(delay))
                check()
            }
        }
    }

    /// Asks for the permission: macOS's own prompt the first time, and the Accessibility list in
    /// System Settings once that has been answered.
    static func request() {
        Logger.app.notice("asking for Accessibility")
        let prompt = "AXTrustedCheckOptionPrompt" as CFString
        if !AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) { openSettings() }
    }

    /// Opens System Settings > Privacy & Security > Accessibility.
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
