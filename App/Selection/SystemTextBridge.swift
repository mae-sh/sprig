import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SprigCore
import os

/// The real TextBridge (ADR-0002). It reads the Selection through Accessibility, falls back to a
/// simulated ⌘C in apps that don't expose it, and puts text back with a simulated ⌘V. Every
/// temporary use of the clipboard is undone afterwards. Without the Accessibility permission
/// there is no Selection and nothing is put back.
///
/// Call it while the Panel isn't key: the keys it presses go to the key window.
@MainActor
final class SystemTextBridge: TextBridge {
    /// How long a call into another app's Accessibility waits for an answer.
    private static let timeout: Float = 0.25
    /// How long the other app gets to answer ⌘C.
    private static let copyWait = Duration.milliseconds(300)
    /// How long the other app gets to read the clipboard after ⌘V before it's restored. Apps
    /// don't say when they've read it.
    private static let pasteWait = Duration.milliseconds(400)
    /// How long a source app that isn't frontmost gets to come forward before pasting.
    private static let activationWait = Duration.seconds(1)

    func readSelection() async -> Selection? {
        guard AXIsProcessTrusted() else {
            Logger.selection.notice("no Accessibility permission, so no Selection")
            return nil
        }
        guard let app = NSRunningApplication.frontmostOther else { return nil }
        let source = app.sourceApp
        switch Self.read(in: app.processIdentifier) {
        case .selected(let text, let editable, let bounds):
            Logger.selection.debug("read \(text.count) characters through Accessibility from \(source.name ?? "?", privacy: .public)")
            return Selection(text: text, isEditable: editable, bounds: bounds, app: source)
        case .nothingSelected where !Self.isElectron(app):
            return nil
        case .nothingSelected, .unreadable:
            break
        }
        guard let text = await copySelection() else { return nil }
        Logger.selection.debug("read \(text.count) characters by copying from \(source.name ?? "?", privacy: .public)")
        return Selection(text: text, isEditable: nil, bounds: nil, app: source)
    }

    func replaceSelection(_ selection: Selection, with text: String) async {
        await paste(text, in: selection.app)
    }

    func insert(_ text: String, in app: SourceApp) async {
        await paste(text, in: app)
    }

    func insert(_ text: String, after selection: Selection) async {
        await paste(text, in: selection.app, afterSelection: true)
    }

    func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: Reading through Accessibility

    private enum Reading {
        case selected(String, editable: Bool, bounds: CGRect?)
        /// The focused element is text and its selected range is empty.
        case nothingSelected
        /// No focused element, or it doesn't expose its selection.
        case unreadable
    }

    /// The focused element's selected text. An empty range from a text element is trusted, so a
    /// plain Ask in a native app doesn't press ⌘C, which would beep with nothing to copy.
    private static func read(in pid: pid_t) -> Reading {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard let focused = element(of: app, kAXFocusedUIElementAttribute) else { return .unreadable }
        AXUIElementSetMessagingTimeout(focused, timeout)
        let range = value(of: focused, kAXSelectedTextRangeAttribute).flatMap { axValue($0, .cfRange) }
        if let text = value(of: focused, kAXSelectedTextAttribute) as? String, !isBlank(text) {
            // Read-only only when Accessibility says the text can't be set.
            let editable = isSettable(focused, kAXSelectedTextAttribute) || isSettable(focused, kAXValueAttribute)
            return .selected(text, editable: editable, bounds: range.flatMap { bounds(of: $0, in: focused) })
        }
        var selected = CFRange()
        if let range, AXValueGetValue(range, .cfRange, &selected), selected.length == 0 { return .nothingSelected }
        return .unreadable
    }

    /// Where the range's text is on screen, in the window server's coordinates.
    private static func bounds(of range: AXValue, in element: AXUIElement) -> CGRect? {
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &result) == .success,
              let result, let rectValue = axValue(result, .cgRect)
        else { return nil }
        var rect = CGRect.null
        guard AXValueGetValue(rectValue, .cgRect, &rect), !rect.isEmpty else { return nil }
        return rect
    }

    private static func value(of element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func element(of element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(of: element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func axValue(_ value: CFTypeRef, _ type: AXValueType) -> AXValue? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        return AXValueGetType(axValue) == type ? axValue : nil
    }

    private static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    /// Electron apps' Accessibility often doesn't follow their editors' selection (VS Code's, for
    /// one), so an empty answer from one isn't trusted.
    private static func isElectron(_ app: NSRunningApplication) -> Bool {
        guard let bundle = app.bundleURL else { return false }
        let framework = bundle.appending(path: "Contents/Frameworks/Electron Framework.framework")
        return FileManager.default.fileExists(atPath: framework.path(percentEncoded: false))
    }

    // MARK: Copying and pasting

    /// Presses ⌘C in the frontmost app and takes the text it copies, then puts the clipboard back.
    private func copySelection() async -> String? {
        let pasteboard = NSPasteboard.general
        Clipboard.borrow()
        defer { Clipboard.giveBack() }
        let snapshot = Clipboard.Snapshot(of: pasteboard)
        let before = pasteboard.changeCount
        Self.press(kVK_ANSI_C)
        let clock = ContinuousClock()
        let deadline = clock.now + Self.copyWait
        var copied: String?
        // An app can clear the pasteboard a moment before it writes the text.
        while clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
            if pasteboard.changeCount != before, let text = pasteboard.string(forType: .string) {
                copied = text
                break
            }
        }
        // Whatever the app copied, the user's clipboard goes back.
        if pasteboard.changeCount != before { snapshot.restore(to: pasteboard) }
        guard let copied, !Self.isBlank(copied) else { return nil }
        return copied
    }

    /// Brings `app` forward if it isn't already, presses ⌘V with `text` on the clipboard, then
    /// puts the clipboard back. `afterSelection` collapses what's selected to its end first, so
    /// the text goes after it instead of over it.
    private func paste(_ text: String, in app: SourceApp, afterSelection: Bool = false) async {
        guard let running = await Self.ready(app) else { return }
        if afterSelection { Self.collapseSelection(in: running) }
        let pasteboard = NSPasteboard.general
        Clipboard.borrow()
        defer { Clipboard.giveBack() }
        let snapshot = Clipboard.Snapshot(of: pasteboard)
        let written = Clipboard.writeTemporarily(text, to: pasteboard)
        Self.press(kVK_ANSI_V)
        try? await Task.sleep(for: Self.pasteWait)
        snapshot.restore(to: pasteboard, ifUnchangedSince: written)
    }

    /// `app`, in front and ready to be pasted into, or nil when it can't be.
    private static func ready(_ app: SourceApp) async -> NSRunningApplication? {
        guard AXIsProcessTrusted() else {
            Logger.selection.notice("no Accessibility permission, so nothing pasted")
            return nil
        }
        guard let running = NSRunningApplication(processIdentifier: app.processID), !running.isTerminated else {
            Logger.selection.error("\(app.name ?? "the source app", privacy: .public) has quit; nothing pasted")
            return nil
        }
        guard await bringForward(running) else {
            Logger.selection.error("\(app.name ?? "the source app", privacy: .public) didn't come forward; nothing pasted")
            return nil
        }
        return running
    }

    private static func bringForward(_ app: NSRunningApplication) async -> Bool {
        if app.isActive { return true }
        app.activate()
        let clock = ContinuousClock()
        let deadline = clock.now + activationWait
        while !app.isActive, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return app.isActive
    }

    /// Moves the caret to the end of what's selected in `app`'s focused element by pressing →,
    /// which collapses a selection to its end in text views, browsers and Electron editors. When
    /// Accessibility says nothing is selected any more (the user clicked elsewhere since), the
    /// caret stays; Electron apps' answer isn't trusted (see `isElectron`).
    private static func collapseSelection(in app: NSRunningApplication) {
        if case .nothingSelected = read(in: app.processIdentifier), !isElectron(app) { return }
        // As a real arrow key comes, and without ⇧, which would extend the selection instead.
        press(kVK_RightArrow, flags: [.maskNumericPad, .maskSecondaryFn])
    }

    /// Presses `key` (a virtual key code) with `flags`, ⌘ unless told otherwise, in the frontmost
    /// app. The event carries only `flags`, so keys the user still holds from the hotkey, such as
    /// ⌥, don't change it.
    private static func press(_ key: Int, flags: CGEventFlags = .maskCommand) {
        let source = CGEventSource(stateID: .combinedSessionState)
        // Keeps the user's own key presses from mixing into the posted ones for a moment.
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cgSessionEventTap)
        }
    }
}

/// Clips are pasted as Inserts are, but stay on the clipboard afterwards, as after a copy.
extension SystemTextBridge: ClipPaster {
    func copy(_ clip: Clip) {
        Clipboard.write(clip, to: .general)
    }

    func paste(_ clip: Clip, in app: SourceApp) async {
        copy(clip)
        guard await Self.ready(app) != nil else { return }
        Self.press(kVK_ANSI_V)
    }
}
