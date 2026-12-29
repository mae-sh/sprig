import Foundation
import Testing
import SprigCore

private let key = "sk-ant-api03-test-key"
private let now = Date(timeIntervalSince1970: 1_796_640_000)

private func apiKeyBackend(_ transport: FakeTransport, keys: MemoryKeyStore = MemoryKeyStore(key)) -> APIKeyBackend {
    APIKeyBackend(keys: keys, transport: transport, now: { now })
}

private func collect(_ stream: AsyncStream<BackendEvent>) async -> [BackendEvent] {
    var events: [BackendEvent] = []
    for await event in stream { events.append(event) }
    return events
}

/// Sends `message` and stops the answer, as the user does, once its first text has arrived.
private func sendAndStop(_ session: any BackendSession, _ message: String) async -> [BackendEvent] {
    let stream = session.send(message, model: .haiku)
    let (arrived, signal) = AsyncStream.makeStream(of: Void.self)
    let reading = Task {
        var events: [BackendEvent] = []
        for await event in stream {
            events.append(event)
            signal.yield()
        }
        return events
    }
    for await _ in arrived { break }
    reading.cancel()
    return await reading.value
}

/// Server-Sent Events in the Messages API shapes, cut down to what sprig reads.
private enum SSE {
    static func event(_ json: String) -> [String] {
        let type = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["type"] as? String ?? "?"
        return ["event: \(type)", "data: \(json)", ""]
    }

    static func ok(_ lines: [String]...) -> FakeTransport.Reply {
        .response(status: 200, headers: ["content-type": "text/event-stream"], lines: lines.flatMap { $0 })
    }

    static let messageStart = event(#"{"type":"message_start","message":{"model":"claude-sonnet-5-5","role":"assistant","content":[]}}"#)
    static func thinking(_ index: Int, signature: String) -> [String] {
        event(#"{"type":"content_block_start","index":\#(index),"content_block":{"type":"thinking","thinking":"","signature":""}}"#)
            + event(#"{"type":"content_block_delta","index":\#(index),"delta":{"type":"thinking_delta","thinking":""}}"#)
            + event(#"{"type":"content_block_delta","index":\#(index),"delta":{"type":"signature_delta","signature":"\#(signature)"}}"#)
            + event(#"{"type":"content_block_stop","index":\#(index)}"#)
    }
    static func textStart(_ index: Int) -> [String] {
        event(#"{"type":"content_block_start","index":\#(index),"content_block":{"type":"text","text":""}}"#)
    }
    static func text(_ index: Int, _ text: String) -> [String] {
        event(#"{"type":"content_block_delta","index":\#(index),"delta":{"type":"text_delta","text":"\#(text)"}}"#)
    }
    static func stop(_ index: Int) -> [String] {
        event(#"{"type":"content_block_stop","index":\#(index)}"#)
    }
    static func end(_ reason: String = "end_turn") -> [String] {
        event(#"{"type":"message_delta","delta":{"stop_reason":"\#(reason)","stop_sequence":null},"usage":{"output_tokens":9}}"#)
            + event(#"{"type":"message_stop"}"#)
    }

    /// A whole answer: a thinking block, then `text`.
    static func answer(_ text: String, signature: String = "sig") -> FakeTransport.Reply {
        ok(messageStart, thinking(0, signature: signature), textStart(1), Self.text(1, text), stop(1), end())
    }

    static func error(_ status: Int, _ type: String, _ message: String, code: String? = nil, headers: [String: String] = [:]) -> FakeTransport.Reply {
        let details = code.map { #","details":{"error_code":"\#($0)"}"# } ?? ""
        let body = #"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"\#(details)},"request_id":"req_1"}"#
        return .response(status: status, headers: headers.merging(["content-type": "application/json"]) { $1 }, lines: [body])
    }
}

@Suite struct APIKeyBackendTests {
    @Test func aMessageGoesToTheMessagesAPIWithTheKeyThePromptAndLowEffort() async throws {
        let transport = FakeTransport([SSE.answer("hi")])
        let session = await apiKeyBackend(transport).openSession()

        _ = await collect(session.send("What's \"sprig\"?\nIn one line.", model: .haiku))

        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == key)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "content-type") == "application/json")
        let body = try #require(transport.bodies.first)
        #expect(body["model"] as? String == "claude-haiku-5-5")
        #expect(body["stream"] as? Bool == true)
        #expect(body["system"] as? String == "You are sprig, a writing and question assistant built into macOS. Be direct and concise. Answer in the language of the user's text unless asked otherwise. When an instruction says to rewrite text, reply with only the rewritten text: no preamble, no quotes, no explanation, and keep the original's line breaks, list markers and formatting conventions. Otherwise answer in Markdown and keep it short unless asked for depth.")
        #expect((body["output_config"] as? [String: Any])?["effort"] as? String == "low")
        #expect(try #require(body["max_tokens"] as? Int) >= 16_000, "room for a long answer")
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages.first?["role"] as? String == "user")
        #expect(messages.first?["content"] as? String == "What's \"sprig\"?\nIn one line.")
        #expect(body["thinking"] == nil && body["temperature"] == nil, "the API refuses them on this version")
    }

    /// Haiku has no server-side fallback, and a request that asks for one anyway is wasted.
    @Test func haikuDoesNotAskForARefusalFallback() async throws {
        let transport = FakeTransport([SSE.answer("hi")])
        _ = await collect(await apiKeyBackend(transport).openSession().send("Say hi", model: .haiku))

        #expect(try #require(transport.bodies.first)["fallbacks"] == nil)
        #expect(try #require(transport.requests.first).value(forHTTPHeaderField: "anthropic-beta") == nil)
    }

    @Test(arguments: [Model.sonnet, .opus])
    func sonnetAndOpusAskForTheServerSideRefusalFallback(_ model: Model) async throws {
        let transport = FakeTransport([SSE.answer("hi")])
        _ = await collect(await apiKeyBackend(transport).openSession().send("Say hi", model: model))

        let body = try #require(transport.bodies.first)
        #expect(body["model"] as? String == model.id)
        #expect(body["fallbacks"] as? String == "default")
        #expect(try #require(transport.requests.first).value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
    }

    /// The API keeps nothing between requests: a Follow-up sends the whole Conversation, with
    /// the answer exactly as it came, thinking and its signature included.
    @Test func aFollowUpSendsTheConversationWithTheAnswerAsItCame() async throws {
        let transport = FakeTransport([SSE.answer("OK", signature: "EqQBsig1"), SSE.answer("teal")])
        let session = await apiKeyBackend(transport).openSession()

        _ = await collect(session.send("Remember teal.", model: .haiku))
        _ = await collect(session.send("Which word?", model: .sonnet))

        let messages = try #require(transport.bodies.last?["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user"])
        #expect(messages[0]["content"] as? String == "Remember teal.")
        let answer = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(answer.count == 2)
        #expect(answer[0]["type"] as? String == "thinking")
        #expect(answer[0]["thinking"] as? String == "")
        #expect(answer[0]["signature"] as? String == "EqQBsig1")
        #expect(answer[1]["type"] as? String == "text")
        #expect(answer[1]["text"] as? String == "OK")
        #expect(messages[2]["content"] as? String == "Which word?")
    }

    /// Retry sends the failed message again; the Conversation mustn't hold it twice.
    @Test func aFailedMessageIsLeftOutSoRetrySendsItOnce() async throws {
        let transport = FakeTransport([SSE.answer("OK"), SSE.error(529, "overloaded_error", "Overloaded"), SSE.answer("teal")])
        let session = await apiKeyBackend(transport).openSession()
        _ = await collect(session.send("Remember teal.", model: .haiku))

        #expect(await collect(session.send("Which word?", model: .haiku)) == [.failed(.overloaded)])
        #expect(await collect(session.send("Which word?", model: .haiku)) == [.textDelta("teal"), .finished])

        let messages = try #require(transport.bodies.last?["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user"])
        #expect(messages.last?["content"] as? String == "Which word?")
    }

    /// Stop keeps what was shown as the answer, so a Follow-up can refer to it.
    @Test func aStoppedAnswerStaysInTheConversationAsFarAsItGot() async throws {
        let transport = FakeTransport([
            .response(status: 200, headers: [:], lines: SSE.messageStart + SSE.thinking(0, signature: "s") + SSE.textStart(1) + SSE.text(1, "One, two"), staysOpen: true),
            SSE.answer("three"),
        ])
        let session = await apiKeyBackend(transport).openSession()

        #expect(await sendAndStop(session, "Count.") == [.textDelta("One, two")])
        _ = await collect(session.send("Go on.", model: .haiku))

        let messages = try #require(transport.bodies.last?["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user"])
        let shown = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(shown.map { $0["type"] as? String } == ["text"], "a thinking block cut short can't go back")
        #expect(shown.first?["text"] as? String == "One, two")
    }

    @Test func anAnswerStoppedBeforeAnyTextLeavesItsMessageOut() async throws {
        let transport = FakeTransport([.response(status: 200, headers: [:], lines: SSE.messageStart, staysOpen: true), SSE.answer("hi")])
        let session = await apiKeyBackend(transport).openSession()
        let stopping = Task { _ = await collect(session.send("Never mind.", model: .haiku)) }
        while transport.requests.isEmpty { await Task.yield() }

        stopping.cancel()
        await stopping.value
        _ = await collect(session.send("Say hi", model: .haiku))

        let messages = try #require(transport.bodies.last?["messages"] as? [[String: Any]])
        #expect(messages.map { $0["content"] as? String } == ["Say hi"])
    }

    @Test func withNoKeySavedTheKeyIsMissingAndNothingIsSent() async {
        let transport = FakeTransport([SSE.answer("hi")])
        let session = await apiKeyBackend(transport, keys: MemoryKeyStore(nil)).openSession()

        #expect(await collect(session.send("Say hi", model: .haiku)) == [.failed(.apiKeyMissing)])
        #expect(transport.requests.isEmpty)
    }

    /// The key is read when a message goes out, so one saved after the Conversation started is
    /// the one used.
    @Test func theKeyIsReadForEachMessage() async throws {
        let keys = MemoryKeyStore(nil)
        let transport = FakeTransport([SSE.answer("hi")])
        let session = await apiKeyBackend(transport, keys: keys).openSession()
        _ = await collect(session.send("Say hi", model: .haiku))

        try keys.save("sk-ant-api03-new")
        #expect(await collect(session.send("Say hi", model: .haiku)) == [.textDelta("hi"), .finished])
        #expect(transport.requests.first?.value(forHTTPHeaderField: "x-api-key") == "sk-ant-api03-new")
    }

    static let statuses: [(FakeTransport.Reply, Problem)] = [
        (SSE.error(402, "billing_error", "Your organization's billing is not set up."), .apiKeyOutOfCredit),
        // The monthly spend cap of the key's tier: a 429 without retry-after.
        (SSE.error(429, "rate_limit_error", "You have reached your API usage limits.", code: "enforced_spend_limit_reached"), .apiKeyOutOfCredit),
        (SSE.error(429, "rate_limit_error", "Too many requests."), .apiRateLimited(retryAfter: nil)),
        (SSE.error(429, "rate_limit_error", "Too many requests.", headers: ["retry-after": "90"]), .apiRateLimited(retryAfter: now.addingTimeInterval(90))),
        (SSE.error(403, "permission_error", "Your API key does not have permission to use the specified resource."), .other("Your API key does not have permission to use the specified resource.")),
        (SSE.error(500, "api_error", "Internal server error"), .other("Internal server error")),
        (.response(status: 502, headers: ["content-type": "text/html"], lines: ["<html>Bad Gateway</html>"]), .other("The API answered with status 502.")),
    ]

    @Test(arguments: statuses)
    func aResponseThatIsntAnAnswerIsItsProblem(_ reply: FakeTransport.Reply, problem: Problem) async {
        let session = await apiKeyBackend(FakeTransport([reply])).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.failed(problem)])
    }

    /// No response, for any reason the network gives: no connection, a lost one, or a proxy
    /// that can't be reached (which CFNetwork reports in its own domain).
    @Test(arguments: [
        URLError(.notConnectedToInternet) as any Error,
        URLError(.networkConnectionLost),
        URLError(.timedOut),
        NSError(domain: kCFErrorDomainCFNetwork as String, code: 310),
    ])
    func aRequestWithNoResponseIsOffline(_ error: any Error) async {
        let session = await apiKeyBackend(FakeTransport([.failure(error)])).openSession()

        #expect(await collect(session.send("Say hi", model: .haiku)) == [.failed(.offline)])
    }

    @Test func anErrorPartwayKeepsTheTextAndIsItsProblem() async {
        let reply = SSE.ok(SSE.messageStart, SSE.textStart(0), SSE.text(0, "Hel"), SSE.event(#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#))
        let session = await apiKeyBackend(FakeTransport([reply])).openSession()

        #expect(await collect(session.send("Say hi", model: .sonnet)) == [.textDelta("Hel"), .failed(.overloaded)])
    }

    @Test func aRefusalPartwayIsRefused() async {
        let reply = SSE.ok(SSE.messageStart, SSE.textStart(0), SSE.text(0, "Sure, "), SSE.stop(0), SSE.end("refusal"))
        let session = await apiKeyBackend(FakeTransport([reply])).openSession()

        #expect(await collect(session.send("Say hi", model: .haiku)) == [.textDelta("Sure, "), .failed(.refused)])
    }

    /// Sonnet declined partway and the fallback model went on from the text so far (shape from
    /// the docs): one answer. What goes back drops the thinking the fallback superseded.
    @Test func aServerSideFallbackPartwayIsOneAnswer() async throws {
        let fallback = SSE.event(#"{"type":"content_block_start","index":2,"content_block":{"type":"fallback","from":{"model":"claude-sonnet-5-5"},"to":{"model":"claude-sonnet-5"},"trigger":{"type":"refusal","category":"cyber"}}}"#)
            + SSE.stop(2)
        let reply = SSE.ok(
            SSE.messageStart, SSE.thinking(0, signature: "before"), SSE.textStart(1), SSE.text(1, "Ports are "), SSE.stop(1),
            fallback, SSE.textStart(3), SSE.text(3, "numbered endpoints."), SSE.stop(3), SSE.end()
        )
        let transport = FakeTransport([reply, SSE.answer("ok")])
        let session = await apiKeyBackend(transport).openSession()

        let events = await collect(session.send("What's a port?", model: .sonnet))
        _ = await collect(session.send("Shorter", model: .sonnet))

        #expect(events == [.textDelta("Ports are "), .textDelta("numbered endpoints."), .finished])
        let messages = try #require(transport.bodies.last?["messages"] as? [[String: Any]])
        let answer = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(answer.map { $0["type"] as? String } == ["text", "fallback", "text"])
    }

    @Test func pingsAndEventsSprigDoesntKnowArePassedOver() async {
        let reply = SSE.ok(
            SSE.messageStart, SSE.event(#"{"type":"ping"}"#), [": a comment"], SSE.textStart(0),
            SSE.event(#"{"type":"content_block_delta","index":0,"delta":{"type":"citations_delta","citation":{}}}"#),
            SSE.text(0, "hi"), SSE.event(#"{"type":"something_new","index":0}"#), SSE.stop(0), SSE.end()
        )
        let session = await apiKeyBackend(FakeTransport([reply])).openSession()

        #expect(await collect(session.send("Say hi", model: .haiku)) == [.textDelta("hi"), .finished])
    }

    @Test func closingTheSessionEndsTheAnswerArriving() async {
        let transport = FakeTransport([.response(status: 200, headers: [:], lines: SSE.messageStart + SSE.textStart(0) + SSE.text(0, "Hel"), staysOpen: true)])
        let session = await apiKeyBackend(transport).openSession()
        let stream = session.send("Say hi", model: .haiku)
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == .textDelta("Hel"))

        session.close()

        #expect(await iterator.next() == nil)
    }
}
