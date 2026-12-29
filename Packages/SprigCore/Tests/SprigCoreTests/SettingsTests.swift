import Testing
import SprigCore

@MainActor
@Suite struct SettingsTests {
    @Test func untouchedSettingsOfferTheBuiltInActionsOnTheirDefaultModels() {
        let store = TestDefaults()

        let settings = Settings(defaults: store.defaults)

        #expect(settings.actions == .builtIn)
    }

    @Test func aModelChosenForAnActionIsKeptForTheNextLaunch() throws {
        let store = TestDefaults()
        Settings(defaults: store.defaults).setModel(.opus, for: Action.summarize.id)

        let settings = Settings(defaults: store.defaults)

        let summarize = try #require(settings.actions.all.first { $0.id == "summarize" })
        #expect(summarize.model == .opus)
        #expect(
            settings.actions.all.filter { $0.id != "summarize" } == Actions.builtIn.all.filter { $0.id != "summarize" },
            "the other Actions keep their models"
        )
        #expect(settings.actions.all.map(\.id) == Actions.builtIn.all.map(\.id), "in the same order")
    }

    @Test func theModelForTypedAsksIsKeptForTheNextLaunch() {
        let store = TestDefaults()
        Settings(defaults: store.defaults).typedAskModel = .haiku

        let settings = Settings(defaults: store.defaults)

        #expect(settings.typedAskModel == .haiku)
        #expect(settings.actions.typedAskModel == .haiku)
        #expect(settings.actions.all == Actions.builtIn.all)
    }

    @Test func theModelForTypedRewritesIsKeptForTheNextLaunch() {
        let store = TestDefaults()
        Settings(defaults: store.defaults).typedRewriteModel = .sonnet

        let settings = Settings(defaults: store.defaults)

        #expect(settings.typedRewriteModel == .sonnet)
        #expect(settings.actions.typedRewriteModel == .sonnet)
        #expect(settings.actions.typedAskModel == Actions.builtIn.typedAskModel)
    }
}

@MainActor
@Suite struct BackendSettingTests {
    @Test func thePlanIsTheBackendUntilAnotherIsChosen() {
        let store = TestDefaults()

        #expect(Settings(defaults: store.defaults).backend == .plan)
    }

    @Test func theBackendChosenIsKeptForTheNextLaunch() {
        let store = TestDefaults()
        Settings(defaults: store.defaults).backend = .apiKey

        #expect(Settings(defaults: store.defaults).backend == .apiKey)
    }
}

@MainActor
@Suite struct SearchSettingTests {
    @Test func searchesWithGoogleAndKeepsClipsUntilChangedAndRemembersTheChange() {
        let store = TestDefaults()
        let settings = Settings(defaults: store.defaults)
        #expect(settings.searchEngine == .google)
        #expect(settings.keepsClips)

        settings.searchEngine = .kagi
        settings.keepsClips = false

        let next = Settings(defaults: store.defaults)
        #expect(next.searchEngine == .kagi)
        #expect(!next.keepsClips)
    }
}
