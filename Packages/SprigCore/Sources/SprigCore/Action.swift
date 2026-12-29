/// A named request sprig can run on the Selection: an Ask, whose answer is read in the Panel, or
/// a Rewrite, whose result replaces the Selection. Built-in Actions ship with sprig; custom
/// Actions, the user's own, will take the same shape.
public struct Action: Identifiable, Equatable, Sendable {
    /// What an Action's result is for.
    public enum Kind: Equatable, Sendable {
        /// The answer is read in the Panel.
        case ask
        /// The result replaces the Selection once the user accepts it.
        case rewrite
    }

    /// Stays the same when the Action is renamed, so settings and hotkeys can be kept by it.
    public struct ID: Hashable, Sendable, ExpressibleByStringLiteral {
        public let rawValue: String

        public init(_ rawValue: String) {
            self.rawValue = rawValue
        }

        public init(stringLiteral rawValue: String) {
            self.rawValue = rawValue
        }
    }

    public let id: ID
    /// What the Panel lists it as, and shows as the message when it runs.
    public var name: String
    public var kind: Kind
    /// What Claude is asked to do with the Selection; it goes in the first message.
    public var instruction: String
    /// The model it runs on.
    public var model: Model

    public init(id: ID, name: String, kind: Kind, instruction: String, model: Model) {
        self.id = id
        self.name = name
        self.kind = kind
        self.instruction = instruction
        self.model = model
    }
}

/// The catalogue of Actions the Panel offers on a Selection, in the order it lists them, and the
/// models typed requests run on.
public struct Actions: Equatable, Sendable {
    public var all: [Action]
    /// The model an Ask typed into the input runs on.
    public var typedAskModel: Model
    /// The model a Rewrite typed into the input (⌘Enter) runs on.
    public var typedRewriteModel: Model

    public init(all: [Action], typedAskModel: Model, typedRewriteModel: Model) {
        self.all = all
        self.typedAskModel = typedAskModel
        self.typedRewriteModel = typedRewriteModel
    }

    /// The Actions that ship with sprig, on their default models: the Rewrites, then the Asks.
    public static let builtIn = Actions(
        all: [.proofread, .shorter, .moreFormal, .friendlier, .explain, .summarize, .keyPoints],
        typedAskModel: .sonnet,
        typedRewriteModel: .haiku
    )
}

extension Action {
    public static let proofread = Action(
        id: "proofread",
        name: "Proofread",
        kind: .rewrite,
        instruction: "Rewrite the selection fixing only spelling, grammar and punctuation. Keep the wording, tone and formatting otherwise unchanged.",
        model: .haiku
    )

    public static let shorter = Action(
        id: "shorter",
        name: "Shorter",
        kind: .rewrite,
        instruction: "Rewrite the selection to be noticeably shorter while keeping its meaning and tone.",
        model: .haiku
    )

    public static let moreFormal = Action(
        id: "moreFormal",
        name: "More formal",
        kind: .rewrite,
        instruction: "Rewrite the selection in a more formal, professional tone, keeping its meaning.",
        model: .haiku
    )

    public static let friendlier = Action(
        id: "friendlier",
        name: "Friendlier",
        kind: .rewrite,
        instruction: "Rewrite the selection in a warmer, friendlier, more casual tone, keeping its meaning.",
        model: .haiku
    )

    public static let explain = Action(
        id: "explain",
        name: "Explain",
        kind: .ask,
        instruction: "Explain the selection in plain terms.",
        model: .sonnet
    )

    public static let summarize = Action(
        id: "summarize",
        name: "Summarize",
        kind: .ask,
        instruction: "Summarize the selection in a few sentences.",
        model: .sonnet
    )

    public static let keyPoints = Action(
        id: "keyPoints",
        name: "Key points",
        kind: .ask,
        instruction: "List the key points of the selection as short bullets.",
        model: .sonnet
    )
}
