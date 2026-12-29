/// Carries out the fixes that take the user out of sprig: Claude Code's install page, its login,
/// sprig's Settings and System Settings. The app's opens them; tests use a fake. Retry never comes
/// here: it stays in the Panel.
@MainActor
public protocol Fixes: AnyObject {
    /// Whether sprig can carry out `fix` now.
    func canPerform(_ fix: Fix) -> Bool
    func perform(_ fix: Fix)
}
