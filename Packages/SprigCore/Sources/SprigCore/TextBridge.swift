/// How sprig reads the Selection from other apps and puts text back. The real one, in the app,
/// reads through Accessibility, falls back to copying, and puts text back by pasting (ADR-0002);
/// tests use a fake.
@MainActor
public protocol TextBridge {
    /// The Selection in the frontmost app, or nil when nothing is selected or it can't be read.
    /// Read it before the Panel takes keyboard focus.
    func readSelection() async -> Selection?
    /// Replaces `selection` with `text` in the app it came from.
    func replaceSelection(_ selection: Selection, with text: String) async
    /// Puts `text` at the caret in `app`.
    func insert(_ text: String, in app: SourceApp) async
    /// Puts `text` just after `selection`, in the app it came from: the selection collapses to
    /// its end first, so it stays.
    func insert(_ text: String, after selection: Selection) async
    /// Puts `text` on the clipboard, to stay there.
    func copy(_ text: String)
}
