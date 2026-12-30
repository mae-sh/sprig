import Foundation

/// What Search does to the Mac. The real one is in the app; tests use a fake.
@MainActor
public protocol Desktop {
    /// Opens an app, a file, a folder or a link, as Finder or the browser would.
    func open(_ url: URL) async throws
    /// Shows a file or an app in Finder.
    func reveal(_ url: URL)
    func run(_ command: SystemCommand) async throws
    /// Turns a setting on when it's off, and off when it's on.
    func toggle(_ setting: SystemSwitch.Setting) async throws
    /// Runs an app command, with optional text typed into its prompt.
    func run(_ command: AppCommand, input: String?) async throws
    /// Reads a running app's enabled menu bar items for live menu search.
    func menuItems(for processID: Int32) async -> [AppCommand]
    /// Puts `text` on the clipboard, to stay there.
    func copy(_ text: String)
}

public extension Desktop {
    func run(_ command: AppCommand, input: String?) async throws {}
    func menuItems(for processID: Int32) async -> [AppCommand] { [] }
}

/// Finds files and folders by name. The real one asks Spotlight's index; tests use a fake.
@MainActor
public protocol FileFinder {
    /// The files and folders whose names contain every word of `typed`, in any order.
    func files(matching typed: String) async -> [FoundFile]
    /// The file at `url`, or nil when it's gone.
    func file(at url: URL) -> FoundFile?
}
