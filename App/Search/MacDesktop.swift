import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SprigCore
import os

/// The real Desktop: opens things as Finder would, and carries out the System and app commands.
@MainActor
final class MacDesktop: Desktop {
    func open(_ url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        if url.isFileURL, url.pathExtension == "app" {
            try await reopenApp(at: url)
        } else {
            _ = try await NSWorkspace.shared.open(url, configuration: configuration)
        }
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func run(_ command: SystemCommand) async throws {
        Logger.search.notice("running \(command.rawValue, privacy: .public)")
        switch command {
        case .lock: try lockScreen()
        case .sleep: try await Self.run("/usr/bin/pmset", ["sleepnow"])
        // Finder calls emptying an empty Bin an error.
        case .emptyBin: try await tell("Finder", "if (count of items of trash) > 0 then empty trash")
        case .restart: try await tell("System Events", "restart")
        case .shutDown: try await tell("System Events", "shut down")
        case .logOut: try await tell("System Events", "log out")
        }
    }

    func toggle(_ setting: SystemSwitch.Setting) async throws {
        Logger.search.notice("switching \(setting.rawValue, privacy: .public)")
        switch setting {
        case .darkMode: try await tell("System Events", "tell appearance preferences to set dark mode to not dark mode")
        case .hidesDock: try await tell("System Events", "tell dock preferences to set autohide to not autohide")
        case .hidesMenuBar: try await tell("System Events", "tell dock preferences to set autohide menu bar to not autohide menu bar")
        default: try await MacSwitches.toggle(setting)
        }
    }

    func run(_ command: AppCommand, input: String?) async throws {
        Logger.search.notice("running app command \(command.id, privacy: .public)")
        switch command.operation {
        case .openURL(let url):
            try await open(url)
        case .openURLTemplate(let prefix, let suffix, let emptyFallback):
            let url: URL
            if let input, !input.isEmpty {
                let encoded = AppIntegrations.percentEncodeQueryValue(input)
                guard let built = URL(string: prefix + encoded + suffix) else {
                    throw Failure(errorDescription: "Couldn't build the link.")
                }
                url = built
            } else if let emptyFallback {
                url = emptyFallback
            } else {
                throw Failure(errorDescription: "Type something first.")
            }
            try await open(url)
        case .reopenApp(let appURL, let fallbackMenuBarItem):
            try await reopenApp(at: appURL, fallbackMenuBarItem: fallbackMenuBarItem)
        case .menuBarExtra(let bundleID, _, let itemTitle):
            try await AppMenuInspector.triggerMenuBarExtra(bundleID: bundleID, itemTitle: itemTitle)
        case .globalShortcut(let bundleID, let appURL, let shortcut, let fallbackMenuBarItem):
            try await triggerGlobalShortcut(
                bundleID: bundleID,
                appURL: appURL,
                shortcut: shortcut,
                fallbackMenuBarItem: fallbackMenuBarItem
            )
        case .shell(let executable, let arguments, let appendInput, let activateApp):
            var args = arguments
            if appendInput, let input, !input.isEmpty {
                args.append(input)
            }
            try await Self.run(executable, args)
            if let activateApp {
                try? await reopenApp(at: activateApp)
            }
        case .appleScript(let app, let script, let activate):
            let full = activate ? "activate\n\(script)" : script
            try await tell(app, full)
        case .openInApp(let target, let appURL):
            try await openFile(target, in: appURL)
        case .appMenuItem(let processID, let path):
            try await AppMenuInspector.triggerMenuItem(processID: processID, path: path)
        case .controlApp(let processID, let name, let action):
            try controlApp(processID: processID, name: name, action: action)
        case .shortcut(let name):
            try await Self.run("/usr/bin/shortcuts", ["run", name])
        case .copy(let text):
            copy(text)
        case .browseCommands, .browseAppMenu:
            break
        }
    }

    func menuItems(for processID: Int32) async -> [AppCommand] {
        await AppMenuInspector.menuItems(for: processID)
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    // MARK: App launching & control

    /// Opens an app, or reopens its main window when it's already running. Accessory/tray apps that
    /// hide their window on close can supply `fallbackMenuBarItem` to click their status item if
    /// `openApplication` didn't bring a window forward.
    private func reopenApp(at url: URL, fallbackMenuBarItem: String? = nil) async throws {
        let bundleID = Bundle(url: url)?.bundleIdentifier
        let wasRunning = bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first } != nil

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)

        if wasRunning, let bundleID, let fallbackMenuBarItem {
            try? await Task.sleep(for: .milliseconds(120))
            if !AppMenuInspector.hasVisibleWindow(bundleID: bundleID) {
                try? await AppMenuInspector.triggerMenuBarExtra(bundleID: bundleID, itemTitle: fallbackMenuBarItem)
            }
        }
    }

    /// Opens `target` inside `appURL`, using Finder reveal for Finder and `NSWorkspace` otherwise.
    private func openFile(_ target: URL, in appURL: URL) async throws {
        let bundleID = Bundle(url: appURL)?.bundleIdentifier
        if bundleID == "com.apple.finder" {
            reveal(target)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.open([target], withApplicationAt: appURL, configuration: configuration)
    }

    private func controlApp(processID: Int32, name: String, action: AppCommand.AppControl) throws {
        guard let running = NSRunningApplication(processIdentifier: processID), !running.isTerminated else {
            throw Failure(errorDescription: "\(name) isn't running.")
        }
        switch action {
        case .focus:
            running.activate()
        case .hide:
            running.hide()
        case .quit:
            if !running.terminate() {
                throw Failure(errorDescription: "\(name) didn't quit.")
            }
        case .forceQuit:
            if !running.forceTerminate() {
                throw Failure(errorDescription: "Couldn't force quit \(name).")
            }
        }
    }

    // MARK: Global Shortcuts

    /// Ensures `bundleID` is running and posts `shortcut` (such as `CmdOrCtrl+Shift+Space`),
    /// falling back to `fallbackMenuBarItem` if the shortcut string cannot be parsed.
    private func triggerGlobalShortcut(
        bundleID: String,
        appURL: URL,
        shortcut: String,
        fallbackMenuBarItem: String?
    ) async throws {
        guard AXIsProcessTrusted() else {
            throw Failure(errorDescription: "Allow sprig in System Settings › Privacy & Security › Accessibility.")
        }
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            try? await Task.sleep(for: .milliseconds(500))
        }
        if let parsed = Self.parseGlobalShortcut(shortcut) {
            // Brief yield so sprig's Panel finishes hiding before the global hotkey fires.
            try? await Task.sleep(for: .milliseconds(50))
            Self.postKey(parsed.keyCode, flags: parsed.flags)
            return
        }
        if let fallbackMenuBarItem {
            try await AppMenuInspector.triggerMenuBarExtra(bundleID: bundleID, itemTitle: fallbackMenuBarItem)
            return
        }
        throw Failure(errorDescription: "Couldn't read shortcut \"\(shortcut)\".")
    }

    /// Parses a `global-hotkey` shortcut string (such as `CmdOrCtrl+Shift+Space` or `Alt+Shift+K`).
    static func parseGlobalShortcut(_ shortcut: String) -> (keyCode: CGKeyCode, flags: CGEventFlags)? {
        let parts = shortcut.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let keyPart = parts.last, let keyCode = keyCode(for: keyPart) else { return nil }
        var flags: CGEventFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "cmdorctrl", "commandorcontrol", "cmd", "command", "super", "meta":
                flags.insert(.maskCommand)
            case "shift":
                flags.insert(.maskShift)
            case "alt", "option":
                flags.insert(.maskAlternate)
            case "ctrl", "control":
                flags.insert(.maskControl)
            default:
                return nil
            }
        }
        return (keyCode, flags)
    }

    private static func keyCode(for name: String) -> CGKeyCode? {
        let key = name.hasPrefix("key") && name.count == 4 ? String(name.dropFirst(3)) :
                  name.hasPrefix("digit") && name.count == 6 ? String(name.dropFirst(5)) : name
        switch key {
        case "space": return CGKeyCode(kVK_Space)
        case "enter", "return": return CGKeyCode(kVK_Return)
        case "tab": return CGKeyCode(kVK_Tab)
        case "escape", "esc": return CGKeyCode(kVK_Escape)
        case "a": return CGKeyCode(kVK_ANSI_A)
        case "b": return CGKeyCode(kVK_ANSI_B)
        case "c": return CGKeyCode(kVK_ANSI_C)
        case "d": return CGKeyCode(kVK_ANSI_D)
        case "e": return CGKeyCode(kVK_ANSI_E)
        case "f": return CGKeyCode(kVK_ANSI_F)
        case "g": return CGKeyCode(kVK_ANSI_G)
        case "h": return CGKeyCode(kVK_ANSI_H)
        case "i": return CGKeyCode(kVK_ANSI_I)
        case "j": return CGKeyCode(kVK_ANSI_J)
        case "k": return CGKeyCode(kVK_ANSI_K)
        case "l": return CGKeyCode(kVK_ANSI_L)
        case "m": return CGKeyCode(kVK_ANSI_M)
        case "n": return CGKeyCode(kVK_ANSI_N)
        case "o": return CGKeyCode(kVK_ANSI_O)
        case "p": return CGKeyCode(kVK_ANSI_P)
        case "q": return CGKeyCode(kVK_ANSI_Q)
        case "r": return CGKeyCode(kVK_ANSI_R)
        case "s": return CGKeyCode(kVK_ANSI_S)
        case "t": return CGKeyCode(kVK_ANSI_T)
        case "u": return CGKeyCode(kVK_ANSI_U)
        case "v": return CGKeyCode(kVK_ANSI_V)
        case "w": return CGKeyCode(kVK_ANSI_W)
        case "x": return CGKeyCode(kVK_ANSI_X)
        case "y": return CGKeyCode(kVK_ANSI_Y)
        case "z": return CGKeyCode(kVK_ANSI_Z)
        case "0": return CGKeyCode(kVK_ANSI_0)
        case "1": return CGKeyCode(kVK_ANSI_1)
        case "2": return CGKeyCode(kVK_ANSI_2)
        case "3": return CGKeyCode(kVK_ANSI_3)
        case "4": return CGKeyCode(kVK_ANSI_4)
        case "5": return CGKeyCode(kVK_ANSI_5)
        case "6": return CGKeyCode(kVK_ANSI_6)
        case "7": return CGKeyCode(kVK_ANSI_7)
        case "8": return CGKeyCode(kVK_ANSI_8)
        case "9": return CGKeyCode(kVK_ANSI_9)
        case "slash", "/": return CGKeyCode(kVK_ANSI_Slash)
        case "backslash", "\\": return CGKeyCode(kVK_ANSI_Backslash)
        case "period", ".": return CGKeyCode(kVK_ANSI_Period)
        case "comma", ",": return CGKeyCode(kVK_ANSI_Comma)
        case "semicolon", ";": return CGKeyCode(kVK_ANSI_Semicolon)
        case "quote", "'": return CGKeyCode(kVK_ANSI_Quote)
        case "minus", "-": return CGKeyCode(kVK_ANSI_Minus)
        case "equal", "=": return CGKeyCode(kVK_ANSI_Equal)
        case "bracketleft", "[": return CGKeyCode(kVK_ANSI_LeftBracket)
        case "bracketright", "]": return CGKeyCode(kVK_ANSI_RightBracket)
        case "backquote", "`": return CGKeyCode(kVK_ANSI_Grave)
        default: return nil
        }
    }

    private static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cgSessionEventTap)
        }
    }

    // MARK: System commands

    /// Locks at once, as ⌃⌘Q does. macOS has no public call for it; this is the one its own lock
    /// menu item uses.
    private func lockScreen() throws {
        typealias Lock = @convention(c) () -> Int32
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        guard let library = dlopen(path, RTLD_LAZY), let symbol = dlsym(library, "SACLockScreenImmediate") else {
            throw Failure(errorDescription: "Press ⌃⌘Q instead.")
        }
        _ = unsafeBitCast(symbol, to: Lock.self)()
    }

    /// Sends an app a command by AppleScript. macOS asks the user the first time, per app. It gets
    /// an hour instead of AppleScript's two minutes: a full Bin takes a while to empty.
    private func tell(_ app: String, _ command: String) async throws {
        do {
            let script = """
                with timeout of 3600 seconds
                    tell application "\(app)"
                        \(command)
                    end tell
                end timeout
                """
            try await Self.run("/usr/bin/osascript", ["-e", script])
        } catch let failure as Failure where failure.errorDescription?.contains("-1743") == true {
            throw Failure(errorDescription: "Allow sprig to control \(app) in System Settings › Privacy & Security › Automation.")
        }
    }

    /// Runs a command-line tool to its end. Its error output is the Failure's message.
    @concurrent
    private static func run(_ tool: String, _ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let output = try errors.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return }
        let message = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        Logger.search.error("\(tool, privacy: .public) failed: \(message, privacy: .public)")
        throw Failure(errorDescription: message.isEmpty ? "macOS didn't say why." : message)
    }
}
