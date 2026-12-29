import AppKit
import Carbon.HIToolbox
import SprigCore
import SwiftUI

/// The floating Panel's window. It never activates sprig, so the other app stays frontmost and
/// keeps its Selection, yet it takes keyboard focus. Esc hides it, and so does losing key status.
/// It grows and shrinks downwards to fit what it shows.
@MainActor
final class Panel: NSPanel {
    /// Called when the Panel hides itself.
    var onHide: (() -> Void)?
    /// Called on ⌘., which stops the answer, when nothing else took it.
    var onStop: (() -> Void)?
    /// Called on ↑ before the input sees it; returns whether it took the key.
    var onUpArrow: (() -> Bool)?
    /// Called on ↓ before the input sees it; returns whether it took the key.
    var onDownArrow: (() -> Bool)?
    /// Called on the number keys 1 to 9 before the input sees them; returns whether it took the
    /// key.
    var onNumberKey: ((Int) -> Bool)?
    /// Called on ⌘Enter before the input sees it; returns whether it took the key.
    var onCommandReturn: (() -> Bool)?
    /// Called on ⌘K before the input sees it; returns whether it took the key.
    var onCommandK: (() -> Bool)?
    /// Called on Esc before hiding the Panel; returns true when it popped a scope instead.
    var onEscape: (() -> Bool)?
    /// Called on Backspace before the input sees it; returns true when it popped a scope.
    var onBackspace: (() -> Bool)?
    /// Called on Enter before the input sees it; returns whether it took the key.
    var onReturn: (() -> Bool)?
    /// Called on Tab before the input sees it; returns whether it took the key.
    var onTab: (() -> Bool)?
    /// The height the content last asked for.
    private var contentHeight = PanelView.inputHeight
    private weak var content: PanelContent?

    init(model: PanelModel, watcher: ClipboardWatcher, settings: Settings) {
        let size = CGSize(width: model.width, height: PanelView.inputHeight)
        // A non-activating panel has to be one from the start: added later, the style is ignored.
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .utilityWindow
        let glass = NSGlassEffectView(frame: CGRect(origin: .zero, size: size))
        glass.cornerRadius = PanelView.cornerRadius
        let content = PanelContent(rootView: PanelView(model: model, watcher: watcher, settings: settings) { [weak self] height in
            self?.contentHeightChanged(to: height)
        })
        self.content = content
        // The Panel sizes itself (fit()), so the content doesn't push the window around.
        content.sizingOptions = []
        glass.contentView = content
        contentView = glass
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// ↑ and ↓ move through the Actions, Results or Clips, and ↑ can reopen the last
    /// Conversation; number keys run an Action; ⌘Enter rewrites, shows a Result in Finder or
    /// copies a Clip; Enter and Tab act on Results. They're offered here, before the input's field editor moves the caret with them, types them
    /// or takes them as Enter. While an input method is still composing a word, they're its keys.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            // Holding Enter down is one Enter, so it can't confirm what the first one asked.
            let isEnter = [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode))
            if isEnter, event.isARepeat { return }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers.isEmpty, takeKey(event) { return }
            if modifiers == .command, Int(event.keyCode) == kVK_Return, onCommandReturn?() == true { return }
            if modifiers == .command, Int(event.keyCode) == kVK_ANSI_K, onCommandK?() == true { return }
        }
        super.sendEvent(event)
    }

    /// Offers an unmodified key press to the Panel's own handlers.
    private func takeKey(_ event: NSEvent) -> Bool {
        switch Int(event.keyCode) {
        case kVK_UpArrow: return onUpArrow?() ?? false
        case kVK_DownArrow: return onDownArrow?() ?? false
        case kVK_Return, kVK_ANSI_KeypadEnter: return onReturn?() ?? false
        case kVK_Tab: return onTab?() ?? false
        case kVK_Delete: return onBackspace?() ?? false
        default:
            guard let number = event.characters.flatMap({ Int($0) }), (1...9).contains(number) else { return false }
            return onNumberKey?(number) ?? false
        }
    }

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape {
            if onEscape?() != true { hide() }
        } else {
            super.keyDown(with: event)
        }
    }

    /// Esc in a text field, and ⌘., which AppKit sends the same way.
    override func cancelOperation(_ sender: Any?) {
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
            onStop?()
        } else if onEscape?() != true {
            hide()
        }
    }

    override func resignKey() {
        super.resignKey()
        hide()
    }

    func hide() {
        guard isVisible else { return }
        orderOut(nil)
        onHide?()
    }

    /// Moves the Panel to `frame`'s top edge, left edge and width, at the height its content
    /// needs.
    func place(_ frame: CGRect) {
        setFrame(frame, display: false)
        // While it was hidden, the content may have changed without asking for its new height.
        contentView?.layoutSubtreeIfNeeded()
        setFrame(fitted(frame, height: contentHeight), display: false)
    }

    /// Fits the Panel to its content, at once unless the content is being laid out. Resizing the
    /// window during its layout leaves the glass at another height for good, which cuts off the top
    /// and bottom of the Panel, so then it waits until the layout is done.
    private func contentHeightChanged(to height: CGFloat) {
        contentHeight = height
        if content?.isLayingOut == true {
            Task { fit() }
        } else {
            fit()
        }
    }

    /// Makes the Panel as tall as its content, keeping its top edge where it is.
    private func fit() {
        guard abs(frame.height - contentHeight) >= 1 else { return }
        setFrame(fitted(frame, height: contentHeight), display: true)
        invalidateShadow()
    }

    /// `frame` made `height` tall with its top edge kept, unless that takes it below its screen's
    /// free area, as it can when it opens low down next to a Selection: then it moves up.
    private func fitted(_ frame: CGRect, height: CGFloat) -> CGRect {
        var frame = frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        let top = CGPoint(x: frame.midX, y: frame.maxY - 1)
        if let free = NSScreen.screens.first(where: { $0.frame.contains(top) })?.visibleFrame, frame.minY < free.minY {
            frame.origin.y = min(free.minY, free.maxY - height)
        }
        return frame
    }
}

/// The Panel's content, which knows when it's being laid out.
private final class PanelContent: NSHostingView<PanelView> {
    private(set) var isLayingOut = false

    override func layout() {
        isLayingOut = true
        super.layout()
        isLayingOut = false
    }
}

/// What the Panel shows: the input, and below it one of its faces. Claude's has a preview of the
/// Selection if there is one, then the Actions offered on it in a fresh Panel, or the Conversation,
/// when it shows one; a fresh Panel that opened with a problem shows it under the input. The others
/// are Search and the Clipboard history. All share the one input, so the caret stays in it.
struct PanelView: View {
    static let askWidth: CGFloat = 640
    static let searchWidth: CGFloat = 720
    static let inputHeight: CGFloat = 72
    private static let searchInputHeight: CGFloat = 64
    /// The most a list of Results or Clips takes, on any screen, before it scrolls.
    private static let listHeight: CGFloat = 420
    static let previewHeight: CGFloat = 34
    static let problemHeight: CGFloat = 46
    static let actionHeight: CGFloat = 34
    static let cornerRadius: CGFloat = 24

    @Bindable var model: PanelModel
    let watcher: ClipboardWatcher
    let settings: Settings
    /// Called with the height the Panel needs.
    let onHeightChange: (CGFloat) -> Void

    @FocusState private var inputFocused: Bool
    @State private var conversationHeight: CGFloat = 0

    /// The Panel's height as it opens, before a Conversation is measured.
    static func restingHeight(of model: PanelModel) -> CGFloat {
        switch model.face {
        case .ask: restingHeight(of: model.state)
        case .search: searchInputHeight + SearchView.height(of: model.search, maxListHeight: listHeight(in: model))
        case .clips: searchInputHeight + ClipsView.height(of: model.clips, maxListHeight: listHeight(in: model))
        }
    }

    /// The most a list takes, so the Panel stays on its screen.
    private static func listHeight(in model: PanelModel) -> CGFloat {
        // The input, a notice and the strip of keys are always in view.
        min(listHeight, max(model.maxHeight - searchInputHeight - problemHeight - SearchView.keyBarHeight, 160))
    }

    /// Claude's face without a Conversation: the input, the Selection's preview, the listed
    /// Actions, and the problem line of a fresh Panel that opened with one.
    static func restingHeight(of state: PanelState) -> CGFloat {
        inputHeight + (state.selection != nil ? previewHeight : 0) + ActionList.height(count: state.actions.count)
            + (freshProblem(of: state) != nil ? problemHeight : 0)
    }

    /// The problem a fresh Panel opened with; a Conversation shows its own under its turns.
    private static func freshProblem(of state: PanelState) -> Problem? {
        state.conversation == nil ? state.problem : nil
    }

    private var state: PanelState { model.state }

    private var freshProblem: Problem? { Self.freshProblem(of: state) }

    private var restingHeight: CGFloat { Self.restingHeight(of: state) }

    /// The most the Conversation takes before it scrolls, so the Panel stays on its screen.
    private var maxConversationHeight: CGFloat {
        max(model.maxHeight - restingHeight - 1, 0)
    }

    private var height: CGFloat {
        guard model.face == .ask, state.conversation != nil else { return Self.restingHeight(of: model) }
        return restingHeight + 1 + min(conversationHeight, maxConversationHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            input
                .frame(height: model.face == .ask ? Self.inputHeight : Self.searchInputHeight)
            switch model.face {
            case .ask: ask
            case .search: SearchView(search: model.search, maxListHeight: Self.listHeight(in: model))
            case .clips: ClipsView(clips: model.clips, watcher: watcher, settings: settings, maxListHeight: Self.listHeight(in: model))
            }
        }
        .frame(width: model.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: height, initial: true) { onHeightChange(height) }
        .onChange(of: model.focusRequests, initial: true) { inputFocused = true }
    }

    /// Claude's face, below the input.
    private var ask: some View {
        VStack(spacing: 0) {
            if let selection = state.selection {
                SelectionPreview(selection: selection)
                    .frame(height: Self.previewHeight, alignment: .top)
            }
            if let freshProblem {
                ProblemLine(problem: freshProblem, state: state)
                    .padding(.horizontal, 22)
                    .frame(height: Self.problemHeight, alignment: .top)
            }
            if !state.actions.isEmpty {
                ActionList(actions: state.actions, marked: state.markedAction) { state.run($0) }
                    .frame(height: ActionList.height(count: state.actions.count), alignment: .top)
            }
            if let conversation = state.conversation {
                Divider()
                ScrollViewReader { scroller in
                    ScrollView {
                        ConversationView(conversation: conversation, state: state)
                            .padding(20)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { conversationHeight = $0 }
                    }
                    .frame(height: min(conversationHeight, maxConversationHeight))
                    // A Follow-up scrolls up to its message, with the answer arriving below it.
                    .onChange(of: conversation.turns.count) { _, count in
                        withAnimation { scroller.scrollTo(count - 1, anchor: .top) }
                    }
                }
            }
        }
    }

    /// What's typed, in the face that shows.
    private var text: Binding<String> {
        switch model.face {
        case .ask: Bindable(state).input
        case .search: Bindable(model.search).input
        case .clips: Bindable(model.clips).input
        }
    }

    private var input: some View {
        HStack(spacing: 12) {
            if model.face == .search, let scope = model.search.scope {
                ScopeChip(scope: scope) {
                    _ = model.search.escape()
                    model.focusInput()
                }
            } else {
                Image(systemName: "leaf")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 22))
                .focused($inputFocused)
                .onSubmit { if model.face == .ask { state.enter() } }
            if model.face == .ask, let conversation = state.conversation, conversation.isAnswering {
                Button("Stop", systemImage: "stop.circle.fill") { conversation.stop() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(".", modifiers: .command)
                    .help("Stop (⌘.)")
            }
        }
        .padding(.horizontal, 22)
    }

    /// The input's hint.
    private var placeholder: String {
        switch model.face {
        case .ask: askPlaceholder
        case .search: model.search.placeholder
        case .clips: "Search your clipboard history"
        }
    }

    /// What Enter does on Claude's face, and ⌘Enter where it rewrites.
    private var askPlaceholder: String {
        switch (state.conversation, state.selection) {
        case (let conversation?, _) where conversation.kind == .rewrite:
            conversation.acceptance == .copy ? "Refine the rewrite, or ↩ to copy it" : "Refine the rewrite, or ↩ to replace"
        case (let conversation?, _) where conversation.canInsert: "Ask more, or ↩ to insert"
        case (_?, nil), (nil, nil): "Ask Claude"
        case (_?, _?): "Ask about the selection"
        case (nil, _?): "Ask about the selection ↩, or rewrite it ⌘↩"
        }
    }
}

/// The start of the Selection on one line, so the user can tell sprig read the right text, and
/// the app it came from.
private struct SelectionPreview: View {
    let selection: Selection

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.quote")
            Text(Self.preview(of: selection.text))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if let app = selection.app.name {
                Text(app)
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 22)
    }

    /// The text's first few hundred characters, each run of white space and line breaks made one
    /// space.
    private static func preview(of text: String) -> String {
        text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// The Actions offered on the Selection, numbered for the number keys that run them. The arrows
/// mark the one Enter runs; a click runs one too.
private struct ActionList: View {
    private static let padding = EdgeInsets(top: 6, leading: 10, bottom: 10, trailing: 10)

    let actions: [Action]
    let marked: Action?
    let run: (Action) -> Void

    /// The list's height, with the divider above it; nothing when there are no Actions.
    static func height(count: Int) -> CGFloat {
        count == 0 ? 0 : 1 + padding.top + CGFloat(count) * PanelView.actionHeight + padding.bottom
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 0) {
                ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                    Button { run(action) } label: {
                        row(action, number: index + 1)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(Self.padding)
        }
    }

    private func row(_ action: Action, number: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: action.symbol)
                .frame(width: 22)
                .foregroundStyle(.secondary)
            Text(action.name)
            Spacer(minLength: 0)
            if number <= 9 {
                Text("\(number)")
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 15))
        .padding(.horizontal, 12)
        .frame(height: PanelView.actionHeight)
        .contentShape(.rect)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(action.id == marked?.id ? Color.accentColor.opacity(0.2) : .clear)
        )
    }
}

extension Action {
    /// The SF Symbol the Panel and Settings list it with.
    var symbol: String {
        switch id {
        case Action.proofread.id: "text.badge.checkmark"
        case Action.shorter.id: "arrow.down.right.and.arrow.up.left"
        case Action.moreFormal.id: "briefcase"
        case Action.friendlier.id: "face.smiling"
        case Action.explain.id: "lightbulb"
        case Action.summarize.id: "text.alignleft"
        case Action.keyPoints.id: "list.bullet"
        default: kind == .ask ? "questionmark.bubble" : "pencil"
        }
    }
}

/// The Conversation's turns: each message, then Claude's answer. An Ask's answer shows as Markdown,
/// with a Copy button once it's complete, and Insert beside it on the latest answer when it
/// finished. A Rewrite's shows as the plain text it would paste, and under the latest version are
/// Replace (or Copy, on a read-only Selection) and Copy. Last, the problem if the last answer
/// failed.
private struct ConversationView: View {
    let conversation: Conversation
    let state: PanelState

    private var isRewrite: Bool { conversation.kind == .rewrite }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(conversation.turns.enumerated()), id: \.offset) { index, turn in
                let isArriving = index == conversation.turns.count - 1 && conversation.isAnswering
                VStack(alignment: .leading, spacing: 14) {
                    Text(turn.message)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    if turn.answer.isEmpty, isArriving {
                        ProgressView()
                            .controlSize(.small)
                    } else if isRewrite {
                        Text(turn.answer)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        MarkdownView(source: turn.answer) { conversation.copy($0, fromAnswerAt: index) }
                    }
                    if conversation.canCopyAnswer(at: index) {
                        HStack(spacing: 12) {
                            if index == conversation.turns.count - 1, conversation.canInsert {
                                InsertButton(afterSelection: conversation.selection != nil, app: conversation.sourceApp?.name) { state.insert() }
                            }
                            CopyButton(help: "Copy the answer") { conversation.copyAnswer(at: index) }
                        }
                    }
                }
                .id(index)
            }
            if isRewrite, conversation.currentVersion != nil {
                RewriteBar(acceptance: conversation.acceptance, accepted: conversation.accepted, accept: { state.accept() }, copy: { conversation.copyVersion() })
            }
            if let problem = conversation.problem {
                ProblemLine(problem: problem, state: state)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Under an Ask's latest finished answer: Insert, which Enter in the empty input also does. It puts
/// the answer at the caret in the app the Panel opened from, or after the Selection.
private struct InsertButton: View {
    let afterSelection: Bool
    let app: String?
    let insert: () -> Void

    var body: some View {
        Button(action: insert) {
            HStack(spacing: 6) {
                Label("Insert", systemImage: "text.insert")
                Text("↩")
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.glass)
        .help(help)
    }

    private var help: String {
        let place = afterSelection ? "after the selection" : "at the caret"
        return "Insert the answer \(place) in \(app ?? "the app you came from") (Enter)"
    }
}

/// Under a Rewrite: Replace, which Enter also does, or Copy when the Selection is read-only;
/// Copy for the latest version; and a note once Enter copied instead of replacing.
private struct RewriteBar: View {
    let acceptance: Conversation.Acceptance?
    let accepted: Conversation.Acceptance?
    let accept: () -> Void
    let copy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button(action: accept) {
                    HStack(spacing: 6) {
                        Label(acceptance == .copy ? "Copy" : "Replace", systemImage: acceptance == .copy ? "doc.on.doc" : "checkmark")
                        Text("↩")
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(acceptance == nil)
                .help(acceptance == .copy ? "The selection can't be changed here, so Enter copies the rewrite" : "Replace the selection with this version (Enter)")
                if acceptance != .copy {
                    CopyButton(help: "Copy this version", copy: copy)
                }
            }
            if accepted == .copy {
                Label("Copied. The selection can't be changed here, so paste it where you need it.", systemImage: "doc.on.clipboard")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One clear line saying what went wrong, and the button for its fix when sprig can carry it out.
private struct ProblemLine: View {
    let problem: Problem
    let state: PanelState

    var body: some View {
        HStack(spacing: 12) {
            Label(problem.message(), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .textSelection(.disabled)
            Spacer(minLength: 0)
            if let fix = state.fix {
                Button(fix.title) { state.performFix() }
                    .buttonStyle(.glass)
            }
        }
        .font(.callout.weight(.medium))
    }
}
