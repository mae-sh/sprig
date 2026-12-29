import AppKit
import CoreServices
import SprigCore
import os

/// The apps installed on this Mac, for Search. It looks again when Search opens, at most every
/// half minute, so a newly installed app shows up without restarting sprig.
@MainActor
final class InstalledApps {
    private static let interval: TimeInterval = 30

    private let onChange: ([InstalledApp]) -> Void
    private var lastLook: Date?

    /// - Parameter onChange: called with every app, by name, each time it has looked.
    init(onChange: @escaping ([InstalledApp]) -> Void) {
        self.onChange = onChange
    }

    func refresh() {
        if let lastLook, Date.now.timeIntervalSince(lastLook) < Self.interval { return }
        lastLook = .now
        Task {
            let apps = await Self.find()
            Logger.search.debug("found \(apps.count) apps")
            onChange(apps)
        }
    }

    @concurrent
    private static func find() async -> [InstalledApp] {
        let folders = [
            URL(filePath: "/Applications"),
            URL(filePath: "/System/Applications"),
            URL(filePath: "/System/Library/CoreServices/Applications"),
            URL.homeDirectory.appending(path: "Applications"),
        ]
        var bundles = [URL(filePath: "/System/Library/CoreServices/Finder.app")]
        for folder in folders {
            for item in contents(of: folder) {
                if item.pathExtension == "app" {
                    bundles.append(item)
                } else if item.hasDirectoryPath {
                    // One folder deep, for Utilities and the suites that make their own folder.
                    bundles += contents(of: item).filter { $0.pathExtension == "app" }
                }
            }
        }
        return bundles.map(app(at:)).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private nonisolated static func contents(of folder: URL) -> [URL] {
        // Not .skipsHiddenFiles: macOS marks /Applications/Safari.app, a link to the real one, as
        // hidden.
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return items.filter { !$0.lastPathComponent.hasPrefix(".") }
    }

    /// Returns a fast snapshot of the apps currently running on this Mac (excluding sprig itself).
    static func runningApps() -> [RunningApp] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSRunningApplication.frontmostOther?.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.processIdentifier != selfPID, !app.isTerminated else { return nil }
            guard app.activationPolicy == .regular || app.activationPolicy == .accessory else { return nil }
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent
            guard let name, !name.isEmpty else { return nil }
            return RunningApp(
                processID: app.processIdentifier,
                bundleID: app.bundleIdentifier,
                name: name,
                url: app.bundleURL,
                isFrontmost: app.processIdentifier == frontPID,
                isRegular: app.activationPolicy == .regular
            )
        }
    }

    private nonisolated static func app(at url: URL) -> InstalledApp {
        var name = FileManager.default.displayName(atPath: url.path(percentEncoded: false))
        // Finder's setting to show every extension applies here too.
        if name.hasSuffix(".app") { name.removeLast(4) }
        let fileName = url.deletingPathExtension().lastPathComponent
        let bundleID = Bundle(url: url)?.bundleIdentifier
        let lastUsed = MDItemCreateWithURL(kCFAllocatorDefault, url.resolvingSymlinksInPath() as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
        return InstalledApp(url: url, name: name, otherName: fileName == name ? nil : fileName, bundleID: bundleID, lastUsed: lastUsed)
    }
}
