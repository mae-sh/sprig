import CoreGraphics
import Testing
import SprigCore

@MainActor
@Suite struct PanelStateTests {
    @Test func thereIsNothingToReopenAtFirst() {
        let panel = PanelState(backend: ScriptedBackend())

        #expect(panel.conversation == nil)
        #expect(!panel.canReopenLast)
        #expect(!panel.reopenLast())
        #expect(panel.conversation == nil)
    }

    @Test func enterInAFreshPanelStartsAConversationThePanelShows() async throws {
        let backend = ScriptedBackend([.textDelta("Hi"), .finished])
        let panel = PanelState(backend: backend)

        await panel.submit("Say hi")?.value

        let conversation = try #require(panel.conversation)
        #expect(conversation.turns == [Conversation.Turn(message: "Say hi", answer: "Hi")])
        #expect(panel.canReopenLast)
        #expect(backend.sends == [.init(message: "Say hi", model: .sonnet)])
    }

    /// The Follow-up stays on the Conversation's model, though another was chosen meanwhile.
    @Test func enterWhileAConversationShowsSendsAFollowUp() async throws {
        let store = TestDefaults()
        let settings = Settings(defaults: store.defaults)
        let backend = ScriptedBackend([.textDelta("OK"), .finished], [.textDelta("teal"), .finished])
        let panel = PanelState(backend: backend, settings: settings)
        settings.typedAskModel = .haiku
        await panel.submit("Remember the word teal.")?.value
        let conversation = try #require(panel.conversation)

        settings.typedAskModel = .sonnet
        await panel.submit("Which word?")?.value

        #expect(panel.conversation === conversation)
        #expect(conversation.turns.map(\.answer) == ["OK", "teal"])
        #expect(backend.sessionsOpened == 1)
        #expect(backend.sends.map(\.model) == [.haiku, .haiku], "a Follow-up keeps the Conversation's model")
    }

    /// The Main hotkey without the Accessibility permission: the Panel still opens, for a plain
    /// Ask, and says what's missing.
    @Test func aFreshPanelShowsTheProblemItOpenedWith() async throws {
        let backend = ScriptedBackend([.textDelta("Paris."), .finished])
        let panel = PanelState(backend: backend)

        panel.openFresh(selection: nil, problem: .accessibilityMissing)

        #expect(panel.conversation == nil)
        #expect(panel.problem == .accessibilityMissing)
        #expect(panel.problem?.fix == .openAccessibilitySettings)

        await panel.submit("Capital of France?")?.value

        #expect(panel.problem == nil, "a plain Ask works without the permission")
        #expect(panel.conversation?.turns.map(\.answer) == ["Paris."])
    }

    @Test func thePanelShowsTheProblemOfTheConversationItShows() async throws {
        let panel = PanelState(backend: ScriptedBackend([.failed(.offline)]))
        await panel.submit("Say hi")?.value
        #expect(panel.problem == .offline)

        panel.openFresh(selection: nil)
        #expect(panel.problem == nil)

        panel.reopenLast()
        #expect(panel.problem == .offline)
    }

    @Test func enterWhileAnAnswerArrivesIsIgnored() async throws {
        let backend = ScriptedBackend([.textDelta("One")])
        let panel = PanelState(backend: backend)
        panel.submit("Count to ten")
        let conversation = try #require(panel.conversation)
        try await until { conversation.phase == .streaming }

        #expect(panel.submit("Faster") == nil)

        #expect(conversation.turns.map(\.message) == ["Count to ten"])
        #expect(backend.sends.count == 1)
    }

    @Test func theMainHotkeyOpensAFreshPanelAndKeepsTheConversationAsTheLast() async throws {
        let backend = ScriptedBackend([.textDelta("Hi"), .finished])
        let panel = PanelState(backend: backend)
        await panel.submit("Say hi")?.value
        let conversation = try #require(panel.conversation)

        panel.openFresh()

        #expect(panel.conversation == nil)
        #expect(panel.canReopenLast)
        #expect(panel.reopenLast())
        #expect(panel.conversation === conversation)
        #expect(conversation.turns == [Conversation.Turn(message: "Say hi", answer: "Hi")])
        #expect(backend.closed == 0, "the last Conversation keeps its session for Follow-ups")
    }

    @Test func aReopenedConversationTakesFollowUps() async throws {
        let backend = ScriptedBackend([.textDelta("OK"), .finished], [.textDelta("teal"), .finished])
        let panel = PanelState(backend: backend)
        await panel.submit("Remember the word teal.")?.value
        panel.openFresh()
        panel.reopenLast()

        await panel.submit("Which word?")?.value

        #expect(panel.conversation?.turns.map(\.answer) == ["OK", "teal"])
        #expect(backend.sessionsOpened == 1)
    }

    /// Only the last Conversation is kept, so the one before it lets go of its session.
    @Test func enterInAFreshPanelReplacesTheLastConversationAndClosesIt() async throws {
        let backend = ScriptedBackend([.textDelta("Hi"), .finished], [.textDelta("Bye"), .finished])
        let panel = PanelState(backend: backend)
        await panel.submit("Say hi")?.value
        let first = try #require(panel.conversation)
        panel.openFresh()

        await panel.submit("Say bye")?.value

        #expect(panel.conversation !== first)
        #expect(panel.conversation?.turns == [Conversation.Turn(message: "Say bye", answer: "Bye")])
        #expect(backend.sessionsOpened == 2)
        #expect(backend.closed == 1)
        panel.openFresh()
        panel.reopenLast()
        #expect(panel.conversation?.turns.map(\.message) == ["Say bye"])
    }

    /// The Panel hid while the answer streamed, and the Main hotkey then opened it fresh.
    @Test func anAnswerKeepsArrivingWhileThePanelIsAwayAndReopensComplete() async throws {
        let backend = ScriptedBackend([.textDelta("One")])
        let panel = PanelState(backend: backend)
        let answering = try #require(panel.submit("Count to three"))
        let conversation = try #require(panel.conversation)
        try await until { conversation.phase == .streaming }

        panel.openFresh()
        backend.continueAnswer([.textDelta(", two, three"), .finished])
        await answering.value

        #expect(backend.stopped == 0)
        #expect(panel.reopenLast())
        #expect(panel.conversation?.turns == [Conversation.Turn(message: "Count to three", answer: "One, two, three")])
        #expect(panel.conversation?.phase == .done)
    }

    /// A new Conversation started from a fresh Panel ends the last one, even mid-answer.
    @Test func enterInAFreshPanelStopsTheLastConversationsAnswer() async throws {
        let backend = ScriptedBackend([.textDelta("One")], [.textDelta("Hi"), .finished])
        let panel = PanelState(backend: backend)
        let counting = try #require(panel.submit("Count to ten"))
        let first = try #require(panel.conversation)
        try await until { first.phase == .streaming }
        panel.openFresh()

        await panel.submit("Say hi")?.value
        await counting.value

        #expect(first.phase == .done)
        #expect(backend.stopped == 1)
        #expect(backend.closed == 1)
    }

    @Test func aPanelOpenedOnASelectionAsksAboutItAndItsFollowUpsDontResendIt() async throws {
        let backend = ScriptedBackend([.textDelta("Rain."), .finished], [.textDelta("Spain."), .finished])
        let panel = PanelState(backend: backend)
        panel.openFresh(selection: rain)
        #expect(panel.selection == rain)

        await panel.submit("What falls?")?.value
        await panel.submit("Where?")?.value

        #expect(panel.conversation?.selection == rain)
        #expect(backend.sends.map(\.message) == [
            "What falls?\n\n<selection>\nThe rain in Spain\n</selection>",
            "Where?",
        ])
    }

    /// The Main hotkey reads the Selection afresh each time; the last Conversation keeps its own.
    @Test func eachFreshPanelHasItsOwnSelectionAndTheLastConversationKeepsItsOwn() async throws {
        let backend = ScriptedBackend([.textDelta("Rain."), .finished])
        let panel = PanelState(backend: backend)
        panel.openFresh(selection: rain)
        await panel.submit("What falls?")?.value

        panel.openFresh(selection: nil)
        #expect(panel.selection == nil)

        panel.reopenLast()
        #expect(panel.selection == rain)
    }

    @Test func aTypedAskRunsOnSonnetUnlessToldOtherwise() async {
        let backend = ScriptedBackend([.textDelta("Paris."), .finished])
        let panel = PanelState(backend: backend)

        await panel.submit("Capital of France?")?.value

        #expect(backend.sends == [.init(message: "Capital of France?", model: .sonnet)])
    }

    @Test func aFreshPanelOnASelectionListsTheBuiltInRewritesThenAsks() {
        let panel = PanelState(backend: ScriptedBackend())

        panel.openFresh(selection: rain)

        #expect(panel.actions.map(\.name) == ["Proofread", "Shorter", "More formal", "Friendlier", "Explain", "Summarize", "Key points"])
    }

    @Test func noActionsWithoutASelectionOrWhileAConversationShows() async {
        let backend = ScriptedBackend([.textDelta("Rain."), .finished])
        let panel = PanelState(backend: backend)
        panel.openFresh(selection: nil)
        #expect(panel.actions.isEmpty)

        panel.openFresh(selection: rain)
        await panel.submit("What falls?")?.value

        #expect(panel.actions.isEmpty)
    }

    @Test func runningAnActionStartsAConversationAboutTheSelectionThatReplacesTheLast() async throws {
        let backend = ScriptedBackend([.textDelta("Hi"), .finished], [.textDelta("Weather."), .finished])
        let panel = PanelState(backend: backend)
        await panel.submit("Say hi")?.value
        panel.openFresh(selection: rain)

        await panel.run(.summarize)?.value

        let conversation = try #require(panel.conversation)
        #expect(conversation.selection == rain)
        #expect(conversation.turns == [Conversation.Turn(message: "Summarize", answer: "Weather.")])
        #expect(backend.sends.last == .init(
            message: "Summarize the selection in a few sentences.\n\n<selection>\nThe rain in Spain\n</selection>",
            model: .sonnet
        ))
        #expect(backend.closed == 1, "the last Conversation let go of its session")
        #expect(panel.reopenLast())
        #expect(panel.conversation === conversation)
    }

    @Test func anActionIsntRunWhileAConversationShows() async {
        let backend = ScriptedBackend([.textDelta("Rain."), .finished])
        let panel = PanelState(backend: backend)
        panel.openFresh(selection: rain)
        await panel.submit("What falls?")?.value

        #expect(panel.run(.explain) == nil)
        #expect(backend.sends.count == 1)
    }

    /// ↓ and ↑ in the empty input move the mark through the listed Actions; ↑ from the first goes
    /// back to the input, and ↑ there is left for reopening the last Conversation.
    @Test func theArrowKeysMoveTheMarkThroughTheActions() {
        let panel = PanelState(backend: ScriptedBackend(), actions: threeAsks)
        panel.openFresh(selection: rain)
        #expect(panel.markedAction == nil)

        #expect(panel.arrowKey(.down))
        #expect(panel.markedAction == .explain)
        #expect(panel.arrowKey(.down))
        #expect(panel.arrowKey(.down))
        #expect(panel.markedAction == .keyPoints)
        #expect(panel.arrowKey(.down))
        #expect(panel.markedAction == .keyPoints, "it stops at the last")

        #expect(panel.arrowKey(.up))
        #expect(panel.markedAction == .summarize)
        #expect(panel.arrowKey(.up))
        #expect(panel.arrowKey(.up))
        #expect(panel.markedAction == nil)
        #expect(!panel.arrowKey(.up), "no last Conversation to reopen")
    }

    /// Typing takes the mark off the Actions and leaves the arrows to the input; in the empty
    /// input again, ↓ starts from the first.
    @Test func typingTakesTheMarkOffTheActions() {
        let panel = PanelState(backend: ScriptedBackend(), actions: threeAsks)
        panel.openFresh(selection: rain)
        panel.arrowKey(.down)
        panel.arrowKey(.down)

        panel.input = "W"

        #expect(panel.markedAction == nil)
        #expect(!panel.arrowKey(.down))
        panel.input = ""
        panel.arrowKey(.down)
        #expect(panel.markedAction == .explain)
    }

    /// ↑ in the empty input of a fresh Panel brings back the last Conversation; with a
    /// Conversation showing, it's left to the input.
    @Test func upInTheEmptyInputOfAFreshPanelReopensTheLastConversation() async {
        let panel = PanelState(backend: ScriptedBackend([.textDelta("Hi"), .finished]))
        await panel.submit("Say hi")?.value
        #expect(!panel.arrowKey(.up))
        panel.openFresh(selection: nil)

        #expect(panel.arrowKey(.up))

        #expect(panel.conversation?.turns.map(\.message) == ["Say hi"])
    }

    @Test func nothingToMarkWithoutActions() {
        let panel = PanelState(backend: ScriptedBackend())
        panel.openFresh(selection: nil)

        #expect(!panel.arrowKey(.down))
        #expect(panel.markedAction == nil)
    }

    // MARK: Enter and number keys

    @Test func enterSendsWhatsTypedAndEmptiesTheInput() async {
        let backend = ScriptedBackend([.textDelta("Hi"), .finished])
        let panel = PanelState(backend: backend)
        panel.input = "  Say hi\n"

        await panel.enter()?.value

        #expect(panel.input == "")
        #expect(backend.sends == [.init(message: "Say hi", model: .sonnet)])
    }

    /// ⌘Enter rewrites the Selection following what's typed.
    @Test func commandEnterRewritesFollowingWhatsTyped() async {
        let backend = ScriptedBackend([.textDelta("Does rain fall in Spain?"), .finished])
        let panel = PanelState(backend: backend)
        panel.openFresh(selection: rain)
        panel.input = "make it a question"

        await panel.enter(.rewrite)?.value

        #expect(panel.conversation?.kind == .rewrite)
        #expect(panel.input == "")
    }

    @Test func enterWhileAnAnswerArrivesKeepsWhatsTyped() async throws {
        let panel = PanelState(backend: ScriptedBackend([.textDelta("One")]))
        panel.input = "Count to ten"
        panel.enter()
        let conversation = try #require(panel.conversation)
        try await until { conversation.phase == .streaming }

        panel.input = "Faster"
        #expect(panel.enter() == nil)

        #expect(panel.input == "Faster")
        conversation.stop()
    }

    @Test func enterInTheEmptyInputRunsTheMarkedAction() async {
        let backend = ScriptedBackend([.textDelta("Rain falls."), .finished])
        let panel = PanelState(backend: backend, actions: threeAsks)
        panel.openFresh(selection: rain)
        panel.arrowKey(.down)
        panel.arrowKey(.down)

        await panel.enter()?.value

        #expect(panel.conversation?.turns.map(\.message) == ["Summarize"])
    }

    /// Enter in the empty input under an Ask's answer Inserts it, once the Panel is out of the
    /// way so the paste reaches the other app.
    @Test func enterInTheEmptyInputInsertsTheAnswerOnceThePanelHides() async {
        let bridge = FakeTextBridge()
        let panel = PanelState(backend: ScriptedBackend([.textDelta("Thanks, Friday works."), .finished]), textBridge: bridge)
        var insertionsWhenHidden: Int?
        panel.hidePanel = { insertionsWhenHidden = bridge.insertions.count }
        panel.openFresh(app: mail)
        await panel.submit("Draft a reply saying Friday is fine")?.value

        await panel.enter()?.value

        #expect(insertionsWhenHidden == 0)
        #expect(bridge.insertions == [.init(text: "Thanks, Friday works.", app: mail)])
    }

    /// Enter in the empty input under a Rewrite replaces the Selection, once the Panel is out of
    /// the way.
    @Test func enterInTheEmptyInputAcceptsTheRewriteOnceThePanelHides() async {
        let bridge = FakeTextBridge()
        let panel = PanelState(backend: ScriptedBackend([.textDelta("The rain in Spain."), .finished]), textBridge: bridge)
        var replacementsWhenHidden: Int?
        panel.hidePanel = { replacementsWhenHidden = bridge.replacements.count }
        panel.openFresh(selection: rain, app: rain.app)
        await panel.run(.proofread)?.value

        await panel.enter()?.value

        #expect(replacementsWhenHidden == 0)
        #expect(bridge.replacements == [.init(selection: rain, text: "The rain in Spain.")])
    }

    /// On a read-only Selection Enter copies the Rewrite instead, and the Panel stays to say so.
    @Test func onAReadOnlySelectionEnterCopiesTheRewriteAndThePanelStays() async {
        let bridge = FakeTextBridge()
        let panel = PanelState(backend: ScriptedBackend([.textDelta("The rain in Spain."), .finished]), textBridge: bridge)
        var hidden = false
        panel.hidePanel = { hidden = true }
        var readOnly = rain
        readOnly.isEditable = false
        panel.openFresh(selection: readOnly, app: rain.app)
        await panel.run(.proofread)?.value

        await panel.enter()?.value

        #expect(!hidden)
        #expect(bridge.copies == ["The rain in Spain."])
        #expect(panel.conversation?.accepted == .copy)
    }

    @Test func aNumberKeyInTheEmptyInputRunsTheActionListedWithIt() async throws {
        let backend = ScriptedBackend([.textDelta("Rain falls."), .finished])
        let panel = PanelState(backend: backend, actions: threeAsks)
        panel.openFresh(selection: rain)

        #expect(panel.numberKey(2))

        let conversation = try #require(panel.conversation)
        #expect(conversation.turns.map(\.message) == ["Summarize"])
    }

    /// The digit is typed instead.
    @Test func aNumberKeyRunsNothingWithTextTypedOrNoActionListedWithIt() {
        let panel = PanelState(backend: ScriptedBackend(), actions: threeAsks)
        panel.openFresh(selection: rain)

        #expect(!panel.numberKey(4))
        #expect(!panel.numberKey(0))
        panel.input = "Top"
        #expect(!panel.numberKey(1))
        #expect(panel.conversation == nil)
    }

    // MARK: Fixes

    @Test func aFailedAnswerOffersRetryWhichSendsItAgain() async {
        let backend = ScriptedBackend([.failed(.offline)], [.textDelta("Hi"), .finished])
        let panel = PanelState(backend: backend)
        await panel.submit("Say hi")?.value
        #expect(panel.fix == .retry)

        await panel.performFix()?.value

        #expect(panel.conversation?.turns.map(\.answer) == ["Hi"])
        #expect(panel.fix == nil)
    }

    /// The fixes that leave sprig go to the app's Fixes.
    @Test func aFixThatLeavesSprigGoesToTheFixes() async {
        let fixes = FakeFixes()
        let panel = PanelState(backend: ScriptedBackend(), fixes: fixes)
        await panel.open(from: mail, accessibilityTrusted: false)
        #expect(panel.fix == .openAccessibilitySettings)

        panel.performFix()

        #expect(fixes.performed == [.openAccessibilitySettings])
    }

    @Test func aFixSprigCantCarryOutNowIsntOffered() async {
        let fixes = FakeFixes()
        fixes.unavailable = [.openSettings]
        let panel = PanelState(backend: ScriptedBackend([.failed(.planLimit(resetsAt: nil))]), fixes: fixes)
        await panel.submit("Say hi")?.value
        #expect(panel.problem == .planLimit(resetsAt: nil))

        #expect(panel.fix == nil)
        panel.performFix()
        #expect(fixes.performed.isEmpty)
    }

    // MARK: Opening

    /// The Main hotkey reads the Selection and opens fresh about it, offering the Actions.
    @Test func theMainHotkeyOpensFreshOnTheSelectionItReads() async {
        let bridge = FakeTextBridge(selection: rain)
        let panel = PanelState(backend: ScriptedBackend(), textBridge: bridge, actions: threeAsks)

        #expect(await panel.open(from: rain.app, accessibilityTrusted: true))

        #expect(panel.selection == rain)
        #expect(panel.actions == threeAsks.all)
        #expect(panel.problem == nil)
    }

    /// Pressed while a Conversation shows, the Main hotkey opens a fresh Panel on the Selection
    /// now, as an Action hotkey does; the Conversation stays the last one.
    @Test func theMainHotkeyWhileAConversationShowsOpensFreshOnTheSelectionNow() async {
        let bridge = FakeTextBridge()
        let panel = PanelState(backend: ScriptedBackend([.textDelta("Paris."), .finished]), textBridge: bridge)
        await panel.open(from: mail, accessibilityTrusted: true)
        await panel.submit("Capital of France?")?.value
        let conversation = panel.conversation
        bridge.selection = rain

        await panel.open(from: rain.app, accessibilityTrusted: true)

        #expect(panel.conversation == nil)
        #expect(panel.selection == rain)
        #expect(panel.lastConversation === conversation)
    }

    /// Without the Accessibility permission nothing is read or put back: the Panel opens for a
    /// plain Ask, says what's missing, and has nowhere to Insert.
    @Test func withoutAccessibilityTheMainHotkeyOpensForAPlainAskAndSaysWhatsMissing() async {
        let bridge = FakeTextBridge(selection: rain)
        let panel = PanelState(backend: ScriptedBackend([.textDelta("Paris."), .finished]), textBridge: bridge)

        await panel.open(from: rain.app, accessibilityTrusted: false)

        #expect(bridge.reads == 0)
        #expect(panel.selection == nil)
        #expect(panel.problem == .accessibilityMissing)
        await panel.submit("Capital of France?")?.value
        #expect(panel.conversation?.canInsert == false)
    }

    @Test func anActionHotkeyRunsItsActionOnTheSelectionItReads() async throws {
        let backend = ScriptedBackend([.textDelta("Rain falls on Spain."), .finished])
        let panel = PanelState(backend: backend, textBridge: FakeTextBridge(selection: rain))

        await panel.open(from: rain.app, running: Action.explain.id, accessibilityTrusted: true)

        let conversation = try #require(panel.conversation)
        #expect(conversation.selection == rain)
        #expect(conversation.turns.map(\.message) == ["Explain"])
    }

    /// The Accessibility line shows and nothing runs.
    @Test func withoutAccessibilityAnActionHotkeyRunsNothing() async {
        let backend = ScriptedBackend()
        let panel = PanelState(backend: backend, textBridge: FakeTextBridge(selection: rain))

        await panel.open(from: rain.app, running: Action.proofread.id, accessibilityTrusted: false)

        #expect(panel.conversation == nil)
        #expect(panel.problem == .accessibilityMissing)
        #expect(backend.sends.isEmpty)
    }

    /// The menu bar can reopen the last Conversation while an Action is marked.
    @Test func reopeningTheLastConversationLeavesNothingMarked() async {
        let backend = ScriptedBackend([.textDelta("Hi"), .finished])
        let panel = PanelState(backend: backend)
        await panel.submit("Say hi")?.value
        panel.openFresh(selection: rain)
        panel.arrowKey(.down)

        panel.reopenLast()

        #expect(panel.markedAction == nil)
        #expect(!panel.arrowKey(.down))
    }

    @Test func aFreshPanelStartsWithNothingMarked() {
        let panel = PanelState(backend: ScriptedBackend())
        panel.openFresh(selection: rain)
        panel.arrowKey(.down)
        panel.arrowKey(.down)

        panel.openFresh(selection: rain)

        #expect(panel.markedAction == nil)
    }
    // MARK: Rewrites

    /// Enter asks about the Selection on the typed Ask's model; ⌘Enter rewrites it following what
    /// was typed, on the typed Rewrite's.
    @Test func enterAsksAndCommandEnterRewrites() async {
        let backend = ScriptedBackend([.textDelta("Weather."), .finished], [.textDelta("Does rain fall in Spain?"), .finished])
        let panel = PanelState(backend: backend)
        panel.openFresh(selection: rain)
        await panel.submit("What is it about?")?.value
        #expect(panel.conversation?.kind == .ask)

        panel.openFresh(selection: rain)
        await panel.submit("make it a question", kind: .rewrite)?.value

        #expect(panel.conversation?.kind == .rewrite)
        #expect(panel.conversation?.currentVersion == "Does rain fall in Spain?")
        #expect(backend.sends == [
            .init(message: "What is it about?\n\n<selection>\nThe rain in Spain\n</selection>", model: .sonnet),
            .init(
                message: "Rewrite the selection following this instruction: make it a question\n\n<selection>\nThe rain in Spain\n</selection>",
                model: .haiku
            ),
        ])
    }

    /// ⌘Enter only starts a Rewrite as a Conversation's first message; later it's a Follow-up,
    /// which on an Ask asks more.
    @Test func commandEnterWhileAConversationShowsIsAFollowUp() async throws {
        let backend = ScriptedBackend([.textDelta("Weather."), .finished], [.textDelta("Spain."), .finished])
        let panel = PanelState(backend: backend)
        panel.openFresh(selection: rain)
        await panel.submit("What is it about?")?.value
        let conversation = try #require(panel.conversation)

        await panel.submit("Where?", kind: .rewrite)?.value

        #expect(panel.conversation === conversation)
        #expect(conversation.kind == .ask)
        #expect(backend.sends.last == .init(message: "Where?", model: .sonnet))
    }

    /// A Rewrite needs a Selection, so without one ⌘Enter asks.
    @Test func commandEnterWithNothingSelectedAsks() async {
        let backend = ScriptedBackend([.textDelta("Paris."), .finished])
        let panel = PanelState(backend: backend)
        panel.openFresh(selection: nil)

        await panel.submit("Capital of France?", kind: .rewrite)?.value

        #expect(panel.conversation?.kind == .ask)
        #expect(backend.sends == [.init(message: "Capital of France?", model: .sonnet)])
    }

    @Test func aRewriteRunFromThePanelPutsItsVersionBackThroughTheTextBridge() async throws {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("The rain in Spain."), .finished])
        let panel = PanelState(backend: backend, textBridge: bridge)
        panel.openFresh(selection: rain)

        await panel.run(.proofread)?.value
        await panel.conversation?.accept()

        #expect(bridge.replacements == [.init(selection: rain, text: "The rain in Spain.")])
    }

    /// Each Conversation Inserts into the app its Panel opened from, even reopened after the Main
    /// hotkey was pressed in another app.
    @Test func anAskInsertsIntoTheAppItsPanelOpenedFrom() async throws {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Friday works."), .finished])
        let panel = PanelState(backend: backend, textBridge: bridge)
        let mail = SourceApp(processID: 733, name: "Mail")
        panel.openFresh(selection: nil, app: mail)
        await panel.submit("Draft a reply saying Friday is fine")?.value

        panel.openFresh(selection: nil, app: SourceApp(processID: 900, name: "Safari"))
        #expect(panel.reopenLast())
        #expect(await panel.conversation?.insert() == true)

        #expect(bridge.insertions == [.init(text: "Friday works.", app: mail)])
    }

    /// Esc hides the Panel without accepting; neither that nor the next Conversation touches the
    /// document.
    @Test func leavingARewriteWithoutAcceptingLeavesTheDocumentAlone() async {
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("Hey, the rain in Spain!"), .finished], [.textDelta("Weather."), .finished])
        let panel = PanelState(backend: backend, textBridge: bridge)
        panel.openFresh(selection: rain)
        await panel.run(.friendlier)?.value

        panel.openFresh(selection: rain)
        await panel.submit("What is it about?")?.value

        #expect(bridge.replacements.isEmpty)
        #expect(bridge.copies.isEmpty)
    }

    /// A model chosen in Settings while sprig runs applies to the next Conversation.
    @Test func aSettingsOverrideChangesTheModelSentForThatAction() async throws {
        let store = TestDefaults()
        let settings = Settings(defaults: store.defaults)
        let backend = ScriptedBackend([.textDelta("Weather."), .finished], [.textDelta("Rain."), .finished])
        let panel = PanelState(backend: backend, settings: settings)

        settings.setModel(.opus, for: Action.summarize.id)
        panel.openFresh(selection: rain)
        let summarize = try #require(panel.actions.first { $0.id == Action.summarize.id })
        await panel.run(summarize)?.value
        panel.openFresh(selection: rain)
        let explain = try #require(panel.actions.first { $0.id == Action.explain.id })
        await panel.run(explain)?.value

        #expect(backend.sends.map(\.model) == [.opus, .sonnet], "only the Action chosen for changes")
    }

    // MARK: Action hotkeys

    /// An Action hotkey opens the Panel fresh on the Selection with its Action already running,
    /// on the model chosen for it in Settings; its Rewrite is then accepted as usual.
    @Test func anActionHotkeyRunsItsActionOnTheSelectionOnTheChosenModel() async throws {
        let store = TestDefaults()
        let settings = Settings(defaults: store.defaults)
        let bridge = FakeTextBridge()
        let backend = ScriptedBackend([.textDelta("The rain in Spain."), .finished])
        let panel = PanelState(backend: backend, textBridge: bridge, settings: settings)
        settings.setModel(.opus, for: Action.proofread.id)

        panel.openFresh(selection: rain, app: rain.app)
        await panel.run(Action.proofread.id)?.value

        let conversation = try #require(panel.conversation)
        #expect(conversation.turns == [Conversation.Turn(message: "Proofread", answer: "The rain in Spain.")])
        #expect(backend.sends == [.init(
            message: "Rewrite the selection fixing only spelling, grammar and punctuation. Keep the wording, tone and formatting otherwise unchanged.\n\n<selection>\nThe rain in Spain\n</selection>",
            model: .opus
        )])
        #expect(await conversation.accept() == .replace)
        #expect(bridge.replacements == [.init(selection: rain, text: "The rain in Spain.")])
    }

    @Test func anActionHotkeyWithNothingSelectedShowsTheProblem() async throws {
        let backend = ScriptedBackend([.textDelta("Unexpected."), .finished])
        let panel = PanelState(backend: backend)

        panel.openFresh(selection: nil, app: mail)
        await panel.run(Action.explain.id)?.value

        #expect(panel.conversation?.turns == [Conversation.Turn(message: "Explain", answer: "")])
        #expect(panel.problem == .nothingSelected)
        #expect(panel.problem?.fix == nil)
        #expect(backend.sends.isEmpty)
    }

    /// The Action never started, so what's typed next isn't a Follow-up to it: it's a plain Ask,
    /// about nothing and Inserted where the hotkey was pressed, even after the Panel opened fresh
    /// elsewhere and ↑ brought the failed Action back.
    @Test func aQuestionTypedAfterNothingWasSelectedIsAPlainAsk() async throws {
        let backend = ScriptedBackend([.textDelta("Paris."), .finished])
        let panel = PanelState(backend: backend)
        panel.openFresh(selection: nil, app: mail)
        await panel.run(Action.proofread.id)?.value
        panel.openFresh(selection: rain, app: rain.app)
        #expect(panel.reopenLast())

        await panel.submit("Capital of France?", kind: .rewrite)?.value

        let conversation = try #require(panel.conversation)
        #expect(conversation.turns == [Conversation.Turn(message: "Capital of France?", answer: "Paris.")])
        #expect(conversation.kind == .ask)
        #expect(conversation.selection == nil)
        #expect(conversation.sourceApp == mail)
        #expect(panel.problem == nil)
        #expect(backend.sends == [.init(message: "Capital of France?", model: .sonnet)])
    }

    @Test func aTypedAskRunsOnTheModelChosenInSettings() async {
        let store = TestDefaults()
        let settings = Settings(defaults: store.defaults)
        let backend = ScriptedBackend([.textDelta("Hi"), .finished])
        let panel = PanelState(backend: backend, settings: settings)

        settings.typedAskModel = .haiku
        await panel.submit("Say hi")?.value

        #expect(backend.sends == [.init(message: "Say hi", model: .haiku)])
    }

    @Test func aTypedRewriteRunsOnTheModelChosenInSettings() async {
        let store = TestDefaults()
        let settings = Settings(defaults: store.defaults)
        let backend = ScriptedBackend([.textDelta("Does rain fall in Spain?"), .finished])
        let panel = PanelState(backend: backend, settings: settings)

        settings.typedRewriteModel = .opus
        panel.openFresh(selection: rain)
        await panel.submit("make it a question", kind: .rewrite)?.value

        #expect(backend.sends.map(\.model) == [.opus])
    }
}

/// The built-in Asks alone, for tests about moving through a list.
private let threeAsks = Actions(all: [.explain, .summarize, .keyPoints], typedAskModel: .sonnet, typedRewriteModel: .haiku)

/// A line selected in Notes.
private let rain = Selection(
    text: "The rain in Spain",
    isEditable: true,
    bounds: CGRect(x: 100, y: 200, width: 120, height: 17),
    app: SourceApp(processID: 501, name: "Notes")
)

/// The app the Panel opened from with nothing selected.
private let mail = SourceApp(processID: 733, name: "Mail")
