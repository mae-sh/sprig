import AppKit
import SprigCore
import os

/// Shows the Panel fresh from the Main hotkey or an Action hotkey, once its PanelState has read
/// the Selection: next to it, or Spotlight-style on the screen in use when sprig doesn't know where
/// it is. Shows it Spotlight-style, and at once, on Search from the Search hotkey, on the Clipboard
/// history, and on the last Conversation from the menu bar. Hides it on Esc, on losing key status,
/// or on a click into another app. Hiding it doesn't stop an answer.
@MainActor
final class PanelController {
    private let model: PanelModel
    private let panel: Panel
    private let accessibility: AccessibilityPermission
    private let apps: InstalledApps
    private let integrations: AppIntegrations
    /// Goes up with each opening, so one that had to read the Selection first knows when another
    /// has come since.
    private var openings = 0
    /// Clicks in other apps while the Panel shows.
    private var clickAway: Any?

    /// - Parameters:
    ///   - settings: the models the Actions and typed requests run on, and Search's choices.
    ///   - search: Search's Results; the controller keeps its apps up to date.
    ///   - clips: the Clipboard history's list, which `watcher` fills.
    init(
        backend: any Backend,
        textBridge: any TextBridge,
        settings: Settings,
        accessibility: AccessibilityPermission,
        fixes: any Fixes,
        search: SearchState,
        clips: ClipListState,
        watcher: ClipboardWatcher
    ) {
        self.accessibility = accessibility
        let model = PanelModel(
            state: PanelState(backend: backend, textBridge: textBridge, fixes: fixes, settings: settings),
            search: search,
            clips: clips
        )
        self.model = model
        panel = Panel(model: model, watcher: watcher, settings: settings)
        let integrations = AppIntegrations { commands, openInTargets in
            search.appCommands = commands
            search.openInTargets = openInTargets
        }
        self.integrations = integrations
        apps = InstalledApps { found in
            search.apps = found
            integrations.refresh(apps: found, force: true)
        }
        let hide: @MainActor () -> Void = { [weak self] in self?.panel.hide() }
        model.state.hidePanel = hide
        search.hidePanel = hide
        clips.hidePanel = hide
        search.reportFailure = { [weak self] in self?.report($0) }
        search.ask = { [weak self] in self?.ask($0) }
        search.showClips = { [weak self] in self?.turnToClips() }
        panel.onHide = { [weak self] in
            self?.stopWatchingClicks()
            search.panelHid()
        }
        panel.onStop = { model.state.conversation?.stop() }
        panel.onUpArrow = { model.arrowKey(.up) }
        panel.onDownArrow = { model.arrowKey(.down) }
        panel.onNumberKey = { model.numberKey($0) }
        panel.onReturn = { model.returnKey() }
        panel.onCommandReturn = { model.commandReturn() }
        panel.onCommandK = { model.commandK() }
        panel.onEscape = { model.escapeKey() }
        panel.onBackspace = { model.backspaceKey() }
        panel.onTab = { model.tabKey() }
    }

    /// Finds the apps, so they're there when Search first opens.
    func prepare() {
        apps.refresh()
    }

    var canReopenLast: Bool { model.state.canReopenLast }

    /// The Main hotkey, or an Action hotkey for the Action `id`: shows the Panel fresh on the
    /// Selection, with the Action already running if there is one. A Panel already showing hides
    /// first, so the Selection is read from the other app, not from the Panel. An answer still
    /// arriving keeps going, in the last Conversation.
    func open(running id: Action.ID? = nil) {
        if panel.isVisible { panel.hide() }
        accessibility.check()
        let trusted = accessibility.isTrusted
        if !trusted { Logger.panel.notice("hotkey without Accessibility") }
        let app = NSRunningApplication.frontmostOther?.sourceApp
        openings += 1
        let opening = openings
        Task {
            guard await model.state.open(from: app, running: id, accessibilityTrusted: trusted) else { return }
            // Search or the Clipboard history opened while the Selection was being read.
            guard opening == openings else { return }
            show(.ask, beside: model.state.selection?.bounds)
        }
    }

    /// Shows the Panel on the last Conversation.
    func reopenLast() {
        guard model.state.reopenLast() else { return }
        if panel.isVisible { panel.hide() }
        show(.ask)
    }

    /// The Search hotkey: shows the Panel on Search, or hides it when it's there already. The
    /// Selection isn't read, which can take half a second, so it opens at once.
    func toggleSearch() {
        let wasSearching = panel.isVisible && model.face == .search
        if panel.isVisible { panel.hide() }
        guard !wasSearching else { return }
        model.search.runningApps = InstalledApps.runningApps()
        model.search.switches = MacSwitches.current()
        apps.refresh()
        integrations.refresh(apps: model.search.apps)
        model.search.openFresh()
        show(.search)
    }

    /// The Clipboard history's hotkey: shows the Panel on it, or hides it when it's there already.
    func toggleClips() {
        let wasShowing = panel.isVisible && model.face == .clips
        if panel.isVisible { panel.hide() }
        guard !wasShowing else { return }
        openClipsFresh()
        show(.clips)
    }

    /// Says that a Result didn't open or a System command didn't work, in a fresh Search. That can
    /// be minutes later, so a Panel in use isn't taken over.
    private func report(_ failure: String) {
        Logger.search.error("\(failure, privacy: .public)")
        if !panel.isVisible {
            model.search.openFresh(notice: failure)
            show(.search)
        } else if model.face == .search {
            model.search.show(notice: failure)
        }
    }

    /// From Search to the Clipboard history, in the Panel that's showing.
    private func turnToClips() {
        openClipsFresh()
        model.face = .clips
        model.focusInput()
    }

    /// The Panel never activates sprig, so the app to paste into is still in front.
    private func openClipsFresh() {
        accessibility.check()
        model.clips.openFresh(from: NSRunningApplication.frontmostOther?.sourceApp, accessibilityTrusted: accessibility.isTrusted)
    }

    /// From Search to Claude, in the Panel that's showing: asks `text`, or waits for a question
    /// when it's empty. Without the Accessibility permission nothing can be put back, so there's no
    /// app to Insert into, as when the Main hotkey opens it.
    private func ask(_ text: String) {
        accessibility.check()
        model.state.openFresh(app: accessibility.isTrusted ? NSRunningApplication.frontmostOther?.sourceApp : nil)
        model.face = .ask
        if !text.isEmpty { model.state.submit(text) }
        model.focusInput()
    }

    #if DEBUG
    /// Look shots: sets the Panel's faces up with `prepare`, then shows `face` Spotlight-style
    /// without reading the Selection.
    func showForLook(_ face: PanelModel.Face = .ask, _ prepare: @escaping (PanelModel) -> Void) {
        prepare(model)
        // As after the hotkey, where reading the Selection comes between the two.
        Task {
            await Task.yield()
            show(face)
        }
    }
    #endif

    /// Places the Panel, on `face`, beside the Selection's `bounds` when known, else
    /// Spotlight-style, with the caret in the input; it then grows or shrinks to fit what it shows.
    private func show(_ face: PanelModel.Face, beside bounds: CGRect? = nil) {
        openings += 1
        model.face = face
        model.width = face == .ask ? PanelView.askWidth : PanelView.searchWidth
        model.focusInput()
        let screens = NSScreen.screens.map { PanelPlacement.Screen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let size = CGSize(width: model.width, height: PanelView.restingHeight(of: model))
        guard let frame = PanelPlacement.frame(
            size: size,
            screens: screens,
            selection: bounds,
            frontWindow: Self.frontWindow(),
            pointer: NSEvent.mouseLocation
        ) else {
            Logger.panel.error("no screen to show the Panel on")
            return
        }
        let top = CGPoint(x: frame.midX, y: frame.maxY - 1)
        if let screen = screens.first(where: { $0.frame.contains(top) }) {
            model.maxHeight = PanelPlacement.maxHeight(placedAt: frame, on: screen)
        }
        panel.place(frame)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        watchClicks()
    }

    /// Losing key status covers most clicks elsewhere; this catches the rest, such as a click
    /// back into the app that was already frontmost.
    private func watchClicks() {
        guard clickAway == nil else { return }
        clickAway = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel.hide() }
        }
    }

    private func stopWatchingClicks() {
        if let clickAway { NSEvent.removeMonitor(clickAway) }
        clickAway = nil
    }

    /// The frontmost app's frontmost normal window, in the window server's coordinates. Bounds
    /// need no permission; only titles do.
    private static func frontWindow() -> CGRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let front = windows.first {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }
        guard let bounds = front?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }
}
