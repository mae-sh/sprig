import SprigCore

/// A TextBridge that supplies a set Selection (or none) and records what sprig puts back.
/// Whether the Selection is editable or read-only is the Selection's own `isEditable`.
@MainActor
final class FakeTextBridge: TextBridge {
    struct Replacement: Equatable {
        var selection: Selection
        var text: String
    }

    struct Insertion: Equatable {
        var text: String
        var app: SourceApp
        /// The Selection the text went after, collapsed to its end; nil when it went at the caret.
        var after: Selection?

        init(text: String, app: SourceApp, after: Selection? = nil) {
            self.text = text
            self.app = app
            self.after = after
        }
    }

    var selection: Selection?
    /// How many times sprig read the Selection.
    private(set) var reads = 0
    private(set) var replacements: [Replacement] = []
    private(set) var insertions: [Insertion] = []
    private(set) var copies: [String] = []

    init(selection: Selection? = nil) {
        self.selection = selection
    }

    func readSelection() async -> Selection? {
        reads += 1
        return selection
    }

    func replaceSelection(_ selection: Selection, with text: String) async {
        replacements.append(Replacement(selection: selection, text: text))
    }

    func insert(_ text: String, in app: SourceApp) async {
        insertions.append(Insertion(text: text, app: app))
    }

    func insert(_ text: String, after selection: Selection) async {
        insertions.append(Insertion(text: text, app: selection.app, after: selection))
    }

    func copy(_ text: String) {
        copies.append(text)
    }
}
