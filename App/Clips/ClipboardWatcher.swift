import AppKit
import ImageIO
import Observation
import SprigCore
import os

/// Adds what's copied in any app to the Clipboard history, while that's on. macOS doesn't tell
/// apps when the clipboard changes, so it looks at the clipboard's change count twice a second.
///
/// macOS asks the user each time an app reads the clipboard on its own, until it's allowed under
/// Paste from Other Apps. So nothing is read before then, or every copy would raise a question.
@MainActor
@Observable
final class ClipboardWatcher {
    /// Whether macOS lets sprig read the clipboard without asking.
    private(set) var isAllowed: Bool

    private let history: ClipHistory
    private let settings: Settings
    private let pasteboard: NSPasteboard
    @ObservationIgnored private var timer: Timer?
    /// The change count last looked at. What was copied before sprig started isn't kept.
    @ObservationIgnored private var seen: Int

    /// - Parameter pasteboard: the clipboard, or a private pasteboard to try the watcher on.
    init(history: ClipHistory, settings: Settings, pasteboard: NSPasteboard = .general) {
        self.history = history
        self.settings = settings
        self.pasteboard = pasteboard
        isAllowed = Self.canRead(pasteboard)
        seen = pasteboard.changeCount
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private static func canRead(_ pasteboard: NSPasteboard) -> Bool {
        // Only the clipboard itself is guarded.
        pasteboard.name != .general || pasteboard.accessBehavior == .alwaysAllow
    }

    /// Reads the clipboard once, so macOS asks and lists sprig under Paste from Other Apps, then
    /// opens that list. It's done off the main thread, which would wait for the answer.
    func requestAccess() {
        Task {
            await Self.readOnce()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard")!)
        }
    }

    @concurrent
    private static func readOnce() async {
        _ = NSPasteboard.general.string(forType: .string)
    }

    /// Adds what's on the clipboard to the history, if it's new and may be kept.
    func look() {
        let allowed = Self.canRead(pasteboard)
        if allowed != isAllowed { isAllowed = allowed }
        let count = pasteboard.changeCount
        // sprig's own short uses are looked at once they're over.
        guard !Clipboard.isBorrowed, count != seen else { return }
        // What sprig put back was there before, so it's only new if it hadn't been seen yet.
        let isPutBack = Clipboard.lastRestore.map { $0 == (from: seen, to: count) } ?? false
        seen = count
        guard settings.keepsClips, allowed, !isPutBack, count != Clipboard.lastClipWritten else { return }
        let app = NSRunningApplication.frontmostOther?.localizedName
        Task { [weak self] in await self?.keep(count, from: app, copiedAt: .now) }
    }

    /// How long an app gets to finish writing what it copies. The count goes up as it starts, and
    /// the mark that says it's secret can come last.
    private static let settling = Duration.milliseconds(100)

    /// Adds what was copied when the change count became `count`, unless something else is on the
    /// clipboard by then: that's looked at in its own turn.
    private func keep(_ count: Int, from app: String?, copiedAt date: Date) async {
        try? await Task.sleep(for: Self.settling)
        guard !Clipboard.isBorrowed, pasteboard.changeCount == count, !Clipboard.isPrivate(pasteboard) else { return }
        guard var clip = await Self.clip(on: pasteboard, app: app), settings.keepsClips else { return }
        clip.copiedAt = date
        history.add(clip)
    }

    /// The most a text's styled form may take. Without it, the text still pastes plain.
    private static let styledLimit = 1_000_000

    private static func clip(on pasteboard: NSPasteboard, app: String?) async -> Clip? {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return Clip(content: .files(files), appName: app) }
        // Text before pictures: a spreadsheet copies its cells as both.
        if let text = pasteboard.string(forType: .string) {
            var styled: [String: Data] = [:]
            for type in [NSPasteboard.PasteboardType.rtf, .html] {
                if let data = pasteboard.data(forType: type), data.count <= styledLimit { styled[type.rawValue] = data }
            }
            return Clip(content: .text(text), styled: styled, appName: app)
        }
        guard let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) else { return nil }
        guard let image = await png(from: data) else { return nil }
        return Clip(content: .image(image.data, width: image.width, height: image.height), appName: app)
    }

    /// A picture as PNG, which is many times smaller than the TIFF most apps copy. A large one
    /// takes a moment, so it's done off the main thread.
    @concurrent
    private static func png(from data: Data) async -> (data: Data, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        if CGImageSourceGetType(source) as String? == "public.png" { return (data, image.width, image.height) }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else { return nil }
        // Keeps the resolution, so a Retina screenshot pastes at its real size.
        CGImageDestinationAddImage(destination, image, CGImageSourceCopyPropertiesAtIndex(source, 0, nil))
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (png as Data, image.width, image.height)
    }
}
