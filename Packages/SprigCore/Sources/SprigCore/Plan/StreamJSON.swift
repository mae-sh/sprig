import Foundation

/// The parts of Claude Code's stream-json output and input sprig uses.
enum StreamJSON {
    /// What a line of output means for the answer being streamed.
    enum Output: Equatable {
        /// A piece of the answer's text.
        case text(String)
        /// The synthetic assistant message an API failure arrives as, naming the failure
        /// (`authentication_failed`, `rate_limit`, `overloaded`, …).
        case assistantError(String)
        /// Claude declined to answer, and the CLI isn't trying another model: the error frame
        /// it ends a refused turn with, or its `model_refusal_no_fallback` notice.
        case refusal
        /// The Plan's usage limits changed. It comes with ordinary answers too.
        case rateLimit(RateLimit)
        /// A request failed and the CLI is about to try it again, from the start.
        case retry(Retry)
        /// The turn is over.
        case result(Result)
    }

    struct RateLimit: Equatable {
        /// Whether requests are being refused.
        var isRejected: Bool
        var resetsAt: Date?
    }

    struct Retry: Equatable {
        var attempt: Int
        /// The HTTP status, or nil when no response came: the connection failed or dropped.
        var errorStatus: Int?
        /// The CLI's name for the failure: `overloaded`, `rate_limit`, `authentication_failed`,
        /// `server_error` or `unknown`.
        var error: String?
    }

    struct Result: Equatable {
        /// Failures can still say "success" as their subtype; this is what tells.
        var isError: Bool
        var subtype: String?
        /// Why the answer ended: `end_turn`, or `refusal` when Claude declined.
        var stopReason: String?
        /// The CLI's name for an API failure, such as `no_credential` or `connection_failed`.
        var apiError: String?
        var apiErrorStatus: Int?
        /// The CLI's text for the turn: the answer, or what went wrong.
        var text: String?
    }

    private struct Line: Decodable {
        struct Event: Decodable {
            struct Delta: Decodable {
                var type: String
                var text: String?
            }

            var type: String
            var delta: Delta?
        }

        struct Message: Decodable {
            var stop_reason: String?
        }

        struct RateLimitInfo: Decodable {
            var status: String?
            var resetsAt: Double?
        }

        var type: String
        var event: Event?
        var message: Message?
        var subtype: String?
        var stop_reason: String?
        var is_error: Bool?
        var result: String?
        var error: String?
        var api_error: String?
        var api_error_status: Int?
        var rate_limit_info: RateLimitInfo?
        var attempt: Int?
        var error_status: Int?

        /// Every field but `type` is read leniently: a field of an unexpected shape is left out
        /// rather than losing the line, which could be the one that ends a turn.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(String.self, forKey: .type)
            event = try? container.decodeIfPresent(Event.self, forKey: .event)
            message = try? container.decodeIfPresent(Message.self, forKey: .message)
            subtype = try? container.decodeIfPresent(String.self, forKey: .subtype)
            stop_reason = try? container.decodeIfPresent(String.self, forKey: .stop_reason)
            is_error = try? container.decodeIfPresent(Bool.self, forKey: .is_error)
            result = try? container.decodeIfPresent(String.self, forKey: .result)
            error = try? container.decodeIfPresent(String.self, forKey: .error)
            api_error = try? container.decodeIfPresent(String.self, forKey: .api_error)
            api_error_status = try? container.decodeIfPresent(Int.self, forKey: .api_error_status)
            rate_limit_info = try? container.decodeIfPresent(RateLimitInfo.self, forKey: .rate_limit_info)
            attempt = try? container.decodeIfPresent(Int.self, forKey: .attempt)
            error_status = try? container.decodeIfPresent(Int.self, forKey: .error_status)
        }

        private enum CodingKeys: String, CodingKey {
            case type, event, message, subtype, stop_reason, is_error, result, error, api_error, api_error_status, rate_limit_info, attempt, error_status
        }
    }

    /// What `line` means, or nil for the many lines sprig ignores (system messages, the full
    /// assistant message, control responses, unknown types).
    static func parse(_ line: String) -> Output? {
        guard let line = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)) else { return nil }
        switch line.type {
        case "stream_event":
            guard let event = line.event, event.type == "content_block_delta",
                  let delta = event.delta, delta.type == "text_delta", let text = delta.text
            else { return nil }
            return .text(text)
        case "assistant":
            // A refusal the CLI moves on to another model for ends with that model's answer
            // instead, so only its final error frame counts.
            if line.message?.stop_reason == "refusal" { return .refusal }
            return line.error.map(Output.assistantError)
        case "rate_limit_event":
            guard let info = line.rate_limit_info else { return nil }
            return .rateLimit(RateLimit(
                isRejected: info.status == "rejected",
                resetsAt: info.resetsAt.map { Date(timeIntervalSince1970: $0) }
            ))
        case "system":
            switch line.subtype {
            case "api_retry": return .retry(Retry(attempt: line.attempt ?? 1, errorStatus: line.error_status, error: line.error))
            case "model_refusal_no_fallback": return .refusal
            default: return nil
            }
        case "result":
            return .result(Result(
                isError: line.is_error ?? false,
                subtype: line.subtype,
                stopReason: line.stop_reason,
                apiError: line.api_error,
                apiErrorStatus: line.api_error_status,
                text: line.result
            ))
        default:
            return nil
        }
    }

    /// A user message, as one line of input.
    static func userMessage(_ text: String) -> String {
        encode(UserMessage(message: .init(content: text)))
    }

    /// A request to stop the turn in progress, as one line of input.
    static func interrupt(id: String) -> String {
        encode(ControlRequest(request_id: id, request: .init(subtype: "interrupt")))
    }

    /// A request to answer the next messages on `model`, as one line of input. The CLI handles
    /// its input in order, so a message can follow straight away.
    static func setModel(_ model: Model, id: String) -> String {
        encode(ControlRequest(request_id: id, request: .init(subtype: "set_model", model: model.id)))
    }

    private struct UserMessage: Encodable {
        struct Message: Encodable {
            var role = "user"
            var content: String
        }

        var type = "user"
        var message: Message
    }

    private struct ControlRequest: Encodable {
        struct Request: Encodable {
            var subtype: String
            var model: String?
        }

        var type = "control_request"
        var request_id: String
        var request: Request
    }

    private static func encode(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding these plain structs can't fail.
        return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
    }
}
