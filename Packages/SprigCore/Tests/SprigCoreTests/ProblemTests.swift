import Foundation
import Testing
import SprigCore

@Suite struct ProblemTests {
    /// 2026-12-08 15:00 UTC, a Tuesday.
    private let threePM = Date(timeIntervalSince1970: 1_796_742_000)
    private let utc = TimeZone(identifier: "UTC")!
    private let british = Locale(identifier: "en_GB")

    /// Each Problem offers the one fix that sorts it out, if there is one.
    @Test(arguments: [
        (Problem.claudeCodeMissing, Fix.installClaudeCode),
        (.claudeCodeLoggedOut, .logIn),
        (.planLimit(resetsAt: nil), .openSettings),
        (.offline, .retry),
        (.apiKeyMissing, .openSettings),
        (.apiKeyInvalid, .openSettings),
        (.apiKeyOutOfCredit, .openSettings),
        (.apiRateLimited(retryAfter: nil), .retry),
        (.overloaded, .retry),
        (.accessibilityMissing, .openAccessibilitySettings),
        (.other("Something broke."), .retry),
    ])
    func eachProblemHasItsFix(problem: Problem, fix: Fix) {
        #expect(problem.fix == fix)
    }

    @Test func nothingFixesARefusalOrAnEmptySelection() {
        #expect(Problem.refused.fix == nil)
        #expect(Problem.nothingSelected.fix == nil)
    }

    /// Retry would only fail again: the Conversation can't go on on the other Backend.
    @Test func nothingFixesAConversationLeftOnTheOtherBackend() {
        #expect(Problem.backendChanged(to: .plan).fix == nil)
        #expect(Problem.backendChanged(to: .apiKey).fix == nil)
    }

    @Test func aChangedBackendSaysWhichOneIsChosenNow() {
        #expect(Problem.backendChanged(to: .plan).message() == "You've switched to your plan. Start a new request to use it.")
        #expect(Problem.backendChanged(to: .apiKey).message() == "You've switched to your API key. Start a new request to use it.")
    }

    @Test func eachFixHasAButtonTitle() {
        #expect(Fix.installClaudeCode.title == "Install Claude Code")
        #expect(Fix.logIn.title == "Log In")
        #expect(Fix.openSettings.title == "Open Settings")
        #expect(Fix.retry.title == "Retry")
        #expect(Fix.openAccessibilitySettings.title == "Open System Settings")
    }

    @Test func thePlanLimitSaysWhenItResetsLaterToday() {
        let noon = threePM.addingTimeInterval(-3 * 3600)

        let message = Problem.planLimit(resetsAt: threePM).message(now: noon, locale: british, timeZone: utc)

        #expect(message == "You've reached your plan's usage limit. It resets at 15:00.")
    }

    @Test func thePlanLimitNamesTheDayWhenItResetsAnotherDay() {
        let dayBefore = threePM.addingTimeInterval(-24 * 3600)

        let message = Problem.planLimit(resetsAt: threePM).message(now: dayBefore, locale: british, timeZone: utc)

        #expect(message == "You've reached your plan's usage limit. It resets Tue 15:00.")
    }

    @Test func thePlanLimitWithoutAResetTimeSaysOnlyThatItWasReached() {
        #expect(Problem.planLimit(resetsAt: nil).message() == "You've reached your plan's usage limit.")
    }

    @Test func otherProblemsSayWhatTheyAre() {
        #expect(Problem.claudeCodeMissing.message() == "Claude Code isn't installed, or sprig can't find it.")
        #expect(Problem.claudeCodeLoggedOut.message() == "Claude Code is logged out.")
        #expect(Problem.offline.message() == "Can't reach Claude. Check your internet connection.")
        #expect(Problem.accessibilityMissing.message() == "sprig needs the Accessibility permission to read the selection.")
        #expect(Problem.other("Claude Code quit unexpectedly.").message() == "Claude Code quit unexpectedly.")
    }

    @Test func aRateLimitSaysHowLongToWait() {
        let message = Problem.apiRateLimited(retryAfter: threePM).message(now: threePM.addingTimeInterval(-30))

        #expect(message == "The API is rate-limiting this key. Try again in 30 seconds.")
    }
}
