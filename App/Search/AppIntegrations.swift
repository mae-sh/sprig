import AppKit
import SprigCore
import Synchronization
import os

/// Discovers built-in app integrations (Obsidian, Spotify, Apple Music, Ghostty, Tailscale, Apple
/// Shortcuts) and user plugins from `~/Library/Application Support/sprig/Plugins/`. Refreshes at
/// most every 30 seconds when Search opens.
@MainActor
final class AppIntegrations {
    private static let interval: TimeInterval = 30

    static var pluginsDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL.homeDirectory.appending(path: "Library/Application Support")
        return support.appending(path: "sprig/Plugins", directoryHint: .isDirectory)
    }

    private let onChange: ([AppCommand], [FileOpenTarget]) -> Void
    private var lastLook: Date?
    private var cachedShortcuts: [String] = []
    private var lastShortcutsLook: Date?

    init(onChange: @escaping ([AppCommand], [FileOpenTarget]) -> Void) {
        self.onChange = onChange
    }

    func refresh(apps: [InstalledApp], force: Bool = false) {
        if !force, let lastLook, Date.now.timeIntervalSince(lastLook) < Self.interval { return }
        lastLook = .now
        let refreshShortcuts = lastShortcutsLook == nil || Date.now.timeIntervalSince(lastShortcutsLook!) >= 60
        let previousShortcuts = cachedShortcuts
        let pluginsDir = Self.pluginsDirectory
        Task {
            let (commands, openInTargets, shortcuts) = await Self.discover(
                apps: apps,
                refreshShortcuts: refreshShortcuts,
                cachedShortcuts: previousShortcuts,
                pluginsDirectory: pluginsDir
            )
            if refreshShortcuts {
                cachedShortcuts = shortcuts
                lastShortcutsLook = .now
            }
            Logger.search.debug("discovered \(commands.count) app commands and \(openInTargets.count) open-in targets")
            onChange(commands, openInTargets)
        }
    }

    @concurrent
    private static func discover(
        apps: [InstalledApp],
        refreshShortcuts: Bool,
        cachedShortcuts: [String],
        pluginsDirectory: URL
    ) async -> ([AppCommand], [FileOpenTarget], [String]) {
        let byBundleID = Dictionary(
            apps.compactMap { app in app.bundleID.map { ($0, app) } },
            uniquingKeysWith: { first, _ in first }
        )

        var commands: [AppCommand] = []
        commands += obsidianCommands(app: byBundleID["md.obsidian"])
        commands += mediaCommands(spotify: byBundleID["com.spotify.client"], music: byBundleID["com.apple.Music"])
        commands += ghosttyCommands(app: byBundleID["com.mitchellh.ghostty"])
        commands += tailscaleCommands(app: byBundleID["io.tailscale.ipn.macsys"])

        let plugins = loadPlugins(from: pluginsDirectory, byBundleID: byBundleID)
        commands += plugins.commands

        let shortcuts = refreshShortcuts ? loadShortcuts() : cachedShortcuts
        commands += shortcutCommands(names: shortcuts, app: byBundleID["com.apple.shortcuts"])
        return (commands, plugins.openInTargets, shortcuts)
    }

    // MARK: User Plugins

    private nonisolated static func loadPlugins(
        from directory: URL,
        byBundleID: [String: InstalledApp]
    ) -> SearchPlugin.Resolved {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return SearchPlugin.Resolved()
        }

        let home = URL.homeDirectory.path(percentEncoded: false)
        var commands: [AppCommand] = []
        var openInTargets: [FileOpenTarget] = []

        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDir), !isDir.boolValue else {
                continue
            }

            let data: Data?
            if url.pathExtension.lowercased() == "json" {
                data = try? Data(contentsOf: url)
            } else if fm.isExecutableFile(atPath: url.path(percentEncoded: false)) {
                data = runPluginExecutable(url)
            } else {
                continue
            }

            guard let data, !data.isEmpty else { continue }
            do {
                let plugin = try SearchPlugin.decode(data)
                let resolved = plugin.resolve(
                    appsByBundleID: byBundleID,
                    homeDirectory: home,
                    isExecutable: { fm.isExecutableFile(atPath: $0) }
                )
                commands += resolved.commands
                openInTargets += resolved.openInTargets
            } catch {
                Logger.search.error("failed to parse plugin \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return SearchPlugin.Resolved(commands: commands, openInTargets: openInTargets)
    }

    private nonisolated static func runPluginExecutable(_ url: URL) -> Data? {
        let process = Process()
        process.executableURL = url
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            Logger.search.error("failed to run plugin \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }

        let pid = process.processIdentifier
        let finished = Mutex(false)
        let killer = DispatchWorkItem {
            let shouldKill = finished.withLock { !$0 }
            if shouldKill { kill(pid, SIGTERM) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3, execute: killer)

        let data = (try? out.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        finished.withLock { $0 = true }
        killer.cancel()

        guard process.terminationStatus == 0 else {
            Logger.search.error("plugin \(url.lastPathComponent, privacy: .public) exited with status \(process.terminationStatus)")
            return nil
        }
        return data
    }

    // MARK: Obsidian

    private nonisolated static func obsidianCommands(app: InstalledApp?) -> [AppCommand] {
        guard let app else { return [] }
        let bundleID = "md.obsidian"
        let vaults = loadObsidianVaults()
        guard !vaults.isEmpty else { return [] }

        var commands: [AppCommand] = []
        for vault in vaults {
            let encodedVault = percentEncodeQueryValue(vault.name)
            if let openURL = URL(string: "obsidian://open?vault=\(encodedVault)") {
                commands.append(AppCommand(
                    id: "obsidian.vault.\(vault.id)",
                    title: "Open Obsidian Vault: \(vault.name)",
                    detail: "Obsidian",
                    kind: "Vault",
                    verb: "Open",
                    keywords: ["obsidian", "vault", vault.name, "notes"],
                    appURL: app.url,
                    appBundleID: bundleID,
                    group: .commands,
                    operation: .openURL(openURL)
                ))
            }
            if let dailyURL = URL(string: "obsidian://daily?vault=\(encodedVault)") {
                commands.append(AppCommand(
                    id: "obsidian.daily.\(vault.id)",
                    title: "Today's Daily Note",
                    detail: "Obsidian · \(vault.name)",
                    kind: "Note",
                    verb: "Open",
                    keywords: ["obsidian", "daily", "daily note", "today", "journal", vault.name],
                    appURL: app.url,
                    appBundleID: bundleID,
                    group: .commands,
                    operation: .openURL(dailyURL)
                ))
            }
            if let emptyNewURL = URL(string: "obsidian://new?vault=\(encodedVault)") {
                commands.append(AppCommand(
                    id: "obsidian.new.\(vault.id)",
                    title: "New Obsidian Note",
                    detail: "Obsidian · \(vault.name)",
                    kind: "Note",
                    verb: "Create",
                    keywords: ["obsidian", "new note", "create note", "note", vault.name],
                    appURL: app.url,
                    appBundleID: bundleID,
                    group: .commands,
                    operation: .openURLTemplate(
                        prefix: "obsidian://new?vault=\(encodedVault)&name=",
                        suffix: "",
                        emptyFallback: emptyNewURL
                    ),
                    prompt: AppCommand.Prompt(
                        placeholder: "Note title (or press ↩ for untitled)…",
                        verb: "Create",
                        allowsEmpty: true
                    )
                ))
            }
            commands.append(AppCommand(
                id: "obsidian.search.\(vault.id)",
                title: "Search Obsidian",
                detail: "Obsidian · \(vault.name)",
                kind: "Search",
                verb: "Search",
                keywords: ["obsidian", "search notes", "find note", "vault", vault.name],
                appURL: app.url,
                appBundleID: bundleID,
                group: .commands,
                operation: .openURLTemplate(
                    prefix: "obsidian://search?vault=\(encodedVault)&query=",
                    suffix: "",
                    emptyFallback: nil
                ),
                prompt: AppCommand.Prompt(
                    placeholder: "Search \(vault.name)…",
                    verb: "Search",
                    allowsEmpty: false
                )
            ))
        }
        return commands
    }

    private struct ObsidianVault {
        var id: String
        var name: String
    }

    private nonisolated static func loadObsidianVaults() -> [ObsidianVault] {
        let configURL = URL.homeDirectory.appending(path: "Library/Application Support/obsidian/obsidian.json")
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vaults = json["vaults"] as? [String: [String: Any]]
        else { return [] }

        let loaded: [(vault: ObsidianVault, ts: Double)] = vaults.compactMap { id, info in
            guard let path = info["path"] as? String,
                  FileManager.default.fileExists(atPath: path)
            else { return nil }
            let name = URL(filePath: path).lastPathComponent
            let ts = info["ts"] as? Double ?? 0
            return (ObsidianVault(id: id, name: name), ts)
        }
        return loaded.sorted { $0.ts > $1.ts }.map(\.vault)
    }

    // MARK: Spotify & Apple Music

    private nonisolated static func mediaCommands(spotify: InstalledApp?, music: InstalledApp?) -> [AppCommand] {
        var commands: [AppCommand] = []
        if let spotify {
            commands += [
                AppCommand(
                    id: "spotify.playPause",
                    title: "Play / Pause Spotify",
                    detail: "Spotify",
                    kind: "Media",
                    verb: "Toggle",
                    keywords: ["play", "pause", "spotify", "music", "song", "resume"],
                    appURL: spotify.url,
                    appBundleID: "com.spotify.client",
                    group: .commands,
                    operation: .appleScript(app: "Spotify", script: "playpause", activate: false)
                ),
                AppCommand(
                    id: "spotify.next",
                    title: "Next Track",
                    detail: "Spotify",
                    kind: "Media",
                    verb: "Skip",
                    keywords: ["next", "skip", "spotify", "song", "track"],
                    appURL: spotify.url,
                    appBundleID: "com.spotify.client",
                    group: .commands,
                    operation: .appleScript(app: "Spotify", script: "next track", activate: false)
                ),
                AppCommand(
                    id: "spotify.previous",
                    title: "Previous Track",
                    detail: "Spotify",
                    kind: "Media",
                    verb: "Back",
                    keywords: ["previous", "back", "spotify", "song", "track"],
                    appURL: spotify.url,
                    appBundleID: "com.spotify.client",
                    group: .commands,
                    operation: .appleScript(app: "Spotify", script: "previous track", activate: false)
                ),
            ]
        }
        if let music {
            commands += [
                AppCommand(
                    id: "music.playPause",
                    title: "Play / Pause Music",
                    detail: "Apple Music",
                    kind: "Media",
                    verb: "Toggle",
                    keywords: spotify == nil ? ["play", "pause", "music", "song"] : ["apple music", "play music", "pause music"],
                    appURL: music.url,
                    appBundleID: "com.apple.Music",
                    group: .commands,
                    operation: .appleScript(app: "Music", script: "playpause", activate: false)
                ),
                AppCommand(
                    id: "music.next",
                    title: "Next Track in Music",
                    detail: "Apple Music",
                    kind: "Media",
                    verb: "Skip",
                    keywords: spotify == nil ? ["next", "skip", "music"] : ["apple music next"],
                    appURL: music.url,
                    appBundleID: "com.apple.Music",
                    group: .commands,
                    operation: .appleScript(app: "Music", script: "next track", activate: false)
                ),
                AppCommand(
                    id: "music.previous",
                    title: "Previous Track in Music",
                    detail: "Apple Music",
                    kind: "Media",
                    verb: "Back",
                    keywords: spotify == nil ? ["previous", "back", "music"] : ["apple music previous"],
                    appURL: music.url,
                    appBundleID: "com.apple.Music",
                    group: .commands,
                    operation: .appleScript(app: "Music", script: "previous track", activate: false)
                ),
            ]
        }
        return commands
    }

    // MARK: Ghostty

    private nonisolated static func ghosttyCommands(app: InstalledApp?) -> [AppCommand] {
        guard let app else { return [] }
        return [
            AppCommand(
                id: "ghostty.newWindow",
                title: "New Ghostty Window",
                detail: "Ghostty",
                kind: "Command",
                verb: "Open",
                keywords: ["ghostty", "terminal", "new terminal", "shell", "new window"],
                appURL: app.url,
                appBundleID: "com.mitchellh.ghostty",
                group: .commands,
                operation: .appleScript(app: "Ghostty", script: "new window", activate: true)
            ),
            AppCommand(
                id: "ghostty.newTab",
                title: "New Ghostty Tab",
                detail: "Ghostty",
                kind: "Command",
                verb: "Open",
                keywords: ["ghostty", "terminal", "new tab", "shell"],
                appURL: app.url,
                appBundleID: "com.mitchellh.ghostty",
                group: .commands,
                operation: .appleScript(app: "Ghostty", script: "new tab", activate: true)
            ),
        ]
    }

    // MARK: Tailscale

    private nonisolated static func tailscaleCommands(app: InstalledApp?) -> [AppCommand] {
        guard let app else { return [] }
        let cli = app.url.appending(path: "Contents/MacOS/Tailscale").path(percentEncoded: false)
        guard FileManager.default.isExecutableFile(atPath: cli) else { return [] }
        return [
            AppCommand(
                id: "tailscale.up",
                title: "Connect Tailscale",
                detail: "Tailscale",
                kind: "VPN",
                verb: "Connect",
                keywords: ["tailscale", "vpn", "tailnet", "connect"],
                appURL: app.url,
                appBundleID: "io.tailscale.ipn.macsys",
                group: .commands,
                operation: .shell(executable: cli, arguments: ["up"], appendInput: false, activateApp: nil)
            ),
            AppCommand(
                id: "tailscale.down",
                title: "Disconnect Tailscale",
                detail: "Tailscale",
                kind: "VPN",
                verb: "Disconnect",
                keywords: ["tailscale", "vpn", "tailnet", "disconnect"],
                appURL: app.url,
                appBundleID: "io.tailscale.ipn.macsys",
                group: .commands,
                operation: .shell(executable: cli, arguments: ["down"], appendInput: false, activateApp: nil)
            ),
        ]
    }

    // MARK: Apple Shortcuts

    private nonisolated static func shortcutCommands(names: [String], app: InstalledApp?) -> [AppCommand] {
        names.map { name in
            AppCommand(
                id: "shortcut.\(name)",
                title: name,
                detail: "Shortcut",
                kind: "Shortcut",
                verb: "Run",
                keywords: ["shortcut", "shortcuts"],
                appURL: app?.url,
                appBundleID: "com.apple.shortcuts",
                symbol: "square.stack.3d.up",
                group: .shortcuts,
                operation: .shortcut(name: name)
            )
        }
    }

    private nonisolated static func loadShortcuts() -> [String] {
        let tool = "/usr/bin/shortcuts"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return [] }
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = ["list"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = try out.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return [] }
            return String(decoding: data, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } catch {
            return []
        }
    }

    // MARK: Helpers

    nonisolated static func percentEncodeQueryValue(_ value: String) -> String {
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }
}
