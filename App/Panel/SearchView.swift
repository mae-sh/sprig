import AppKit
import SprigCore
import SwiftUI

/// Search below the input: the Results under their headings, and along the bottom the keys that
/// work on the marked one.
struct SearchView: View {
    let search: SearchState
    /// The most the list takes before it scrolls.
    let maxListHeight: CGFloat

    static var keyBarHeight: CGFloat { KeyBar.height }

    static func height(of search: SearchState, maxListHeight: CGFloat) -> CGFloat {
        (search.notice == nil ? 0 : PanelView.problemHeight)
            + min(listHeight(of: search), maxListHeight) + KeyBar.height
    }

    /// The whole list's height, with the divider above it; nothing when it's empty.
    private static func listHeight(of search: SearchState) -> CGFloat {
        if search.sections.isEmpty {
            guard search.scope != nil else { return 0 }
            return 1 + ListMetrics.row + ListMetrics.padding * 2
        }
        let rows = search.sections.reduce(0) { $0 + $1.results.count }
        return 1 + CGFloat(search.sections.count) * ListMetrics.heading + CGFloat(rows) * ListMetrics.row + ListMetrics.padding
    }

    var body: some View {
        VStack(spacing: 0) {
            if let notice = search.notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: PanelView.problemHeight, alignment: .top)
            }
            if !search.sections.isEmpty {
                PanelList(marked: search.marked?.id, first: search.sections.first?.results.first?.id) {
                    ForEach(search.sections) { section in
                        ListHeading(title: section.title)
                        ForEach(section.results) { row($0) }
                    }
                }
                .frame(height: min(Self.listHeight(of: search), maxListHeight))
            } else if let scope = search.scope {
                Divider()
                scopeEmptyState(for: scope)
                    .padding(.horizontal, 22)
                    .frame(height: ListMetrics.row + ListMetrics.padding * 2)
            }
            KeyBar(message: statusMessage, isWarning: search.isConfirming, keys: keys)
        }
    }

    private var statusMessage: String {
        if let confirming = search.confirming { return confirming.confirmation }
        if let message = search.confirmationMessage { return message }
        return "sprig"
    }

    @ViewBuilder
    private func scopeEmptyState(for scope: SearchScope) -> some View {
        HStack(spacing: 10) {
            if case .commands(_, let loading) = scope.kind, loading {
                ProgressView()
                    .controlSize(.small)
                Text("Reading menu items…")
                    .foregroundStyle(Color.quiet)
            } else {
                Text("No matching commands")
                    .foregroundStyle(Color.quiet)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 14))
    }

    private func row(_ result: SearchResult) -> some View {
        let isMarked = result.id == search.marked?.id
        return ListRow(
            title: result.title,
            detail: result.switchedOn == nil ? result.detail() : nil,
            isMarked: isMarked,
            isWarning: isMarked && search.confirmingResultID == result.id,
            open: { search.open(result) }
        ) {
            ResultIcon(result: result)
        } trailing: {
            if case .ask = result {
                KeyCap("⇥")
            } else if let isOn = result.switchedOn {
                SwitchState(isOn: isOn)
            } else if let kind = result.kind {
                Text(kind)
            }
        }
        .id(result.id)
    }

    private var keys: [KeyBar.Key] {
        var keys: [KeyBar.Key] = []
        if let marked = search.marked {
            keys.append(KeyBar.Key(does: marked.verb, cap: "↩"))
            if search.canOpenActions {
                keys.append(KeyBar.Key(does: "Actions", cap: "⌘K"))
            }
            if marked.fileURL != nil {
                keys.append(KeyBar.Key(does: "Show in Finder", cap: "⌘↩"))
            }
        }
        if search.scope != nil {
            keys.append(KeyBar.Key(does: "Back", cap: "⎋"))
        }
        return keys
    }
}

/// The Clipboard history below the input: the Clips, newest first, or why there are none.
struct ClipsView: View {
    let clips: ClipListState
    let watcher: ClipboardWatcher
    @Bindable var settings: Settings
    let maxListHeight: CGFloat

    private static let emptyHeight: CGFloat = 84

    static func height(of clips: ClipListState, maxListHeight: CGFloat) -> CGFloat {
        min(listHeight(clips), maxListHeight) + KeyBar.height
    }

    private static func listHeight(_ clips: ClipListState) -> CGFloat {
        let count = clips.clips.count
        return 1 + (count == 0 ? emptyHeight : ListMetrics.padding + CGFloat(count) * ListMetrics.row + ListMetrics.padding)
    }

    var body: some View {
        let shown = clips.clips
        VStack(spacing: 0) {
            if shown.isEmpty {
                Divider()
                empty
                    .padding(.horizontal, 22)
                    .frame(height: Self.emptyHeight)
            } else {
                PanelList(marked: clips.marked?.id, first: shown.first?.id) {
                    Color.clear.frame(height: ListMetrics.padding)
                    ForEach(shown) { row($0) }
                }
                .frame(height: min(Self.listHeight(clips), maxListHeight))
            }
            KeyBar(message: shown.isEmpty ? "Clipboard history" : "Kept until sprig quits", keys: keys)
        }
    }

    private func row(_ clip: Clip) -> some View {
        ListRow(title: clip.title, detail: nil, truncation: .tail, isMarked: clip.id == clips.marked?.id, open: { clips.open(clip) }) {
            ClipIcon(clip: clip)
        } trailing: {
            Text([clip.appName, clip.copiedAt.formatted(date: .omitted, time: .shortened)].compactMap(\.self).joined(separator: "  ·  "))
        }
        .id(clip.id)
    }

    @ViewBuilder private var empty: some View {
        if !settings.keepsClips {
            message("Clipboard history is off.") {
                Button("Turn On") { settings.keepsClips = true }
            }
        } else if !watcher.isAllowed {
            message("macOS asks before sprig can see what you copy. Set sprig to Allow under Paste from Other Apps.") {
                Button("Allow…") {
                    clips.hidePanel()
                    watcher.requestAccess()
                }
            }
        } else if clips.isEmpty {
            message("Nothing copied yet. What you copy from now on shows up here.") { EmptyView() }
        } else {
            message("Nothing you've copied matches “\(clips.input)”.") { EmptyView() }
        }
    }

    private func message(_ text: String, @ViewBuilder fix: () -> some View) -> some View {
        HStack(spacing: 16) {
            Text(text)
                .foregroundStyle(Color.quiet)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            fix()
                .buttonStyle(.glass)
        }
        .font(.system(size: 14))
    }

    private var keys: [KeyBar.Key] {
        guard clips.marked != nil else { return [] }
        return clips.canPaste
            ? [KeyBar.Key(does: "Paste", cap: "↩"), KeyBar.Key(does: "Copy", cap: "⌘↩")]
            : [KeyBar.Key(does: "Copy", cap: "↩")]
    }
}

// MARK: The list's parts

extension Color {
    /// For headings and details. `.secondary` is too faint on the Panel's glass at these sizes.
    fileprivate static let quiet = Color.primary.opacity(0.62)
}

/// The list's measurements, which the Panel's height is worked out from.
private enum ListMetrics {
    static let row: CGFloat = 40
    static let heading: CGFloat = 30
    static let padding: CGFloat = 8
}

/// A scrolling list that keeps the marked row in view.
private struct PanelList<ID: Hashable & Sendable, Content: View>: View {
    let marked: ID?
    /// The first row's id. Marking it scrolls to the very top, with its heading.
    let first: ID?
    @ViewBuilder let content: Content

    private static var top: String { "top" }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        Color.clear.frame(height: 0).id(Self.top)
                        content
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, ListMetrics.padding)
                }
                .scrollIndicators(.automatic)
                .onChange(of: marked) { _, marked in
                    guard let marked else { return }
                    if marked == first { scroller.scrollTo(Self.top, anchor: .top) } else { scroller.scrollTo(marked) }
                }
            }
        }
    }
}

private struct ListHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.quiet)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: ListMetrics.heading, alignment: .bottom)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One Result or Clip. A click does what Enter does.
private struct ListRow<Icon: View, Trailing: View>: View {
    let title: String
    let detail: String?
    /// File names keep their ending when they're cut short; other text keeps its start.
    var truncation = Text.TruncationMode.middle
    let isMarked: Bool
    var isWarning = false
    let open: () -> Void
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing

    var body: some View {
        // The second click of a double-click isn't a second Enter.
        Button { if (NSApp.currentEvent?.clickCount ?? 1) < 2 { open() } } label: {
            HStack(spacing: 12) {
                icon
                    .frame(width: 26, height: 26)
                Text(title)
                    .font(.system(size: 15))
                    .truncationMode(truncation)
                    .layoutPriority(1)
                if let detail {
                    Text(detail)
                        .foregroundStyle(Color.quiet)
                        .truncationMode(.head)
                }
                Spacer(minLength: 12)
                trailing
                    .foregroundStyle(Color.quiet)
                    .layoutPriority(2)
            }
            .lineLimit(1)
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(height: ListMetrics.row)
            .contentShape(.rect)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isMarked ? (isWarning ? Color.orange.opacity(0.28) : Color.primary.opacity(0.12)) : .clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isMarked ? .isSelected : [])
    }
}

/// The strip along the bottom: what sprig has to say, and the keys that work now.
private struct KeyBar: View {
    static let height: CGFloat = 42

    struct Key: Identifiable {
        let does: String
        let cap: String
        var id: String { does }
    }

    let message: String
    var isWarning = false
    let keys: [Key]

    var body: some View {
        HStack(spacing: 18) {
            Text(message)
                .foregroundStyle(isWarning ? Color.primary : Color.quiet)
                .fontWeight(isWarning ? .medium : .regular)
                .lineLimit(1)
            Spacer(minLength: 0)
            ForEach(keys) { key in
                HStack(spacing: 7) {
                    Text(key.does)
                    KeyCap(key.cap)
                }
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 20)
        .frame(height: Self.height)
        .background(Color.primary.opacity(0.05))
    }
}

private struct KeyCap: View {
    let key: String

    init(_ key: String) {
        self.key = key
    }

    var body: some View {
        Text(key)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.12), in: .rect(cornerRadius: 5))
    }
}

// MARK: Icons

/// Pill shown at the left of the input bar while drilled into an app's Actions, project browser
/// or command prompt. Clicking it pops back one level, just like Esc.
struct ScopeChip: View {
    let scope: SearchScope
    let dismiss: () -> Void

    var body: some View {
        Button(action: dismiss) {
            HStack(spacing: 6) {
                if let appURL = scope.appURL {
                    Image(nsImage: FileIcons.icon(for: appURL))
                        .resizable()
                        .frame(width: 18, height: 18)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: scope.symbol ?? "command")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.quiet)
                        .accessibilityHidden(true)
                }
                Text(scope.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.11), in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help("Go back (Esc)")
    }
}

extension SearchResult {
    /// How a setting is set, or nil when that isn't known or this is something else.
    fileprivate var switchedOn: Bool? {
        if case .systemSwitch(let item) = self { item.isOn } else { nil }
    }
}

/// Shows how a setting is set. Clicking it clicks its row, which switches the setting.
private struct SwitchState: View {
    let isOn: Bool

    var body: some View {
        Toggle("", isOn: .constant(isOn))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .allowsHitTesting(false)
            .accessibilityRepresentation { Text(isOn ? "On" : "Off") }
    }
}

private struct ResultIcon: View {
    let result: SearchResult

    var body: some View {
        switch result {
        case .app(let app): file(app.url)
        case .appCommand(let command):
            if let appURL = command.appURL {
                file(appURL)
            } else {
                symbol(command.symbol ?? "command")
            }
        case .file(let found): file(found.url)
        case .settingsPage: file(URL(filePath: "/System/Applications/System Settings.app"))
        case .command(let command): symbol(command.symbol)
        case .systemSwitch(let item): symbol(item.setting.symbol)
        case .calculation: symbol("equal")
        case .clipboardHistory: symbol("list.clipboard")
        case .ask: symbol("leaf")
        case .webAddress: symbol("globe")
        case .webSearch: symbol("magnifyingglass")
        }
    }

    private func file(_ url: URL) -> some View {
        Image(nsImage: FileIcons.icon(for: url))
            .resizable()
            .accessibilityHidden(true)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16))
            .foregroundStyle(Color.quiet)
            .accessibilityHidden(true)
    }
}

/// Finder's icons, kept once read.
@MainActor
private enum FileIcons {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        return cache
    }()

    static func icon(for url: URL) -> NSImage {
        let path = url.path(percentEncoded: false)
        if let icon = cache.object(forKey: path as NSString) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }
}

/// A Clip's icon: the picture itself, the file's icon, or a symbol for text.
private struct ClipIcon: View {
    let clip: Clip

    @State private var thumbnail: CGImage?

    var body: some View {
        switch clip.content {
        case .text:
            symbol("text.alignleft")
        case .files(let urls):
            Image(nsImage: FileIcons.icon(for: urls[0]))
                .resizable()
                .accessibilityHidden(true)
        case .image(let data, _, _):
            Group {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 2)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 26, height: 26)
                        .clipShape(.rect(cornerRadius: 5))
                } else {
                    symbol("photo")
                }
            }
            .task(id: clip.id) { thumbnail = await Self.thumbnail(of: data) }
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16))
            .foregroundStyle(Color.quiet)
            .accessibilityHidden(true)
    }

    @concurrent
    private static func thumbnail(of data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

extension SystemSwitch.Setting {
    fileprivate var symbol: String {
        switch self {
        case .darkMode: "circle.lefthalf.filled"
        case .wifi: "wifi"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .mute: "speaker.slash"
        case .nightShift: "sun.horizon"
        case .trueTone: "sun.max"
        case .hidesDock: "dock.rectangle"
        case .hidesMenuBar: "menubar.rectangle"
        case .reduceMotion: "circle.dotted.and.circle"
        case .reduceTransparency: "square.on.square"
        case .increaseContrast: "circle.righthalf.filled"
        case .differentiateWithoutColour: "square.on.circle"
        case .greyscale: "camera.filters"
        case .invertColours: "circle.inset.filled"
        }
    }
}

extension SystemCommand {
    fileprivate var symbol: String {
        switch self {
        case .lock: "lock"
        case .sleep: "moon.zzz"
        case .emptyBin: "trash"
        case .restart: "arrow.clockwise"
        case .shutDown: "power"
        case .logOut: "rectangle.portrait.and.arrow.right"
        }
    }

    /// What the bottom strip says while the command waits for its second Enter.
    fileprivate var confirmation: String {
        switch self {
        case .emptyBin: "Press ↩ again to delete everything in the Bin for good"
        case .restart: "Press ↩ again to restart this Mac"
        case .shutDown: "Press ↩ again to shut down this Mac"
        case .logOut: "Press ↩ again to log out"
        // These run on the first Enter.
        case .lock, .sleep: ""
        }
    }
}
