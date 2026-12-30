#if DEBUG
import AppKit
import SprigCore

/// Look shots: `SPRIG_LOOK=<shot>` starts a Debug build on one screen with canned content, for
/// screenshots (scripts/look-shots.sh). The Panel runs on a scripted Backend and Selection, so no
/// Claude Code process starts and nothing is read from or pasted into other apps. Settings are kept
/// apart from the real ones. `SPRIG_LOOK_KEYS="down tab"` presses those keys first, by the names in
/// LookKeyPress. Once the screen has settled, sprig prints `look-ready <window number>`.
enum LookShot: String, CaseIterable {
    case ask, answer, actions, explain, rewrite, problem, settings, setup
    case suggestions, search, switches, calculator, confirm, clips, copying, commands, appActions

    static var requested: LookShot? {
        ProcessInfo.processInfo.environment["SPRIG_LOOK"].flatMap(LookShot.init(rawValue:))
    }
}

@MainActor
final class LookDelegate: NSObject, NSApplicationDelegate {
    private let shot: LookShot
    private let settings: Settings
    private let plan = PlanBackend.live()
    private let history = ClipHistory()
    /// The windows' owners, kept alive while sprig runs.
    private var owners: [AnyObject] = []

    init(shot: LookShot) {
        self.shot = shot
        let suite = "app.sprig.look"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        settings = Settings(defaults: UserDefaults(suiteName: suite) ?? .standard)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let fixes = SystemFixes(plan: plan)
        // Offered as in sprig, where it opens Settings.
        fixes.openSettings = {}
        var settle: Duration = .milliseconds(800)
        switch shot {
        case .settings:
            let backend = ChosenBackend(settings: settings, plan: plan, apiKey: LookBackend(reply: ""))
            let window = SettingsWindow(
                settings: settings,
                loginItem: LoginItem(),
                backend: backend,
                apiKeys: LookKeys(),
                spotlight: SpotlightHotkey(),
                folders: FolderAccess(),
                clipboard: ClipboardWatcher(history: history, settings: settings),
                clipHistory: history
            )
            owners.append(window)
            window.show()
        case .setup:
            let backend = ChosenBackend(settings: settings, plan: plan, apiKey: LookBackend(reply: ""))
            let accessibility = AccessibilityPermission()
            let claudeCode = ClaudeCodeCheck(plan: plan)
            let setup = SetupWindow(accessibility: accessibility, spotlight: SpotlightHotkey(), folders: FolderAccess(), claudeCode: claudeCode, fixes: fixes, backend: backend)
            owners += [accessibility, claudeCode, setup]
            accessibility.start()
            setup.show()
            Task { await claudeCode.check() }
            settle = .milliseconds(2500)
        case .ask, .answer, .actions, .explain, .rewrite, .problem, .suggestions, .search, .switches, .calculator, .confirm, .clips, .copying, .commands, .appActions:
            // The Mac's own apps, never its files or what was used.
            let defaults = UserDefaults(suiteName: "app.sprig.look") ?? .standard
            let panel = PanelController(
                backend: Self.backend(for: shot),
                textBridge: LookBridge(),
                settings: settings,
                accessibility: AccessibilityPermission(),
                fixes: fixes,
                search: SearchState(desktop: LookDesktop(), finder: LookFiles(), settings: settings, usage: UsageLog(defaults: defaults)),
                clips: ClipListState(history: history, paster: LookBridge()),
                watcher: ClipboardWatcher(history: history, settings: settings)
            )
            owners.append(panel)
            let face: PanelModel.Face = switch shot {
            case .suggestions, .search, .switches, .calculator, .confirm, .commands, .appActions: .search
            case .clips, .copying: .clips
            default: .ask
            }
            panel.showForLook(face) { [shot, history] model in
                Self.prepare(model.state, for: shot)
                Self.prepare(model.search, for: shot)
                if shot == .clips { Self.fill(history, model.clips) }
            }
        }
        Task {
            try? await Task.sleep(for: settle)
            if shot == .copying { await copyThings() }
            await LookKeyPress.pressRequested()
            let window = NSApp.windows.first { $0.isVisible && $0.isKeyWindow } ?? NSApp.windows.first(where: \.isVisible)
            print("look-ready \(window?.windowNumber ?? 0)")
            fflush(stdout)
        }
    }

    private static let note = Selection(
        text: "Idempotent operations can be retried safely: running one twice has the same effect as running it once.",
        isEditable: false,
        bounds: nil,
        app: SourceApp(processID: 0, name: "Safari")
    )

    private static let draft = Selection(
        text: "hey, just checking if your still ok to meet tomorow at 3? i can bring the the slides",
        isEditable: true,
        bounds: nil,
        app: SourceApp(processID: 0, name: "Messages")
    )

    private static func backend(for shot: LookShot) -> LookBackend {
        switch shot {
        case .answer:
            LookBackend(reply: """
            Use a soft reset:

            ```sh
            git reset --soft HEAD~1
            ```

            The branch moves back one commit and its changes stay **staged**. Use `git reset HEAD~1` instead to keep them unstaged.
            """)
        case .explain:
            LookBackend(reply: """
            An **idempotent** operation gives the same result however many times you run it.

            That makes retries safe. If a request times out and you can't tell whether it went through, you can send it again without doing the thing twice, like pressing a lift button that's already lit.
            """)
        case .rewrite:
            LookBackend(reply: "Hey, just checking if you're still OK to meet tomorrow at 3? I can bring the slides.")
        case .problem:
            LookBackend(reply: "", problem: .planLimit(resetsAt: Date().addingTimeInterval(2 * 60 * 60)))
        case .ask, .actions, .settings, .setup, .suggestions, .search, .switches, .calculator, .confirm, .clips, .copying, .commands, .appActions:
            LookBackend(reply: "")
        }
    }

    private static func prepare(_ state: PanelState, for shot: LookShot) {
        switch shot {
        case .ask:
            state.openFresh()
        case .answer:
            state.openFresh()
            _ = state.submit("How do I undo my last git commit but keep the changes?")
        case .actions:
            state.openFresh(selection: note, app: note.app)
        case .explain:
            state.openFresh(selection: note, app: note.app)
            _ = state.run(Action.explain)
        case .rewrite:
            state.openFresh(selection: draft, app: draft.app)
            _ = state.run(Action.proofread)
        case .problem:
            state.openFresh()
            _ = state.submit("What's the tallest mountain in Australia?")
        case .settings, .setup, .suggestions, .search, .switches, .calculator, .confirm, .clips, .copying, .commands, .appActions:
            break
        }
    }

    private static func prepare(_ search: SearchState, for shot: LookShot) {
        let names = ["Calculator", "Calendar", "Mail", "Maps", "Music", "Notes", "Photos", "Reminders", "Weather"]
        search.apps = names.enumerated().map { index, name in
            InstalledApp(url: URL(filePath: "/System/Applications/\(name).app"), name: name, lastUsed: Date(timeIntervalSinceReferenceDate: Double(-index)))
        }
        switch shot {
        case .search: search.input = "cal"
        case .switches:
            search.switches = SystemSwitch.Setting.allCases.map { SystemSwitch($0, isOn: $0 == .bluetooth ? nil : $0 == .wifi) }
            search.input = "toggle"
        case .calculator: search.input = "5 km in miles"
        case .confirm:
            search.input = "restart"
            search.enter()
        case .commands:
            let notesURL = URL(filePath: "/System/Applications/Notes.app")
            let musicURL = URL(filePath: "/System/Applications/Music.app")
            let terminalURL = URL(filePath: "/System/Applications/Utilities/Terminal.app")
            search.appCommands = [
                AppCommand(
                    id: "look.daily",
                    title: "Today's Daily Note",
                    detail: "Obsidian · Notes",
                    kind: "Note",
                    verb: "Open",
                    keywords: ["obsidian", "daily", "note"],
                    appURL: notesURL,
                    group: .commands,
                    operation: .openURL(notesURL)
                ),
                AppCommand(
                    id: "look.music",
                    title: "Play / Pause Music",
                    detail: "Apple Music",
                    kind: "Media",
                    verb: "Toggle",
                    keywords: ["play", "pause", "music", "note"],
                    appURL: musicURL,
                    group: .commands,
                    operation: .appleScript(app: "Music", script: "playpause", activate: false)
                ),
                AppCommand(
                    id: "look.window",
                    title: "New Terminal Window",
                    detail: "Terminal",
                    kind: "Command",
                    verb: "Open",
                    keywords: ["terminal", "window", "note"],
                    appURL: terminalURL,
                    group: .commands,
                    operation: .openURL(terminalURL)
                ),
            ]
            search.input = "note"
        case .appActions:
            let notesURL = URL(filePath: "/System/Applications/Notes.app")
            search.apps = [
                InstalledApp(url: notesURL, name: "Notes", bundleID: "com.apple.Notes"),
            ]
            search.runningApps = [
                RunningApp(processID: 42, bundleID: "com.apple.Notes", name: "Notes", url: notesURL, isFrontmost: true),
            ]
            search.appCommands = [
                AppCommand(
                    id: "look.notes.new",
                    title: "New Note",
                    detail: "Notes",
                    kind: "Command",
                    verb: "Create",
                    appURL: notesURL,
                    appBundleID: "com.apple.Notes",
                    operation: .openURL(notesURL)
                ),
            ]
            search.input = "notes"
            _ = search.toggleActions()
        default: break
        }
    }

    /// Copies one thing of each kind on a pasteboard of its own, never the user's clipboard, with
    /// the real watcher looking after each. Then prints the Clips it kept: the ones marked secret
    /// and temporary mustn't be there.
    private func copyThings() async {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let watcher = ClipboardWatcher(history: history, settings: settings, pasteboard: pasteboard)
        func copy(_ write: (NSPasteboardItem) -> Void) async {
            let item = NSPasteboardItem()
            write(item)
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
            watcher.look()
            try? await Task.sleep(for: .milliseconds(200))
        }
        let picture = NSWorkspace.shared.icon(forFile: "/System/Applications/Photos.app").tiffRepresentation ?? Data()
        await copy { $0.setString("plain text", forType: .string) }
        await copy {
            $0.setString("styled text", forType: .string)
            $0.setData(Data("{\\rtf1 styled text}".utf8), forType: .rtf)
        }
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"] {
            await copy {
                $0.setString("must not be kept: \(marker)", forType: .string)
                $0.setData(Data(), forType: .init(marker))
            }
        }
        await copy { $0.setData(picture, forType: .tiff) }
        await copy { $0.setString(URL(filePath: "/System/Applications/Photos.app").absoluteString, forType: .fileURL) }
        for clip in history.clips { print("look-clip \(clip.title) styled:\(clip.styled.count)") }
        settings.keepsClips = false
        await copy { $0.setString("must not be kept: turned off", forType: .string) }
        settings.keepsClips = true
        print("look-clips \(history.clips.count)")
    }

    private static func fill(_ history: ClipHistory, _ list: ClipListState) {
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Photos.app")
        let picture = icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) ?? Data()
        history.add(Clip(content: .text("git switch -c feat/launcher"), appName: "Terminal"))
        history.add(Clip(content: .files([URL(filePath: "/System/Library/CoreServices/DefaultDesktop.heic")]), appName: "Finder"))
        history.add(Clip(content: .image(picture, width: 1024, height: 768), appName: "Preview"))
        history.add(Clip(content: .text("https://developer.apple.com/documentation/appkit/nspasteboard"), appName: "Safari"))
        history.add(Clip(content: .text("Hey, just checking if you're still OK to meet tomorrow at 3? I can bring the slides."), appName: "Messages"))
        list.openFresh(from: note.app, accessibilityTrusted: true)
    }
}

/// Opens nothing and runs nothing: it only prints what it was asked to do.
@MainActor
private struct LookDesktop: Desktop {
    func open(_ url: URL) async throws { print("look-open \(url.absoluteString)") }
    func reveal(_ url: URL) { print("look-reveal \(url.absoluteString)") }
    func run(_ command: SystemCommand) async throws { print("look-run \(command.rawValue)") }
    func toggle(_ setting: SystemSwitch.Setting) async throws { print("look-toggle \(setting.rawValue)") }
    func run(_ command: AppCommand, input: String?) async throws { print("look-appcmd \(command.id) \(input ?? "")") }
    func copy(_ text: String) { print("look-copy \(text)") }
}

/// Two made-up files for any search that starts with "cal", and no real ones.
@MainActor
private struct LookFiles: FileFinder {
    func files(matching typed: String) async -> [FoundFile] {
        guard typed.hasPrefix("cal") else { return [] }
        let documents = URL.homeDirectory.appending(path: "Documents")
        return [
            FoundFile(url: documents.appending(path: "Uni/Calculus week 4.pdf"), isFolder: false),
            FoundFile(url: URL.homeDirectory.appending(path: "Downloads/calendar-exports"), isFolder: true),
        ]
    }

    func file(at url: URL) -> FoundFile? { nil }
}

/// Key presses for a look shot, sent through the app as the window server's are.
@MainActor
private enum LookKeyPress {
    private typealias Stroke = (code: UInt16, characters: String, flags: NSEvent.ModifierFlags)

    private static let keys: [String: Stroke] = [
        "down": (125, "\u{F701}", [.numericPad, .function]),
        "up": (126, "\u{F700}", [.numericPad, .function]),
        "enter": (36, "\r", []),
        // Held down until it repeats.
        "enter-repeat": (36, "\r", []),
        "command-enter": (36, "\r", .command),
        "tab": (48, "\t", []),
        "esc": (53, "\u{1B}", []),
        "delete": (51, "\u{7F}", []),
    ]

    /// Presses each name in `SPRIG_LOOK_KEYS`; anything that isn't a name is typed.
    static func pressRequested() async {
        for name in (ProcessInfo.processInfo.environment["SPRIG_LOOK_KEYS"] ?? "").split(separator: " ").map(String.init) {
            let strokes: [Stroke] = keys[name].map { [$0] } ?? name.map { (code: 0, characters: String($0), flags: []) }
            for stroke in strokes {
                let event = NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: stroke.flags,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
                    context: nil,
                    characters: stroke.characters,
                    charactersIgnoringModifiers: stroke.characters,
                    isARepeat: name.hasSuffix("-repeat"),
                    keyCode: stroke.code
                )
                if let event { NSApp.sendEvent(event) }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
        try? await Task.sleep(for: .milliseconds(300))
    }
}

/// Answers every message with `reply`, in a few pieces, or fails with `problem`.
private struct LookBackend: Backend {
    let reply: String
    var problem: Problem?

    func openSession() async -> any BackendSession {
        LookSession(reply: reply, problem: problem)
    }
}

private struct LookSession: BackendSession {
    let reply: String
    let problem: Problem?

    func send(_ message: String, model: Model) -> AsyncStream<BackendEvent> {
        AsyncStream { continuation in
            if let problem {
                continuation.yield(.failed(problem))
            } else {
                for line in reply.split(separator: "\n", omittingEmptySubsequences: false) {
                    continuation.yield(.textDelta(line + "\n"))
                }
                continuation.yield(.finished)
            }
            continuation.finish()
        }
    }

    func close() {}
}

/// Reads no Selection and puts nothing into other apps.
@MainActor
private struct LookBridge: TextBridge, ClipPaster {
    func readSelection() async -> Selection? { nil }
    func replaceSelection(_ selection: Selection, with text: String) async {}
    func insert(_ text: String, in app: SourceApp) async {}
    func insert(_ text: String, after selection: Selection) async {}
    func copy(_ text: String) {}
    func copy(_ clip: Clip) { print("look-copy \(clip.title)") }
    func paste(_ clip: Clip, in app: SourceApp) async { print("look-paste \(clip.title)") }
}

/// No API key, and never the Keychain.
private struct LookKeys: APIKeyStore {
    func read() throws -> String? { nil }
    func save(_ key: String) throws {}
    func delete() throws {}
}
#endif
