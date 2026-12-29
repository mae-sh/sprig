import Foundation

/// The Messages API as sprig calls it: one streamed `POST /v1/messages` per answer, carrying the
/// whole Conversation, and the Server-Sent Events that come back.
enum MessagesAPI {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let version = "2026-10-21"
    /// Lets Sonnet and Opus hand a request they decline to the model Anthropic recommends for it,
    /// in the same call and on the same stream.
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Room for a long answer. Rate limits count only the tokens written, so a high ceiling
    /// costs nothing.
    static let maxTokens = 32_000

    private struct Body: Encodable {
        struct OutputConfig: Encodable {
            var effort: String
        }

        var model: String
        var max_tokens: Int
        var stream: Bool
        var system: String
        var messages: [JSONValue]
        var output_config: OutputConfig
        /// Only on models that have a server-side fallback: Haiku has none.
        var fallbacks: String?
    }

    /// The request for an answer on `model` to the last of `messages`. The system prompt and the
    /// low effort are the Plan's own.
    static func request(key: String, model: Model, messages: [JSONValue]) -> URLRequest {
        let fallsBack = model != .haiku
        let body = Body(
            model: model.id,
            max_tokens: maxTokens,
            stream: true,
            system: Prompt.system,
            messages: messages,
            output_config: .init(effort: "low"),
            fallbacks: fallsBack ? "default" : nil
        )
        var request = URLRequest(url: endpoint, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("text/event-stream", forHTTPHeaderField: "accept")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(version, forHTTPHeaderField: "anthropic-version")
        if fallsBack { request.setValue(fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
        request.httpBody = try? JSONEncoder().encode(body)
        return request
    }

    static func userMessage(_ text: String) -> JSONValue {
        .object(["role": .string("user"), "content": .string(text)])
    }

    /// The assistant's turn to send back with the next message: its content blocks as they
    /// arrived, in order. Blocks a server-side fallback superseded (thinking and tool use before
    /// the last `fallback` block) are left out, as the API asks, and so is text that never came.
    static func assistantMessage(_ blocks: [Int: JSONValue]) -> JSONValue? {
        let ordered = blocks.sorted { $0.key < $1.key }.map(\.value)
        let lastFallback = ordered.lastIndex { $0["type"]?.string == "fallback" }
        let content = ordered.enumerated().filter { position, block in
            let type = block["type"]?.string
            if let lastFallback, position < lastFallback, ["thinking", "redacted_thinking", "tool_use"].contains(type) { return false }
            return type != "text" || block["text"]?.string?.isEmpty == false
        }.map(\.element)
        guard content.contains(where: { $0["type"]?.string == "text" }) else { return nil }
        return .object(["role": .string("assistant"), "content": .array(content)])
    }

    /// The text an answer stopped partway had shown, as the assistant's turn. Its thinking may be
    /// incomplete, so only the text goes back.
    static func stoppedMessage(_ blocks: [Int: JSONValue]) -> JSONValue? {
        assistantMessage(blocks.filter { $0.value["type"]?.string == "text" })
    }

    /// What one line of the stream says, as sprig reads it.
    enum Event: Equatable {
        case blockStart(index: Int, block: JSONValue)
        case delta(index: Int, delta: JSONValue)
        case messageDelta(stopReason: String?)
        case messageStop
        case error(type: String?, message: String?)
    }

    /// Reads one line of the stream. Every event's `data` names its type, so the `event:` lines,
    /// blank lines, comments, pings and event types sprig doesn't know are passed over (nil).
    static func event(_ line: String) -> Event? {
        guard line.hasPrefix("data:") else { return nil }
        guard let data = try? JSONDecoder().decode(JSONValue.self, from: Data(line.dropFirst(5).utf8)) else { return nil }
        let index = data["index"].flatMap { if case .number(let index) = $0 { Int(index) } else { nil } }
        switch data["type"]?.string {
        case "content_block_start":
            guard let index, let block = data["content_block"] else { return nil }
            return .blockStart(index: index, block: block)
        case "content_block_delta":
            guard let index, let delta = data["delta"] else { return nil }
            return .delta(index: index, delta: delta)
        case "message_delta":
            return .messageDelta(stopReason: data["delta"]?["stop_reason"]?.string)
        case "message_stop":
            return .messageStop
        case "error":
            return .error(type: data["error"]?["type"]?.string, message: data["error"]?["message"]?.string)
        default:
            return nil
        }
    }
}
