import Foundation
import SwiftUI

/// Markdown rendered block by block: headings, paragraphs, lists, code blocks, quotes and rules.
/// `Text` draws the inline styles (bold, italics, inline code, links) itself. Re-parsed whole on
/// each change, which is cheap at an answer's length and copes with half-arrived Markdown.
struct MarkdownView: View {
    let source: String
    /// Copies a code block's text.
    let copy: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownBlock.parse(source).enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, copy: copy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MarkdownBlock {
    enum Kind: Equatable {
        case paragraph
        case heading(level: Int)
        /// `depth` is 1 for a top-level list.
        case listItem(marker: String, depth: Int)
        case code
        case quote
        case rule
    }

    var kind: Kind
    var content: AttributedString

    static func parse(_ source: String) -> [MarkdownBlock] {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let document = try? AttributedString(markdown: source, options: options) else {
            return [MarkdownBlock(kind: .paragraph, content: AttributedString(source))]
        }
        // Neighbouring runs with the same block intent are one block.
        return document.runs[\.presentationIntent].map { intent, range in
            var content = AttributedString(document[range])
            let kind = intent.map(kind(of:)) ?? .paragraph
            if kind == .code, content.characters.last == "\n" {
                content.characters.removeLast()
            }
            return MarkdownBlock(kind: kind, content: content)
        }
    }

    /// The block's kind from its intent's components, innermost first.
    private static func kind(of intent: PresentationIntent) -> Kind {
        let kinds = intent.components.map(\.kind)
        if kinds.contains(where: { if case .codeBlock = $0 { true } else { false } }) { return .code }
        if let index = kinds.firstIndex(where: { if case .listItem = $0 { true } else { false } }),
           case .listItem(let ordinal) = kinds[index] {
            let depth = kinds.filter { $0 == .orderedList || $0 == .unorderedList }.count
            let ordered = kinds.dropFirst(index + 1).first == .orderedList
            return .listItem(marker: ordered ? "\(ordinal)." : "•", depth: max(depth, 1))
        }
        if kinds.contains(.blockQuote) { return .quote }
        for kind in kinds {
            if case .header(let level) = kind { return .heading(level: level) }
            if kind == .thematicBreak { return .rule }
        }
        return .paragraph
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock
    let copy: (String) -> Void

    var body: some View {
        switch block.kind {
        case .paragraph:
            Text(block.content)
        case .heading(let level):
            Text(block.content)
                .font(level == 1 ? .title2 : level == 2 ? .title3 : .headline)
                .bold()
                .padding(.top, 4)
        case .listItem(let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).monospacedDigit().foregroundStyle(.secondary)
                Text(block.content)
            }
            .padding(.leading, CGFloat(depth - 1) * 18)
        case .code:
            ScrollView(.horizontal) {
                Text(block.content)
                    .font(.system(.body, design: .monospaced))
                    .fixedSize()
                    .padding(10)
            }
            .scrollIndicators(.never)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                CopyButton(help: "Copy the code") { copy(String(block.content.characters)) }
                    .labelStyle(.iconOnly)
                    .padding(6)
                    .background(.regularMaterial, in: .rect(cornerRadius: 6))
                    .padding(4)
            }
        case .quote:
            Text(block.content)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Capsule().fill(.tertiary).frame(width: 3)
                }
        case .rule:
            Divider()
        }
    }
}
