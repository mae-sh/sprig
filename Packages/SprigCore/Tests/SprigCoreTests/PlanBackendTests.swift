import Foundation
import Synchronization
import Testing
import SprigCore

private let claude = ClaudeLocation(
    executable: URL(fileURLWithPath: "/Users/user/.local/bin/claude"),
    searchPath: "/Users/user/.local/bin:/opt/homebrew/bin:/usr/bin:/bin"
)
private let folder = URL(fileURLWithPath: "/Users/user/Library/Application Support/sprig/Plan", isDirectory: true)

private func planBackend(
    _ launcher: FakeLauncher,
    environment: [String: String] = ["HOME": "/Users/user"],
    claude location: ClaudeLocation? = claude
) -> PlanBackend {
    PlanBackend(launcher: launcher, environment: environment, workingDirectory: folder, locateClaude: { location })
}

/// Stands in for the warm process's idle timer: every wait lasts until `fire()`.
private final class FakeIdleTimer: Sendable {
    private let sleepers = Mutex<[CheckedContinuation<Void, Never>]>([])

    var waiting: Int { sleepers.withLock { $0.count } }

    @Sendable func sleep(_ duration: Duration) async throws {
        await withCheckedContinuation { continuation in sleepers.withLock { $0.append(continuation) } }
    }

    /// Ends every wait so far.
    func fire() {
        let woken = sleepers.withLock { sleepers in
            defer { sleepers = [] }
            return sleepers
        }
        woken.forEach { $0.resume() }
    }
}

private func collect(_ stream: AsyncStream<BackendEvent>) async -> [BackendEvent] {
    var events: [BackendEvent] = []
    for await event in stream { events.append(event) }
    return events
}

/// stream-json lines in the shapes the CLI prints (see Fixtures/plain-ask.jsonl), cut down to
/// the fields sprig reads.
private enum Line {
    static func delta(_ text: String) -> String {
        let quoted = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
        return #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":\#(quoted)}}}"#
    }

    static let messageStart = #"{"type":"stream_event","event":{"type":"message_start","message":{"role":"assistant","content":[]}}}"#
    static let success = #"{"type":"result","subtype":"success","is_error":false,"stop_reason":"end_turn","result":"ok"}"#
    /// The CLI announcing it will try a failed request again; no status means no response came.
    static func retry(_ attempt: Int, status: Int? = nil, error: String = "unknown") -> String {
        #"{"type":"system","subtype":"api_retry","attempt":\#(attempt),"max_retries":10,"retry_delay_ms":534,"error_status":\#(status.map(String.init) ?? "null"),"error":"\#(error)"}"#
    }

    /// A turn Claude declined, with no error flag: only `stop_reason` says so.
    static let refusal = #"{"type":"result","subtype":"success","is_error":false,"stop_reason":"refusal","result":"Here is how"}"#
    /// What a turn ends with after an interrupt control request.
    static let interrupted = #"{"type":"result","subtype":"error_during_execution","is_error":true,"stop_reason":null,"terminal_reason":"aborted_streaming","result":null,"errors":["[ede_diagnostic] result_type=user last_content_type=n/a stop_reason=null"]}"#
}

@Suite struct PlanBackendTests {
    @Test func launchesClaudeWithExactlyTheSpecArguments() async throws {
        let launcher = FakeLauncher()
        await planBackend(launcher).warmUp()

        let process = try #require(launcher.launched.first)
        #expect(process.configuration.executable == claude.executable)
        #expect(process.configuration.arguments == [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--tools", "",
            "--strict-mcp-config",
            "--setting-sources", "",
            "--no-chrome",
            "--no-session-persistence",
            "--system-prompt", "You are sprig, a writing and question assistant built into macOS. Be direct and concise. Answer in the language of the user's text unless asked otherwise. When an instruction says to rewrite text, reply with only the rewritten text: no preamble, no quotes, no explanation, and keep the original's line breaks, list markers and formatting conventions. Otherwise answer in Markdown and keep it short unless asked for depth.",
            "--model", "claude-sonnet-5-5",
            "--effort", "low",
        ])
        #expect(!process.configuration.arguments.contains("--bare"))
        #expect(process.configuration.workingDirectory == folder)
    }

    @Test func launchesOnTheChosenDefaultModel() async throws {
        let launcher = FakeLauncher()
        let backend = PlanBackend(launcher: launcher, model: .haiku, environment: [:], workingDirectory: folder, locateClaude: { claude })
        await backend.warmUp()

        let arguments = try #require(launcher.launched.first).configuration.arguments
        let model = try #require(arguments.firstIndex(of: "--model"))
        #expect(arguments[model + 1] == "claude-haiku-5-5")
    }

    /// With an API key in the environment, the CLI would bill it instead of the Plan.
    @Test func theProcessNeverSeesAPICredentialsAndRunsOnTheLoginShellPath() async throws {
        let launcher = FakeLauncher()
        let inherited = [
            "HOME": "/Users/user",
            "LANG": "en_GB.UTF-8",
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "ANTHROPIC_API_KEY": "sk-ant-api03-secret",
            "ANTHROPIC_AUTH_TOKEN": "token",
            "ANTHROPIC_BASE_URL": "https://proxy.example",
        ]
        await planBackend(launcher, environment: inherited).warmUp()

        #expect(try #require(launcher.launched.first).configuration.environment == [
            "HOME": "/Users/user",
            "LANG": "en_GB.UTF-8",
            "PATH": "/Users/user/.local/bin:/opt/homebrew/bin:/usr/bin:/bin",
        ])
    }

    /// What a Claude Code session sets for programs it runs, when sprig is started from one.
    @Test func theProcessDoesNotInheritAClaudeCodeSessionButKeepsTheConfigFolder() async throws {
        let launcher = FakeLauncher()
        let inherited = [
            "HOME": "/Users/user",
            "CLAUDECODE": "1",
            "CLAUDE_CODE_ENTRYPOINT": "sdk-ts",
            "CLAUDE_EFFORT": "high",
            "CLAUDE_CONFIG_DIR": "/Users/user/.claude-work",
        ]
        await planBackend(launcher, environment: inherited).warmUp()

        #expect(try #require(launcher.launched.first).configuration.environment == [
            "HOME": "/Users/user",
            "CLAUDE_CONFIG_DIR": "/Users/user/.claude-work",
            "PATH": "/Users/user/.local/bin:/opt/homebrew/bin:/usr/bin:/bin",
        ])
    }

    @Test func keepsTheInheritedPathWhenTheLoginShellPathIsUnknown() async throws {
        let launcher = FakeLauncher()
        let location = ClaudeLocation(executable: claude.executable, searchPath: nil)
        await planBackend(launcher, environment: ["PATH": "/usr/bin:/bin"], claude: location).warmUp()

        #expect(try #require(launcher.launched.first).configuration.environment == ["PATH": "/usr/bin:/bin"])
    }

    @Test func warmingUpTwiceKeepsOneProcessReady() async {
        let launcher = FakeLauncher()
        let backend = planBackend(launcher)

        await backend.warmUp()
        await backend.warmUp()

        #expect(launcher.launched.count == 1)
    }

    @Test func openingASessionHandsOverTheWarmProcessAndWarmsTheNext() async throws {
        let launcher = FakeLauncher { $0.reply([Line.success]) }
        let backend = planBackend(launcher)
        await backend.warmUp()

        let first = await backend.openSession()
        #expect(launcher.launched.count == 2)
        _ = await collect(first.send("Say hi", model: .sonnet))
        #expect(launcher.launched[0].written.count == 1)
        #expect(launcher.launched[1].written.isEmpty)

        let second = await backend.openSession()
        #expect(launcher.launched.count == 3)
        _ = await collect(second.send("Say hi", model: .sonnet))
        #expect(launcher.launched[1].written.count == 1)
        #expect(launcher.launched[2].written.isEmpty)
    }

    @Test func openingASessionWithNothingWarmLaunchesOneForItAndOneToKeepWarm() async {
        let launcher = FakeLauncher()

        _ = await planBackend(launcher).openSession()

        #expect(launcher.launched.count == 2)
    }

    @Test func closingASessionTerminatesItsProcessOnly() async {
        let launcher = FakeLauncher()
        let backend = planBackend(launcher)

        let session = await backend.openSession()
        session.close()

        #expect(launcher.launched.map(\.isTerminated) == [true, false])
    }

    @Test func aWarmProcessThatExitsIsReplacedAndTheNextRequestStillWorks() async throws {
        let launcher = FakeLauncher { $0.reply([Line.messageStart, Line.delta("hi"), Line.success]) }
        let backend = planBackend(launcher)
        await backend.warmUp()

        launcher.launched[0].exit()
        try await until { launcher.launched.count == 2 }

        let session = await backend.openSession()
        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.textDelta("hi"), .finished])
        #expect(launcher.launched[1].written.count == 1, "the replacement answered")
    }

    /// A process that can't stay up isn't relaunched over and over; the next request launches one.
    @Test func aReplacementThatExitsTooWaitsForTheNextRequest() async throws {
        let launcher = FakeLauncher()
        let backend = planBackend(launcher)
        await backend.warmUp()
        launcher.launched[0].exit()
        try await until { launcher.launched.count == 2 }

        launcher.launched[1].exit()
        try await Task.sleep(for: .milliseconds(50))
        #expect(launcher.launched.count == 2)

        _ = await backend.openSession()
        #expect(launcher.launched.count == 4, "one for the session, one kept warm")
    }

    @Test func aWarmProcessIdleTooLongIsReplacedAndTheNextRequestStillWorks() async throws {
        let launcher = FakeLauncher { $0.reply([Line.messageStart, Line.delta("hi"), Line.success]) }
        let timer = FakeIdleTimer()
        let backend = PlanBackend(launcher: launcher, environment: [:], workingDirectory: folder, maxIdleAge: .seconds(3600), sleep: timer.sleep, locateClaude: { claude })
        await backend.warmUp()
        try await until { timer.waiting == 1 }

        timer.fire()
        try await until { launcher.launched.count == 2 }

        #expect(launcher.launched[0].isTerminated)
        let session = await backend.openSession()
        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.textDelta("hi"), .finished])
        #expect(launcher.launched[1].written.count == 1, "the replacement answered")
    }

    @Test func aProcessHandedToASessionIsNeverRetiredForIdling() async throws {
        let launcher = FakeLauncher()
        let timer = FakeIdleTimer()
        let backend = PlanBackend(launcher: launcher, environment: [:], workingDirectory: folder, maxIdleAge: .seconds(3600), sleep: timer.sleep, locateClaude: { claude })
        await backend.warmUp()
        let session = await backend.openSession()
        try await until { timer.waiting == 2 }

        timer.fire()
        try await until { launcher.launched.count == 3 }

        #expect(launcher.launched.map(\.isTerminated) == [false, true, false], "only the idle warm process went")
        withExtendedLifetime(session) {}
    }

    /// The warm process started before the user logged in may hold on to having no login, so
    /// the next session gets a process launched after the login.
    @Test func afterALoggedOutAnswerTheNextSessionGetsAFreshProcess() async throws {
        let launcher = FakeLauncher { $0.reply(try! Fixture.planLines("logged-out")) }
        let backend = planBackend(launcher)
        let session = await backend.openSession()
        #expect(await collect(session.send("Reply with: hi", model: .haiku)) == [.failed(.claudeCodeLoggedOut)])
        try await until { launcher.launched[1].isTerminated }

        let next = await backend.openSession()
        _ = await collect(next.send("Reply with: hi", model: .haiku))

        #expect(launcher.launched.count == 4)
        #expect(launcher.launched[2].writtenObjects.contains { $0["type"] as? String == "user" }, "a process launched after the failure answered")
    }

    @Test func aMessageGoesToTheProcessAsAStreamJSONUserMessage() async throws {
        let launcher = FakeLauncher { $0.reply([Line.success]) }
        let session = await planBackend(launcher).openSession()

        _ = await collect(session.send("What's \"sprig\"?\nIn one line.", model: .sonnet))

        let written = try #require(launcher.launched.first?.writtenObjects.first)
        #expect(written["type"] as? String == "user")
        let message = try #require(written["message"] as? [String: Any])
        #expect(message["role"] as? String == "user")
        #expect(message["content"] as? String == "What's \"sprig\"?\nIn one line.")
    }

    /// Recorded from the real CLI with scripts/capture-fixture.sh.
    @Test func aRecordedAnswerStreamsAsTextThenFinishes() async throws {
        let url = try #require(Bundle.module.url(forResource: "plain-ask", withExtension: "jsonl", subdirectory: "Fixtures"))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        let launcher = FakeLauncher { $0.reply(lines) }
        let session = await planBackend(launcher).openSession()

        let events = await collect(session.send("Name three primary colours as a Markdown list.", model: .haiku))

        let text = events.compactMap { if case .textDelta(let text) = $0 { text } else { nil } }
        #expect(text.count > 1, "the answer arrives in pieces")
        #expect(text.joined() == "- Red\n- Yellow\n- Blue")
        #expect(events.last == .finished)
    }

    /// Recorded from the real CLI with scripts/capture-fixture.sh: the second answer only knows
    /// the word because the first message is still in the session's context.
    @Test func aFollowUpIsAnsweredInTheSameSessionWithEarlierTurnsInContext() async throws {
        let replies = try Fixture.planTurns("follow-up")
        #expect(replies.count == 2)
        let launcher = FakeLauncher { process in replies.forEach(process.reply) }
        let backend = planBackend(launcher)
        let session = await backend.openSession()

        let first = await collect(session.send("Remember the word teal. Reply with just: OK", model: .haiku))
        let second = await collect(session.send("Which word did I ask you to remember? Reply with just that word, in lowercase.", model: .haiku))

        #expect(first == [.textDelta("OK"), .finished])
        #expect(second == [.textDelta("teal"), .finished])
        let process = try #require(launcher.launched.first)
        #expect(process.writtenObjects.filter { $0["type"] as? String == "user" }.count == 2)
        #expect(launcher.launched.dropFirst().allSatisfy { $0.written.isEmpty }, "no other process was sent anything")
    }

    /// The process launched on Sonnet; it switches only when a message asks for another model,
    /// and the switch goes ahead of the message.
    @Test func switchesTheProcesssModelOnlyWhenAMessageAsksForAnother() async throws {
        let launcher = FakeLauncher { process in (0..<4).forEach { _ in process.reply([Line.success]) } }
        let session = await planBackend(launcher).openSession()
        let process = try #require(launcher.launched.first)

        for model: Model in [.sonnet, .haiku, .haiku, .sonnet] {
            _ = await collect(session.send("Reply with ok", model: model))
        }

        let written = process.writtenObjects.map { line -> String in
            guard line["type"] as? String == "control_request" else { return line["type"] as? String ?? "?" }
            let request = line["request"] as? [String: Any]
            return "\(request?["subtype"] as? String ?? "?") \(request?["model"] as? String ?? "?")"
        }
        #expect(written == [
            "user",
            "set_model claude-haiku-5-5", "user",
            "user",
            "set_model claude-sonnet-5-5", "user",
        ])
        let requestIDs = process.writtenObjects.compactMap { $0["request_id"] as? String }
        #expect(Set(requestIDs).count == 2, "each control request has its own id")
    }

    @Test func aProcessLaunchedOnHaikuNeedsNoSwitchForHaiku() async throws {
        let launcher = FakeLauncher { $0.reply([Line.success]) }
        let backend = PlanBackend(launcher: launcher, model: .haiku, environment: [:], workingDirectory: folder, locateClaude: { claude })
        let session = await backend.openSession()

        _ = await collect(session.send("Reply with ok", model: .haiku))

        #expect(try #require(launcher.launched.first).writtenObjects.map { $0["type"] as? String } == ["user"])
    }

    /// Recorded from the real CLI with scripts/capture-fixture.sh: launched on Haiku, the second
    /// message switched to Sonnet. The CLI acknowledges the switch with a control response and a
    /// replayed `/model` line, which aren't part of the answer, and the context survives it.
    @Test func aRecordedModelSwitchKeepsTheContextAndAnswersOnTheNewModel() async throws {
        let replies = try Fixture.planTurns("model-switch")
        #expect(replies.count == 2)
        let switched = try #require(replies.last)
        #expect(switched.contains { $0.contains(#""type":"control_response""#) && $0.contains("claude-sonnet-5-5") })
        #expect(switched.contains { $0.contains(#""model":"claude-sonnet-5-5""#) && $0.contains("message_start") })
        let launcher = FakeLauncher { process in replies.forEach(process.reply) }
        let backend = PlanBackend(launcher: launcher, model: .haiku, environment: [:], workingDirectory: folder, locateClaude: { claude })
        let session = await backend.openSession()

        let first = await collect(session.send("Remember the word teal. Reply with just: OK", model: .haiku))
        let second = await collect(session.send("Which word did I ask you to remember? Reply with just that word, in lowercase.", model: .sonnet))

        #expect(first == [.textDelta("OK"), .finished])
        #expect(second.compactMap { if case .textDelta(let text) = $0 { text } else { nil } }.joined() == "teal")
        #expect(second.last == .finished)
    }

    /// The CLI reports failures with `is_error`, even when the subtype says "success". One sprig
    /// has no name for shows the CLI's own words.
    @Test func anUnknownErrorResultFailsTheAnswerWithItsText() async {
        let error = #"{"duration_api_ms":0,"stop_reason":"stop_sequence","terminal_reason":"api_error","is_error":true,"subtype":"success","api_error":"prompt_too_long","result":"Prompt is too long","type":"result"}"#
        let launcher = FakeLauncher { $0.reply([Line.messageStart, Line.delta("Hel"), error]) }
        let session = await planBackend(launcher).openSession()

        let events = await collect(session.send("Say hi", model: .sonnet))

        #expect(events == [.textDelta("Hel"), .failed(.other("Prompt is too long"))])
    }

    @Test func theProcessQuittingMidAnswerFailsIt() async throws {
        let launcher = FakeLauncher { $0.reply([Line.delta("Hel")]) }
        let session = await planBackend(launcher).openSession()
        let stream = session.send("Say hi", model: .sonnet)

        try #require(launcher.launched.first).exit()

        #expect(await collect(stream) == [.textDelta("Hel"), .failed(.other("Claude Code quit unexpectedly."))])
        #expect(await collect(session.send("Again", model: .sonnet)) == [.failed(.other("Claude Code quit unexpectedly."))])
    }

    @Test func noClaudeMeansClaudeCodeIsMissing() async {
        let launcher = FakeLauncher()
        let session = await planBackend(launcher, claude: nil).openSession()

        let events = await collect(session.send("Say hi", model: .sonnet))

        #expect(launcher.launched.isEmpty)
        #expect(events == [.failed(.claudeCodeMissing)])
    }

    @Test func aClaudeThatWontLaunchIsMissingToo() async {
        let launcher = FakeLauncher(failsToLaunch: true)
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.failed(.claudeCodeMissing)])
    }

    /// Recorded with an empty CLAUDE_CONFIG_DIR, which is how a logged-out Claude Code looks.
    @Test func aRecordedLoggedOutAnswerIsClaudeCodeLoggedOut() async throws {
        let launcher = FakeLauncher { $0.reply(try! Fixture.planLines("logged-out")) }
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Reply with: hi", model: .haiku)) == [.failed(.claudeCodeLoggedOut)])
    }

    /// Hand-built from the observed shapes (see the note inside the fixture): a plan limit can't
    /// be reached on demand.
    @Test func thePlanLimitSaysWhenItResets() async throws {
        let launcher = FakeLauncher { $0.reply(try! Fixture.planLines("plan-limit")) }
        let session = await planBackend(launcher).openSession()

        let events = await collect(session.send("Reply with: hi", model: .haiku))

        #expect(events == [.failed(.planLimit(resetsAt: Date(timeIntervalSince1970: 1_796_646_000)))])
    }

    /// A rate_limit_event comes with ordinary answers too; only a rejected one says when the limit
    /// lifts.
    @Test func aPlanLimitWithoutARejectedWindowHasNoResetTime() async {
        let allowed = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1796646000,"rateLimitType":"five_hour"}}"#
        let limit = #"{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","api_error":"usage_limit_reached","api_error_status":null,"result":"You've hit your weekly limit"}"#
        let launcher = FakeLauncher { $0.reply([allowed, limit]) }
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.failed(.planLimit(resetsAt: nil))])
    }

    @Test func anOrdinaryAnswerWithARateLimitReportFinishes() async {
        let allowed = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","resetsAt":1796646000,"rateLimitType":"five_hour","utilization":0.9}}"#
        let launcher = FakeLauncher { $0.reply([Line.delta("hi"), allowed, Line.success]) }
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.textDelta("hi"), .finished])
    }

    /// What the CLI prints when it gives up on reaching the API (recorded with
    /// CLAUDE_CODE_MAX_RETRIES=1).
    @Test func aConnectionFailureIsOffline() async {
        let synthetic = #"{"type":"assistant","message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"API Error: Connection refused — a firewall or proxy may be blocking it (ECONNREFUSED)"}]},"error":"server_error","is_api_error_message":true,"api_error":"connection_failed"}"#
        let result = #"{"duration_api_ms":0,"stop_reason":"stop_sequence","terminal_reason":"api_error","is_error":true,"subtype":"success","api_error_status":null,"api_error":"connection_failed","result":"API Error: Connection refused — a firewall or proxy may be blocking it (ECONNREFUSED)","type":"result"}"#
        let launcher = FakeLauncher { $0.reply([synthetic, result]) }
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.failed(.offline)])
    }

    /// Offline, the CLI retries for about three minutes before it gives up; sprig gives up at the
    /// second retry and stops the request.
    @Test func aConnectionThatFailsTwiceIsOfflineAndTheRequestIsStopped() async throws {
        let launcher = FakeLauncher { $0.reply([Line.retry(1), Line.retry(2)]) }
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.failed(.offline)])

        let process = try #require(launcher.launched.first)
        let interrupt = try #require(process.writtenObjects.last)
        #expect((interrupt["request"] as? [String: Any])?["subtype"] as? String == "interrupt")
    }

    /// Recorded through a proxy on a closed port (HTTPS_PROXY=http://127.0.0.1:9): two retries,
    /// sprig's interrupt, and the stopped request's result.
    @Test func aRecordedOfflineAnswerIsOfflineAndTheProcessStaysUsable() async throws {
        let launcher = FakeLauncher { process in
            process.reply(try! Fixture.planLines("offline"))
            process.reply([Line.messageStart, Line.delta("hi"), Line.success])
        }
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Reply with: hi", model: .haiku)) == [.failed(.offline)])
        #expect(await collect(session.send("Reply with: hi", model: .haiku)) == [.textDelta("hi"), .finished])
    }

    /// Recorded through a proxy that cut the answer's connection partway: the CLI announced a
    /// retry, sprig stopped it, and the stopped request's result followed.
    @Test func aRecordedDroppedConnectionKeepsWhatArrivedAndIsOffline() async throws {
        let launcher = FakeLauncher { process in
            process.reply(try! Fixture.planLines("dropped-connection"))
            process.reply([Line.messageStart, Line.delta("ok"), Line.success])
        }
        let session = await planBackend(launcher).openSession()

        let events = await collect(session.send("Write the numbers from one to forty in words, separated by commas. Nothing else.", model: .haiku))

        let text = events.compactMap { if case .textDelta(let text) = $0 { text } else { nil } }
        #expect(text.joined().hasPrefix("one, two, three"))
        #expect(events.last == .failed(.offline))
        #expect(await collect(session.send("Reply with ok", model: .haiku)) == [.textDelta("ok"), .finished])
    }

    @Test func oneRetryIsWaitedFor() async {
        let launcher = FakeLauncher { $0.reply([Line.retry(1), Line.messageStart, Line.delta("hi"), Line.success]) }
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.textDelta("hi"), .finished])
    }

    @Test func aBusyServerIsOverloadedAtTheSecondRetry() async {
        let launcher = FakeLauncher { $0.reply([Line.retry(1, status: 529, error: "overloaded"), Line.retry(2, status: 529, error: "overloaded")]) }
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.failed(.overloaded)])
    }

    /// After a connection drops mid-answer the CLI starts the whole answer again, which would
    /// repeat what already showed; sprig stops it and offers Retry instead.
    @Test func aConnectionDroppedMidAnswerIsOfflineAndTheRestartedAnswerIsDropped() async throws {
        let launcher = FakeLauncher { process in
            process.reply([Line.messageStart, Line.delta("One, two"), Line.retry(1), Line.messageStart, Line.delta("One")])
            process.reply([Line.messageStart, Line.delta("ok"), Line.success])
        }
        let session = await planBackend(launcher).openSession()
        let process = try #require(launcher.launched.first)

        #expect(await collect(session.send("Count to ten", model: .sonnet)) == [.textDelta("One, two"), .failed(.offline)])
        #expect(process.writtenObjects.last?["type"] as? String == "control_request")

        process.print([Line.interrupted])
        #expect(await collect(session.send("Reply with ok", model: .sonnet)) == [.textDelta("ok"), .finished])
    }

    @Test func anOverloadedAnswerIsOverloaded() async {
        let synthetic = #"{"type":"assistant","message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"API Error: Overloaded"}]},"error":"overloaded","is_api_error_message":true}"#
        let result = #"{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","api_error_status":529,"result":"API Error: Overloaded"}"#
        let launcher = FakeLauncher { $0.reply([synthetic, result]) }
        let session = await planBackend(launcher).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.failed(.overloaded)])
    }

    /// Part of the answer arrived before Claude declined, and the result names the refusal only
    /// in its `stop_reason`: the answer still fails as refused, so a Rewrite never takes the part
    /// that arrived as its version.
    @Test func aRefusalAfterSomeTextFailsAsRefused() async throws {
        let launcher = FakeLauncher { process in
            process.reply([Line.messageStart, Line.delta("Here is how"), Line.refusal])
        }
        let session = await planBackend(launcher).openSession()

        let events = await collect(session.send("Say hi", model: .sonnet))

        #expect(events == [.textDelta("Here is how"), .failed(.refused)])
    }

    /// The API key became the Backend while an answer was arriving: the answer ends there, and
    /// says so, with the process.
    @Test func coolingDownEndsAnAnswerStillArriving() async throws {
        let launcher = FakeLauncher { $0.reply([Line.messageStart, Line.delta("One")]) }
        let backend = planBackend(launcher)
        let session = await backend.openSession()
        let answer = Task { await collect(session.send("Count to a hundred", model: .sonnet)) }
        let process = try #require(launcher.launched.first)
        try await until { !process.written.isEmpty }

        await backend.coolDown()

        #expect(await answer.value.last == .failed(.backendChanged(to: .apiKey)))
        #expect(process.isTerminated)
    }

    /// The CLI ends an interrupted turn with an error result; that result belongs to the stopped
    /// answer, not the next one.
    @Test func stoppingAnAnswerInterruptsItAndTheNextAnswerIsUnaffected() async throws {
        let launcher = FakeLauncher { process in
            process.reply([Line.messageStart, Line.delta("One")])
            process.reply([Line.messageStart, Line.delta("ok"), Line.success])
        }
        let session = await planBackend(launcher).openSession()
        let process = try #require(launcher.launched.first)

        var first: [BackendEvent] = []
        for await event in session.send("Count to a hundred", model: .sonnet) {
            first.append(event)
            break
        }
        #expect(first == [.textDelta("One")])
        let interrupt = try #require(process.writtenObjects.last)
        #expect(interrupt["type"] as? String == "control_request")
        #expect((interrupt["request"] as? [String: Any])?["subtype"] as? String == "interrupt")

        process.print([Line.delta(", two"), Line.interrupted])
        let second = await collect(session.send("Reply with ok", model: .sonnet))

        #expect(second == [.textDelta("ok"), .finished])
    }
}

/// `claude auth status --json`, as Claude Code 2.1.337 prints it (personal fields redacted).
private enum AuthStatus {
    static let loggedIn = """
        {
          "loggedIn": true,
          "authMethod": "claude.ai",
          "apiProvider": "firstParty",
          "analyticsDisabled": false,
          "loginExpiresAt": "2026-12-17T04:41:45.022Z",
          "email": "<redacted>",
          "subscriptionType": "pro",
          "planTier": "pro"
        }
        """.split(separator: "\n").map(String.init)

    /// Logged in with an Anthropic Console account, which bills API usage per token. Built by
    /// hand: only `authMethod` differs from a Plan login, and its exact value here is a stand-in,
    /// as anything but `claude.ai` counts.
    static let apiAccount = """
        {
          "loggedIn": true,
          "authMethod": "console",
          "apiProvider": "firstParty",
          "analyticsDisabled": false,
          "loginExpiresAt": null,
          "email": "<redacted>"
        }
        """.split(separator: "\n").map(String.init)

    /// With an empty CLAUDE_CONFIG_DIR.
    static let loggedOut = """
        {
          "loggedIn": false,
          "authMethod": "none",
          "apiProvider": "firstParty",
          "analyticsDisabled": false,
          "loginExpiresAt": null,
          "consoleProfileSignInOffered": true
        }
        """.split(separator: "\n").map(String.init)
}

/// The setup window's Claude Code step.
@Suite struct ClaudeCodeStatusTests {
    /// A launcher whose processes print `lines` and exit.
    private func printing(_ lines: [String]) -> FakeLauncher {
        FakeLauncher { process in
            process.print(lines)
            process.exit()
        }
    }

    @Test func installedAndLoggedIn() async throws {
        let launcher = printing(AuthStatus.loggedIn)
        let backend = planBackend(launcher, environment: ["HOME": "/Users/user", "ANTHROPIC_API_KEY": "sk-ant-api03-secret"])

        #expect(await backend.claudeCodeStatus() == .loggedIn)

        let check = try #require(launcher.launched.first).configuration
        #expect(check.executable == claude.executable)
        #expect(check.arguments == ["auth", "status", "--json"])
        #expect(check.environment["ANTHROPIC_API_KEY"] == nil, "asked as the warm process would be, so an API key can't stand in for the Plan")
    }

    /// Requests on such a login are billed per token, which the Plan must never do: logging in
    /// with the Claude plan is the fix.
    @Test func loggedInWithAnAPIAccountIsNotThePlan() async {
        #expect(await planBackend(printing(AuthStatus.apiAccount)).claudeCodeStatus() == .loggedInWithoutPlan)
    }

    @Test func installedButLoggedOut() async {
        #expect(await planBackend(printing(AuthStatus.loggedOut)).claudeCodeStatus() == .loggedOut)
    }

    @Test func notInstalled() async {
        #expect(await planBackend(FakeLauncher(), claude: nil).claudeCodeStatus() == .missing)
        #expect(await planBackend(FakeLauncher(failsToLaunch: true)).claudeCodeStatus() == .missing)
    }

    /// Something other than the JSON sprig knows, as from a much older CLI: logging in again is
    /// the fix to offer.
    @Test func unreadableOutputCountsAsLoggedOut() async {
        #expect(await planBackend(printing(["Unknown option: --json"])).claudeCodeStatus() == .loggedOut)
    }

    @Test func checkingDoesntTouchTheWarmProcess() async {
        let launcher = printing(AuthStatus.loggedIn)
        let backend = planBackend(launcher)

        _ = await backend.claudeCodeStatus()

        #expect(launcher.launched.count == 1, "no process was warmed for it")
    }
}

@Suite struct ClaudeLocatorTests {
    private let home = "/Users/user"

    @Test func takesTheFirstClaudeOnTheSearchPath() {
        let found = ClaudeLocator.find(
            searchPath: "/opt/homebrew/bin:/Users/user/.npm-global/bin",
            home: home,
            isExecutable: { $0 == "/Users/user/.npm-global/bin/claude" || $0 == "/Users/user/.local/bin/claude" }
        )
        #expect(found == URL(fileURLWithPath: "/Users/user/.npm-global/bin/claude"))
    }

    @Test func fallsBackToKnownInstallLocations() {
        let found = ClaudeLocator.find(
            searchPath: "/usr/bin:/bin",
            home: home,
            isExecutable: { $0 == "/Users/user/.local/bin/claude" }
        )
        #expect(found == URL(fileURLWithPath: "/Users/user/.local/bin/claude"))
    }

    @Test func findsTheOlderLocalInstallWithoutASearchPath() {
        let found = ClaudeLocator.find(searchPath: nil, home: home, isExecutable: { $0 == "/Users/user/.claude/local/claude" })
        #expect(found == URL(fileURLWithPath: "/Users/user/.claude/local/claude"))
    }

    @Test func nothingWhenClaudeIsNowhere() {
        #expect(ClaudeLocator.find(searchPath: "/usr/bin", home: home, isExecutable: { _ in false }) == nil)
    }
}
