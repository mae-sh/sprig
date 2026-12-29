import Foundation
import Observation

/// The user's choices: the Backend, the model each Action runs on, the models typed requests run
/// on, the web search engine, and whether there's a Clipboard history. Kept in user defaults; a
/// changed model or Backend applies to the next Conversation. The API key itself is kept in the
/// Keychain, never here.
@MainActor
@Observable
public final class Settings {
    /// The route requests take to Claude. `ChosenBackend.choose(_:)` changes it and starts or
    /// stops the Plan's warm process to suit.
    public var backend: BackendChoice {
        didSet { defaults.set(backend.rawValue, forKey: Key.backend) }
    }

    /// The model an Ask typed into the input runs on.
    public var typedAskModel: Model {
        didSet { defaults.set(typedAskModel.stored, forKey: Key.typedAskModel) }
    }

    /// The model a Rewrite typed into the input (⌘Enter) runs on.
    public var typedRewriteModel: Model {
        didSet { defaults.set(typedRewriteModel.stored, forKey: Key.typedRewriteModel) }
    }

    /// The engine Search looks things up on the web with.
    public var searchEngine: SearchEngine {
        didSet { defaults.set(searchEngine.rawValue, forKey: Key.searchEngine) }
    }

    /// Whether sprig keeps a Clipboard history. Only this choice is saved, never a Clip.
    public var keepsClips: Bool {
        didSet { defaults.set(keepsClips, forKey: Key.keepsClips) }
    }

    /// The models chosen for Actions, by Action. An Action without one runs on its default.
    private var actionModels: [Action.ID: Model]

    private let builtIn: Actions
    private let defaults: UserDefaults

    private enum Key {
        static let backend = "backend"
        static let actionModels = "actionModels"
        static let typedAskModel = "typedAskModel"
        static let typedRewriteModel = "typedRewriteModel"
        static let searchEngine = "searchEngine"
        static let keepsClips = "keepsClips"
    }

    /// - Parameters:
    ///   - defaults: where the choices are kept.
    ///   - builtIn: the Actions and typed models sprig ships with, used where nothing was chosen.
    public init(defaults: UserDefaults = .standard, builtIn: Actions = .builtIn) {
        self.defaults = defaults
        self.builtIn = builtIn
        backend = defaults.string(forKey: Key.backend).flatMap(BackendChoice.init(rawValue:)) ?? .plan
        // A model sprig doesn't know, say from a later version, is left out: the default applies.
        typedAskModel = defaults.string(forKey: Key.typedAskModel).flatMap(Model.init(stored:)) ?? builtIn.typedAskModel
        typedRewriteModel = defaults.string(forKey: Key.typedRewriteModel).flatMap(Model.init(stored:)) ?? builtIn.typedRewriteModel
        searchEngine = defaults.string(forKey: Key.searchEngine).flatMap(SearchEngine.init(rawValue:)) ?? .google
        keepsClips = defaults.object(forKey: Key.keepsClips) as? Bool ?? true
        let stored = defaults.dictionary(forKey: Key.actionModels) as? [String: String] ?? [:]
        actionModels = Dictionary(uniqueKeysWithValues: stored.compactMap { id, model in
            Model(stored: model).map { (Action.ID(id), $0) }
        })
    }

    /// The Actions the Panel offers, each on its chosen model, and the typed requests' models.
    public var actions: Actions {
        var actions = builtIn
        actions.typedAskModel = typedAskModel
        actions.typedRewriteModel = typedRewriteModel
        for index in actions.all.indices {
            if let model = actionModels[actions.all[index].id] { actions.all[index].model = model }
        }
        return actions
    }

    /// Runs the Action `id` on `model` from now on.
    public func setModel(_ model: Model, for id: Action.ID) {
        actionModels[id] = model
        let stored = Dictionary(uniqueKeysWithValues: actionModels.map { ($0.key.rawValue, $0.value.stored) })
        defaults.set(stored, forKey: Key.actionModels)
    }
}

/// Which Backend requests take: the Plan, the default, or the API key.
public enum BackendChoice: String, Sendable, CaseIterable {
    case plan
    case apiKey
}

extension Model {
    /// How Settings keeps it: by family.
    fileprivate var stored: String {
        family.lowercased()
    }

    fileprivate init?(stored: String) {
        guard let model = Model.allCases.first(where: { $0.stored == stored }) else { return nil }
        self = model
    }
}
