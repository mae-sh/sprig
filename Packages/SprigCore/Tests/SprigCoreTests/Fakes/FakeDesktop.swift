import Foundation
import SprigCore

/// A Desktop that records what Search does to the Mac, and can fail at it.
@MainActor
final class FakeDesktop: Desktop {
    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private(set) var opened: [URL] = []
    private(set) var revealed: [URL] = []
    private(set) var ran: [SystemCommand] = []
    private(set) var toggled: [SystemSwitch.Setting] = []
    private(set) var ranAppCommands: [(command: AppCommand, input: String?)] = []
    private(set) var copies: [String] = []
    /// Menu items returned for a given process ID.
    var menusByPID: [Int32: [AppCommand]] = [:]
    /// What opening and running fail with, if they do.
    var failure: Failure?

    func open(_ url: URL) async throws {
        if let failure { throw failure }
        opened.append(url)
    }

    func reveal(_ url: URL) {
        revealed.append(url)
    }

    func run(_ command: SystemCommand) async throws {
        if let failure { throw failure }
        ran.append(command)
    }

    func toggle(_ setting: SystemSwitch.Setting) async throws {
        if let failure { throw failure }
        toggled.append(setting)
    }

    func run(_ command: AppCommand, input: String?) async throws {
        if let failure { throw failure }
        ranAppCommands.append((command, input))
    }

    func menuItems(for processID: Int32) async -> [AppCommand] {
        menusByPID[processID] ?? []
    }

    func copy(_ text: String) {
        copies.append(text)
    }
}

/// A FileFinder over a set list of files. While `isHeld`, its answers wait.
@MainActor
final class FakeFileFinder: FileFinder {
    var all: [FoundFile] = []
    var isHeld = false
    private(set) var asked: [String] = []

    func files(matching typed: String) async -> [FoundFile] {
        asked.append(typed)
        while isHeld { await Task.yield() }
        let words = typed.lowercased().split(separator: " ")
        return all.filter { file in words.allSatisfy { file.name.lowercased().contains($0) } }
    }

    func file(at url: URL) -> FoundFile? {
        all.first { $0.url == url }
    }
}
