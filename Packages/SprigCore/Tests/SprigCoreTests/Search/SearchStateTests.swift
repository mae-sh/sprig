import Foundation
import Testing
import SprigCore

@MainActor
@Suite struct SearchStateTests {
    private let desktop = FakeDesktop()
    private let finder = FakeFileFinder()
    private let store = TestDefaults()
    private let settings: Settings
    private let usage: UsageLog
    private let search: SearchState

    init() {
        settings = Settings(defaults: store.defaults)
        usage = UsageLog(defaults: store.defaults)
        search = SearchState(desktop: desktop, finder: finder, settings: settings, usage: usage, fileDelay: .zero)
        search.apps = ["Calculator", "Calendar", "Clock", "FaceTime", "Safari", "System Settings", "Visual Studio Code"].map(Self.app)
        search.switches = SystemSwitch.Setting.allCases.map { SystemSwitch($0, isOn: true) }
    }

    private static func app(_ name: String) -> InstalledApp {
        InstalledApp(url: URL(filePath: "/Applications/\(name).app"), name: name)
    }

    private static func file(_ path: String, isFolder: Bool = false, lastUsed: Date? = nil) -> FoundFile {
        FoundFile(url: URL(filePath: path), isFolder: isFolder, lastUsed: lastUsed)
    }

    private func titles(_ section: String) -> [String] {
        search.sections.first { $0.title == section }?.results.map(\.title) ?? []
    }

    // MARK: Finding

    @Test(arguments: [
        ("cal", ["Calculator", "Calendar"]),
        ("saf", ["Safari"]),
        ("code", ["Visual Studio Code"]),
        ("vsc", ["Visual Studio Code"]),
        ("vscode", ["Visual Studio Code"]),
        ("code visual", ["Visual Studio Code"]),
        ("ft", ["FaceTime"]),
        ("sysset", ["System Settings"]),
        ("fari", ["Safari"]),
        ("SÁFARI", ["Safari"]),
        ("zzz", []),
    ])
    func findsAppsByName(typed: String, expected: [String]) {
        search.input = typed
        #expect(titles("Apps") == expected)
    }

    @Test func findsAnAppByItsFileNameToo() {
        search.apps = [InstalledApp(url: URL(filePath: "/Applications/Visual Studio Code.app"), name: "Code", otherName: "Visual Studio Code")]
        search.input = "visual"
        #expect(titles("Apps") == ["Code"])
    }

    @Test func aBetterMatchComesFirstWhateverItsKind() {
        search.input = "lock"
        #expect(search.marked == .command(.lock))
        #expect(titles("Apps") == ["Clock"])

        search.input = "clock"
        #expect(search.marked == .app(Self.app("Clock")))
    }

    @Test func theAppOpenedMostComesFirstAmongEqualMatches() {
        search.input = "cal"
        #expect(search.marked?.title == "Calculator")
        search.open(.app(Self.app("Calendar")))

        search.openFresh()
        search.input = "cal"
        #expect(search.marked?.title == "Calendar")
    }

    @Test(arguments: [("trash", "Empty Bin"), ("reboot", "Restart"), ("dark", "Toggle Dark Mode"), ("wifi", "Wi-Fi"), ("clipboard", "Clipboard History")])
    func findsSystemResultsByOtherWords(typed: String, expected: String) {
        search.input = typed
        #expect(search.marked?.title == expected)
    }

    @Test(arguments: [
        ("wifi off", SystemSwitch.Setting.wifi), ("toggle wifi", .wifi), ("turn on bluetooth", .bluetooth), ("unmute", .mute),
        ("hide dock", .hidesDock), ("true tone", .trueTone), ("reduce motion", .reduceMotion), ("grayscale", .greyscale),
    ])
    func findsSettingsToSwitch(typed: String, expected: SystemSwitch.Setting) {
        search.input = typed
        #expect(search.marked == .systemSwitch(SystemSwitch(expected, isOn: true)))
    }

    @Test(arguments: [("wifi", "Wi-Fi", SystemSwitch.Setting.wifi), ("wif", "Wi-Fi", .wifi), ("bluetooth", "Bluetooth", .bluetooth), ("dock", "Desktop & Dock", .hidesDock)])
    func aSettingsPageStaysAboveItsSwitchHoweverOftenThatIsUsed(typed: String, page: String, setting: SystemSwitch.Setting) {
        for _ in 1...20 { search.open(.systemSwitch(SystemSwitch(setting, isOn: true))) }
        search.input = typed
        #expect(search.marked?.title == page)
        #expect(titles("System").contains(setting.title))
    }

    @Test func aSwitchSaysHowItIsSetAndEnterTogglesIt() async throws {
        var hidden = false
        search.hidePanel = { hidden = true }
        search.switches = [SystemSwitch(.mute, isOn: false)]
        search.input = "mute"
        #expect(search.marked?.detail() == "Off")
        #expect(search.marked?.verb == "Turn On")
        search.switches = [SystemSwitch(.mute, isOn: nil)]
        #expect(search.marked?.detail() == nil)
        #expect(search.marked?.verb == "Toggle")

        search.enter()

        #expect(hidden)
        try await until { !desktop.toggled.isEmpty }
        #expect(desktop.toggled == [.mute])
    }

    @Test(arguments: ["cal", "on", "off", "sparen"])
    func aLooseMatchNeverOffersASwitch(typed: String) {
        search.input = typed
        #expect(!titles("System").contains { $0.hasPrefix("Toggle") })
    }

    @Test func aSettingThisMacCannotSwitchIsNotOffered() {
        search.switches = []
        search.input = "toggle wifi"
        #expect(titles("System") == [])
    }

    @Test func aSumShowsItsAnswerAndEnterCopiesIt() {
        var hidden = false
        search.hidePanel = { hidden = true }
        search.input = "1200*3"
        #expect(search.marked?.detail() == "1200*3")

        search.enter()

        #expect(desktop.copies == ["3600"])
        #expect(hidden)
    }

    @Test func filesArriveBelowTheRestAndSayWhereTheyAre() async throws {
        let home = URL(filePath: "/Users/someone")
        finder.all = [
            Self.file("/Users/someone/Documents/Uni/Calculus week 4.pdf"),
            Self.file("/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/Notes/calls", isFolder: true),
            Self.file("/Users/someone/local.txt"),
            Self.file("/Users/someone/Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault/recall.md"),
        ]
        search.input = "cal"
        #expect(titles("Files") == [])

        try await until { !titles("Files").isEmpty }

        #expect(search.sections.map(\.title) == ["Apps", "Files", "Use “cal” with"])
        let files = search.sections[1].results
        #expect(files.map(\.title) == ["Calculus week 4.pdf", "calls", "local.txt", "recall.md"])
        #expect(files.map { $0.detail(home: home) } == ["Documents › Uni", "iCloud Drive › Notes", "Home", "iCloud Drive › obsidian › Vault"])
        #expect(files.map(\.kind) == ["PDF", "Folder", "TXT", "MD"])
    }

    @Test func theMostRecentlyOpenedFileComesFirstAmongEqualMatches() async throws {
        finder.all = [
            Self.file("/a/report old.pdf", lastUsed: Date(timeIntervalSinceReferenceDate: 1)),
            Self.file("/a/report new.pdf", lastUsed: Date(timeIntervalSinceReferenceDate: 2)),
        ]
        search.input = "report"
        try await until { !titles("Files").isEmpty }
        #expect(titles("Files") == ["report new.pdf", "report old.pdf"])
    }

    /// The last files stay while more is typed, when they still match, so the list doesn't jump.
    @Test func filesThatStillMatchStayWhileTheNextOnesAreFound() async throws {
        finder.all = [Self.file("/a/budget.xlsx"), Self.file("/a/buddy.png")]
        search.input = "bud"
        try await until { !titles("Files").isEmpty }

        finder.isHeld = true
        search.input = "budg"

        #expect(titles("Files") == ["budget.xlsx"])
        finder.isHeld = false
    }

    @Test func anOldSearchsFilesNeverReplaceTheNewOnes() async throws {
        finder.all = [Self.file("/a/alpha.txt"), Self.file("/a/beta.txt")]
        finder.isHeld = true
        search.input = "alpha"
        try await until { finder.asked == ["alpha"] }
        search.input = "beta"
        try await until { finder.asked == ["alpha", "beta"] }
        finder.isHeld = false

        try await until { !titles("Files").isEmpty }
        for _ in 0..<20 { await Task.yield() }

        #expect(titles("Files") == ["beta.txt"])
    }

    @Test func aWebAddressOpensAndAFileNameIsNotOne() {
        search.input = "github.com/apple"
        #expect(search.marked == .webAddress(URL(string: "https://github.com/apple")!))
        search.input = "notes.md"
        #expect(search.marked == .ask("notes.md"))
    }

    @Test func aFileThatArrivesNeverTakesTheMarkFromAWebAddress() async throws {
        finder.all = [Self.file("/a/example.com notes.txt")]
        search.input = "example.com"
        try await until { !titles("Files").isEmpty }
        #expect(search.marked == .webAddress(URL(string: "https://example.com")!))
    }

    @Test func theWebIsSearchedWithTheChosenEngine() async throws {
        settings.searchEngine = .duckDuckGo
        search.input = "c++ & rust"
        let web = try #require(search.sections.last?.results.last)
        #expect(web.title == "Search DuckDuckGo")

        search.open(web)

        try await until { !desktop.opened.isEmpty }
        #expect(desktop.opened.map(\.absoluteString) == ["https://duckduckgo.com/?q=c%2B%2B%20%26%20rust"])
    }

    // MARK: Suggestions

    @Test func suggestsWhatWasOpenedMostThenWhatMacOSSaysWasUsedLast() async throws {
        let notes = Self.file("/a/notes.txt")
        finder.all = [notes]
        search.apps = [
            Self.app("Safari"),
            InstalledApp(url: URL(filePath: "/Applications/Mail.app"), name: "Mail", lastUsed: Date(timeIntervalSinceReferenceDate: 1)),
            InstalledApp(url: URL(filePath: "/Applications/Music.app"), name: "Music", lastUsed: Date(timeIntervalSinceReferenceDate: 2)),
        ]
        search.open(.app(Self.app("Safari")))
        search.open(.file(notes))
        search.open(.file(notes))

        search.openFresh()

        #expect(titles("Suggestions") == ["notes.txt", "Safari", "Music", "Mail"])
        #expect(search.sections.count == 1)
    }

    @Test func aFileThatIsGoneIsNotSuggested() {
        search.open(.file(Self.file("/a/gone.txt")))
        search.openFresh()
        #expect(search.sections.isEmpty)
        #expect(search.marked == nil)
    }

    @Test func openingsCountForLessAsTimePasses() {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        let usage = UsageLog(defaults: store.defaults, now: { now })
        let search = SearchState(desktop: desktop, finder: finder, settings: settings, usage: usage)
        search.apps = [Self.app("Safari"), Self.app("Clock")]
        search.open(.app(Self.app("Safari")))
        search.open(.app(Self.app("Safari")))
        now += 60 * 24 * 60 * 60
        search.open(.app(Self.app("Clock")))

        search.openFresh()

        #expect(search.sections.first?.results.map(\.title) == ["Clock", "Safari"])
    }

    // MARK: Keys

    @Test func theArrowsMoveTheMarkAndStopAtTheEnds() {
        search.input = "cal"
        search.arrowKey(.up)
        #expect(search.marked?.title == "Calculator")
        search.arrowKey(.down)
        #expect(search.marked?.title == "Calendar")
        for _ in 0..<10 { search.arrowKey(.down) }
        #expect(search.marked == .webSearch("cal", .google))
    }

    @Test func theMarkStaysOnItsResultWhenFilesArriveAndGoesBackToTheTopWhenMoreIsTyped() async throws {
        finder.all = [Self.file("/a/calls.txt")]
        search.input = "cal"
        search.arrowKey(.down)
        search.arrowKey(.down)
        #expect(search.marked == .ask("cal"))
        try await until { !titles("Files").isEmpty }
        #expect(search.marked == .ask("cal"))

        search.input = "calc"
        #expect(search.marked?.title == "Calculator")
    }

    @Test func enterOpensTheMarkedApp() async throws {
        search.input = "saf"
        search.enter()
        try await until { !desktop.opened.isEmpty }
        #expect(desktop.opened == [URL(filePath: "/Applications/Safari.app")])
    }

    /// Typed fast, Enter comes before the files do. It opens the file, not Claude.
    @Test func enterWaitsForFilesBeforeAskingClaude() async throws {
        var asked: [String] = []
        search.ask = { asked.append($0) }
        finder.all = [Self.file("/a/budget.xlsx")]
        search.input = "budget"

        search.enter()

        try await until { !desktop.opened.isEmpty }
        #expect(desktop.opened == [URL(filePath: "/a/budget.xlsx")])
        #expect(asked == [])
    }

    /// Esc, or Tab, while Enter still waits for the files.
    @Test(arguments: [true, false])
    func leavingForgetsAnEnterThatWasWaitingForFiles(byHiding: Bool) async throws {
        var asked: [String] = []
        search.ask = { asked.append($0) }
        finder.all = [Self.file("/a/budget.xlsx")]
        search.input = "budget"
        search.enter()

        if byHiding { search.panelHid() } else { search.tab() }

        try await until { !titles("Files").isEmpty }
        for _ in 0..<20 { await Task.yield() }
        #expect(desktop.opened == [])
        #expect(asked == (byHiding ? [] : ["budget"]))
    }

    @Test func hidingForgetsTheFirstEnterOfTwo() {
        search.input = "restart"
        search.enter()
        search.panelHid()
        #expect(search.confirming == nil)
    }

    @Test func enterAsksClaudeWhenNothingElseMatches() async throws {
        var asked: [String] = []
        search.ask = { asked.append($0) }
        search.input = " what is a monad "
        search.enter()
        try await until { !asked.isEmpty }
        #expect(asked == ["what is a monad"])
    }

    @Test func tabAsksClaudeWhateverIsMarked() {
        var asked: [String] = []
        search.ask = { asked.append($0) }
        search.input = "cal"
        search.tab()
        #expect(asked == ["cal"])
    }

    @Test func commandEnterShowsAppsAndFilesInFinder() {
        search.input = "saf"
        #expect(search.reveal())
        #expect(desktop.revealed == [URL(filePath: "/Applications/Safari.app")])
        search.input = "2+2"
        #expect(!search.reveal())
    }

    @Test(arguments: [SystemCommand.restart, .shutDown, .logOut, .emptyBin])
    func whatCannotBeUndoneNeedsASecondEnter(command: SystemCommand) async throws {
        search.input = command.name
        #expect(search.marked == .command(command))
        search.enter()
        #expect(search.confirming == command)
        #expect(desktop.ran == [])

        search.enter()
        try await until { !desktop.ran.isEmpty }
        #expect(desktop.ran == [command])
    }

    @Test func movingOnOrReopeningForgetsTheFirstEnter() {
        search.input = "restart"
        search.enter()
        search.arrowKey(.down)
        #expect(search.confirming == nil)
        search.arrowKey(.up)
        search.enter()
        #expect(search.confirming == .restart)
        search.input = "restar"
        #expect(search.confirming == nil)
        search.enter()
        search.openFresh()
        #expect(search.confirming == nil)
        #expect(desktop.ran == [])
    }

    @Test func aFailureIsReportedWithItsReason() async throws {
        var failures: [String] = []
        search.reportFailure = { failures.append($0) }
        desktop.failure = .init(errorDescription: "It's damaged.")
        search.input = "saf"
        search.enter()
        try await until { !failures.isEmpty }
        search.input = "lock screen"
        search.enter()
        try await until { failures.count == 2 }
        #expect(failures == ["Couldn't open Safari. It's damaged.", "Lock Screen didn't work. It's damaged."])
    }

    @Test func aNoticeStaysUntilSomethingIsTyped() {
        search.openFresh(notice: "Couldn't open Safari.")
        #expect(search.notice == "Couldn't open Safari.")
        search.input = "s"
        #expect(search.notice == nil)
    }

    // MARK: App integrations & scopes

    @Test func findsAppCommandsProjectsAndShortcutsAndRunsThem() async throws {
        let obsidianURL = URL(filePath: "/Applications/Obsidian.app")
        let editorURL = URL(filePath: "/Applications/Zed.app")
        let dailyNote = AppCommand(
            id: "obsidian.daily",
            title: "Today's Daily Note",
            detail: "Obsidian · Notes",
            kind: "Note",
            verb: "Open",
            keywords: ["obsidian", "daily", "journal"],
            appURL: obsidianURL,
            appBundleID: "md.obsidian",
            group: .commands,
            operation: .openURL(URL(string: "obsidian://daily?vault=Notes")!)
        )
        let project = AppCommand(
            id: "editor.project.sprig",
            title: "sprig",
            detail: "Zed",
            kind: "Project",
            verb: "Open",
            keywords: ["zed", "zed sprig"],
            appURL: editorURL,
            appBundleID: "dev.zed.Zed",
            group: .projects,
            operation: .shell(executable: "/usr/local/bin/zed", arguments: ["/tmp/sprig"], appendInput: false, activateApp: editorURL)
        )
        let shortcut = AppCommand(
            id: "shortcut.daily",
            title: "Morning Routine",
            detail: "Shortcut",
            kind: "Shortcut",
            verb: "Run",
            keywords: ["shortcut"],
            group: .shortcuts,
            operation: .shortcut(name: "Morning Routine")
        )
        search.appCommands = [dailyNote, project, shortcut]

        search.input = "daily"
        #expect(search.marked == .appCommand(dailyNote))
        search.enter()
        try await until { desktop.ranAppCommands.count == 1 }
        #expect(desktop.ranAppCommands.first?.command == dailyNote)

        search.openFresh()
        search.input = "zed sprig"
        #expect(search.marked == .appCommand(project))

        search.input = "morning"
        #expect(search.marked == .appCommand(shortcut))
    }

    @Test func commandKOpensAppActionsAndEscReturnsToPreviousSearch() async throws {
        let appURL = URL(filePath: "/Applications/Tailscale.app")
        let tailscale = InstalledApp(url: appURL, name: "Tailscale", bundleID: "io.tailscale.ipn.macsys")
        search.apps = [tailscale]
        search.runningApps = [RunningApp(processID: 99, bundleID: "io.tailscale.ipn.macsys", name: "Tailscale", url: appURL, isRegular: false)]
        let disconnect = AppCommand(
            id: "tailscale.down",
            title: "Disconnect Tailscale",
            detail: "Tailscale",
            verb: "Disconnect",
            appURL: appURL,
            appBundleID: "io.tailscale.ipn.macsys",
            operation: .menuBarExtra(bundleID: "io.tailscale.ipn.macsys", appURL: appURL, itemTitle: "Disconnect")
        )
        search.appCommands = [disconnect]

        search.input = "tailscale"
        #expect(search.canOpenActions)
        #expect(search.toggleActions())
        #expect(search.scope?.title == "Tailscale")
        #expect(search.input == "")
        #expect(titles("Tailscale").contains("Disconnect Tailscale"))
        #expect(titles("Tailscale").contains("Quit Tailscale"))
        #expect(titles("Tailscale").contains("Force Quit Tailscale"))

        // Filtering inside Actions narrows to Force Quit, which requires a second Enter.
        search.input = "force quit"
        #expect(search.marked?.title == "Force Quit Tailscale")
        search.enter()
        #expect(search.isConfirming)
        #expect(desktop.ranAppCommands.isEmpty)
        search.enter()
        try await until { desktop.ranAppCommands.count == 1 }
        #expect(desktop.ranAppCommands.first?.command.title == "Force Quit Tailscale")

        // Opening Actions again and pressing Esc restores the previous search text.
        search.openFresh()
        search.input = "tailscale"
        #expect(search.toggleActions())
        #expect(search.escape())
        #expect(search.scope == nil)
        #expect(search.input == "tailscale")
        #expect(!search.escape())
    }

    @Test func promptCommandsCollectInputBeforeRunning() async throws {
        let obsidianURL = URL(filePath: "/Applications/Obsidian.app")
        let searchNotes = AppCommand(
            id: "obsidian.search",
            title: "Search Obsidian",
            detail: "Obsidian · Notes",
            verb: "Search",
            appURL: obsidianURL,
            operation: .openURLTemplate(prefix: "obsidian://search?vault=Notes&query=", suffix: "", emptyFallback: nil),
            prompt: AppCommand.Prompt(placeholder: "Search Notes…", verb: "Search", allowsEmpty: false)
        )
        search.appCommands = [searchNotes]

        search.input = "obsidian"
        search.enter()
        #expect(search.scope?.title == "Search Obsidian")
        #expect(desktop.ranAppCommands.isEmpty)

        // Empty input doesn't run when allowsEmpty is false.
        search.enter()
        #expect(desktop.ranAppCommands.isEmpty)

        // Backspace on empty input pops back.
        #expect(search.backspaceWhenEmpty())
        #expect(search.scope == nil)

        // Re-enter prompt, type text, and run.
        search.enter()
        search.input = "buy oat milk"
        search.enter()
        try await until { desktop.ranAppCommands.count == 1 }
        #expect(desktop.ranAppCommands.first?.command == searchNotes)
        #expect(desktop.ranAppCommands.first?.input == "buy oat milk")
    }

    @Test func frontmostAppMenuSearchLoadsAndFiltersMenuItems() async throws {
        let obsidianURL = URL(filePath: "/Applications/Obsidian.app")
        search.runningApps = [
            RunningApp(processID: 55, bundleID: "md.obsidian", name: "Obsidian", url: obsidianURL, isFrontmost: true, isRegular: true),
        ]
        let newTab = AppCommand(
            id: "menu.55.File/New Tab",
            title: "New Tab",
            detail: "File",
            kind: "⌘T",
            verb: "Run",
            operation: .appMenuItem(processID: 55, path: ["File", "New Tab"]),
            searchableAtTopLevel: false
        )
        desktop.menusByPID[55] = [newTab]

        search.input = "menu"
        #expect(search.marked?.title == "Search Obsidian Menu")
        search.enter()
        try await until { !titles("Obsidian Menu").isEmpty }
        #expect(titles("Obsidian Menu") == ["New Tab"])

        search.input = "tab"
        search.enter()
        try await until { desktop.ranAppCommands.count == 1 }
        #expect(desktop.ranAppCommands.first?.command == newTab)
    }

    @Test func folderActionsOfferInstalledDeveloperToolsAndPluginTargets() async throws {
        let customIDE = InstalledApp(url: URL(filePath: "/Applications/CustomIDE.app"), name: "CustomIDE", bundleID: "com.example.ide")
        let ghostty = InstalledApp(url: URL(filePath: "/Applications/Ghostty.app"), name: "Ghostty", bundleID: "com.mitchellh.ghostty")
        search.apps = [customIDE, ghostty]
        search.openInTargets = [
            FileOpenTarget(
                bundleID: "com.example.ide",
                label: "CustomIDE",
                foldersOnly: true,
                cliExecutable: "/usr/local/bin/custom-ide",
                cliArguments: ["open", "{path}"]
            ),
        ]
        finder.all = [Self.file("/Users/someone/projects/demo", isFolder: true)]

        search.input = "demo"
        try await until { !titles("Files").isEmpty }
        #expect(search.marked?.title == "demo")
        #expect(search.toggleActions())
        let actionTitles = titles("demo")
        #expect(actionTitles.contains("Open in CustomIDE"))
        #expect(actionTitles.contains("Open in Ghostty"))
        #expect(actionTitles.contains("Copy Path"))

        search.input = "customide"
        search.enter()
        try await until { desktop.ranAppCommands.count == 1 }
        #expect(desktop.ranAppCommands.first?.command.operation == .shell(
            executable: "/usr/local/bin/custom-ide",
            arguments: ["open", "/Users/someone/projects/demo"],
            appendInput: false,
            activateApp: customIDE.url
        ))
    }
}
