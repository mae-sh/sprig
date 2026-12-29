import Foundation

/// A user defaults domain of a test's own, empty at first and removed when the test is done, so
/// Settings never reads or writes the real ones.
final class TestDefaults {
    private let name = "app.sprig.tests.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: name)!
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
    }
}
