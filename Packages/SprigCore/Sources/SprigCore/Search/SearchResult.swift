import Foundation

/// An app Search can open.
public struct InstalledApp: Equatable, Sendable {
    public var url: URL
    /// The name Finder shows.
    public var name: String
    /// The bundle's own file name, without .app, when it differs: people type either.
    public var otherName: String?
    /// The app's bundle identifier, when known.
    public var bundleID: String?
    /// When macOS says it was last opened.
    public var lastUsed: Date?

    public init(url: URL, name: String, otherName: String? = nil, bundleID: String? = nil, lastUsed: Date? = nil) {
        self.url = url
        self.name = name
        self.otherName = otherName
        self.bundleID = bundleID
        self.lastUsed = lastUsed
    }
}

/// A file or folder found by name.
public struct FoundFile: Equatable, Sendable {
    public var url: URL
    public var isFolder: Bool
    /// When macOS says it was last opened.
    public var lastUsed: Date?

    public init(url: URL, isFolder: Bool, lastUsed: Date? = nil) {
        self.url = url
        self.isFolder = isFolder
        self.lastUsed = lastUsed
    }

    public var name: String { url.lastPathComponent }

    /// "Folder", or the file's extension: "PDF".
    var kind: String {
        if isFolder { return "Folder" }
        return url.pathExtension.isEmpty ? "File" : url.pathExtension.uppercased()
    }

    /// The folder it's in, from the home folder down: "Documents › Uni", "iCloud Drive › Notes".
    func place(home: URL) -> String {
        var folders = url.deletingLastPathComponent().pathComponents
        let homeFolders = home.pathComponents
        if folders.starts(with: homeFolders) {
            folders.removeFirst(homeFolders.count)
            if folders.starts(with: Self.iCloud), folders.count > Self.iCloud.count {
                // Each app has a container of its own there, such as iCloud~md~obsidian, which
                // Finder shows as a folder of iCloud Drive.
                let container = folders[Self.iCloud.count]
                folders.removeFirst(Self.iCloud.count + 1)
                if container != Self.iCloudDrive.last {
                    if folders.first == "Documents" { folders.removeFirst() }
                    folders.insert(container.split(separator: "~").last.map(String.init) ?? container, at: 0)
                }
                folders.insert("iCloud Drive", at: 0)
            }
            if folders.isEmpty { return "Home" }
        } else if folders.first == "/" {
            folders.removeFirst()
        }
        return folders.joined(separator: " › ")
    }

    /// Where iCloud keeps files, from the home folder down.
    public static let iCloud = ["Library", "Mobile Documents"]
    /// iCloud Drive's own folder in there.
    public static let iCloudDrive = iCloud + ["com~apple~CloudDocs"]
}

/// One thing Search offers for what's typed, with one thing Enter does to it.
public enum SearchResult: Equatable, Sendable, Identifiable {
    case app(InstalledApp)
    case appCommand(AppCommand)
    case file(FoundFile)
    case calculation(Calculation)
    case command(SystemCommand)
    case systemSwitch(SystemSwitch)
    case settingsPage(SettingsPage)
    /// The Clipboard history, shown in the Panel.
    case clipboardHistory
    /// What's typed, asked as a plain Ask.
    case ask(String)
    /// What's typed is a web address.
    case webAddress(URL)
    /// What's typed, looked up with the chosen search engine.
    case webSearch(String, SearchEngine)

    public var id: String {
        switch self {
        case .app(let app): "app:" + app.url.path(percentEncoded: false)
        case .appCommand(let command): "appcmd:" + command.id
        case .file(let file): "file:" + file.url.path(percentEncoded: false)
        case .calculation: "calculation"
        case .command(let command): "command:" + command.rawValue
        case .systemSwitch(let item): "switch:" + item.setting.rawValue
        case .settingsPage(let page): "settings:" + page.id
        case .clipboardHistory: "clipboard"
        case .ask: "ask"
        case .webAddress: "address"
        case .webSearch: "web"
        }
    }

    public var title: String {
        switch self {
        case .app(let app): app.name
        case .appCommand(let command): command.title
        case .file(let file): file.name
        case .calculation(let calculation): calculation.answer
        case .command(let command): command.name
        case .systemSwitch(let item): item.setting.title
        case .settingsPage(let page): page.name
        case .clipboardHistory: "Clipboard History"
        case .ask: "Ask Claude"
        case .webAddress(let url): "Open \(url.host() ?? url.absoluteString)"
        case .webSearch(_, let engine): "Search \(engine.name)"
        }
    }

    /// More about it, beside its title: where a file is, the sum an answer is
    /// to, or whether a setting is on.
    public func detail(home: URL = .homeDirectory) -> String? {
        switch self {
        case .appCommand(let command): command.detail
        case .file(let file): file.place(home: home)
        case .calculation(let calculation): calculation.question
        case .systemSwitch(let item): item.isOn.map { $0 ? "On" : "Off" }
        default: nil
        }
    }

    /// What it is, at the end of its row.
    public var kind: String? {
        switch self {
        case .app: "App"
        case .appCommand(let command): command.kind
        case .file(let file): file.kind
        case .command, .systemSwitch: "System"
        case .settingsPage: "System Settings"
        case .clipboardHistory: "sprig"
        case .calculation, .ask, .webAddress, .webSearch: nil
        }
    }

    /// What Enter does to it.
    public var verb: String {
        switch self {
        case .app, .file, .settingsPage, .clipboardHistory, .webAddress: "Open"
        case .appCommand(let command): command.verb
        case .calculation: "Copy"
        case .command: "Run"
        case .systemSwitch(let item): item.isOn.map { $0 ? "Turn Off" : "Turn On" } ?? "Toggle"
        case .ask: "Ask"
        case .webSearch: "Search"
        }
    }

    /// The app, file or folder ⌘Enter shows in Finder.
    public var fileURL: URL? {
        switch self {
        case .app(let app): app.url
        case .file(let file): file.url
        default: nil
        }
    }
}

/// Results of a kind, under one heading.
public struct SearchSection: Equatable, Sendable, Identifiable {
    public var title: String
    public var results: [SearchResult]

    public var id: String { title }

    public init(title: String, results: [SearchResult]) {
        self.title = title
        self.results = results
    }
}
