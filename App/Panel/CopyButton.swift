import SwiftUI

/// Copies, through the Conversation, and shows a tick for a moment after.
struct CopyButton: View {
    let help: String
    let copy: () -> Void

    @State private var copied = false

    init(help: String, copy: @escaping () -> Void) {
        self.help = help
        self.copy = copy
    }

    var body: some View {
        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
            copy()
            copied = true
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(.secondary)
        .help(help)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
