import AppKit
import KeyboardShortcuts
import SprigCore
import SwiftUI

/// SwiftUI has a `Settings` scene too. In this app, `Settings` is always sprig's.
typealias Settings = SprigCore.Settings

/// The Settings window, opened from the menu bar or a Problem's Open Settings. It exists only
/// while it's open.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let settings: Settings
    private let loginItem: LoginItem
    private let backend: ChosenBackend
    private let apiKeys: any APIKeyStore
    private let spotlight: SpotlightHotkey
    private let folders: FolderAccess
    private let clipboard: ClipboardWatcher
    private let clipHistory: ClipHistory
    private var window: NSWindow?

    /// - Parameters:
    ///   - backend: the Backend choice, which Settings changes.
    ///   - apiKeys: where the API key is kept, the Keychain; read only while the window is open.
    ///   - spotlight: whether macOS still keeps the Search hotkey for Spotlight.
    ///   - folders: whether Search can see files in the folders macOS protects.
    ///   - clipHistory: emptied when the Clipboard history is turned off.
    init(
        settings: Settings,
        loginItem: LoginItem,
        backend: ChosenBackend,
        apiKeys: any APIKeyStore,
        spotlight: SpotlightHotkey,
        folders: FolderAccess,
        clipboard: ClipboardWatcher,
        clipHistory: ClipHistory
    ) {
        self.settings = settings
        self.loginItem = loginItem
        self.backend = backend
        self.apiKeys = apiKeys
        self.spotlight = spotlight
        self.folders = folders
        self.clipboard = clipboard
        self.clipHistory = clipHistory
    }

    func show() {
        loginItem.refresh()
        spotlight.check()
        let window = self.window ?? make()
        self.window = window
        NSApp.comeForward()
        window.makeKeyAndOrderFront(nil)
    }

    /// Launch at login, Spotlight's shortcut and the folders allowed can change in System Settings
    /// while the window is open behind it.
    func windowDidBecomeKey(_ notification: Notification) {
        loginItem.refresh()
        spotlight.check()
        folders.recheck()
    }

    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        window = nil
    }

    private func make() -> NSWindow {
        let view = SettingsView(
            settings: settings,
            loginItem: loginItem,
            backend: backend,
            apiKey: APIKeySetting(keys: apiKeys),
            spotlight: spotlight,
            folders: folders,
            clipboard: clipboard,
            clipHistory: clipHistory
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "sprig Settings"
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 500, height: 640))
        window.contentMinSize = NSSize(width: 440, height: 320)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("sprig.settings")
        if !window.setFrameUsingName("sprig.settings") { window.center() }
        return window
    }
}

/// macOS refuses `NSApp.activate()` to an app without a Dock icon, so a window would open behind
/// the active app and get no keys. Settings opens only when the user asks, so it takes focus the
/// way macOS 13 allowed.
@MainActor
private protocol ComesForward {
    func activate(ignoringOtherApps flag: Bool)
}

extension NSApplication: ComesForward {}

extension NSApplication {
    /// Brings sprig forward for a window the user asked for.
    func comeForward() {
        (self as any ComesForward).activate(ignoringOtherApps: true)
    }
}

private struct SettingsView: View {
    @Bindable var settings: Settings
    let loginItem: LoginItem
    let backend: ChosenBackend
    let apiKey: APIKeySetting
    let spotlight: SpotlightHotkey
    let folders: FolderAccess
    let clipboard: ClipboardWatcher
    let clipHistory: ClipHistory

    var body: some View {
        Form {
            Section {
                LabeledContent("Main hotkey") {
                    KeyboardShortcuts.Recorder(for: .mainHotkey)
                        .refusing(hotkeys, except: .mainHotkey)
                        .accessibilityLabel("Main hotkey")
                }
                Toggle("Launch at login", isOn: Binding(get: { loginItem.isOn }, set: { loginItem.set($0) }))
                if loginItem.needsApproval {
                    LabeledContent("macOS needs your approval in Login Items.") {
                        Button("Open Login Items") { loginItem.openSystemSettings() }
                    }
                }
                if let warning = loginItem.warning {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("The Main hotkey opens sprig from any app: with the Actions when you've selected text, for a question when you haven't.")
            }

            Section {
                LabeledContent("Search hotkey") {
                    KeyboardShortcuts.Recorder(for: .searchHotkey) { _ in spotlight.check() }
                        .refusing(hotkeys, except: .searchHotkey)
                        .accessibilityLabel("Search hotkey")
                }
                if spotlight.isTaken {
                    LabeledContent("macOS still uses this hotkey for Spotlight. In Keyboard Shortcuts › Spotlight, turn off Show Spotlight search.") {
                        Button("Open Keyboard Settings") { SpotlightHotkey.openSettings() }
                    }
                }
                if folders.state != .allowed {
                    LabeledContent("Files in Desktop, Documents, Downloads and iCloud Drive don't show up until you allow each folder.") {
                        FolderAccessButton(folders: folders)
                    }
                }
                Picker("Search the web with", selection: $settings.searchEngine) {
                    ForEach(SearchEngine.allCases, id: \.self) { Text($0.name).tag($0) }
                }
            } header: {
                Text("Search")
            } footer: {
                Text("The Search hotkey opens apps, files and System Settings, works out sums and units, and runs commands such as Lock Screen. Tab asks Claude.")
            }

            Section {
                Toggle("Keep a clipboard history", isOn: $settings.keepsClips)
                    .onChange(of: settings.keepsClips) { _, keeps in
                        if !keeps { clipHistory.clear() }
                    }
                if settings.keepsClips {
                    LabeledContent("Clipboard history hotkey") {
                        KeyboardShortcuts.Recorder(for: .clipsHotkey)
                            .refusing(hotkeys, except: .clipsHotkey)
                            .accessibilityLabel("Clipboard history hotkey")
                    }
                    if !clipboard.isAllowed {
                        LabeledContent("macOS asks before sprig can see what you copy. Set sprig to Allow under Paste from Other Apps.") {
                            Button("Allow…") { clipboard.requestAccess() }
                        }
                    }
                }
            } header: {
                Text("Clipboard")
            } footer: {
                Text("The last \(ClipHistory.limit) things you copied, in memory only: they're gone when sprig quits or you turn this off. What password managers mark as secret is never kept.")
            }

            BackendSection(backend: backend, apiKey: apiKey)

            Section {
                ModelPicker(title: "Questions you type (↩)", model: $settings.typedAskModel)
                ModelPicker(title: "Rewrites you type (⌘↩)", model: $settings.typedRewriteModel)
            } header: {
                Text("Typed requests")
            }

            Section {
                ForEach(settings.actions.all) { action in
                    ActionRow(action: action, settings: settings, hotkeys: hotkeys)
                }
            } header: {
                Text("Actions")
            } footer: {
                Text("Give an Action its own hotkey to run it straight away on the text you've selected. Haiku is quickest and lightest on your plan's limits, Opus the most capable, Sonnet in between. A change applies from the next request.")
            }
        }
        .formStyle(.grouped)
    }

    /// sprig's hotkeys: the Panel's, then each Action's.
    private var hotkeys: [Hotkey] {
        [
            Hotkey(name: .mainHotkey, does: "opens sprig"),
            Hotkey(name: .searchHotkey, does: "opens Search"),
            Hotkey(name: .clipsHotkey, does: "opens the clipboard history"),
        ]
            + settings.actions.all.map { Hotkey(name: .action($0.id), does: "runs \($0.name)") }
    }
}

/// Has macOS ask about the folders, or opens its list once one was turned down.
struct FolderAccessButton: View {
    let folders: FolderAccess

    var body: some View {
        switch folders.state {
        case .unknown: Button("Allow Files…") { folders.request() }
        case .asking: ProgressView().controlSize(.small)
        case .incomplete: Button("Open System Settings") { FolderAccess.openSettings() }
        case .allowed: EmptyView()
        }
    }
}

/// The Backend: the Plan or an API key, and the key itself when it's chosen.
private struct BackendSection: View {
    let backend: ChosenBackend
    let apiKey: APIKeySetting

    var body: some View {
        Section {
            Picker("Answer through", selection: Binding(get: { backend.choice }, set: { choice in
                Task { await backend.choose(choice) }
            })) {
                Text("Your Claude plan").tag(BackendChoice.plan)
                Text("An API key").tag(BackendChoice.apiKey)
            }
            .pickerStyle(.radioGroup)
            if backend.choice == .apiKey {
                APIKeyField(setting: apiKey)
            }
        } header: {
            Text("Backend")
        } footer: {
            switch backend.choice {
            case .plan:
                Text("Requests go through Claude Code on your plan and cost nothing extra. Claude Code has to be installed and logged in.")
            case .apiKey:
                Text("Requests go straight to the Claude API and are billed to the key per token. The key is kept in your Keychain. A change applies from the next request.")
            }
        }
    }
}

/// Where the API key is pasted. The saved key is never shown again: the field only replaces it.
private struct APIKeyField: View {
    let setting: APIKeySetting
    @State private var pasted = ""

    var body: some View {
        LabeledContent("API key") {
            HStack {
                SecureField(setting.isSaved ? "Saved in your Keychain" : "sk-ant-…", text: $pasted)
                    .labelsHidden()
                    .accessibilityLabel("API key")
                    .onSubmit(save)
                Button("Save", action: save)
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        if setting.isSaved {
            LabeledContent("A key is saved.") {
                Button("Remove") { setting.remove() }
            }
        }
        if let warning = setting.warning {
            Text(warning)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func save() {
        setting.save(pasted)
        pasted = ""
    }
}

/// One of sprig's hotkeys and what it does, for refusing a key combination another one already has.
private struct Hotkey {
    let name: KeyboardShortcuts.Name
    let does: String
}

extension KeyboardShortcuts.Recorder {
    /// Refuses a key combination any of `hotkeys` but `name` already has, so one press never does
    /// two things.
    fileprivate func refusing(_ hotkeys: [Hotkey], except name: KeyboardShortcuts.Name) -> Self {
        shortcutValidation { shortcut in
            guard let taken = hotkeys.first(where: { $0.name != name && $0.name.shortcut == shortcut }) else { return .allow }
            return .disallow(reason: "This hotkey already \(taken.does).")
        }
    }
}

/// One Action's line: its name, its Action hotkey if the user recorded one, and the model it runs
/// on.
private struct ActionRow: View {
    let action: Action
    let settings: Settings
    /// sprig's hotkeys, so the Action's can't be one of the others.
    let hotkeys: [Hotkey]

    var body: some View {
        LabeledContent {
            HStack {
                KeyboardShortcuts.Recorder(for: .action(action.id))
                    .refusing(hotkeys, except: .action(action.id))
                    .accessibilityLabel("\(action.name) hotkey")
                ModelPicker(title: action.name, model: Binding(get: { action.model }, set: { settings.setModel($0, for: action.id) }))
                    .labelsHidden()
            }
        } label: {
            Label(action.name, systemImage: action.symbol)
        }
    }
}

private struct ModelPicker: View {
    let title: String
    @Binding var model: Model

    var body: some View {
        Picker(title, selection: $model) {
            ForEach(Model.allCases, id: \.self) { model in
                Text(model.family).tag(model)
            }
        }
    }
}

