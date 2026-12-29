/// A Claude model sprig can use. The same identifiers work on the Plan (`claude --model`) and
/// with an API key.
public enum Model: String, Sendable, CaseIterable {
    case haiku = "claude-haiku-5-5"
    case sonnet = "claude-sonnet-5-5"
    case opus = "claude-opus-5-5"

    public var id: String { rawValue }

    /// Its family's name, as Settings shows it, and, in lowercase, keeps it: a choice then carries
    /// over when a family's model ID moves on to a newer version.
    public var family: String {
        switch self {
        case .haiku: "Haiku"
        case .sonnet: "Sonnet"
        case .opus: "Opus"
        }
    }
}
