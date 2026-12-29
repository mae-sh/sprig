import Foundation

/// A user-defined Search integration loaded from `~/Library/Application Support/sprig/Plugins/`.
///
/// Plugins are either static `.json` files or executable scripts that print this JSON to stdout.
public struct SearchPlugin: Decodable, Equatable, Sendable {
    public var requiresApp: String?
    public var requiresExecutable: String?
    public var commands: [Command]?
    public var openInTargets: [OpenInTarget]?

    public init(
        requiresApp: String? = nil,
        requiresExecutable: String? = nil,
        commands: [Command]? = nil,
        openInTargets: [OpenInTarget]? = nil
    ) {
        self.requiresApp = requiresApp
        self.requiresExecutable = requiresExecutable
        self.commands = commands
        self.openInTargets = openInTargets
    }

    public struct Command: Decodable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var detail: String?
        public var kind: String?
        public var verb: String?
        public var keywords: [String]?
        public var appBundleID: String?
        public var symbol: String?
        public var group: String?
        public var confirmation: String?
        public var prompt: Prompt?
        public var searchableAtTopLevel: Bool?
        public var action: Action

        public init(
            id: String,
            title: String,
            detail: String? = nil,
            kind: String? = nil,
            verb: String? = nil,
            keywords: [String]? = nil,
            appBundleID: String? = nil,
            symbol: String? = nil,
            group: String? = nil,
            confirmation: String? = nil,
            prompt: Prompt? = nil,
            searchableAtTopLevel: Bool? = nil,
            action: Action
        ) {
            self.id = id
            self.title = title
            self.detail = detail
            self.kind = kind
            self.verb = verb
            self.keywords = keywords
            self.appBundleID = appBundleID
            self.symbol = symbol
            self.group = group
            self.confirmation = confirmation
            self.prompt = prompt
            self.searchableAtTopLevel = searchableAtTopLevel
            self.action = action
        }
    }

    public struct Prompt: Decodable, Equatable, Sendable {
        public var placeholder: String
        public var verb: String?
        public var allowsEmpty: Bool?

        public init(placeholder: String, verb: String? = nil, allowsEmpty: Bool? = nil) {
            self.placeholder = placeholder
            self.verb = verb
            self.allowsEmpty = allowsEmpty
        }
    }

    public struct OpenInTarget: Decodable, Equatable, Sendable {
        public var bundleID: String
        public var label: String
        public var foldersOnly: Bool?
        public var cliExecutable: String?
        public var cliArguments: [String]?

        public init(
            bundleID: String,
            label: String,
            foldersOnly: Bool? = nil,
            cliExecutable: String? = nil,
            cliArguments: [String]? = nil
        ) {
            self.bundleID = bundleID
            self.label = label
            self.foldersOnly = foldersOnly
            self.cliExecutable = cliExecutable
            self.cliArguments = cliArguments
        }
    }

    public indirect enum Action: Decodable, Equatable, Sendable {
        case openURL(url: String)
        case openURLTemplate(prefix: String, suffix: String, emptyFallback: String?)
        case reopenApp(bundleID: String?, fallbackMenuBarItem: String?)
        case menuBarExtra(bundleID: String?, itemTitle: String)
        case globalShortcut(bundleID: String?, shortcut: String, fallbackMenuBarItem: String?)
        case shell(executable: String, arguments: [String], appendInput: Bool, activateApp: Bool)
        case appleScript(app: String, script: String, activate: Bool)
        case copy(text: String)
        case browseCommands(title: String, symbol: String?, commands: [Command])

        private enum CodingKeys: String, CodingKey {
            case type
            case url, prefix, suffix, emptyFallback
            case bundleID, fallbackMenuBarItem, itemTitle, shortcut
            case executable, arguments, appendInput, activateApp
            case app, script, activate
            case text
            case title, symbol, commands
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let type = try container.decode(String.self, forKey: .type)
            switch type {
            case "openURL":
                self = .openURL(url: try container.decode(String.self, forKey: .url))
            case "openURLTemplate":
                self = .openURLTemplate(
                    prefix: try container.decode(String.self, forKey: .prefix),
                    suffix: try container.decodeIfPresent(String.self, forKey: .suffix) ?? "",
                    emptyFallback: try container.decodeIfPresent(String.self, forKey: .emptyFallback)
                )
            case "reopenApp":
                self = .reopenApp(
                    bundleID: try container.decodeIfPresent(String.self, forKey: .bundleID),
                    fallbackMenuBarItem: try container.decodeIfPresent(String.self, forKey: .fallbackMenuBarItem)
                )
            case "menuBarExtra":
                self = .menuBarExtra(
                    bundleID: try container.decodeIfPresent(String.self, forKey: .bundleID),
                    itemTitle: try container.decode(String.self, forKey: .itemTitle)
                )
            case "globalShortcut":
                self = .globalShortcut(
                    bundleID: try container.decodeIfPresent(String.self, forKey: .bundleID),
                    shortcut: try container.decode(String.self, forKey: .shortcut),
                    fallbackMenuBarItem: try container.decodeIfPresent(String.self, forKey: .fallbackMenuBarItem)
                )
            case "shell":
                self = .shell(
                    executable: try container.decode(String.self, forKey: .executable),
                    arguments: try container.decodeIfPresent([String].self, forKey: .arguments) ?? [],
                    appendInput: try container.decodeIfPresent(Bool.self, forKey: .appendInput) ?? false,
                    activateApp: try container.decodeIfPresent(Bool.self, forKey: .activateApp) ?? false
                )
            case "appleScript":
                self = .appleScript(
                    app: try container.decode(String.self, forKey: .app),
                    script: try container.decode(String.self, forKey: .script),
                    activate: try container.decodeIfPresent(Bool.self, forKey: .activate) ?? false
                )
            case "copy":
                self = .copy(text: try container.decode(String.self, forKey: .text))
            case "browseCommands":
                self = .browseCommands(
                    title: try container.decode(String.self, forKey: .title),
                    symbol: try container.decodeIfPresent(String.self, forKey: .symbol),
                    commands: try container.decode([Command].self, forKey: .commands)
                )
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .type,
                    in: container,
                    debugDescription: "Unknown SearchPlugin action type: \(type)"
                )
            }
        }
    }

    public struct Resolved: Equatable, Sendable {
        public var commands: [AppCommand]
        public var openInTargets: [FileOpenTarget]

        public init(commands: [AppCommand] = [], openInTargets: [FileOpenTarget] = []) {
            self.commands = commands
            self.openInTargets = openInTargets
        }
    }

    public static func decode(_ data: Data) throws -> SearchPlugin {
        try JSONDecoder().decode(SearchPlugin.self, from: data)
    }

    /// Resolves the plugin's commands and file-open targets against the apps and tools on this Mac.
    public func resolve(
        appsByBundleID: [String: InstalledApp],
        homeDirectory: String,
        isExecutable: (String) -> Bool
    ) -> Resolved {
        if let requiresApp, appsByBundleID[requiresApp] == nil {
            return Resolved()
        }
        if let requiresExecutable {
            let expanded = Self.expandTilde(requiresExecutable, home: homeDirectory)
            guard isExecutable(expanded) else { return Resolved() }
        }

        let resolvedCommands = (commands ?? []).compactMap {
            resolveCommand($0, defaultBundleID: requiresApp, appsByBundleID: appsByBundleID, home: homeDirectory, isExecutable: isExecutable)
        }
        let resolvedTargets: [FileOpenTarget] = (openInTargets ?? []).compactMap { target in
            var cliPath: String?
            if let raw = target.cliExecutable {
                let expanded = Self.expandTilde(raw, home: homeDirectory)
                guard isExecutable(expanded) else { return nil }
                cliPath = expanded
            }
            return FileOpenTarget(
                bundleID: target.bundleID,
                label: target.label,
                foldersOnly: target.foldersOnly ?? false,
                cliExecutable: cliPath,
                cliArguments: target.cliArguments ?? []
            )
        }
        return Resolved(commands: resolvedCommands, openInTargets: resolvedTargets)
    }

    private func resolveCommand(
        _ command: Command,
        defaultBundleID: String?,
        appsByBundleID: [String: InstalledApp],
        home: String,
        isExecutable: (String) -> Bool
    ) -> AppCommand? {
        let bundleID = command.appBundleID ?? defaultBundleID
        let appURL = bundleID.flatMap { appsByBundleID[$0]?.url }
        let operation: AppCommand.Operation
        switch command.action {
        case .openURL(let raw):
            guard let url = URL(string: raw) else { return nil }
            operation = .openURL(url)
        case .openURLTemplate(let prefix, let suffix, let emptyFallback):
            operation = .openURLTemplate(
                prefix: prefix,
                suffix: suffix,
                emptyFallback: emptyFallback.flatMap(URL.init(string:))
            )
        case .reopenApp(let actionBundleID, let fallbackMenuBarItem):
            let resolvedBundleID = actionBundleID ?? bundleID
            guard let targetURL = resolvedBundleID.flatMap({ appsByBundleID[$0]?.url }) else { return nil }
            operation = .reopenApp(targetURL, fallbackMenuBarItem: fallbackMenuBarItem)
        case .menuBarExtra(let actionBundleID, let itemTitle):
            guard let resolvedBundleID = actionBundleID ?? bundleID,
                  let targetURL = appsByBundleID[resolvedBundleID]?.url
            else { return nil }
            operation = .menuBarExtra(bundleID: resolvedBundleID, appURL: targetURL, itemTitle: itemTitle)
        case .globalShortcut(let actionBundleID, let shortcut, let fallbackMenuBarItem):
            guard let resolvedBundleID = actionBundleID ?? bundleID,
                  let targetURL = appsByBundleID[resolvedBundleID]?.url
            else { return nil }
            operation = .globalShortcut(
                bundleID: resolvedBundleID,
                appURL: targetURL,
                shortcut: shortcut,
                fallbackMenuBarItem: fallbackMenuBarItem
            )
        case .shell(let executable, let arguments, let appendInput, let activateApp):
            let expanded = Self.expandTilde(executable, home: home)
            guard isExecutable(expanded) else { return nil }
            let expandedArgs = arguments.map { Self.expandTilde($0, home: home) }
            operation = .shell(
                executable: expanded,
                arguments: expandedArgs,
                appendInput: appendInput,
                activateApp: activateApp ? appURL : nil
            )
        case .appleScript(let app, let script, let activate):
            operation = .appleScript(app: app, script: script, activate: activate)
        case .copy(let text):
            operation = .copy(text)
        case .browseCommands(let title, let symbol, let children):
            let resolvedChildren = children.compactMap {
                resolveCommand($0, defaultBundleID: bundleID, appsByBundleID: appsByBundleID, home: home, isExecutable: isExecutable)
            }
            guard !resolvedChildren.isEmpty else { return nil }
            operation = .browseCommands(title: title, appURL: appURL, symbol: symbol, commands: resolvedChildren)
        }

        let group = command.group.flatMap(AppCommand.Group.init(rawValue:)) ?? .commands
        let prompt = command.prompt.map {
            AppCommand.Prompt(
                placeholder: $0.placeholder,
                verb: $0.verb ?? "Run",
                allowsEmpty: $0.allowsEmpty ?? false
            )
        }
        return AppCommand(
            id: command.id,
            title: command.title,
            detail: command.detail,
            kind: command.kind,
            verb: command.verb ?? "Run",
            keywords: command.keywords ?? [],
            appURL: appURL,
            appBundleID: bundleID,
            symbol: command.symbol,
            group: group,
            operation: operation,
            confirmation: command.confirmation,
            prompt: prompt,
            searchableAtTopLevel: command.searchableAtTopLevel ?? true
        )
    }

    static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst()) }
        return path
    }
}

/// An app offered in a file or folder's "Open in <App>" actions drawer.
public struct FileOpenTarget: Equatable, Sendable {
    public var bundleID: String
    public var label: String
    public var foldersOnly: Bool
    /// Optional CLI tool to run instead of `NSWorkspace.open`; `{path}` in `cliArguments` is
    /// replaced with the target file or folder path.
    public var cliExecutable: String?
    public var cliArguments: [String]

    public init(
        bundleID: String,
        label: String,
        foldersOnly: Bool = false,
        cliExecutable: String? = nil,
        cliArguments: [String] = []
    ) {
        self.bundleID = bundleID
        self.label = label
        self.foldersOnly = foldersOnly
        self.cliExecutable = cliExecutable
        self.cliArguments = cliArguments
    }
}
