import Foundation
import Testing
import SprigCore

@MainActor
@Suite struct ClipTests {
    private final class FakePaster: ClipPaster {
        var copied: [Clip] = []
        var pasted: [(clip: Clip, app: SourceApp)] = []

        func copy(_ clip: Clip) { copied.append(clip) }
        func paste(_ clip: Clip, in app: SourceApp) async { pasted.append((clip, app)) }
    }

    private let history = ClipHistory()
    private let paster = FakePaster()
    private let list: ClipListState
    private let mail = SourceApp(processID: 7, name: "Mail")

    init() {
        list = ClipListState(history: history, paster: paster)
    }

    private func text(_ text: String, app: String? = nil) -> Clip {
        Clip(content: .text(text), appName: app)
    }

    // MARK: The history

    @Test func theNewestClipComesFirst() {
        history.add(text("one"))
        history.add(text("two"))
        #expect(history.clips.map(\.title) == ["two", "one"])
    }

    @Test func copyingTheSameThingAgainMovesItUp() {
        for word in ["one", "two", "one"] { history.add(text(word)) }
        #expect(history.clips.map(\.title) == ["one", "two"])
    }

    /// A large picture is ready after the text that was copied later.
    @Test func aClipThatArrivesLateGoesWhereItWasCopied() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        history.add(Clip(content: .text("first"), copiedAt: start))
        history.add(Clip(content: .text("third"), copiedAt: start + 2))
        history.add(Clip(content: .image(Data([1]), width: 1, height: 1), copiedAt: start + 1))
        #expect(history.clips.map(\.title) == ["third", "Image, 1 × 1", "first"])
    }

    @Test func blankTextIsNotKept() {
        history.add(text(" \n"))
        #expect(history.clips.isEmpty)
    }

    @Test func onlyTheLast200AreKept() {
        for number in 1...205 { history.add(text("\(number)")) }
        #expect(history.clips.count == 200)
        #expect(history.clips.last?.title == "6")
    }

    @Test func theOldestPicturesGoBeforeTheyTakeTooMuchMemory() {
        for shade in 0..<6 {
            history.add(Clip(content: .image(Data(repeating: UInt8(shade), count: 20_000_000), width: 10, height: shade)))
        }
        #expect(history.clips.map(\.title) == ["Image, 10 × 5", "Image, 10 × 4", "Image, 10 × 3", "Image, 10 × 2", "Image, 10 × 1"])
        history.add(Clip(content: .image(Data(count: 30_000_000), width: 1, height: 1)))
        #expect(history.clips.count == 5, "one that big isn't kept")
    }

    @Test func aClipsTitleIsOneLine() {
        #expect(text("  first\n\tsecond  line ").title == "first second line")
        let files = ["/a/x.txt", "/a/y.txt"].map { URL(filePath: $0) }
        #expect(Clip(content: .files([files[0]])).title == "x.txt")
        #expect(Clip(content: .files(files)).title == "2 files: x.txt, y.txt")
    }

    // MARK: The list

    @Test func typingFindsClipsByTheirTextOrApp() {
        history.add(text("Meeting at 3", app: "Mail"))
        history.add(text("git push", app: "Terminal"))
        list.openFresh(from: mail, accessibilityTrusted: true)
        #expect(list.clips.count == 2)

        list.input = "MEET 3"
        #expect(list.clips.map(\.title) == ["Meeting at 3"])
        list.input = "terminal"
        #expect(list.marked?.title == "git push")
        list.input = "nothing like it"
        #expect(list.marked == nil)
        #expect(!list.isEmpty)
    }

    @Test func enterPastesTheMarkedClipIntoTheAppThePanelOpenedFrom() async throws {
        var hidden = false
        list.hidePanel = { hidden = true }
        for word in ["one", "two", "three"] { history.add(text(word)) }
        list.openFresh(from: mail, accessibilityTrusted: true)
        list.arrowKey(.down)

        list.enter()

        try await until { !paster.pasted.isEmpty }
        #expect(paster.pasted.map(\.clip.title) == ["two"])
        #expect(paster.pasted.first?.app == mail)
        #expect(hidden)
        #expect(history.clips.map(\.title) == ["two", "three", "one"], "used again, it's on top")
    }

    @Test func enterCopiesWithoutTheAccessibilityPermissionOrAnApp() {
        history.add(text("one"))
        list.openFresh(from: mail, accessibilityTrusted: false)
        #expect(!list.canPaste)
        list.enter()
        list.openFresh(from: nil, accessibilityTrusted: true)
        list.enter()
        #expect(paster.copied.map(\.title) == ["one", "one"])
        #expect(paster.pasted.isEmpty)
    }

    @Test func commandEnterCopies() {
        history.add(text("one"))
        list.openFresh(from: mail, accessibilityTrusted: true)
        list.copyMarked()
        #expect(paster.copied.map(\.title) == ["one"])
    }

    /// A Clip copied while the list shows goes on top, and the mark stays on its Clip.
    @Test func theMarkStaysOnItsClipWhenAnotherArrives() {
        for word in ["one", "two"] { history.add(text(word)) }
        list.openFresh(from: mail, accessibilityTrusted: true)
        list.arrowKey(.down)
        history.add(text("three"))
        #expect(list.marked?.title == "one")
    }

    @Test func openingAgainStartsAtTheTop() {
        for word in ["one", "two"] { history.add(text(word)) }
        list.openFresh(from: mail, accessibilityTrusted: true)
        list.input = "one"
        list.openFresh(from: mail, accessibilityTrusted: true)
        #expect(list.input.isEmpty)
        #expect(list.marked?.title == "two")
    }
}
