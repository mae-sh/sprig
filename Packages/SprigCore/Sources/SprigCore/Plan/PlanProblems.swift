import Foundation

/// How Claude Code's reports of a failed turn become Problems. The CLI's names for failures are
/// marked internal in its own code and gain new values, so anything unknown is `other`, in the
/// CLI's words.
enum PlanProblems {
    /// `api_error` values that mean Claude Code has no usable login.
    private static let loggedOut: Set<String> = ["no_credential", "token_revoked"]
    /// `api_error` values that mean Claude couldn't be reached.
    private static let unreachable: Set<String> = ["connection_failed", "request_timeout", "stream_idle_timeout"]

    /// What went wrong in a turn that ended with `result`, or nil when it succeeded. A refusal
    /// can come without the error flag, so it's looked for first.
    /// - Parameters:
    ///   - assistantError: the `error` of the turn's synthetic assistant message, if any.
    ///   - refused: whether the CLI said during the turn that Claude declined it.
    ///   - rateLimit: the session's latest rate-limit report. Reports only come when something
    ///     changes, so it can be from an earlier turn.
    static func problem(for result: StreamJSON.Result, assistantError: String?, refused: Bool, rateLimit: StreamJSON.RateLimit?) -> Problem? {
        if refused || result.stopReason == "refusal" { return .refused }
        guard result.isError else { return nil }
        let apiError = result.apiError ?? ""
        if loggedOut.contains(apiError) {
            return .claudeCodeLoggedOut
        }
        if apiError == "usage_limit_reached" {
            return planLimit(rateLimit)
        }
        if let problem = problem(named: assistantError, status: result.apiErrorStatus, rateLimit: rateLimit) {
            return problem
        }
        if unreachable.contains(apiError) {
            return .offline
        }
        if rateLimit?.isRejected == true {
            return planLimit(rateLimit)
        }
        let text = result.text.flatMap { $0.isEmpty ? nil : $0 }
        return .other(text ?? "Claude Code couldn't answer (\(result.subtype ?? "error")).")
    }

    /// What went wrong when the CLI gives up on a request sprig won't wait for it to retry.
    static func problem(for retry: StreamJSON.Retry, rateLimit: StreamJSON.RateLimit?) -> Problem {
        if let problem = problem(named: retry.error, status: retry.errorStatus, rateLimit: rateLimit) { return problem }
        guard let status = retry.errorStatus else { return .offline }
        return .other("Claude Code couldn't get an answer (error \(status)).")
    }

    /// The Problem a failed request's `error` name or HTTP `status` points to, when it's one both
    /// reports share: the login, the plan's limit, or Claude being overloaded.
    private static func problem(named error: String?, status: Int?, rateLimit: StreamJSON.RateLimit?) -> Problem? {
        if error == "authentication_failed" { return .claudeCodeLoggedOut }
        if error == "rate_limit" || status == 429 { return planLimit(rateLimit) }
        if error == "overloaded" || status == 529 { return .overloaded }
        return nil
    }

    private static func planLimit(_ rateLimit: StreamJSON.RateLimit?) -> Problem {
        .planLimit(resetsAt: rateLimit?.isRejected == true ? rateLimit?.resetsAt : nil)
    }
}
