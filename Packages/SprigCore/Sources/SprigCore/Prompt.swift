/// What sprig tells Claude.
public enum Prompt {
    /// The one system prompt for every Backend. The Plan fixes it when its process launches,
    /// before sprig knows which Action will run, so Action instructions travel in the messages.
    public static let system = "You are sprig, a writing and question assistant built into macOS. Be direct and concise. Answer in the language of the user's text unless asked otherwise. When an instruction says to rewrite text, reply with only the rewritten text: no preamble, no quotes, no explanation, and keep the original's line breaks, list markers and formatting conventions. Otherwise answer in Markdown and keep it short unless asked for depth."

    /// The instruction for a Rewrite the user typed (⌘Enter); it goes in the first message like
    /// any Action's.
    static func rewrite(following typed: String) -> String {
        "Rewrite the selection following this instruction: \(typed)"
    }

    /// A Conversation's first message: the instruction or typed question, then the Selection
    /// between delimiters. With no Selection, the question goes as is.
    static func firstMessage(_ instruction: String, selection: Selection?) -> String {
        guard let selection else { return instruction }
        return "\(instruction)\n\n<selection>\n\(selection.text)\n</selection>"
    }
}
