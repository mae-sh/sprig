import Foundation
import Testing
import SprigCore

private let claude = ClaudeLocation(executable: URL(fileURLWithPath: "/Users/user/.local/bin/claude"), searchPath: nil)
private let folder = URL(fileURLWithPath: "/Users/user/Library/Application Support/sprig/Plan", isDirectory: true)

private func collect(_ stream: AsyncStream<BackendEvent>) async -> [BackendEvent] {
    var events: [BackendEvent] = []
    for await event in stream { events.append(event) }
    return events
}

private let success = #"{"type":"result","subtype":"success","is_error":false,"stop_reason":"end_turn","result":"ok"}"#

/// sprig with both Backends, the Plan's processes and the network faked, and an API key saved.
@MainActor
private struct Rig {
    let store = TestDefaults()
    let settings: Settings
    let launcher = FakeLauncher { $0.reply([success]) }
    let keys = MemoryKeyStore("sk-ant-api03-saved")
    let transport: FakeTransport
    let plan: PlanBackend
    let backend: ChosenBackend

    init(choosing choice: BackendChoice = .plan) throws {
        settings = Settings(defaults: store.defaults)
        settings.backend = choice
        transport = FakeTransport(try Fixture.apiExchanges("plain-ask") + Fixture.apiExchanges("plain-ask"))
        plan = PlanBackend(launcher: launcher, environment: ["ANTHROPIC_API_KEY": "sk-ant-api03-elsewhere"], workingDirectory: folder, locateClaude: { claude })
        backend = ChosenBackend(settings: settings, plan: plan, apiKey: APIKeyBackend(keys: keys, transport: transport))
    }

    /// The processes that were sent a message.
    var processesAsked: [FakeProcess] {
        launcher.launched.filter { $0.writtenObjects.contains { $0["type"] as? String == "user" } }
    }

    /// How many messages went to the Plan, over all its processes.
    var messagesSent: Int {
        launcher.launched.flatMap(\.writtenObjects).filter { $0["type"] as? String == "user" }.count
    }
}

@MainActor
@Suite struct ChosenBackendTests {
    /// Even with a key saved in sprig and another in the environment, the Plan never bills one.
    @Test func withThePlanChosenAnAskGoesToThePlanAndTheKeyIsNeverUsed() async throws {
        let rig = try Rig(choosing: .plan)
        await rig.backend.start()

        let session = await rig.backend.openSession()
        #expect(await collect(session.send("Say hi", model: .haiku)) == [.finished])

        #expect(rig.processesAsked.count == 1)
        #expect(rig.keys.reads == 0)
        #expect(rig.transport.requests.isEmpty)
        #expect(rig.processesAsked.allSatisfy { $0.configuration.environment["ANTHROPIC_API_KEY"] == nil })
    }

    @Test func withTheAPIKeyChosenNoProcessRunsAndAsksGoToTheAPI() async throws {
        let rig = try Rig(choosing: .apiKey)
        await rig.backend.start()

        let session = await rig.backend.openSession()
        let events = await collect(session.send("Name three primary colours as a Markdown list.", model: .haiku))

        #expect(events.last == .finished)
        #expect(rig.launcher.launched.isEmpty)
        #expect(rig.transport.requests.count == 1)
    }

    @Test func switchingToTheAPIKeyStopsTheWarmProcess() async throws {
        let rig = try Rig(choosing: .plan)
        await rig.backend.start()
        let warm = try #require(rig.launcher.launched.first)

        await rig.backend.choose(.apiKey)
        _ = await collect(await rig.backend.openSession().send("Name three primary colours as a Markdown list.", model: .haiku))

        #expect(rig.settings.backend == .apiKey)
        #expect(warm.isTerminated)
        #expect(rig.launcher.launched.count == 1, "no other process started")
        #expect(rig.processesAsked.isEmpty)
        #expect(rig.transport.requests.count == 1)
    }

    @Test func switchingBackToThePlanWarmsAProcessAgain() async throws {
        let rig = try Rig(choosing: .apiKey)
        await rig.backend.start()

        await rig.backend.choose(.plan)
        let session = await rig.backend.openSession()
        _ = await collect(session.send("Say hi", model: .sonnet))

        #expect(rig.settings.backend == .plan)
        #expect(rig.processesAsked.count == 1)
        #expect(rig.processesAsked.first === rig.launcher.launched.first, "the warm process answered")
        #expect(rig.transport.requests.isEmpty)
    }

    /// The setup window replaces the warm process when Claude Code turns logged in; with the API
    /// key chosen there's none to replace.
    @Test func loggingInToClaudeCodeWhileTheAPIKeyIsChosenStartsNoProcess() async throws {
        let rig = try Rig(choosing: .plan)
        await rig.backend.start()
        await rig.backend.choose(.apiKey)

        await rig.plan.replaceWarmProcess()

        #expect(rig.launcher.launched.count == 1)
    }

    /// A Conversation started on the API key can't run up the key once the Plan is chosen. Its
    /// context can't move to the Plan, so the next request starts afresh there.
    @Test func aConversationOnTheAPIKeyStopsUsingItOnceThePlanIsChosen() async throws {
        let rig = try Rig(choosing: .apiKey)
        let session = await rig.backend.openSession()
        _ = await collect(session.send("Name three primary colours as a Markdown list.", model: .haiku))

        await rig.backend.choose(.plan)
        let events = await collect(session.send("Shorter", model: .haiku))

        #expect(events == [.failed(.backendChanged(to: .plan))])
        #expect(rig.transport.requests.count == 1)
    }

    /// No Claude Code process runs on the API key, the last Conversation's included. Its
    /// Follow-ups can't reach the Plan any more, and say why.
    @Test func switchingToTheAPIKeyEndsTheLastConversationsProcessToo() async throws {
        let rig = try Rig(choosing: .plan)
        await rig.backend.start()
        let session = await rig.backend.openSession()
        _ = await collect(session.send("Say hi", model: .haiku))

        await rig.backend.choose(.apiKey)
        let events = await collect(session.send("Shorter", model: .haiku))

        #expect(events == [.failed(.backendChanged(to: .apiKey))])
        #expect(rig.launcher.launched.allSatisfy { $0.isTerminated }, "no Claude Code process runs")
        #expect(rig.messagesSent == 1, "the Follow-up never reached the Plan")
        #expect(rig.transport.requests.isEmpty)
    }
}
