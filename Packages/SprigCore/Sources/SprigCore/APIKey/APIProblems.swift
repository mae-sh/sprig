import Foundation

/// What went wrong with a request on the API key, as a Problem.
/// The API asks clients to go by the status, the error's type and its code, not its message; the
/// one exception is running out of prepaid credit, which comes as a 400 known only by its words.
enum APIProblems {
    /// The API's error body: `{"type":"error","error":{"type":…,"message":…,"details":{"error_code":…}}}`.
    private struct Body: Decodable {
        struct Error: Decodable {
            struct Details: Decodable {
                var error_code: String?
            }

            var type: String?
            var message: String?
            var details: Details?
        }

        var error: Error?
    }

    /// Spend caps: the key's organisation can't spend more until the cap lifts or is raised.
    private static let spendLimitCodes: Set<String> = ["enforced_spend_limit_reached", "contract_spend_limit_reached"]

    /// A response that isn't an answer: `status`, its headers (lowercase names) and its body.
    /// `now` is when it arrived, for `retry-after`.
    static func problem(status: Int, headers: [String: String], body: String, now: Date) -> Problem {
        let error = (try? JSONDecoder().decode(Body.self, from: Data(body.utf8)))?.error
        switch status {
        case 401:
            return .apiKeyInvalid
        case 402:
            return .apiKeyOutOfCredit
        case 429:
            if let code = error?.details?.error_code, spendLimitCodes.contains(code) { return .apiKeyOutOfCredit }
            let retryAfter = headers["retry-after"].flatMap(TimeInterval.init).map { now.addingTimeInterval($0) }
            return .apiRateLimited(retryAfter: retryAfter)
        case 529:
            return .overloaded
        default:
            guard let error else { return .other("The API answered with status \(status).") }
            return problem(type: error.type, message: error.message)
        }
    }

    /// An error the API names by its type, as in an `error` event partway through an answer.
    static func problem(type: String?, message: String?) -> Problem {
        if message?.lowercased().contains("credit balance is too low") == true { return .apiKeyOutOfCredit }
        switch type {
        case "authentication_error": return .apiKeyInvalid
        case "billing_error": return .apiKeyOutOfCredit
        case "rate_limit_error": return .apiRateLimited(retryAfter: nil)
        case "overloaded_error": return .overloaded
        default: return .other(message ?? "The API answered with an error.")
        }
    }

    /// A request that got no response. Every network failure is offline to the user: no
    /// connection, a lost one, a timeout, or a proxy that can't be reached (CFNetwork's own
    /// domain).
    static func problem(for error: any Error) -> Problem {
        let domain = (error as NSError).domain
        return domain == NSURLErrorDomain || domain == kCFErrorDomainCFNetwork as String ? .offline : .other(error.localizedDescription)
    }
}
