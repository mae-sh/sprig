import CoreServices
import Foundation
import SprigCore
import os

/// Finds files and folders by name in Spotlight's index, which macOS keeps whether or not its
/// hotkey is on. It looks in the home folder and iCloud Drive, apps' folders there included, and
/// leaves out hidden files, the rest of the Library, and what's inside apps, packages and node_modules.
@MainActor
final class SpotlightFileFinder: FileFinder {
    /// The index is asked here: a query blocks its thread for some hundredths of a second.
    private static let queue = DispatchQueue(label: "app.sprig.files", qos: .userInitiated)
    /// The most one query returns, the Library's files included. The index stops at the first
    /// ones it comes across, in no useful order, so the best names are asked for on their own.
    private nonisolated static let limit = 500

    func files(matching typed: String) async -> [FoundFile] {
        await withCheckedContinuation { continuation in
            Self.queue.async { continuation.resume(returning: Self.find(typed)) }
        }
    }

    func file(at url: URL) -> FoundFile? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder) else { return nil }
        return FoundFile(url: url, isFolder: isFolder.boolValue)
    }

    private nonisolated static func find(_ typed: String) -> [FoundFile] {
        let words = typed.split(whereSeparator: \.isWhitespace).map { escaped(String($0)) }
        guard let first = words.first else { return [] }
        let start = ContinuousClock.now
        let contains = words.map { "kMDItemFSName == \"*\($0)*\"cd" }.joined(separator: " && ")
        let queries = [
            // Opened at some time, which few files have been.
            "\(contains) && kMDItemLastUsedDate > $time.iso(2001-01-01T00:00:00Z)",
            "\(contains) && kMDItemFSName == \"\(first)*\"cd",
            contains,
        ]
        var found: [String: FoundFile] = [:]
        for query in queries {
            for file in run(query) { found[file.url.path(percentEncoded: false)] = file }
        }
        Logger.search.debug("found \(found.count) files in \(start.duration(to: .now).formatted(.units(allowed: [.milliseconds])), privacy: .public)")
        return Array(found.values)
    }

    private nonisolated static func run(_ text: String) -> [FoundFile] {
        // Read for all the results at once, which is many times faster than one by one. A path only
        // comes from the item itself, but naming it here makes that quick too.
        let attributes = [kMDItemPath, kMDItemContentTypeTree, kMDItemLastUsedDate] as CFArray
        guard let query = MDQueryCreate(kCFAllocatorDefault, text as CFString, attributes, nil) else {
            Logger.search.error("Spotlight couldn't read a query")
            return []
        }
        // The home folder as a whole. Naming the folders in it makes macOS ask the user for
        // Desktop, Documents and Downloads, one by one.
        MDQuerySetSearchScope(query, [NSHomeDirectory()] as CFArray, 0)
        MDQuerySetMaxCount(query, limit)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        func value(_ attribute: CFString, at index: CFIndex) -> Any? {
            MDQueryGetAttributeValueOfResultAtIndex(query, attribute, index).map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
        }
        return (0..<MDQueryGetResultCount(query)).compactMap { index in
            let item = unsafeBitCast(MDQueryGetResultAtIndex(query, index), to: MDItem.self)
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String, isWanted(path) else { return nil }
            let types = value(kMDItemContentTypeTree, at: index) as? [String] ?? []
            return FoundFile(url: URL(filePath: path), isFolder: types.contains("public.folder"), lastUsed: value(kMDItemLastUsedDate, at: index) as? Date)
        }
    }

    private nonisolated static let library = NSHomeDirectory() + "/Library/"
    private nonisolated static let iCloud = NSHomeDirectory() + "/" + FoundFile.iCloud.joined(separator: "/") + "/"

    private nonisolated static let packages: Set<String> = [
        "app", "appex", "bundle", "framework", "photoslibrary", "musiclibrary", "tvlibrary", "xcodeproj", "xcworkspace", "xcassets",
    ]

    private nonisolated static func isWanted(_ path: String) -> Bool {
        guard !path.hasPrefix(library) || path.hasPrefix(iCloud) else { return false }
        let parts = path.split(separator: "/")
        // Apps are Results of their own.
        guard let name = parts.last, !name.hasPrefix("."), !name.hasSuffix(".app") else { return false }
        return !parts.dropLast().contains { folder in
            folder.hasPrefix(".") || folder == "node_modules" || packages.contains((folder as NSString).pathExtension)
        }
    }

    /// `word` for use inside a query's quotes, with nothing in it special.
    private nonisolated static func escaped(_ word: String) -> String {
        word.replacing(/[\\"*'?]/) { "\\" + $0.output }
    }
}
