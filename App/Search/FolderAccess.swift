import AppKit
import Observation
import Security
import SprigCore
import os

/// Whether macOS lets sprig see the files in Desktop, Documents, Downloads and iCloud Drive.
/// Until it does, Spotlight's index leaves them out of sprig's searches without a word.
///
/// macOS has no way to look without asking, and it asks for each folder. So sprig only looks when
/// the user presses the button, and remembers the answer for as long as macOS does.
@MainActor
@Observable
final class FolderAccess {
    enum State {
        case unknown
        /// macOS is asking.
        case asking
        case allowed
        /// At least one folder was turned down.
        case incomplete
    }

    private(set) var state: State

    /// The requirement macOS knew sprig by when every folder was allowed. An ad-hoc build has a
    /// new one each time, and macOS forgets its permissions with the old one.
    private static let key = "foldersAllowedFor"

    init() {
        let requirement = Self.requirement
        state = requirement != nil && UserDefaults.standard.string(forKey: Self.key) == requirement ? .allowed : .unknown
    }

    /// Looks into each folder, which makes macOS ask about those it hasn't asked about yet.
    func request() {
        guard state != .asking else { return }
        state = .asking
        Task { settle(await Self.canReadAll()) }
    }

    /// Looks again once every folder has been answered for, when macOS no longer asks: the user can
    /// change the answers in System Settings.
    func recheck() {
        guard state == .incomplete || state == .allowed else { return }
        Task { settle(await Self.canReadAll()) }
    }

    private func settle(_ isComplete: Bool) {
        let new = isComplete ? State.allowed : .incomplete
        guard new != state else { return }
        Logger.search.notice("folders: \(isComplete ? "all allowed" : "some not allowed", privacy: .public)")
        state = new
        UserDefaults.standard.set(isComplete ? Self.requirement : nil, forKey: Self.key)
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders")!)
    }

    /// Off the main thread: each look waits until the user has answered.
    @concurrent
    private static func canReadAll() async -> Bool {
        let home = URL.homeDirectory
        let folders = ["Desktop", "Documents", "Downloads"].map { home.appending(path: $0) }
            + [FoundFile.iCloudDrive.reduce(home) { $0.appending(path: $1) }]
        var isComplete = true
        for folder in folders {
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            } catch CocoaError.fileReadNoSuchFile {
                // Not every Mac has iCloud Drive.
            } catch {
                isComplete = false
            }
        }
        return isComplete
    }

    /// The designated requirement of the running sprig, which macOS ties its permissions to.
    private static var requirement: String? {
        var code: SecCode?
        var file: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopyDesignatedRequirement(file, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess
        else { return nil }
        return text as String?
    }
}
