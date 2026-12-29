import Foundation
import Observation

/// One Conversation: a first request plus its follow-ups, and everything the Panel shows about
/// it. It reaches Claude only through the injected Backend, and the other app only through the
/// injected TextBridge.
///
/// Its kind is fixed by its first message. On an Ask, Follow-ups ask more; on a Rewrite, each
/// complete answer is a new version of the Selection, and accepting puts the latest one back.
@MainActor
@Observable
public final class Conversation {
    public enum Phase: Equatable, Sendable {
        /// Nothing asked yet.
        case ready
        /// Asked; waiting for the first words of the answer.
        case preparing
        /// The answer is arriving.
        case streaming
        /// The answer is complete, or was stopped.
        case done
        /// The answer couldn't be completed; `problem` says why.
        case failed
    }

    /// A message the user sent and Claude's answer to it, as far as it has arrived.
    public struct Turn: Equatable, Sendable {
        public var message: String
        public var answer: String

        public init(message: String, answer: String) {
            self.message = message
            self.answer = answer
        }
    }

    /// What accepting a Rewrite does.
    public enum Acceptance: Equatable, Sendable {
        /// Pastes the current version in place of the Selection.
        case replace
        /// Copies the current version, because Accessibility says the Selection can't be changed
        /// where it is.
        case copy
    }

    public private(set) var phase = Phase.ready
    public private(set) var turns: [Turn] = []
    public private(set) var problem: Problem?
    /// What the Conversation is about, if anything was selected. Only the first message carries
    /// it; Follow-ups rely on the session keeping it in context.
    public let selection: Selection?
    /// The app the Panel opened from, where Insert puts an answer: the Selection's, or the
    /// frontmost one when nothing was selected.
    public let sourceApp: SourceApp?
    /// Ask or Rewrite, fixed by the first message; nil before it.
    public private(set) var kind: Action.Kind?
    /// On a Rewrite, the latest answer that arrived complete: what accepting puts back. An answer
    /// still arriving, stopped part-way or failed isn't a version, so the one before it stays.
    public private(set) var currentVersion: String?
    /// What the last `accept()` did, until the next message; the Panel says so when it copied.
    public private(set) var accepted: Acceptance?
    /// On an Ask, the latest answer if it arrived complete: what Insert puts in the other app. nil
    /// while a new one arrives, and when the latest was stopped part-way or failed.
    public private(set) var latestAnswer: String?

    private let backend: any Backend
    private let textBridge: (any TextBridge)?
    /// The model the Conversation started on; its Follow-ups use it too.
    @ObservationIgnored private var model: Model?
    /// What was last sent to the Backend, for Retry.
    @ObservationIgnored private var lastSent: String?
    @ObservationIgnored private var session: (any BackendSession)?
    @ObservationIgnored private var answering: Task<Void, Never>?

    /// - Parameters:
    ///   - textBridge: where accepted, inserted and copied results go; without one, nothing is put
    ///     back or copied.
    ///   - sourceApp: the app the Panel opened from, for Insert when nothing was selected; a
    ///     Selection's own app comes first.
    public init(
        backend: any Backend,
        textBridge: (any TextBridge)? = nil,
        selection: Selection? = nil,
        sourceApp: SourceApp? = nil
    ) {
        self.backend = backend
        self.textBridge = textBridge
        self.selection = selection
        self.sourceApp = selection?.app ?? sourceApp
    }

    public var isAnswering: Bool { phase == .preparing || phase == .streaming }

    /// Asks `question`, a typed Ask. The question shows in `turns` at once and the answer streams
    /// into the same turn. Ignored while an answer is still arriving.
    /// - Returns: the work of answering, which completes when the answer ends or is stopped.
    @discardableResult
    public func ask(_ question: String, model: Model) -> Task<Void, Never> {
        request(question, showing: question, model: model, kind: .ask)
    }

    /// ⌘Enter: rewrites the Selection following `instruction`, which the user typed, on `model`.
    /// Only a first message starts a Rewrite; later, `instruction` is a plain Follow-up in the
    /// Conversation's own kind. Ignored while an answer is still arriving.
    /// - Returns: the work of answering, which completes when the answer ends or is stopped.
    @discardableResult
    public func rewrite(following instruction: String, model: Model) -> Task<Void, Never> {
        let text = turns.isEmpty ? Prompt.rewrite(following: instruction) : instruction
        return request(text, showing: instruction, model: model, kind: .rewrite)
    }

    /// Runs `action` on the Selection, on the Action's model, as an Ask or a Rewrite. The Panel
    /// shows the Action's name as the message; Claude gets its instruction. Ignored while an
    /// answer is still arriving. An Action needs a Selection: with nothing selected, Claude isn't
    /// asked and the Conversation fails with "nothing selected", before it has a kind or a model.
    /// - Returns: the work of answering, which completes when the answer ends or is stopped.
    @discardableResult
    public func run(_ action: Action) -> Task<Void, Never> {
        guard selection != nil else {
            turns.append(Turn(message: action.name, answer: ""))
            problem = .nothingSelected
            phase = .failed
            return Task {}
        }
        return request(action.instruction, showing: action.name, model: action.model, kind: action.kind)
    }

    /// Sends `text`, around the Selection when it's the first message, and shows `message` as
    /// what the user asked. The first message fixes the Conversation's model and kind.
    private func request(_ text: String, showing message: String, model: Model, kind: Action.Kind) -> Task<Void, Never> {
        if isAnswering, let answering { return answering }
        if turns.isEmpty {
            self.model = model
            self.kind = kind
        }
        let model = self.model ?? model
        let sent = turns.isEmpty ? Prompt.firstMessage(text, selection: selection) : text
        turns.append(Turn(message: message, answer: ""))
        return send(sent, model: model)
    }

    /// Retry, the fix for a failed answer: sends the failed message again, in place of the
    /// answer that failed. A failed first message goes to a new session, as nothing in the old
    /// one is needed; a failed Follow-up goes to the same session, which holds the earlier turns.
    /// - Returns: the work of answering, or nil when the last answer didn't fail.
    @discardableResult
    public func retry() -> Task<Void, Never>? {
        guard phase == .failed, let model, let lastSent, !turns.isEmpty else { return nil }
        turns[turns.count - 1].answer = ""
        if turns.count == 1 {
            session?.close()
            session = nil
        }
        return send(lastSent, model: model)
    }

    private func send(_ sent: String, model: Model) -> Task<Void, Never> {
        lastSent = sent
        phase = .preparing
        problem = nil
        accepted = nil
        latestAnswer = nil
        let task = Task { await answer(sent, model: model) }
        answering = task
        return task
    }

    /// Asks more in the same Conversation, on the model it started with. Earlier turns stay in
    /// the Backend session's context.
    /// - Returns: the work of answering, or nil before the first message and while an answer
    ///   is still arriving, when the Follow-up is ignored.
    @discardableResult
    public func followUp(_ text: String) -> Task<Void, Never>? {
        guard let model, !isAnswering else { return nil }
        return ask(text, model: model)
    }

    /// What Enter does on a Rewrite now: replaces the Selection with the current version, or
    /// copies it when Accessibility says the Selection is read-only. nil when there's nothing to
    /// accept: an Ask, no version yet, or a new one arriving.
    public var acceptance: Acceptance? {
        guard kind == .rewrite, currentVersion != nil, !isAnswering, let selection, textBridge != nil else { return nil }
        return selection.isEditable == false ? .copy : .replace
    }

    /// Enter on a Rewrite: puts the current version in place of the Selection, keeping the
    /// Selection's own white space at either end, or copies it when the Selection is read-only.
    /// The Panel must be out of the way before a replace, as the paste goes to the key window.
    /// - Returns: what it did, or nil when there was nothing to accept.
    @discardableResult
    public func accept() async -> Acceptance? {
        guard let acceptance, let version = currentVersion, let selection, let textBridge else { return nil }
        switch acceptance {
        case .replace:
            await textBridge.replaceSelection(selection, with: Self.fitting(version, into: selection.text))
        case .copy:
            textBridge.copy(version)
        }
        accepted = acceptance
        return acceptance
    }

    /// Whether Insert can put the latest answer in the other app now: on an Ask whose latest
    /// answer arrived complete, with an app to go back to, unless Accessibility says the
    /// Selection is read-only, where there's no caret.
    public var canInsert: Bool {
        kind == .ask && latestAnswer != nil && sourceApp != nil && textBridge != nil && selection?.isEditable != false
    }

    /// Insert: puts the latest answer at the caret in the app the Panel opened from, or, on an
    /// Ask about a Selection, just after the Selection so it stays. The Panel must be out of the
    /// way first, as the paste goes to the key window.
    /// - Returns: whether it inserted; false when there was nothing to insert or nowhere to.
    @discardableResult
    public func insert() async -> Bool {
        guard canInsert, let latestAnswer, let sourceApp, let textBridge else { return false }
        let answer = latestAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        if let selection {
            await textBridge.insert(Self.placing(answer, after: selection.text), after: selection)
        } else {
            await textBridge.insert(answer, in: sourceApp)
        }
        return true
    }

    /// `answer` with the gap it needs after `selected`. When the Selection ends in white space,
    /// the caret lands after it, so the answer keeps that white space between it and what follows.
    /// Otherwise the answer is set apart: by a blank line when either spans lines, else a space.
    private static func placing(_ answer: String, after selected: String) -> String {
        let trailing = selected.trailingWhitespace
        if !trailing.isEmpty { return answer + trailing }
        let spansLines = (selected + answer).contains { $0.isNewline }
        return (spansLines ? "\n\n" : " ") + answer
    }

    /// Copy on a Rewrite: copies the current version, even while a new one arrives. Does nothing
    /// without one.
    public func copyVersion() {
        guard let currentVersion else { return }
        textBridge?.copy(currentVersion)
    }

    /// Whether Copy can put the answer of turn `index` on the clipboard: on an Ask, once some of
    /// it has arrived and it isn't arriving any more. A stopped or failed answer copies as far as
    /// it got.
    public func canCopyAnswer(at index: Int) -> Bool {
        let arriving = isAnswering && index == turns.count - 1
        return kind == .ask && textBridge != nil && turns.indices.contains(index) && !turns[index].answer.isEmpty && !arriving
    }

    /// Copy on an Ask: puts the answer of turn `index` on the clipboard, as it shows.
    public func copyAnswer(at index: Int) {
        guard canCopyAnswer(at: index) else { return }
        textBridge?.copy(turns[index].answer)
    }

    /// Copy on part of an Ask's answer, such as a code block in it: puts `part` on the clipboard,
    /// when the answer of turn `index` can be copied.
    public func copy(_ part: String, fromAnswerAt index: Int) {
        guard canCopyAnswer(at: index) else { return }
        textBridge?.copy(part)
    }

    /// `version` trimmed, then given `original`'s white space at either end, so a paragraph
    /// selected with its line break keeps it.
    private static func fitting(_ version: String, into original: String) -> String {
        original.leadingWhitespace + version.trimmingCharacters(in: .whitespacesAndNewlines) + original.trailingWhitespace
    }

    /// Stops the answer that is arriving, keeping what has arrived so far.
    public func stop() {
        answering?.cancel()
    }

    /// Ends the Conversation: stops any answer and closes its Backend session.
    public func close() {
        stop()
        session?.close()
        session = nil
    }

    private func answer(_ message: String, model: Model) async {
        let session: any BackendSession
        if let open = self.session {
            session = open
        } else {
            session = await backend.openSession()
            guard !Task.isCancelled else {
                session.close()
                phase = .done
                return
            }
            self.session = session
        }
        for await event in session.send(message, model: model) {
            switch event {
            case .textDelta(let text):
                turns[turns.count - 1].answer += text
                phase = .streaming
            case .finished:
                let answer = turns[turns.count - 1].answer
                if !answer.isEmpty {
                    if kind == .rewrite { currentVersion = answer } else { latestAnswer = answer }
                }
                phase = .done
                return
            case .failed(let problem):
                self.problem = problem
                phase = .failed
                return
            }
        }
        // The stream ended early: the user stopped the answer, or the session went away.
        phase = .done
    }
}

extension String {
    /// The white space, line breaks included, it starts with.
    fileprivate var leadingWhitespace: String {
        String(prefix { $0.isWhitespace })
    }

    /// The white space, line breaks included, it ends with.
    fileprivate var trailingWhitespace: String {
        String(reversed().prefix { $0.isWhitespace }.reversed())
    }
}
