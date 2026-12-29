import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SprigCore
import os

/// Reads and triggers menu bar items and menu bar extras (status menus) through macOS Accessibility.
enum AppMenuInspector {
    private static let axTimeout: Float = 0.3
    private static let maxDepth = 3
    private static let maxItems = 400

    /// Every enabled leaf menu item of the running app `processID`.
    @concurrent
    static func menuItems(for processID: pid_t) async -> [AppCommand] {
        guard AXIsProcessTrusted() else {
            Logger.search.notice("no Accessibility permission for menu inspection")
            return []
        }
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, axTimeout)
        guard let menuBar = axElement(of: app, kAXMenuBarAttribute) else { return [] }
        let topMenus = axChildren(of: menuBar)
        guard topMenus.count > 1 else { return [] }

        var results: [AppCommand] = []
        // Skip index 0 (the Apple menu ).
        for topItem in topMenus.dropFirst() {
            guard results.count < maxItems else { break }
            guard let topTitle = axString(of: topItem, kAXTitleAttribute), !topTitle.isEmpty else { continue }
            guard let submenu = firstMenuChild(of: topItem) else { continue }
            collectItems(
                from: submenu,
                processID: processID,
                path: [topTitle],
                depth: 1,
                into: &results
            )
        }
        return results
    }

    /// Triggers the menu item at `path` (e.g. `["File", "New Tab"]`) in `processID`.
    @MainActor
    static func triggerMenuItem(processID: pid_t, path: [String]) async throws {
        guard AXIsProcessTrusted() else {
            throw MacDesktop.Failure(errorDescription: "Allow sprig in System Settings › Privacy & Security › Accessibility.")
        }
        guard !path.isEmpty else {
            throw MacDesktop.Failure(errorDescription: "Menu item path was empty.")
        }
        if let running = NSRunningApplication(processIdentifier: processID), !running.isTerminated {
            running.activate()
            try? await Task.sleep(for: .milliseconds(80))
        }
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, axTimeout)
        guard let menuBar = axElement(of: app, kAXMenuBarAttribute) else {
            throw MacDesktop.Failure(errorDescription: "Couldn't read the app's menu bar.")
        }
        guard let target = findMenuItem(in: menuBar, path: path[...]) else {
            throw MacDesktop.Failure(errorDescription: "Menu item “\(path.last ?? "")” isn't available.")
        }
        let status = AXUIElementPerformAction(target, kAXPressAction as CFString)
        guard status == .success else {
            throw MacDesktop.Failure(errorDescription: "macOS refused to trigger “\(path.last ?? "")”.")
        }
    }

    /// Triggers an item inside a menu-bar-extra app's status menu.
    @MainActor
    static func triggerMenuBarExtra(bundleID: String, itemTitle: String) async throws {
        guard AXIsProcessTrusted() else {
            throw MacDesktop.Failure(errorDescription: "Allow sprig in System Settings › Privacy & Security › Accessibility.")
        }
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            throw MacDesktop.Failure(errorDescription: "The app isn't running.")
        }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let extrasBar = axElement(of: app, "AXExtrasMenuBar"),
              let statusItem = axChildren(of: extrasBar).first
        else {
            throw MacDesktop.Failure(errorDescription: "Couldn't find its menu bar icon.")
        }

        // Open the status item's menu.
        let pressStatus = AXUIElementPerformAction(statusItem, kAXPressAction as CFString)
        guard pressStatus == .success else {
            throw MacDesktop.Failure(errorDescription: "Couldn't open its menu bar menu.")
        }

        // Wait briefly for the menu to appear, then locate and press the target item.
        let needle = itemTitle.lowercased()
        let deadline = ContinuousClock.now + .milliseconds(800)
        var targetItem: AXUIElement?
        while ContinuousClock.now < deadline {
            if let menu = firstMenuChild(of: statusItem) ?? firstMenuChild(of: extrasBar) {
                for item in axChildren(of: menu) {
                    if let title = axString(of: item, kAXTitleAttribute),
                       title.lowercased() == needle,
                       axBool(of: item, kAXEnabledAttribute) != false {
                        targetItem = item
                        break
                    }
                }
                if targetItem != nil { break }
            }
            try? await Task.sleep(for: .milliseconds(25))
        }

        guard let targetItem else {
            // Close the menu if we didn't find the item.
            _ = AXUIElementPerformAction(statusItem, kAXCancelAction as CFString)
            throw MacDesktop.Failure(errorDescription: "“\(itemTitle)” isn't available right now.")
        }
        let result = AXUIElementPerformAction(targetItem, kAXPressAction as CFString)
        guard result == .success else {
            throw MacDesktop.Failure(errorDescription: "Couldn't trigger “\(itemTitle)”.")
        }
    }

    /// Returns true if the running app `bundleID` currently has at least one visible window.
    @MainActor
    static func hasVisibleWindow(bundleID: String) -> Bool {
        guard AXIsProcessTrusted(),
              let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        else { return false }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement]
        else { return false }
        return !windows.isEmpty
    }

    // MARK: Traversal helpers

    private nonisolated static func collectItems(
        from menu: AXUIElement,
        processID: pid_t,
        path: [String],
        depth: Int,
        into results: inout [AppCommand]
    ) {
        for item in axChildren(of: menu) {
            guard results.count < maxItems else { return }
            guard let title = axString(of: item, kAXTitleAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty
            else { continue }
            guard axBool(of: item, kAXEnabledAttribute) != false else { continue }
            // Skip macOS auto-injected dictation/emoji/help search rows.
            if title == "Start Dictation…" || title == "Emoji & Symbols" { continue }

            let nextPath = path + [title]
            if let submenu = firstMenuChild(of: item) {
                if depth < maxDepth {
                    collectItems(from: submenu, processID: processID, path: nextPath, depth: depth + 1, into: &results)
                }
                continue
            }

            let shortcut = shortcutDisplay(of: item)
            let breadcrumb = path.joined(separator: " › ")
            let idPath = nextPath.joined(separator: "/")
            results.append(AppCommand(
                id: "menu.\(processID).\(idPath)",
                title: title,
                detail: breadcrumb,
                kind: shortcut,
                verb: "Run",
                keywords: [breadcrumb],
                symbol: "menubar.rectangle",
                group: .commands,
                operation: .appMenuItem(processID: processID, path: nextPath),
                searchableAtTopLevel: false
            ))
        }
    }

    private nonisolated static func findMenuItem(in container: AXUIElement, path: ArraySlice<String>) -> AXUIElement? {
        guard let head = path.first else { return nil }
        let rest = path.dropFirst()
        for child in axChildren(of: container) {
            guard axString(of: child, kAXTitleAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) == head else {
                continue
            }
            if rest.isEmpty { return child }
            if let submenu = firstMenuChild(of: child),
               let found = findMenuItem(in: submenu, path: rest) {
                return found
            }
        }
        return nil
    }

    private nonisolated static func firstMenuChild(of element: AXUIElement) -> AXUIElement? {
        for child in axChildren(of: element) {
            if axString(of: child, kAXRoleAttribute) == kAXMenuRole {
                return child
            }
        }
        return nil
    }

    private nonisolated static func axChildren(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement]
        else { return [] }
        return children
    }

    private nonisolated static func axElement(of element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private nonisolated static func axString(of element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private nonisolated static func axBool(of element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private nonisolated static func axInt(of element: AXUIElement, _ attribute: String) -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.intValue
    }

    /// Formats a menu item's keyboard shortcut (e.g. `⇧⌘P`) if Accessibility exposes one.
    private nonisolated static func shortcutDisplay(of item: AXUIElement) -> String? {
        let key: String
        if let cmdChar = axString(of: item, kAXMenuItemCmdCharAttribute), !cmdChar.isEmpty {
            key = cmdChar.uppercased()
        } else if let virtualKey = axInt(of: item, kAXMenuItemCmdVirtualKeyAttribute),
                  let mapped = virtualKeyGlyph(virtualKey) {
            key = mapped
        } else {
            return nil
        }
        let mods = axInt(of: item, kAXMenuItemCmdModifiersAttribute) ?? 0
        var prefix = ""
        if mods & (1 << 2) != 0 { prefix += "⌃" }
        if mods & (1 << 1) != 0 { prefix += "⌥" }
        if mods & (1 << 0) != 0 { prefix += "⇧" }
        if mods & (1 << 3) == 0 { prefix += "⌘" }
        return prefix + key
    }

    private nonisolated static func virtualKeyGlyph(_ keyCode: Int) -> String? {
        switch keyCode {
        case kVK_Return, kVK_ANSI_KeypadEnter: "↩"
        case kVK_Tab: "⇥"
        case kVK_Space: "Space"
        case kVK_Delete: "⌫"
        case kVK_ForwardDelete: "⌦"
        case kVK_Escape: "⎋"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_UpArrow: "↑"
        case kVK_DownArrow: "↓"
        default: nil
        }
    }
}
