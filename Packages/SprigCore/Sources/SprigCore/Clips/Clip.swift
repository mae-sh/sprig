import Foundation
import Observation

/// One thing copied in any app while sprig was running.
public struct Clip: Equatable, Sendable, Identifiable {
    public enum Content: Equatable, Sendable {
        case text(String)
        /// A picture, as PNG data, and its size in pixels.
        case image(Data, width: Int, height: Int)
        case files([URL])
    }

    public let id: UUID
    public var content: Content
    /// The text's styled forms, by pasteboard type, so it pastes the way it was copied.
    public var styled: [String: Data]
    /// The app it was copied in.
    public var appName: String?
    public var copiedAt: Date

    public init(id: UUID = UUID(), content: Content, styled: [String: Data] = [:], appName: String? = nil, copiedAt: Date = .now) {
        self.id = id
        self.content = content
        self.styled = styled
        self.appName = appName
        self.copiedAt = copiedAt
    }

    /// The Clip on one line: the start of the text, or what the picture or files are.
    public var title: String {
        switch content {
        case .text(let text):
            text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        case .image(_, let width, let height):
            "Image, \(width) × \(height)"
        case .files(let urls):
            urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files: " + urls.map(\.lastPathComponent).joined(separator: ", ")
        }
    }

    /// What typing in the Clipboard history looks through.
    fileprivate var searchText: String {
        switch content {
        case .text(let text): text
        case .image: "image picture"
        case .files(let urls): urls.map(\.lastPathComponent).joined(separator: "\n")
        }
    }

    fileprivate func matches(_ typed: String) -> Bool {
        let text = [searchText, appName ?? ""].joined(separator: "\n")
        return typed.split(whereSeparator: \.isWhitespace).allSatisfy {
            text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    fileprivate var byteCount: Int {
        let content = switch content {
        case .text(let text): text.utf8.count
        case .image(let data, _, _): data.count
        case .files(let urls): urls.count * 200
        }
        return content + styled.values.reduce(0) { $0 + $1.count }
    }
}

/// The Clipboard history: the Clips, newest first. In memory only, and never written anywhere,
/// so it's gone when sprig quits.
@MainActor
@Observable
public final class ClipHistory {
    public static let limit = 200
    /// The most memory the Clips take together. Pictures reach it long before text does.
    public static let byteLimit = 100_000_000

    public private(set) var clips: [Clip] = []

    public init() {}

    /// Adds `clip` by when it was copied, usually at the top: a large picture can take longer to
    /// get ready than the text copied after it. Copied before, it moves up instead of being listed
    /// twice. The oldest go when there are too many, or they take too much memory; a Clip too big on its own
    /// isn't kept.
    public func add(_ clip: Clip) {
        guard clip.byteCount <= Self.byteLimit / 4 else { return }
        if case .text(let text) = clip.content, text.allSatisfy(\.isWhitespace) { return }
        if let same = clips.firstIndex(where: { $0.content == clip.content }) {
            guard clips[same].copiedAt <= clip.copiedAt else { return }
            clips.remove(at: same)
        }
        clips.insert(clip, at: clips.firstIndex { $0.copiedAt <= clip.copiedAt } ?? clips.endIndex)
        if clips.count > Self.limit { clips.removeLast(clips.count - Self.limit) }
        var bytes = clips.reduce(0) { $0 + $1.byteCount }
        while bytes > Self.byteLimit, let oldest = clips.popLast() { bytes -= oldest.byteCount }
    }

    /// Moves `clip` to the top, as it's used again.
    fileprivate func use(_ clip: Clip) {
        var clip = clip
        clip.copiedAt = .now
        add(clip)
    }

    public func clear() {
        clips = []
    }

    fileprivate func clips(matching typed: String) -> [Clip] {
        typed.allSatisfy(\.isWhitespace) ? clips : clips.filter { $0.matches(typed) }
    }
}

/// Puts Clips back. The real one, in the app, pastes with ⌘V (ADR-0002); tests use a fake.
@MainActor
public protocol ClipPaster {
    /// Puts `clip` on the clipboard, to stay there.
    func copy(_ clip: Clip)
    /// Copies `clip`, then pastes it at the caret in `app`.
    func paste(_ clip: Clip, in app: SourceApp) async
}

/// What the Panel shows as the Clipboard history, and what its keys do.
@MainActor
@Observable
public final class ClipListState {
    /// What's typed in the input, to find a Clip by.
    public var input = "" {
        didSet { if input != oldValue { chosen = nil } }
    }
    /// Whether Enter pastes. Without the Accessibility permission, or an app to paste into, it
    /// copies.
    public private(set) var canPaste = false

    /// Hides the Panel; set by the app.
    @ObservationIgnored public var hidePanel: @MainActor () -> Void = {}

    private let history: ClipHistory
    private let paster: any ClipPaster
    /// The app the Panel opened from, where Enter pastes.
    private var app: SourceApp?
    private var chosen: Clip.ID?

    public init(history: ClipHistory, paster: any ClipPaster) {
        self.history = history
        self.paster = paster
    }

    /// Starts again with nothing typed and the newest Clip marked.
    public func openFresh(from app: SourceApp?, accessibilityTrusted: Bool) {
        input = ""
        chosen = nil
        self.app = app
        canPaste = accessibilityTrusted && app != nil
    }

    public var clips: [Clip] { history.clips(matching: input) }

    /// Whether anything was copied at all, whatever is typed.
    public var isEmpty: Bool { history.clips.isEmpty }

    public var marked: Clip? {
        let clips = clips
        return clips.first { $0.id == chosen } ?? clips.first
    }

    /// ↓ or ↑: marks the next or the previous Clip, and stays at either end.
    public func arrowKey(_ direction: PanelState.Direction) {
        let clips = clips
        guard let marked, let index = clips.firstIndex(where: { $0.id == marked.id }) else { return }
        chosen = clips[direction == .down ? min(index + 1, clips.count - 1) : max(index - 1, 0)].id
    }

    /// Enter pastes the marked Clip into the app the Panel opened from.
    public func enter() {
        if let marked { open(marked) }
    }

    /// Enter on `clip`, or a click on it. Used again, it moves to the top.
    public func open(_ clip: Clip) {
        guard canPaste, let app else { return copy(clip) }
        history.use(clip)
        hidePanel()
        Task { [paster] in await paster.paste(clip, in: app) }
    }

    /// ⌘Enter copies the marked Clip.
    public func copyMarked() {
        if let marked { copy(marked) }
    }

    private func copy(_ clip: Clip) {
        history.use(clip)
        hidePanel()
        paster.copy(clip)
    }
}
