import Foundation
import Testing
import SprigCore

/// A Backend under the shared contract, answering from recorded fixtures: the Plan replays the
/// CLI's stream-json (NAME.jsonl) through a fake process, the API key replays the Messages API's
/// responses (NAME.http) through a fake network. A shared scenario has the same NAME for both.
enum ContractBackend: String, CaseIterable, CustomTestStringConvertible {
    case plan
    case apiKey

    var testDescription: String { rawValue }

    /// A session whose answers are the fixtures' turns, in order: one turn per message sent.
    func session(replaying fixtures: [String]) async throws -> any BackendSession {
        switch self {
        case .plan:
            let turns = try fixtures.flatMap(Fixture.planTurns)
            // The capture tool launches on the first message's model, Haiku.
            let launcher = FakeLauncher { process in turns.forEach(process.reply) }
            let backend = PlanBackend(launcher: launcher, model: .haiku, environment: [:], workingDirectory: contractFolder, locateClaude: { contractClaude })
            return await backend.openSession()
        case .apiKey:
            let transport = FakeTransport(try fixtures.flatMap(Fixture.apiExchanges))
            return await APIKeyBackend(keys: MemoryKeyStore("sk-ant-api03-test"), transport: transport, now: { contractNow }).openSession()
        }
    }
}

private let contractClaude = ClaudeLocation(executable: URL(fileURLWithPath: "/Users/user/.local/bin/claude"), searchPath: nil)
private let contractFolder = URL(fileURLWithPath: "/Users/user/Library/Application Support/sprig/Plan", isDirectory: true)
/// When the API's answers arrive, for the times they name.
let contractNow = Date(timeIntervalSince1970: 1_796_640_000)

private func collect(_ stream: AsyncStream<BackendEvent>) async -> [BackendEvent] {
    var events: [BackendEvent] = []
    for await event in stream { events.append(event) }
    return events
}

private func text(of events: [BackendEvent]) -> [String] {
    events.compactMap { if case .textDelta(let text) = $0 { text } else { nil } }
}

/// What both Backends promise a Conversation, checked against what the real CLI and the real API
/// send. Fixtures built by hand say so inside.
@Suite struct BackendContractTests {
    @Test(arguments: ContractBackend.allCases)
    func aRecordedAnswerStreamsAsTextThenFinishes(_ backend: ContractBackend) async throws {
        let session = try await backend.session(replaying: ["plain-ask"])

        let events = await collect(session.send("Name three primary colours as a Markdown list.", model: .haiku))

        #expect(text(of: events).count > 1, "the answer arrives in pieces")
        #expect(text(of: events).joined() == "- Red\n- Yellow\n- Blue")
        #expect(events.last == .finished)
    }

    /// The second answer only knows the word because the first message is still in the
    /// session's context.
    @Test(arguments: ContractBackend.allCases)
    func aFollowUpIsAnsweredWithEarlierTurnsInContext(_ backend: ContractBackend) async throws {
        let session = try await backend.session(replaying: ["follow-up"])

        let first = await collect(session.send("Remember the word teal. Reply with just: OK", model: .haiku))
        let second = await collect(session.send("Which word did I ask you to remember? Reply with just that word, in lowercase.", model: .haiku))

        #expect(first == [.textDelta("OK"), .finished])
        #expect(second == [.textDelta("teal"), .finished])
    }

    @Test(arguments: ContractBackend.allCases)
    func aFollowUpOnAnotherModelKeepsTheContext(_ backend: ContractBackend) async throws {
        let session = try await backend.session(replaying: ["model-switch"])

        let first = await collect(session.send("Remember the word teal. Reply with just: OK", model: .haiku))
        let second = await collect(session.send("Which word did I ask you to remember? Reply with just that word, in lowercase.", model: .sonnet))

        #expect(first == [.textDelta("OK"), .finished])
        #expect(text(of: second).joined() == "teal")
        #expect(second.last == .finished)
    }

    /// The connection was cut partway through the answer.
    @Test(arguments: ContractBackend.allCases)
    func aDroppedConnectionKeepsWhatArrivedIsOfflineAndTheMessageCanBeSentAgain(_ backend: ContractBackend) async throws {
        let session = try await backend.session(replaying: ["dropped-connection", "plain-ask"])

        let events = await collect(session.send("Write the numbers from one to forty in words, separated by commas. Nothing else.", model: .haiku))

        #expect(text(of: events).joined().hasPrefix("one, two, three"))
        #expect(events.last == .failed(.offline))
        let retried = await collect(session.send("Name three primary colours as a Markdown list.", model: .haiku))
        #expect(text(of: retried).joined() == "- Red\n- Yellow\n- Blue")
        #expect(retried.last == .finished)
    }

    static let recordedProblems: [(ContractBackend, String, Problem)] = [
        (.plan, "logged-out", .claudeCodeLoggedOut),
        (.plan, "plan-limit", .planLimit(resetsAt: Date(timeIntervalSince1970: 1_796_646_000))),
        (.plan, "offline", .offline),
        (.plan, "refusal", .refused),
        (.apiKey, "offline", .offline),
        (.apiKey, "invalid-key", .apiKeyInvalid),
        (.apiKey, "out-of-credit", .apiKeyOutOfCredit),
        (.apiKey, "rate-limited", .apiRateLimited(retryAfter: contractNow.addingTimeInterval(30))),
        (.apiKey, "overloaded", .overloaded),
        (.apiKey, "refusal", .refused),
    ]

    /// Each failure arrives as its Problem, and the session takes the next message, as Retry on
    /// a Follow-up needs.
    @Test(arguments: recordedProblems)
    func aRecordedFailureIsItsProblem(_ backend: ContractBackend, fixture: String, problem: Problem) async throws {
        let session = try await backend.session(replaying: [fixture, "plain-ask"])

        #expect(await collect(session.send("Reply with: hi", model: .haiku)) == [.failed(problem)])

        let next = await collect(session.send("Name three primary colours as a Markdown list.", model: .haiku))
        #expect(text(of: next).joined() == "- Red\n- Yellow\n- Blue")
        #expect(next.last == .finished)
    }
}
