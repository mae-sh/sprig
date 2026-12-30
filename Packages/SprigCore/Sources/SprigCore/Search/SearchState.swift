import Foundation
import Observation

/// What the Panel shows when the Search hotkey opened it, and what its keys do: the Results for
/// what's typed, or the Suggestions before anything is.
///
/// Results sprig knows at once come first: a calculation, apps, the System's commands and pages,
/// and app commands, projects and Shortcuts. Files arrive a moment later and always go below
/// those, so they never move what Enter is about to open. Asking Claude and searching the web
/// come last.
@MainActor
@Observable
public final class SearchState {
    /// What's typed in the input.
    public var input = "" {
        didSet { if input != oldValue { inputChanged() } }
    }
    public private(set) var sections: [SearchSection] = []
    /// The System command waiting for its second Enter.
    public private(set) var confirming: SystemCommand?
    /// An app command waiting for its second Enter (such as Force Quit).
    public private(set) var confirmingCommand: AppCommand?
    /// Active drill-in scope (actions drawer, project/menu browser, or command text prompt).
    public private(set) var scope: SearchScope?
    /// One line about what went wrong with the Result last opened.
    public private(set) var notice: String?

    /// Hides the Panel; set by the app, like the closures below.
    @ObservationIgnored public var hidePanel: @MainActor () -> Void = {}
    /// Says that opening a Result went wrong, some time after the Panel hid.
    @ObservationIgnored public var reportFailure: @MainActor (String) -> Void = { _ in }
    /// Asks Claude; with nothing typed, opens the Panel ready for a question.
    @ObservationIgnored public var ask: @MainActor (String) -> Void = { _ in }
    /// Shows the Clipboard history.
    @ObservationIgnored public var showClips: @MainActor () -> Void = {}

    /// The apps installed. The app keeps it up to date.
    public var apps: [InstalledApp] = [] {
        didSet { if apps != oldValue { refresh() } }
    }
    /// App integrations, projects and Shortcuts discovered on this Mac.
    public var appCommands: [AppCommand] = [] {
        didSet { if appCommands != oldValue { refresh() } }
    }
    /// Extra "Open in <App>" targets registered by user plugins.
    public var openInTargets: [FileOpenTarget] = [] {
        didSet { if openInTargets != oldValue { refresh() } }
    }
    /// Apps currently running on this Mac, refreshed when Search opens.
    public var runningApps: [RunningApp] = [] {
        didSet { if runningApps != oldValue { refresh() } }
    }

    /// The settings this Mac can switch and how they're set, refreshed when Search opens.
    public var switches: [SystemSwitch] = [] {
        didSet { if switches != oldValue { refresh() } }
    }

    private struct ScopeFrame {
        var scope: SearchScope
        var savedInput: String
        var savedChosen: SearchResult.ID?
    }

    private let desktop: any Desktop
    private let finder: any FileFinder
    private let settings: Settings
    private let usage: UsageLog
    /// How long typing has to pause before files are looked for.
    private let fileDelay: Duration

    /// The Result the arrows moved to; nil while the first one is marked.
    private var chosen: SearchResult.ID?
    private var files: [FoundFile] = []
    private var scopeStack: [ScopeFrame] = []
    @ObservationIgnored private var fileSearch: Task<Void, Never>?
    @ObservationIgnored private var menuLoad: Task<Void, Never>?
    /// Files for what's typed are still being looked for.
    @ObservationIgnored private var isFindingFiles = false
    /// Enter was pressed before the files arrived, with nothing better to open.
    @ObservationIgnored private var opensWhenFound = false

    static let suggestionLimit = 7
    static let appLimit = 5
    static let systemLimit = 4
    static let commandLimit = 5
    static let projectLimit = 5
    static let shortcutLimit = 4
    static let fileLimit = 6

    public init(desktop: any Desktop, finder: any FileFinder, settings: Settings, usage: UsageLog, fileDelay: Duration = .milliseconds(60)) {
        self.desktop = desktop
        self.finder = finder
        self.settings = settings
        self.usage = usage
        self.fileDelay = fileDelay
        refresh()
    }

    private var typed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether a Result is currently waiting for a second Enter.
    public var isConfirming: Bool { confirming != nil || confirmingCommand != nil }

    /// The Result ID waiting for a second Enter, when one is.
    public var confirmingResultID: SearchResult.ID? {
        if let confirming { return SearchResult.command(confirming).id }
        if let confirmingCommand { return SearchResult.appCommand(confirmingCommand).id }
        return nil
    }

    /// Warning text for the bottom strip while a command waits for its second Enter.
    public var confirmationMessage: String? {
        confirmingCommand?.confirmation
    }

    /// Whether ⌘K can open an Actions list for the currently marked Result.
    public var canOpenActions: Bool {
        if scope != nil { return false }
        guard let marked else { return false }
        return !actions(for: marked).isEmpty
    }

    /// Placeholder shown in the Panel's input field.
    public var placeholder: String {
        scope?.placeholder ?? "Search apps, commands and files, or ask Claude"
    }

    // MARK: Opening

    /// The Search hotkey: starts again with nothing typed, and with `notice` when something went
    /// wrong.
    public func openFresh(notice: String? = nil) {
        clearScopes()
        input = ""
        chosen = nil
        forgetEnter()
        refresh()
        self.notice = notice
    }

    /// The Panel hid: an Enter still waiting, for files or for a second one, counts for nothing.
    public func panelHid() {
        menuLoad?.cancel()
        menuLoad = nil
        forgetEnter()
    }

    private func forgetEnter() {
        confirming = nil
        confirmingCommand = nil
        opensWhenFound = false
    }

    private func clearScopes() {
        menuLoad?.cancel()
        menuLoad = nil
        scopeStack.removeAll()
        scope = nil
    }

    /// Shows `notice` above what's there.
    public func show(notice: String) {
        self.notice = notice
    }

    // MARK: Results

    private var results: [SearchResult] { sections.flatMap(\.results) }

    /// The Result Enter opens: the first, until the arrows move.
    public var marked: SearchResult? {
        results.first { $0.id == chosen } ?? results.first
    }

    private func inputChanged() {
        chosen = nil
        notice = nil
        forgetEnter()
        if scope == nil {
            findFiles()
        } else {
            fileSearch?.cancel()
            isFindingFiles = false
        }
        refresh()
    }

    private func findFiles() {
        fileSearch?.cancel()
        let typed = typed
        // One letter is in nearly every name.
        guard typed.count > 1 else {
            files = []
            isFindingFiles = false
            return
        }
        // The last files that still match stay until the new ones arrive, so the list doesn't jump.
        files.removeAll { NameMatch.score(typed, in: $0.name) == nil }
        isFindingFiles = true
        fileSearch = Task { [finder, fileDelay] in
            try? await Task.sleep(for: fileDelay)
            guard !Task.isCancelled else { return }
            let found = await finder.files(matching: typed)
            guard !Task.isCancelled else { return }
            filesArrived(found)
        }
    }

    private func filesArrived(_ found: [FoundFile]) {
        files = found
        isFindingFiles = false
        refresh()
        if opensWhenFound {
            opensWhenFound = false
            enter()
        }
    }

    private func refresh() {
        if let scope {
            sections = scopedSections(for: scope, typed: typed)
            return
        }
        sections = (typed.isEmpty ? [suggestions] : matches(for: typed)).filter { !$0.results.isEmpty }
    }

    private func scopedSections(for scope: SearchScope, typed: String) -> [SearchSection] {
        switch scope.kind {
        case .prompt(let command):
            var preview = command
            preview.verb = command.prompt?.verb ?? command.verb
            if !typed.isEmpty {
                preview.detail = typed
            }
            return [SearchSection(title: scope.title, results: [.appCommand(preview)])]
        case .commands(let commands, let loading):
            if loading && commands.isEmpty { return [] }
            let results: [SearchResult]
            if typed.isEmpty {
                results = commands.map(SearchResult.appCommand)
            } else {
                let matched = commands.compactMap { match(typed, .appCommand($0), otherNames: commandOtherNames($0)) }
                results = Self.best(matched, limit: 40).map(\.result)
            }
            return results.isEmpty ? [] : [SearchSection(title: scope.title, results: results)]
        }
    }

    /// The apps, files and commands opened most from sprig, topped up with the apps macOS says
    /// were used last.
    private var suggestions: SearchSection {
        let appByID = Dictionary(apps.map { (SearchResult.app($0).id, $0) }, uniquingKeysWith: { first, _ in first })
        let commandByID = Dictionary(appCommands.map { (SearchResult.appCommand($0).id, $0) }, uniquingKeysWith: { first, _ in first })
        var results: [SearchResult] = []
        for id in usage.ranked where results.count < Self.suggestionLimit {
            if let app = appByID[id] {
                results.append(.app(app))
            } else if let command = commandByID[id] {
                results.append(.appCommand(command))
            } else if id.hasPrefix("file:"), let file = finder.file(at: URL(filePath: String(id.dropFirst(5)))) {
                results.append(.file(file))
            }
        }
        let recent = apps.filter { $0.lastUsed != nil }.sorted { $0.lastUsed! > $1.lastUsed! }.map(SearchResult.app)
        for app in recent where results.count < Self.suggestionLimit && !results.contains(app) {
            results.append(app)
        }
        return SearchSection(title: "Suggestions", results: results)
    }

    private struct Match {
        var result: SearchResult
        var score: Double
    }

    private func matches(for typed: String) -> [SearchSection] {
        let appMatches = self.apps.compactMap { match(typed, .app($0), otherNames: [$0.otherName].compactMap(\.self)) }
        var systemMatches = SystemCommand.allCases.compactMap { match(typed, .command($0), otherNames: $0.keywords) }
        systemMatches += [match(typed, .clipboardHistory, otherNames: ["Paste", "Copied"])].compactMap(\.self)
        systemMatches += SettingsPage.all.compactMap { match(typed, .settingsPage($0), otherNames: $0.keywords) }
        // Enter switches these at once, so they're harder to hit by accident: not from the middle
        // of a word, as "cal" is in Greyscale, and a point less, which usage can't make up, so a
        // settings page that matches as well comes first.
        systemMatches += switches.compactMap { item in
            match(typed, .systemSwitch(item), otherNames: item.setting.keywords(for: typed))
                .flatMap { $0.score < Double(NameMatch.inside + 1) ? nil : Match(result: $0.result, score: $0.score - 1) }
        }

        let dynamicCommands = dynamicTopLevelCommands()
        let topCommands = appCommands.filter(\.searchableAtTopLevel) + dynamicCommands
        let commandMatches = topCommands.filter { $0.group == .commands }.compactMap {
            match(typed, .appCommand($0), otherNames: commandOtherNames($0))
        }
        let projectMatches = topCommands.filter { $0.group == .projects }.compactMap {
            match(typed, .appCommand($0), otherNames: commandOtherNames($0))
        }
        let shortcutMatches = topCommands.filter { $0.group == .shortcuts }.compactMap {
            match(typed, .appCommand($0), otherNames: commandOtherNames($0))
        }

        let groups: [(priority: Int, title: String, matches: [Match])] = [
            (0, "Apps", Self.best(appMatches, limit: Self.appLimit)),
            (1, "System", Self.best(systemMatches, limit: Self.systemLimit)),
            (2, AppCommand.Group.commands.title, Self.best(commandMatches, limit: Self.commandLimit)),
            (3, AppCommand.Group.projects.title, Self.best(projectMatches, limit: Self.projectLimit)),
            (4, AppCommand.Group.shortcuts.title, Self.best(shortcutMatches, limit: Self.shortcutLimit)),
        ]
        // The kind with the best match goes first: Lock Screen before Clock for "lock",
        // exact command matches before looser app matches. Equal scores keep priority order.
        let orderedKnown = groups.sorted { lhs, rhs in
            let leftScore = lhs.matches.first?.score.rounded(.down) ?? -Double.infinity
            let rightScore = rhs.matches.first?.score.rounded(.down) ?? -Double.infinity
            if leftScore != rightScore { return leftScore > rightScore }
            return lhs.priority < rhs.priority
        }

        let calculation = Calculator.answer(typed).map { [SearchResult.calculation($0)] } ?? []
        let address = WebAddress.url(from: typed).map { [SearchResult.webAddress($0)] } ?? []
        return [SearchSection(title: "Calculator", results: calculation)]
            + orderedKnown.map { SearchSection(title: $0.title, results: $0.matches.map(\.result)) }
            + [
                SearchSection(title: "Website", results: address),
                SearchSection(title: "Files", results: bestFiles(for: typed)),
                // What can be done with any text at all.
                SearchSection(title: "Use “\(typed)” with", results: [.ask(typed), .webSearch(typed, settings.searchEngine)]),
            ]
    }

    /// Commands synthesized from currently running apps: live menu bar search for the frontmost app,
    /// and Quit commands for running GUI apps.
    private func dynamicTopLevelCommands() -> [AppCommand] {
        var result: [AppCommand] = []
        if let frontmost = runningApps.first(where: { $0.isFrontmost && $0.isRegular }) {
            result.append(AppCommand(
                id: "menu.frontmost.\(frontmost.processID)",
                title: "Search \(frontmost.name) Menu",
                detail: "Menu Bar",
                kind: "Menu",
                verb: "Browse",
                keywords: ["menu", "menu bar", "app menu", "\(frontmost.name) menu", "commands"],
                appURL: frontmost.url,
                appBundleID: frontmost.bundleID,
                symbol: "menubar.rectangle",
                group: .commands,
                operation: .browseAppMenu(processID: frontmost.processID, appName: frontmost.name, appURL: frontmost.url)
            ))
        }
        // Only synthesize Quit commands when the user's query mentions quit/close, so normal app
        // searches stay clean.
        let lowered = typed.lowercased()
        if lowered.contains("quit") || lowered.hasPrefix("kill ") {
            for app in runningApps where app.isRegular {
                result.append(AppCommand(
                    id: "quit.\(app.processID)",
                    title: "Quit \(app.name)",
                    detail: "Running App",
                    kind: "App",
                    verb: "Quit",
                    keywords: ["kill \(app.name)"],
                    appURL: app.url,
                    appBundleID: app.bundleID,
                    group: .commands,
                    operation: .controlApp(processID: app.processID, name: app.name, action: .quit)
                ))
            }
        }
        return result
    }

    private func commandOtherNames(_ command: AppCommand) -> [String] {
        var names = command.keywords
        if let detail = command.detail { names.append(detail) }
        return names
    }

    /// `result`, if its title or one of its `otherNames` matches.
    private func match(_ typed: String, _ result: SearchResult, otherNames: [String] = []) -> Match? {
        // A little less for a name that doesn't show.
        let scores = [NameMatch.score(typed, in: result.title)].compactMap(\.self)
            + otherNames.compactMap { NameMatch.score(typed, in: $0).map { $0 - 5 } }
        return scores.max().map { Match(result: result, score: Double($0) + usageBoost(result)) }
    }

    /// Less than 1, so it only orders Results that match equally well.
    private func usageBoost(_ result: SearchResult) -> Double {
        let weight = usage.weight(of: result.id)
        return weight / (weight + 1)
    }

    private static func best(_ matches: [Match], limit: Int) -> [Match] {
        // Equal matches keep their order: by name for apps, as listed for the System.
        let ordered = matches.enumerated().sorted {
            $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset
        }
        return ordered.prefix(limit).map(\.element)
    }

    private func bestFiles(for typed: String) -> [SearchResult] {
        // The most recently opened first where names match equally well.
        let recent = files.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
        return Self.best(recent.compactMap { match(typed, .file($0)) }, limit: Self.fileLimit).map(\.result)
    }

    // MARK: Actions & Scopes

    /// ⌘K: opens contextual Actions for the marked app, file or folder, or closes the current
    /// Actions list.
    @discardableResult
    public func toggleActions() -> Bool {
        if scope != nil {
            popScope()
            return true
        }
        guard let marked else { return false }
        let items = actions(for: marked)
        guard !items.isEmpty else { return false }
        let title: String
        let appURL: URL?
        switch marked {
        case .app(let app):
            title = app.name
            appURL = app.url
        case .file(let file):
            title = file.name
            appURL = file.url
        case .appCommand(let command):
            title = command.detail ?? command.title
            appURL = command.appURL
        default:
            return false
        }
        pushScope(SearchScope(title: title, appURL: appURL, kind: .commands(items)))
        return true
    }

    /// Contextual actions for `result`, shown on ⌘K.
    private func actions(for result: SearchResult) -> [AppCommand] {
        switch result {
        case .app(let app):
            return appActions(for: app)
        case .file(let file):
            return fileActions(for: file)
        default:
            return []
        }
    }

    private func appActions(for app: InstalledApp) -> [AppCommand] {
        var list: [AppCommand] = []
        list.append(AppCommand(
            id: "action.open.\(app.url.path(percentEncoded: false))",
            title: "Open \(app.name)",
            verb: "Open",
            appURL: app.url,
            operation: .reopenApp(app.url),
            searchableAtTopLevel: false
        ))
        // Commands belonging to this app (matched by bundleID or bundle URL).
        let owned = appCommands.filter { command in
            if let bid = app.bundleID, let cbid = command.appBundleID, bid == cbid { return true }
            return command.appURL == app.url
        }
        list.append(contentsOf: owned)

        if let running = runningApp(matching: app) {
            if running.isRegular {
                list.append(AppCommand(
                    id: "action.menu.\(running.processID)",
                    title: "Search \(app.name) Menu",
                    detail: "Menu Bar",
                    kind: "Menu",
                    verb: "Browse",
                    keywords: ["menu", "menu bar"],
                    symbol: "menubar.rectangle",
                    operation: .browseAppMenu(processID: running.processID, appName: app.name, appURL: app.url),
                    searchableAtTopLevel: false
                ))
                list.append(AppCommand(
                    id: "action.hide.\(running.processID)",
                    title: "Hide \(app.name)",
                    verb: "Hide",
                    symbol: "eye.slash",
                    operation: .controlApp(processID: running.processID, name: app.name, action: .hide),
                    searchableAtTopLevel: false
                ))
            }
            list.append(AppCommand(
                id: "action.quit.\(running.processID)",
                title: "Quit \(app.name)",
                verb: "Quit",
                symbol: "xmark.circle",
                operation: .controlApp(processID: running.processID, name: app.name, action: .quit),
                searchableAtTopLevel: false
            ))
            list.append(AppCommand(
                id: "action.forcequit.\(running.processID)",
                title: "Force Quit \(app.name)",
                verb: "Force Quit",
                symbol: "bolt.slash",
                operation: .controlApp(processID: running.processID, name: app.name, action: .forceQuit),
                confirmation: "Press ↩ again to force quit \(app.name)",
                searchableAtTopLevel: false
            ))
        }
        list.append(AppCommand(
            id: "action.reveal.\(app.url.path(percentEncoded: false))",
            title: "Show in Finder",
            verb: "Show",
            symbol: "folder",
            operation: .openInApp(target: app.url, app: URL(filePath: "/System/Library/CoreServices/Finder.app")),
            searchableAtTopLevel: false
        ))
        return list
    }

    private func fileActions(for file: FoundFile) -> [AppCommand] {
        var list: [AppCommand] = [
            AppCommand(
                id: "file.open.\(file.url.path(percentEncoded: false))",
                title: "Open \(file.name)",
                verb: "Open",
                appURL: file.url,
                operation: .openURL(file.url),
                searchableAtTopLevel: false
            ),
        ]
        // "Open in <App>" for installed developer tools, terminals, and plugin-registered targets.
        let builtInTargets: [FileOpenTarget] = [
            FileOpenTarget(bundleID: "com.mitchellh.ghostty", label: "Ghostty", foldersOnly: true),
            FileOpenTarget(bundleID: "com.apple.Terminal", label: "Terminal", foldersOnly: true),
            FileOpenTarget(bundleID: "dev.zed.Zed", label: "Zed", foldersOnly: false),
            FileOpenTarget(bundleID: "com.microsoft.VSCode", label: "Visual Studio Code", foldersOnly: false),
            FileOpenTarget(bundleID: "com.apple.dt.Xcode", label: "Xcode", foldersOnly: false),
        ]
        var seenBundleIDs: Set<String> = []
        let targets = (openInTargets + builtInTargets).filter { seenBundleIDs.insert($0.bundleID).inserted }
        let filePath = file.url.path(percentEncoded: false)
        for target in targets {
            if target.foldersOnly && !file.isFolder { continue }
            guard let app = installedApp(bundleID: target.bundleID) else { continue }
            let operation: AppCommand.Operation
            if let cli = target.cliExecutable {
                let args = target.cliArguments.map { $0.replacingOccurrences(of: "{path}", with: filePath) }
                operation = .shell(executable: cli, arguments: args, appendInput: false, activateApp: app.url)
            } else {
                operation = .openInApp(target: file.url, app: app.url)
            }
            list.append(AppCommand(
                id: "file.openin.\(target.bundleID).\(filePath)",
                title: "Open in \(target.label)",
                detail: file.name,
                verb: "Open",
                appURL: app.url,
                operation: operation,
                searchableAtTopLevel: false
            ))
        }
        list.append(AppCommand(
            id: "file.copypath.\(file.url.path(percentEncoded: false))",
            title: "Copy Path",
            detail: file.url.path(percentEncoded: false),
            verb: "Copy",
            symbol: "doc.on.doc",
            operation: .copy(file.url.path(percentEncoded: false)),
            searchableAtTopLevel: false
        ))
        return list
    }

    private func runningApp(matching app: InstalledApp) -> RunningApp? {
        runningApps.first { running in
            if let bid = app.bundleID, let rbid = running.bundleID, bid == rbid { return true }
            if let rurl = running.url, rurl.standardizedFileURL == app.url.standardizedFileURL { return true }
            return false
        }
    }

    private func installedApp(bundleID: String) -> InstalledApp? {
        apps.first { $0.bundleID == bundleID }
    }

    private func pushScope(_ next: SearchScope) {
        scopeStack.append(ScopeFrame(scope: next, savedInput: input, savedChosen: chosen))
        scope = next
        chosen = nil
        forgetEnter()
        input = ""
        refresh()
    }

    private func popScope() {
        menuLoad?.cancel()
        menuLoad = nil
        guard let popped = scopeStack.popLast() else { return }
        scope = scopeStack.last?.scope
        forgetEnter()
        input = popped.savedInput
        chosen = popped.savedChosen
        refresh()
    }

    /// Esc: pops one scope level if drilled in, returning true; at root, returns false so the
    /// Panel hides.
    public func escape() -> Bool {
        guard !scopeStack.isEmpty else { return false }
        popScope()
        return true
    }

    /// Backspace on an empty input pops one scope level, returning true.
    public func backspaceWhenEmpty() -> Bool {
        guard input.isEmpty, !scopeStack.isEmpty else { return false }
        popScope()
        return true
    }

    // MARK: Keys

    /// ↓ or ↑: marks the next or the previous Result, and stays at either end.
    public func arrowKey(_ direction: PanelState.Direction) {
        guard let marked, let index = results.firstIndex(where: { $0.id == marked.id }) else { return }
        let next = direction == .down ? min(index + 1, results.count - 1) : max(index - 1, 0)
        chosen = results[next].id
        forgetEnter()
    }

    /// Enter opens the marked Result. When all there is so far is asking Claude or the web, and
    /// files are still being looked for, it waits the moment they take.
    public func enter() {
        if case .prompt(let command) = scope?.kind {
            let text = typed
            guard !text.isEmpty || command.prompt?.allowsEmpty == true else { return }
            runAppCommand(command, input: text.isEmpty ? nil : text)
            return
        }
        guard let marked else { return }
        if scope == nil, chosen == nil, isFindingFiles, isLastResort(marked) {
            opensWhenFound = true
            return
        }
        open(marked)
    }

    private func isLastResort(_ result: SearchResult) -> Bool {
        switch result {
        case .ask, .webSearch: true
        default: false
        }
    }

    /// ⌘Enter shows the marked app or file in Finder.
    /// - Returns: false when it's neither.
    @discardableResult
    public func reveal() -> Bool {
        guard let url = marked?.fileURL else { return false }
        hidePanel()
        desktop.reveal(url)
        return true
    }

    /// Tab asks Claude what's typed.
    public func tab() {
        guard scope == nil else { return }
        forgetEnter()
        ask(typed)
    }

    /// Enter on `result`, or a click on it.
    public func open(_ result: SearchResult) {
        notice = nil
        if case .command(let command) = result, command.needsConfirmation, confirming != command {
            chosen = result.id
            confirming = command
            confirmingCommand = nil
            return
        }
        if case .appCommand(let command) = result, command.confirmation != nil, confirmingCommand != command {
            chosen = result.id
            confirming = nil
            confirmingCommand = command
            return
        }
        forgetEnter()
        switch result {
        case .calculation, .ask, .webAddress, .webSearch: break
        case .appCommand(let command):
            if command.tracksUsage { usage.note(result.id) }
        default:
            usage.note(result.id)
        }
        switch result {
        case .app(let app): open(app.url, named: app.name)
        case .appCommand(let command): openAppCommand(command)
        case .file(let file): open(file.url, named: file.name)
        case .settingsPage(let page): open(URL(string: page.link)!, named: page.name)
        case .webAddress(let url): open(url, named: url.host() ?? "the page")
        case .webSearch(let text, let engine): open(engine.url(for: text), named: engine.name)
        case .command(let command): leave(orSay: "\(command.name) didn't work.") { try await $0.run(command) }
        case .systemSwitch(let item):
            leave(orSay: "\(item.setting.title) didn't work.") { try await $0.toggle(item.setting) }
        case .calculation(let calculation):
            hidePanel()
            desktop.copy(calculation.number)
        case .clipboardHistory: showClips()
        case .ask(let text): ask(text)
        }
    }

    private func openAppCommand(_ command: AppCommand) {
        if case .prompt = scope?.kind {
            let text = typed
            guard !text.isEmpty || command.prompt?.allowsEmpty == true else { return }
            runAppCommand(command, input: text.isEmpty ? nil : text)
            return
        }
        if command.prompt != nil {
            pushScope(SearchScope(title: command.title, appURL: command.appURL, symbol: command.symbol, kind: .prompt(command)))
            return
        }
        switch command.operation {
        case .browseCommands(let title, let appURL, let symbol, let commands):
            pushScope(SearchScope(title: title, appURL: appURL ?? command.appURL, symbol: symbol ?? command.symbol, kind: .commands(commands)))
        case .browseAppMenu(let pid, let appName, let appURL):
            let loadingScope = SearchScope(title: "\(appName) Menu", appURL: appURL, symbol: "menubar.rectangle", kind: .commands([], loading: true))
            pushScope(loadingScope)
            let depth = scopeStack.count
            menuLoad?.cancel()
            menuLoad = Task { [desktop] in
                let items = await desktop.menuItems(for: pid)
                guard !Task.isCancelled, scopeStack.count == depth else { return }
                let loaded = SearchScope(title: "\(appName) Menu", appURL: appURL, symbol: "menubar.rectangle", kind: .commands(items, loading: false))
                scopeStack[depth - 1].scope = loaded
                scope = loaded
                if items.isEmpty {
                    notice = "Couldn't read menu items for \(appName). Allow sprig in Accessibility."
                }
                refresh()
            }
        case .copy(let text):
            clearScopes()
            hidePanel()
            desktop.copy(text)
        default:
            runAppCommand(command, input: nil)
        }
    }

    private func runAppCommand(_ command: AppCommand, input: String?) {
        clearScopes()
        leave(orSay: "\(command.title) didn't work.") { try await $0.run(command, input: input) }
    }

    private func open(_ url: URL, named name: String) {
        clearScopes()
        leave(orSay: "Couldn't open \(name).") { try await $0.open(url) }
    }

    /// Hides the Panel and does `work`. When it fails, says so with `failure` and the reason.
    private func leave(orSay failure: String, _ work: @escaping @MainActor (any Desktop) async throws -> Void) {
        hidePanel()
        Task { [desktop] in
            do {
                try await work(desktop)
            } catch {
                reportFailure("\(failure) \(error.localizedDescription)")
            }
        }
    }
}
