import Foundation
import Observation

/// What the Panel shows across its openings, and what its keys and buttons do: a fresh start,
/// about the Selection if there is one and with the Actions offered on it, or the last
/// Conversation. The app's Panel only draws it and passes its keys on.
///
/// Only the last Conversation is kept, in memory, until sprig quits. The Main hotkey opens the
/// Panel fresh and leaves the last Conversation as it is, answer still arriving if it was; ↑ in
/// the empty input, or the menu bar, shows it again.
@MainActor
@Observable
public final class PanelState {
    /// The one Conversation kept: the one the Panel shows, or showed last.
    public private(set) var lastConversation: Conversation?
    /// What's typed in the input. Typing takes the mark off the Actions: the arrows, the number
    /// keys and Enter only pick an Action in the empty input.
    public var input = "" {
        didSet { if !input.isEmpty { mark = nil } }
    }
    /// Hides the Panel; set by the app. Insert and accepting a Rewrite call it before pasting, so
    /// the paste reaches the app the Panel opened from.
    @ObservationIgnored public var hidePanel: @MainActor () -> Void = {}

    private var showsLast = false
    private var fresh = FreshStart()
    /// Where ↓ and ↑ have moved to in the listed Actions; nil while it's on the input.
    private var mark: Int?
    /// The Selection is being read, so another press doesn't read it again.
    @ObservationIgnored private var opening = false

    /// What the Main hotkey opened the Panel fresh with.
    private struct FreshStart {
        /// What was selected.
        var selection: Selection?
        /// The app it opened from, where Insert goes.
        var app: SourceApp?
        /// What stood in the way of reading the Selection.
        var problem: Problem?
    }

    private let backend: any Backend
    private let textBridge: (any TextBridge)?
    private let fixes: (any Fixes)?
    /// The Actions and the typed models, read each time they're needed.
    private let currentCatalogue: @MainActor () -> Actions

    private var catalogue: Actions { currentCatalogue() }

    /// A Panel that always offers `actions`.
    /// - Parameters:
    ///   - textBridge: where the Selection is read from, and its Conversations put results.
    ///   - fixes: carries out the fixes that leave sprig; without it, only Retry is offered.
    public convenience init(backend: any Backend, textBridge: (any TextBridge)? = nil, fixes: (any Fixes)? = nil, actions: Actions = .builtIn) {
        self.init(backend: backend, textBridge: textBridge, fixes: fixes) { actions }
    }

    /// A Panel that follows `settings`: a model chosen there applies to the next Conversation.
    /// - Parameters:
    ///   - textBridge: where the Selection is read from, and its Conversations put results.
    ///   - fixes: carries out the fixes that leave sprig; without it, only Retry is offered.
    public convenience init(backend: any Backend, textBridge: (any TextBridge)? = nil, fixes: (any Fixes)? = nil, settings: Settings) {
        self.init(backend: backend, textBridge: textBridge, fixes: fixes) { settings.actions }
    }

    private init(backend: any Backend, textBridge: (any TextBridge)?, fixes: (any Fixes)?, catalogue: @escaping @MainActor () -> Actions) {
        self.backend = backend
        self.textBridge = textBridge
        self.fixes = fixes
        currentCatalogue = catalogue
    }

    /// The Conversation the Panel shows, or nil when it's fresh.
    public var conversation: Conversation? { showsLast ? lastConversation : nil }

    /// What the Panel is about: the Selection it opened fresh with, or the one the Conversation
    /// it shows started with.
    public var selection: Selection? { showsLast ? lastConversation?.selection : fresh.selection }

    /// The problem the Panel shows: the one it opened fresh with, such as the Accessibility
    /// permission missing, or the shown Conversation's.
    public var problem: Problem? { showsLast ? lastConversation?.problem : fresh.problem }

    public var canReopenLast: Bool { lastConversation != nil }

    /// The Actions the Panel lists: the catalogue's when it opened fresh on a Selection, none
    /// otherwise.
    public var actions: [Action] { conversation == nil && fresh.selection != nil ? catalogue.all : [] }

    /// The listed Action Enter runs, if ↓ and ↑ have moved onto one.
    public var markedAction: Action? { mark.map { actions[$0] } }

    // MARK: Opening

    /// The Main hotkey, or an Action hotkey for the Action `id`: reads the Selection while `app`
    /// still has the keyboard, then shows a fresh start about it, noting `app` for Insert, and
    /// runs the Action if there is one. Without the Accessibility permission nothing can be read
    /// or put back, so nothing is: the Panel opens for a plain Ask, saying what's missing, and no
    /// Action runs. Either way the last Conversation stays as it is.
    /// - Returns: false when ignored, because the Selection is still being read for an earlier
    ///   press.
    @discardableResult
    public func open(from app: SourceApp?, running id: Action.ID? = nil, accessibilityTrusted: Bool) async -> Bool {
        guard !opening else { return false }
        guard accessibilityTrusted else {
            openFresh(problem: .accessibilityMissing)
            return true
        }
        opening = true
        let selection = await textBridge?.readSelection()
        opening = false
        openFresh(selection: selection, app: app)
        if let id { run(id) }
        return true
    }

    /// Shows a fresh start, about `selection` if there is one, with nothing marked, and `problem`
    /// if something stood in the way of reading it. `app` is where it opened from, for Insert
    /// when nothing was selected. The last Conversation stays as it is.
    public func openFresh(selection: Selection? = nil, app: SourceApp? = nil, problem: Problem? = nil) {
        fresh = FreshStart(selection: selection, app: app, problem: problem)
        mark = nil
        showsLast = false
    }

    /// Shows the last Conversation again.
    /// - Returns: false when there is none.
    @discardableResult
    public func reopenLast() -> Bool {
        guard lastConversation != nil else { return false }
        showsLast = true
        mark = nil
        return true
    }

    // MARK: Keys

    public enum Direction: Sendable {
        case up, down
    }

    /// ↓ or ↑ in the input. In the empty input they move the mark through the listed Actions,
    /// and ↑ with nothing marked in a fresh Panel brings back the last Conversation.
    /// - Returns: whether it did either, so the key goes no further.
    @discardableResult
    public func arrowKey(_ direction: Direction) -> Bool {
        guard input.isEmpty else { return false }
        switch direction {
        case .down: return moveMark(.down)
        case .up: return conversation == nil && (moveMark(.up) || reopenLast())
        }
    }

    /// Moves the mark one Action down or up. Up from the first Action it goes back to the input.
    /// - Returns: false when there was nowhere to move.
    private func moveMark(_ direction: Direction) -> Bool {
        switch (direction, mark) {
        case (.down, nil) where !actions.isEmpty:
            mark = 0
        case (.down, let index?):
            mark = min(index + 1, actions.count - 1)
        case (.up, let index?):
            mark = index > 0 ? index - 1 : nil
        default:
            return false
        }
        return true
    }

    /// A number key in the empty input runs the Action listed with that number.
    /// - Returns: whether it ran one; otherwise the digit is typed.
    public func numberKey(_ number: Int) -> Bool {
        guard input.isEmpty, actions.indices.contains(number - 1) else { return false }
        run(actions[number - 1])
        return true
    }

    /// Enter, or ⌘Enter for `kind` `.rewrite`. What's typed is sent, as `submit(_:kind:)`
    /// sends it, and the input empties. In the empty input Enter runs the marked Action, else
    /// Inserts the Ask's answer, else accepts the Rewrite.
    /// - Returns: the work it started, or nil when there was nothing to do, or it was ignored
    ///   because an answer is still arriving.
    @discardableResult
    public func enter(_ kind: Action.Kind = .ask) -> Task<Void, Never>? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty else {
            let sending = submit(text, kind: kind)
            if sending != nil { input = "" }
            return sending
        }
        if let markedAction { return run(markedAction) }
        return insert() ?? accept()
    }

    // MARK: Requests

    /// Sends `text`. While the Panel shows a Conversation, it's a Follow-up in it, of its own
    /// kind, on its own model, and the Selection isn't sent again. In a fresh Panel it starts a
    /// new Conversation, about the Selection the Panel opened with, on the typed Ask's model, or
    /// the typed Rewrite's for `kind` `.rewrite` (⌘Enter); it replaces the last one, which
    /// stops and lets go of its session. A Rewrite needs a Selection: without one, `text` is
    /// asked. An Action that found nothing selected never started, so `text` isn't a Follow-up to
    /// it but a plain Ask in its place, from the same app.
    /// - Returns: the work of answering, or nil when ignored because an answer is still arriving.
    @discardableResult
    public func submit(_ text: String, kind: Action.Kind = .ask) -> Task<Void, Never>? {
        if let conversation {
            guard conversation.problem == .nothingSelected else { return conversation.followUp(text) }
            return startConversation(selection: nil, app: conversation.sourceApp).ask(text, model: catalogue.typedAskModel)
        }
        if kind == .rewrite, fresh.selection != nil {
            return startConversation().rewrite(following: text, model: catalogue.typedRewriteModel)
        }
        return startConversation().ask(text, model: catalogue.typedAskModel)
    }

    /// Runs `action` in a fresh Panel: a new Conversation of the Action's kind about the Selection
    /// the Panel opened with, on the Action's model, which replaces the last one. The input
    /// empties.
    /// - Returns: the work of answering, or nil when ignored because a Conversation shows.
    @discardableResult
    public func run(_ action: Action) -> Task<Void, Never>? {
        guard conversation == nil else { return nil }
        input = ""
        return startConversation().run(action)
    }

    /// An Action hotkey, once the Panel opened fresh: runs the Action `id` from the catalogue, on
    /// the model chosen for it, as `run(_:)` does, whether or not anything was selected.
    /// - Returns: the work of answering, or nil when ignored because a Conversation shows or no
    ///   Action has that id.
    @discardableResult
    public func run(_ id: Action.ID) -> Task<Void, Never>? {
        guard let action = catalogue.all.first(where: { $0.id == id }) else { return nil }
        return run(action)
    }

    /// Insert: hides the Panel, then puts the shown Ask's latest answer at the caret in the app
    /// the Panel opened from, after the Selection if there is one.
    /// - Returns: the work of inserting, or nil when there's nothing to insert.
    @discardableResult
    public func insert() -> Task<Void, Never>? {
        guard let conversation, conversation.canInsert else { return nil }
        hidePanel()
        return Task { _ = await conversation.insert() }
    }

    /// Accepting the shown Rewrite: hides the Panel, then replaces the Selection with the current
    /// version; or, when the Selection is read-only, copies it, and the Panel stays to say so.
    /// - Returns: the work of accepting, or nil when there's nothing to accept.
    @discardableResult
    public func accept() -> Task<Void, Never>? {
        guard let conversation, let acceptance = conversation.acceptance else { return nil }
        if acceptance == .replace { hidePanel() }
        return Task { _ = await conversation.accept() }
    }

    // MARK: Fixes

    /// The fix the Panel offers for its problem, when sprig can carry it out: Retry on a
    /// Conversation's failed answer, the others through the Fixes.
    public var fix: Fix? {
        guard let fix = problem?.fix else { return nil }
        let canPerform = fix == .retry ? conversation != nil : fixes?.canPerform(fix) == true
        return canPerform ? fix : nil
    }

    /// The fix's button: Retry sends the failed message again; the others leave sprig, and the
    /// Panel hides as the other app comes forward.
    /// - Returns: the work of answering again on Retry, else nil.
    @discardableResult
    public func performFix() -> Task<Void, Never>? {
        guard let fix else { return nil }
        guard fix == .retry else {
            fixes?.perform(fix)
            return nil
        }
        return conversation?.retry()
    }

    /// A new Conversation, shown, in place of the last one, which stops and lets go of its
    /// session. It's about what the Panel opened fresh with, unless told otherwise.
    private func startConversation() -> Conversation {
        startConversation(selection: fresh.selection, app: fresh.app)
    }

    private func startConversation(selection: Selection?, app: SourceApp?) -> Conversation {
        lastConversation?.close()
        let conversation = Conversation(backend: backend, textBridge: textBridge, selection: selection, sourceApp: app)
        lastConversation = conversation
        showsLast = true
        mark = nil
        return conversation
    }
}
