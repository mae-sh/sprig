import Foundation

/// Something that went wrong, as the Panel shows it: one line, and the one fix that sorts it out
/// when there is one. Both Backends report their failures in these terms.
public enum Problem: Equatable, Sendable {
    /// The Plan can't start: there's no `claude` CLI where sprig looks.
    case claudeCodeMissing
    /// Claude Code has no login, or its login was revoked.
    case claudeCodeLoggedOut
    /// The Plan's usage limit was reached; it lifts at `resetsAt` when Claude Code says when.
    case planLimit(resetsAt: Date?)
    /// Claude can't be reached, or the connection dropped mid-answer.
    case offline
    /// The API key is chosen as the Backend, but none is saved.
    case apiKeyMissing
    case apiKeyInvalid
    case apiKeyOutOfCredit
    /// Requests on the API key are being turned away until `retryAfter`, when the API says.
    case apiRateLimited(retryAfter: Date?)
    /// Claude is too busy to answer right now.
    case overloaded
    /// Claude declined to answer.
    case refused
    /// The Conversation started on one Backend, and `to` has been chosen since. Its context
    /// can't move across: the key isn't billed once the Plan is chosen, and no Claude Code
    /// process runs once the API key is.
    case backendChanged(to: BackendChoice)
    /// sprig can't read the Selection or put text back without the Accessibility permission.
    case accessibilityMissing
    /// An Action that needs a Selection ran with nothing selected.
    case nothingSelected
    case other(String)

    /// What the Panel offers to sort the problem out, or nil when nothing sprig can do helps.
    public var fix: Fix? {
        switch self {
        case .claudeCodeMissing: .installClaudeCode
        case .claudeCodeLoggedOut: .logIn
        // Settings is where the Backend or the key changes.
        case .planLimit, .apiKeyMissing, .apiKeyInvalid, .apiKeyOutOfCredit: .openSettings
        case .offline, .apiRateLimited, .overloaded, .other: .retry
        case .accessibilityMissing: .openAccessibilitySettings
        case .refused, .nothingSelected, .backendChanged: nil
        }
    }

    /// The one line the Panel shows. Times are given in `locale` and `timeZone`, relative to `now`.
    public func message(now: Date = .now, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        switch self {
        case .claudeCodeMissing:
            return "Claude Code isn't installed, or sprig can't find it."
        case .claudeCodeLoggedOut:
            return "Claude Code is logged out."
        case .planLimit(let resetsAt):
            let reached = "You've reached your plan's usage limit."
            guard let resetsAt else { return reached }
            return "\(reached) It resets \(Self.when(resetsAt, now: now, locale: locale, timeZone: timeZone))."
        case .offline:
            return "Can't reach Claude. Check your internet connection."
        case .apiKeyMissing:
            return "There's no API key in Settings."
        case .apiKeyInvalid:
            return "The API key isn't valid."
        case .apiKeyOutOfCredit:
            return "The API key is out of credit."
        case .apiRateLimited(let retryAfter):
            let limited = "The API is rate-limiting this key."
            guard let retryAfter, retryAfter > now else { return limited }
            let seconds = Int(retryAfter.timeIntervalSince(now).rounded(.up))
            let wait = seconds < 120 ? "\(seconds) seconds" : "\(Int((Double(seconds) / 60).rounded(.up))) minutes"
            return "\(limited) Try again in \(wait)."
        case .overloaded:
            return "Claude is overloaded right now."
        case .refused:
            return "Claude declined to answer this."
        case .backendChanged(let choice):
            let chosen = switch choice {
            case .plan: "your plan"
            case .apiKey: "your API key"
            }
            return "You've switched to \(chosen). Start a new request to use it."
        case .accessibilityMissing:
            return "sprig needs the Accessibility permission to read the selection."
        case .nothingSelected:
            return "Nothing is selected."
        case .other(let message):
            return message
        }
    }

    /// "at 15:00" later today, else the day and time.
    private static func when(_ date: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
        if calendar.isDate(date, inSameDayAs: now) {
            return "at " + date.formatted(style.hour().minute())
        }
        style = style.weekday(.abbreviated).hour().minute()
        return date.formatted(style)
    }
}

/// The one thing the Panel offers to sort a Problem out.
public enum Fix: Equatable, Sendable {
    /// Opens Claude Code's install page.
    case installClaudeCode
    /// Opens Terminal running Claude Code's login.
    case logIn
    /// Opens sprig's Settings, where the Backend and the API key are chosen.
    case openSettings
    /// Sends the failed message again.
    case retry
    /// Opens the Accessibility list in System Settings.
    case openAccessibilitySettings

    /// The fix's button title.
    public var title: String {
        switch self {
        case .installClaudeCode: "Install Claude Code"
        case .logIn: "Log In"
        case .openSettings: "Open Settings"
        case .retry: "Retry"
        case .openAccessibilitySettings: "Open System Settings"
        }
    }
}
