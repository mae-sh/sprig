import Foundation

/// A command Search can run on an app, project, Shortcut or running app's menu bar.
public struct AppCommand: Equatable, Sendable, Identifiable {
    /// Where the command sits among top-level Search results.
    public enum Group: String, Equatable, Sendable {
        case commands
        case projects
        case shortcuts

        public var title: String {
            switch self {
            case .commands: "Commands"
            case .projects: "Projects"
            case .shortcuts: "Shortcuts"
            }
        }
    }

    /// Extra text the user types in the Panel before the command runs.
    public struct Prompt: Equatable, Sendable {
        public var placeholder: String
        public var verb: String
        public var allowsEmpty: Bool

        public init(placeholder: String, verb: String = "Run", allowsEmpty: Bool = false) {
            self.placeholder = placeholder
            self.verb = verb
            self.allowsEmpty = allowsEmpty
        }
    }

    public enum AppControl: String, Equatable, Sendable {
        case focus, hide, quit, forceQuit
    }

    public enum Operation: Equatable, Sendable {
        /// Opens a URL (such as `obsidian://...`).
        case openURL(URL)
        /// Opens a URL built by percent-encoding the prompt text between `prefix` and `suffix`.
        case openURLTemplate(prefix: String, suffix: String, emptyFallback: URL?)
        /// Opens or reopens an app's main window; optional `fallbackMenuBarItem` clicks a menu bar
        /// extra item if an accessory/tray app didn't bring a window forward.
        case reopenApp(URL, fallbackMenuBarItem: String? = nil)
        /// Clicks a menu item inside a running app's menu bar extra (status item).
        case menuBarExtra(bundleID: String, appURL: URL, itemTitle: String)
        /// Ensures an app is running and posts a global shortcut (such as `CmdOrCtrl+Shift+Space`),
        /// falling back to a menu bar extra item if the shortcut cannot be parsed.
        case globalShortcut(bundleID: String, appURL: URL, shortcut: String, fallbackMenuBarItem: String? = nil)
        /// Runs a CLI tool, optionally appending the prompt text as the last argument.
        case shell(executable: String, arguments: [String], appendInput: Bool, activateApp: URL?)
        /// Runs an AppleScript command against `app`.
        case appleScript(app: String, script: String, activate: Bool)
        /// Opens `target` (a file or folder) with `app`.
        case openInApp(target: URL, app: URL)
        /// Triggers a menu bar item in a running app along `path` (e.g. `["File", "New Tab"]`).
        case appMenuItem(processID: Int32, path: [String])
        /// Controls a running app (focus, hide, quit, force quit).
        case controlApp(processID: Int32, name: String, action: AppControl)
        /// Runs an Apple Shortcut by name.
        case shortcut(name: String)
        /// Copies text to the clipboard.
        case copy(String)
        /// Drills into a filterable sub-list of commands.
        case browseCommands(title: String, appURL: URL?, symbol: String?, commands: [AppCommand])
        /// Drills into a running app's live menu bar items.
        case browseAppMenu(processID: Int32, appName: String, appURL: URL?)
    }

    public var id: String
    public var title: String
    /// Shown muted beside the title (e.g. "Spotify", "Obsidian · Notes").
    public var detail: String?
    /// Shown at the trailing edge of the row (e.g. "Command", "Project", "Shortcut", "⌘T").
    public var kind: String?
    /// What Enter does to it.
    public var verb: String
    /// Other words it can be found by.
    public var keywords: [String]
    /// The app whose icon is shown, when there is one.
    public var appURL: URL?
    /// The owning app's bundle identifier, used to group commands under that app's ⌘K Actions.
    public var appBundleID: String?
    /// SF Symbol shown when `appURL` is nil.
    public var symbol: String?
    /// Which section this command appears in at top-level Search.
    public var group: Group
    /// What Enter runs.
    public var operation: Operation
    /// When set, Enter has to be pressed twice and the bottom bar shows this warning.
    public var confirmation: String?
    /// When set, Enter asks for text in the input bar before running `operation`.
    public var prompt: Prompt?
    /// Whether this command appears in top-level Search, or only inside a drill-in/⌘K scope.
    public var searchableAtTopLevel: Bool

    public init(
        id: String,
        title: String,
        detail: String? = nil,
        kind: String? = nil,
        verb: String = "Run",
        keywords: [String] = [],
        appURL: URL? = nil,
        appBundleID: String? = nil,
        symbol: String? = nil,
        group: Group = .commands,
        operation: Operation,
        confirmation: String? = nil,
        prompt: Prompt? = nil,
        searchableAtTopLevel: Bool = true
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.kind = kind
        self.verb = verb
        self.keywords = keywords
        self.appURL = appURL
        self.appBundleID = appBundleID
        self.symbol = symbol
        self.group = group
        self.operation = operation
        self.confirmation = confirmation
        self.prompt = prompt
        self.searchableAtTopLevel = searchableAtTopLevel
    }

    /// Whether running this command should be remembered in UsageLog for Suggestions.
    public var tracksUsage: Bool {
        switch operation {
        case .appMenuItem, .controlApp, .copy, .browseCommands, .browseAppMenu:
            false
        default:
            prompt == nil && searchableAtTopLevel
        }
    }
}

/// An app currently running on the Mac, used for live menu search and running-app controls.
public struct RunningApp: Equatable, Sendable {
    public var processID: Int32
    public var bundleID: String?
    public var name: String
    public var url: URL?
    public var isFrontmost: Bool
    /// True for regular GUI apps that appear in the Dock / Cmd-Tab switcher.
    public var isRegular: Bool

    public init(
        processID: Int32,
        bundleID: String? = nil,
        name: String,
        url: URL? = nil,
        isFrontmost: Bool = false,
        isRegular: Bool = true
    ) {
        self.processID = processID
        self.bundleID = bundleID
        self.name = name
        self.url = url
        self.isFrontmost = isFrontmost
        self.isRegular = isRegular
    }
}

/// A drill-in view inside Search: either a scoped list of commands or a text prompt for one.
public struct SearchScope: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case commands([AppCommand], loading: Bool = false)
        case prompt(AppCommand)
    }

    public var title: String
    public var appURL: URL?
    public var symbol: String?
    public var kind: Kind

    public init(title: String, appURL: URL? = nil, symbol: String? = nil, kind: Kind) {
        self.title = title
        self.appURL = appURL
        self.symbol = symbol
        self.kind = kind
    }

    public var placeholder: String {
        switch kind {
        case .commands: "Filter \(title)…"
        case .prompt(let command): command.prompt?.placeholder ?? "Type to continue…"
        }
    }
}
