import CoreGraphics
import Foundation
import Testing
import SprigCore

@MainActor
@Suite struct ConversationTests {
    @Test func plainAskStreamsTheAnswerIntoTheTurn() async {
        let backend = ScriptedBackend([.textDelta("Hello"), .textDelta(", world."), .finished])
        let conversation = Conversation(backend: backend)

        await conversation.ask("Say hi", model: .sonnet).value

        #expect(conversation.turns == [Conversation.Turn(message: "Say hi", answer: "Hello, world.")])
        #expect(conversation.phase == .done)
        #expect(conversation.problem == nil)
        #expect(backend.sends == [.init(message: "Say hi", model: .sonnet)])
    }

    @Test func theQuestionShowsAtOnceWhileTheAnswerIsPrepared() {
        let backend = ScriptedBackend([])
        let conversation = Conversation(backend: backend)
        #expect(conversation.phase == .ready)
        #expect(conversation.turns.isEmpty)

        conversation.ask("Say hi", model: .sonnet)

        #expect(conversation.turns == [Conversation.Turn(message: "Say hi", answer: "")])
        #expect(conversation.phase == .preparing)
    }

    @Test func stopKeepsWhatHasArrivedAndStopsTheAnswer() async throws {
        let backend = ScriptedBackend([.textDelta("One, two")])
        let conversation = Conversation(backend: backend)
        let asking = conversation.ask("Count to ten", model: .sonnet)
        try await until { conversation.phase == .streaming }

        conversation.stop()
        await asking.value

        #expect(conversation.turns == [Conversation.Turn(message: "Count to ten", answer: "One, two")])
        #expect(conversation.phase == .done)
        #expect(conversation.problem == nil)
        #expect(backend.stopped == 1)
    }

    @Test func stopBeforeTheFirstWordEndsWithAnEmptyReply() async throws {
        let backend = ScriptedBackend([])
        let conversation = Conversation(backend: backend)
        let asking = conversation.ask("Say hi", model: .sonnet)
        try await until { backend.sends.count == 1 }

        conversation.stop()
        await asking.value

        #expect(conversation.turns == [Conversation.Turn(message: "Say hi", answer: "")])
        #expect(conversation.phase == .done)
        #expect(backend.stopped == 1)
    }

    @Test func failureShowsTheProblemAndKeepsThePartialReply() async {
        let backend = ScriptedBackend([.textDelta("Hel"), .failed(.other("Claude Code quit unexpectedly."))])
        let conversation = Conversation(backend: backend)

        await conversation.ask("Say hi", model: .sonnet).value

        #expect(conversation.phase == .failed)
        #expect(conversation.problem == .other("Claude Code quit unexpectedly."))
        #expect(conversation.turns == [Conversation.Turn(message: "Say hi", answer: "Hel")])
    }

    @Test func aFollowUpAsksMoreInTheSameSessionOnTheSameModel() async throws {
        let backend = ScriptedBackend([.textDelta("OK"), .finished], [.textDelta("teal"), .finished])
        let conversation = Conversation(backend: backend)
        await conversation.ask("Remember the word teal.", model: .haiku).value

        let followingUp = try #require(conversation.followUp("Which word?"))
        #expect(conversation.turns.last == Conversation.Turn(message: "Which word?", answer: ""))
        #expect(conversation.phase == .preparing)
        await followingUp.value

        #expect(conversation.turns == [
            Conversation.Turn(message: "Remember the word teal.", answer: "OK"),
            Conversation.Turn(message: "Which word?", answer: "teal"),
        ])
        #expect(conversation.phase == .done)
        #expect(backend.sessionsOpened == 1)
        #expect(backend.sends == [
            .init(message: "Remember the word teal.", model: .haiku),
            .init(message: "Which word?", model: .haiku),
        ])
    }

    @Test func aFollowUpAfterAFailureClearsTheProblem() async throws {
        let backend = ScriptedBackend([.failed(.other("Claude Code quit unexpectedly."))], [.textDelta("Hi"), .finished])
        let conversation = Conversation(backend: backend)
        await conversation.ask("Say hi", model: .sonnet).value

        await conversation.followUp("Again")?.value

        #expect(conversation.problem == nil)
        #expect(conversation.phase == .done)
        #expect(conversation.turns.last == Conversation.Turn(message: "Again", answer: "Hi"))
    }

    @Test func noFollowUpBeforeTheFirstMessageOrWhileAnAnswerArrives() async throws {
        let backend = ScriptedBackend([.textDelta("One")])
        let conversation = Conversation(backend: backend)
        #expect(conversation.followUp("Too early") == nil)

        conversation.ask("Count to ten", model: .sonnet)
        try await until { conversation.phase == .streaming }

        #expect(conversation.followUp("Too soon") == nil)
        #expect(conversation.turns.map(\.message) == ["Count to ten"])
        #expect(backend.sends.count == 1)
    }

    @Test func askAboutTheSelectionSendsTheQuestionThenTheDelimitedSelection() async {
        let bridge = FakeTextBridge(selection: hamlet)
        let backend = ScriptedBackend([.textDelta("Whether life is worth it."), .finished])
        let conversation = Conversation(backend: backend, selection: await bridge.readSelection())

        await conversation.ask("What is he asking?", model: .sonnet).value

        #expect(backend.sends == [.init(
            message: "What is he asking?\n\n<selection>\nTo be, or not to be,\nthat is the question.\n</selection>",
            model: .sonnet
        )])
        // The Panel shows what the user typed, not the message around the Selection.
        #expect(conversation.turns == [Conversation.Turn(message: "What is he asking?", answer: "Whether life is worth it.")])
    }

    @Test func withNothingSelectedTheQuestionIsSentAsIs() async {
        let bridge = FakeTextBridge(selection: nil)
        let backend = ScriptedBackend([.textDelta("Paris."), .finished])
        let conversation = Conversation(backend: backend, selection: await bridge.readSelection())

        await conversation.ask("Capital of France?", model: .sonnet).value

        #expect(backend.sends == [.init(message: "Capital of France?", model: .sonnet)])
    }

    @Test func followUpsAboutTheSelectionDontSendItAgain() async {
        let bridge = FakeTextBridge(selection: hamlet)
        let backend = ScriptedBackend([.textDelta("Whether life is worth it."), .finished], [.textDelta("Hamlet."), .finished])
        let conversation = Conversation(backend: backend, selection: await bridge.readSelection())
        await conversation.ask("What is he asking?", model: .sonnet).value

        await conversation.followUp("Who says it?")?.value

        #expect(backend.sends.map(\.message).last == "Who says it?")
        #expect(backend.sessionsOpened == 1)
        #expect(conversation.turns.map(\.message) == ["What is he asking?", "Who says it?"])
    }

    /// What the Panel shows for each failure: the problem's line and its one fix.
    @Test(arguments: [
        (Problem.claudeCodeMissing, Fix?.some(.installClaudeCode)),
        (.claudeCodeLoggedOut, .logIn),
        (.planLimit(resetsAt: Date(timeIntervalSince1970: 1_796_742_000)), .openSettings),
        (.offline, .retry),
        (.apiKeyInvalid, .openSettings),
        (.apiKeyOutOfCredit, .openSettings),
        (.apiRateLimited(retryAfter: nil), .retry),
        (.overloaded, .retry),
        (.refused, nil),
        (.accessibilityMissing, .openAccessibilitySettings),
        (.nothingSelected, nil),
        (.other("Claude Code quit unexpectedly."), .retry),
    ])
    func aFailedAnswerShowsTheProblemAndItsFix(problem: Problem, fix: Fix?) async {
        let backend = ScriptedBackend([.failed(problem)])
        let conversation = Conversation(backend: backend)

        await conversation.ask("Say hi", model: .sonnet).value

        #expect(conversation.phase == .failed)
        #expect(conversation.problem == problem)
        #expect(conversation.problem?.fix == fix)
    }

    @Test func retryingAFailedFirstMessageSendsItAgainInANewSession() async throws {
        let backend = ScriptedBackend([.textDelta("Wheth"), .failed(.offline)], [.textDelta("Whether life is worth it."), .finished])
        let conversation = Conversation(backend: backend, selection: hamlet)
        await conversation.ask("What is he asking?", model: .haiku).value

        let retrying = try #require(conversation.retry())
        #expect(conversation.problem == nil)
        #expect(conversation.phase == .preparing)
        #expect(conversation.turns == [Conversation.Turn(message: "What is he asking?", answer: "")], "the cut-off answer goes")
        await retrying.value

        #expect(conversation.phase == .done)
        #expect(conversation.turns == [Conversation.Turn(message: "What is he asking?", answer: "Whether life is worth it.")])
        let sent = "What is he asking?\n\n<selection>\nTo be, or not to be,\nthat is the question.\n</selection>"
        #expect(backend.sends == [.init(message: sent, model: .haiku), .init(message: sent, model: .haiku)])
        #expect(backend.sessionsOpened == 2, "nothing from the failed session is needed")
        #expect(backend.closed == 1)
    }

    @Test func retryingAFailedFollowUpSendsItAgainInTheSameSession() async throws {
        let backend = ScriptedBackend([.textDelta("OK"), .finished], [.failed(.offline)], [.textDelta("teal"), .finished])
        let conversation = Conversation(backend: backend)
        await conversation.ask("Remember the word teal.", model: .haiku).value
        await conversation.followUp("Which word?")?.value

        await conversation.retry()?.value

        #expect(conversation.turns.map(\.answer) == ["OK", "teal"])
        #expect(backend.sends.map(\.message) == ["Remember the word teal.", "Which word?", "Which word?"])
        #expect(backend.sessionsOpened == 1, "the earlier turns stay in context")
    }

    @Test func thereIsNothingToRetryUnlessTheAnswerFailed() async {
        let backend = ScriptedBackend([.textDelta("Hi"), .finished])
        let conversation = Conversation(backend: backend)
        #expect(conversation.retry() == nil)

        await conversation.ask("Say hi", model: .sonnet).value

        #expect(conversation.retry() == nil)
        #expect(backend.sends.count == 1)
    }

    /// The built-in Asks with their instructions, each on Sonnet.
    @Test(arguments: [
        ("Explain", "Explain the selection in plain terms."),
        ("Summarize", "Summarize the selection in a few sentences."),
        ("Key points", "List the key points of the selection as short bullets."),
    ])
    func aBuiltInAskSendsItsInstructionAboutTheSelectionOnSonnet(name: String, instruction: String) async throws {
        let action = try #require(Actions.builtIn.all.first { $0.name == name })
        let backend = ScriptedBackend([.textDelta("A soliloquy."), .finished])
        let conversation = Conversation(backend: backend, selection: hamlet)

        await conversation.run(action).value

        #expect(action.kind == .ask)
        #expect(backend.sends == [.init(
            message: "\(instruction)\n\n<selection>\nTo be, or not to be,\nthat is the question.\n</selection>",
            model: .sonnet
        )])
        // The Panel shows the Action's name, not its instruction.
        #expect(conversation.turns == [Conversation.Turn(message: name, answer: "A soliloquy.")])
        #expect(conversation.phase == .done)
    }

    @Test func aFollowUpOnAnActionStaysOnTheActionsModel() async throws {
        let quick = Action(id: "quick", name: "Quick", kind: .ask, instruction: "Say it quickly.", model: .haiku)
        let backend = ScriptedBackend([.textDelta("Life or death."), .finished], [.textDelta("Hamlet."), .finished])
        let conversation = Conversation(backend: backend, selection: hamlet)
        await conversation.run(quick).value

        await conversation.followUp("Who says it?")?.value

        #expect(backend.sends == [
            .init(message: "Say it quickly.\n\n<selection>\nTo be, or not to be,\nthat is the question.\n</selection>", model: .haiku),
            .init(message: "Who says it?", model: .haiku),
        ])
        #expect(conversation.turns.map(\.message) == ["Quick", "Who says it?"])
    }

    /// An Action hotkey pressed with nothing selected: the Panel shows the Action and says nothing
    /// is selected, with no fix to offer, and Claude isn't asked.
    @Test(arguments: [Action.proofread, Action.explain])
    func anActionWithNothingSelectedFailsWithNothingSelected(action: Action) async {
        let backend = ScriptedBackend([.textDelta("Unexpected."), .finished])
        let conversation = Conversation(backend: backend, selection: nil, sourceApp: mail)

        await conversation.run(action).value

        #expect(conversation.phase == .failed)
        #expect(conversation.problem == .nothingSelected)
        #expect(conversation.turns == [Conversation.Turn(message: action.name, answer: "")])
        #expect(conversation.retry() == nil)
        #expect(backend.sessionsOpened == 0)
        #expect(backend.sends.isEmpty)
    }

    // MARK: Rewrites

    /// The built-in Rewrites with their instructions, each on Haiku.
    @Test(arguments: [
        ("Proofread", "Rewrite the selection fixing only spelling, grammar and punctuation. Keep the wording, tone and formatting otherwise unchanged."),
        ("Shorter", "Rewrite the selection to be noticeably shorter while keeping its meaning and tone."),
        ("More formal", "Rewrite the selection in a more formal, professional tone, keeping its meaning."),
        ("Friendlier", "Rewrite the selection in a warmer, friendlier, more casual tone, keeping its meaning."),
    ])
    func aBuiltInRewriteSendsItsInstructionAboutTheSelectionOnHaiku(name: String, instruction: String) async throws {
        let action = try #require(Actions.builtIn.all.first { $0.name == name })
        let backend = ScriptedBackend([.textDelta("To be or not to be:"), .textDelta(" that is the question."), .finished])
        let conversation = Conversation(backend: backend, selection: hamlet)

        await conversation.run(action).value

        #expect(conversation.kind == .rewrite)
        #expect(backend.sends == [.init(
            message: "\(instruction)\n\n<selection>\nTo be, or not to be,\nthat is the question.\n</selection>",
            model: .haiku
        )])
        #expect(conversation.turns == [Conversation.Turn(message: name, answer: "To be or not to be: that is the question.")])
        #expect(conversation.currentVersion == "To be or not to be: that is the question.")
    }

    @Test func aTypedRewriteSendsTheTypedInstructionAboutTheSelection() async {
        let backend = ScriptedBackend([.textDelta("Live or die: that's the thing."), .finished])
        let conversation = Conversation(backend: backend, selection: hamlet)

        await conversation.rewrite(following: "make it modern", model: .haiku).value

        #expect(conversation.kind == .rewrite)
        #expect(backend.sends == [.init(
            message: "Rewrite the selection following this instruction: make it modern\n\n<selection>\nTo be, or not to be,\nthat is the question.\n</selection>",
            model: .haiku
        )])
        // The Panel shows what the user typed.
        #expect(conversation.turns == [Conversation.Turn(message: "make it modern", answer: "Live or die: that's the thing.")])
        #expect(conversation.currentVersion == "Live or die: that's the thing.")
    }

    @Test func acceptingARewriteReplacesTheSelectionWithItsVersion() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("To be or not to be:"), .textDelta(" that is the question."), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: hamlet)
        await conversation.run(.proofread).value
        #expect(conversation.acceptance == .replace)

        #expect(await conversation.accept() == .replace)

        #expect(bridge.replacements == [.init(selection: hamlet, text: "To be or not to be: that is the question.")])
        #expect(bridge.copies.isEmpty)
    }

    /// Each answer on a Rewrite is a new version, and Enter takes the latest.
    @Test func aFollowUpOnARewriteMakesANewVersionAndAcceptingUsesTheLatest() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend(
            [.textDelta("Whether to live or die: that is the question."), .finished],
            [.textDelta("Live or die?"), .finished]
        )
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: hamlet)
        await conversation.run(.shorter).value
        #expect(conversation.currentVersion == "Whether to live or die: that is the question.")

        await conversation.followUp("Shorter still")?.value

        #expect(conversation.kind == .rewrite)
        #expect(conversation.currentVersion == "Live or die?")
        #expect(backend.sends.map(\.message).last == "Shorter still")
        #expect(backend.sends.map(\.model) == [.haiku, .haiku])
        await conversation.accept()
        #expect(bridge.replacements.map(\.text) == ["Live or die?"])
    }

    @Test func onAReadOnlySelectionAcceptingCopiesTheVersionAndSaysSo() async {
        var readOnly = hamlet
        readOnly.isEditable = false
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("To be or not to be: that is the question."), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: readOnly)
        await conversation.run(.proofread).value
        #expect(conversation.acceptance == .copy)
        #expect(conversation.accepted == nil)

        #expect(await conversation.accept() == .copy)

        #expect(bridge.copies == ["To be or not to be: that is the question."])
        #expect(bridge.replacements.isEmpty)
        #expect(conversation.accepted == .copy, "the Panel says it copied instead")
    }

    /// The ⌘C fallback can't tell whether the Selection can be changed, so sprig pastes.
    @Test func whenAccessibilityCantTellAcceptingReplaces() async {
        var copied = hamlet
        copied.isEditable = nil
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("To be or not to be: that is the question."), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: copied)
        await conversation.run(.proofread).value

        #expect(await conversation.accept() == .replace)

        #expect(bridge.replacements.count == 1)
    }

    /// A paragraph selected with its line break keeps it, though Claude's version leaves it out.
    @Test func theReplacementKeepsTheSelectionsOuterWhiteSpace() async {
        let paragraph = Selection(text: "  teh rain in spain\n", isEditable: true, bounds: nil, app: hamlet.app)
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("The rain in Spain.\n\n"), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: paragraph)
        await conversation.run(.proofread).value

        await conversation.accept()

        #expect(bridge.replacements.map(\.text) == ["  The rain in Spain.\n"])
    }

    @Test func copyCopiesTheLatestVersion() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Live or die: the question."), .finished], [.textDelta("Live or die?"), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: hamlet)
        await conversation.run(.shorter).value
        await conversation.followUp("Shorter still")?.value

        conversation.copyVersion()

        #expect(bridge.copies == ["Live or die?"])
        #expect(bridge.replacements.isEmpty)
        #expect(conversation.accepted == nil, "Copy is no notice-worthy fallback")
    }

    /// A version still arriving, or stopped part-way, isn't one: accepting it could cut the
    /// Selection short.
    @Test func aRewriteStoppedPartWayHasNoVersionAndLeavesTheDocumentAlone() async throws {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("To be or")])
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: hamlet)
        let rewriting = conversation.run(.proofread)
        try await until { conversation.phase == .streaming }
        #expect(conversation.acceptance == nil, "nothing to accept while the version arrives")

        conversation.stop()
        await rewriting.value

        #expect(conversation.currentVersion == nil)
        #expect(conversation.acceptance == nil)
        #expect(await conversation.accept() == nil)
        conversation.copyVersion()
        #expect(bridge.replacements.isEmpty)
        #expect(bridge.copies.isEmpty)
    }

    @Test func aFailedFollowUpOnARewriteKeepsTheVersionBeforeIt() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend(
            [.textDelta("Live or die: the question."), .finished],
            [.textDelta("Live"), .failed(.other("Claude Code quit unexpectedly."))]
        )
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: hamlet)
        await conversation.run(.shorter).value

        await conversation.followUp("Shorter still")?.value

        #expect(conversation.phase == .failed)
        #expect(conversation.currentVersion == "Live or die: the question.")
        #expect(await conversation.accept() == .replace)
        #expect(bridge.replacements.map(\.text) == ["Live or die: the question."])
    }

    /// An Ask's answers are read in the Panel, never put back.
    @Test func anAskHasNoVersionToAccept() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Whether life is worth it."), .finished], [.textDelta("Hamlet."), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: hamlet)
        await conversation.ask("What is he asking?", model: .sonnet).value
        await conversation.followUp("Who says it?")?.value

        #expect(conversation.kind == .ask)
        #expect(conversation.currentVersion == nil)
        #expect(conversation.acceptance == nil)
        #expect(await conversation.accept() == nil)
        #expect(bridge.replacements.isEmpty)
    }

    /// Copy under an Ask's answers: each answer, earlier ones included, goes on the clipboard
    /// through the TextBridge.
    @Test func copyOnAnAskCopiesThatAnswer() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Paris."), .finished], [.textDelta("About two "), .textDelta("million."), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, sourceApp: mail)
        await conversation.ask("Capital of France?", model: .sonnet).value
        await conversation.followUp("How many live there?")?.value
        #expect(conversation.canCopyAnswer(at: 0))
        #expect(conversation.canCopyAnswer(at: 1))

        conversation.copyAnswer(at: 1)
        conversation.copyAnswer(at: 0)

        #expect(bridge.copies == ["About two million.", "Paris."])
        #expect(bridge.insertions.isEmpty)
    }

    /// An answer still arriving has nothing to copy yet; once stopped, what arrived can be.
    @Test func anAskAnswerCanBeCopiedOnlyOnceItStopsArriving() async throws {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Paris is")])
        let conversation = Conversation(backend: backend, textBridge: bridge, sourceApp: mail)
        let asking = conversation.ask("Capital of France?", model: .sonnet)
        try await until { conversation.phase == .streaming }

        #expect(!conversation.canCopyAnswer(at: 0))
        conversation.copyAnswer(at: 0)
        #expect(bridge.copies.isEmpty)

        conversation.stop()
        await asking.value
        conversation.copyAnswer(at: 0)
        #expect(bridge.copies == ["Paris is"])
    }

    /// Copy on a code block in an Ask's answer copies just the block, through the TextBridge.
    @Test func copyOnPartOfAnAskAnswerCopiesThatPart() async throws {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Run:\n\n```\nswift test\n"), .textDelta("```"), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, sourceApp: mail)
        await conversation.ask("How do I run the tests?", model: .sonnet).value

        conversation.copy("swift test", fromAnswerAt: 0)

        #expect(bridge.copies == ["swift test"])
    }

    /// A Rewrite copies its version, not each answer.
    @Test func aRewriteHasNoAnswerToCopy() async {
        let bridge = FakeTextBridge()
        let conversation = Conversation(backend: ScriptedBackend([.textDelta("To be."), .finished]), textBridge: bridge, selection: hamlet)
        await conversation.run(.shorter).value

        #expect(!conversation.canCopyAnswer(at: 0))
        conversation.copyAnswer(at: 0)
        #expect(bridge.copies.isEmpty)
    }

    /// "Draft a reply saying…" with nothing selected: Insert puts the latest answer at the caret
    /// in the app the Panel opened from.
    @Test func insertPutsTheLatestAnswerAtTheCaretInTheAppThePanelOpenedFrom() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend(
            [.textDelta("Thanks, Friday works."), .finished],
            [.textDelta("Thanks! Friday works "), .textDelta("for me."), .finished]
        )
        let conversation = Conversation(backend: backend, textBridge: bridge, sourceApp: mail)
        await conversation.ask("Draft a reply saying Friday is fine", model: .sonnet).value
        await conversation.followUp("Warmer")?.value
        #expect(conversation.canInsert)

        #expect(await conversation.insert())

        #expect(bridge.insertions == [.init(text: "Thanks! Friday works for me.", app: mail)])
    }

    /// An Ask about a Selection keeps it: Insert puts the answer just after it, in its app, with a
    /// space so the two don't run together.
    @Test func onASelectionInsertPutsTheAnswerAfterItInsteadOfOverIt() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Is it worth going on?"), .finished])
        let question = Selection(text: "To be, or not to be?", isEditable: true, bounds: nil, app: SourceApp(processID: 412, name: "TextEdit"))
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: question, sourceApp: mail)
        await conversation.ask("Say it plainly", model: .sonnet).value

        #expect(await conversation.insert())

        #expect(bridge.insertions == [.init(text: " Is it worth going on?", app: question.app, after: question)])
        #expect(bridge.replacements.isEmpty)
    }

    /// After a Selection of several lines, or before an answer of several, the answer starts a
    /// new paragraph.
    @Test func anAnswerAfterSeveralLinesStartsANewParagraph() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Whether life is worth it."), .finished], [.textDelta("Hamlet,\nin Act 3."), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: hamlet)
        await conversation.ask("What is he asking?", model: .sonnet).value
        await conversation.insert()
        let oneLine = Selection(text: "To be", isEditable: true, bounds: nil, app: hamlet.app)
        let second = Conversation(backend: backend, textBridge: bridge, selection: oneLine)
        await second.ask("Who says it, and where?", model: .sonnet).value
        await second.insert()

        #expect(bridge.insertions.map(\.text) == ["\n\nWhether life is worth it.", "\n\nHamlet,\nin Act 3."])
    }

    /// A paragraph triple-clicked with its line break: the caret lands on the next line, so the
    /// answer takes its own line there, with the break after it.
    @Test func anAnswerAfterASelectionEndingInWhiteSpaceKeepsThatWhiteSpaceAfterIt() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("\nIt's Hamlet.\n"), .finished])
        let paragraph = Selection(text: "To be, or not to be.\n", isEditable: true, bounds: nil, app: hamlet.app)
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: paragraph)
        await conversation.ask("Who says it?", model: .sonnet).value

        await conversation.insert()

        #expect(bridge.insertions.map(\.text) == ["It's Hamlet.\n"])
    }

    /// Text selected on a web page or in a PDF has no caret next to it to insert at.
    @Test func aReadOnlySelectionHasNoInsert() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Whether life is worth it."), .finished])
        var onAPage = hamlet
        onAPage.isEditable = false
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: onAPage)
        await conversation.ask("What is he asking?", model: .sonnet).value

        #expect(!conversation.canInsert)
        #expect(await conversation.insert() == false)
        #expect(bridge.insertions.isEmpty)
    }

    /// Insert takes a finished answer only: not one still arriving, nor one stopped part-way.
    @Test func noInsertWhileTheAnswerArrivesOrAfterItWasStopped() async throws {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Dear Sam,")])
        let conversation = Conversation(backend: backend, textBridge: bridge, sourceApp: mail)
        let asking = conversation.ask("Draft a reply", model: .sonnet)
        try await until { conversation.phase == .streaming }
        #expect(!conversation.canInsert, "nothing to insert while the answer arrives")

        conversation.stop()
        await asking.value

        #expect(!conversation.canInsert)
        #expect(await conversation.insert() == false)
        #expect(bridge.insertions.isEmpty)
    }

    /// Insert goes with the latest answer, so a failed Follow-up leaves nothing to insert.
    @Test func aFailedFollowUpLeavesNothingToInsert() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend(
            [.textDelta("Thanks, Friday works."), .finished],
            [.textDelta("Thanks!"), .failed(.other("Claude Code quit unexpectedly."))]
        )
        let conversation = Conversation(backend: backend, textBridge: bridge, sourceApp: mail)
        await conversation.ask("Draft a reply saying Friday is fine", model: .sonnet).value
        await conversation.followUp("Warmer")?.value

        #expect(!conversation.canInsert)
        #expect(await conversation.insert() == false)
        #expect(bridge.insertions.isEmpty)
    }

    /// A Rewrite replaces its Selection on accepting; it has no Insert.
    @Test func aRewriteHasNoInsert() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("To be or not to be: that is the question."), .finished])
        let conversation = Conversation(backend: backend, textBridge: bridge, selection: hamlet)
        await conversation.run(.proofread).value

        #expect(!conversation.canInsert)
        #expect(await conversation.insert() == false)
        #expect(bridge.insertions.isEmpty)
    }

    /// A Conversation's kind is fixed by its first message: a Rewrite typed later is a plain
    /// Follow-up.
    @Test func aRewriteAfterTheFirstMessageIsAFollowUpOfTheSameKind() async {
        let backend = ScriptedBackend([.textDelta("Whether life is worth it."), .finished], [.textDelta("Is life worth it?"), .finished])
        let conversation = Conversation(backend: backend, selection: hamlet)
        await conversation.ask("What is he asking?", model: .sonnet).value

        await conversation.rewrite(following: "make it a question", model: .haiku).value

        #expect(conversation.kind == .ask)
        #expect(backend.sends.last == .init(message: "make it a question", model: .sonnet))
    }

    @Test func closingTheConversationClosesItsSessionOnce() async {
        let backend = ScriptedBackend([.textDelta("Hi"), .finished])
        let conversation = Conversation(backend: backend)
        await conversation.ask("Say hi", model: .sonnet).value

        conversation.close()
        conversation.close()

        #expect(backend.sessionsOpened == 1)
        #expect(backend.closed == 1)
    }
}

/// Two lines selected in an editable text view.
private let hamlet = Selection(
    text: "To be, or not to be,\nthat is the question.",
    isEditable: true,
    bounds: CGRect(x: 200, y: 300, width: 180, height: 34),
    app: SourceApp(processID: 412, name: "TextEdit")
)

/// The app a plain Ask was opened from, with nothing selected.
private let mail = SourceApp(processID: 733, name: "Mail")

/// Waits, on the main actor, until `condition` holds; fails the test after a second.
@MainActor
func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(1)
    while !condition() {
        guard clock.now < deadline else {
            Issue.record("condition never held", sourceLocation: sourceLocation)
            return
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}
