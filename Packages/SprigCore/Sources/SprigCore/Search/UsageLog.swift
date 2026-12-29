import Foundation

/// How often and how lately each Result was opened from sprig, for ranking Results and for the
/// Suggestions. Each opening counts for 1 and halves in weight every two weeks. Kept in user
/// defaults: ids and weights, never what was typed.
@MainActor
public final class UsageLog {
    private struct Entry {
        var weight: Double
        /// When `weight` was right.
        var date: Date
    }

    private static let key = "searchUsage"
    private static let halfLife: TimeInterval = 14 * 24 * 60 * 60
    private static let limit = 200

    private let defaults: UserDefaults
    private let now: () -> Date
    private var entries: [SearchResult.ID: Entry]

    public init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        let stored = defaults.dictionary(forKey: Self.key) as? [String: [Double]] ?? [:]
        entries = stored.compactMapValues { pair in
            guard pair.count == 2 else { return nil }
            return Entry(weight: pair[0], date: Date(timeIntervalSinceReferenceDate: pair[1]))
        }
    }

    /// Notes that the Result `id` was opened.
    func note(_ id: SearchResult.ID) {
        entries[id] = Entry(weight: weight(of: id) + 1, date: now())
        if entries.count > Self.limit, let least = ranked.last { entries[least] = nil }
        defaults.set(entries.mapValues { [$0.weight, $0.date.timeIntervalSinceReferenceDate] }, forKey: Self.key)
    }

    /// 0 for a Result never opened.
    func weight(of id: SearchResult.ID) -> Double {
        guard let entry = entries[id] else { return 0 }
        return entry.weight * pow(0.5, max(now().timeIntervalSince(entry.date), 0) / Self.halfLife)
    }

    /// Every Result opened, the most used first.
    var ranked: [SearchResult.ID] {
        entries.keys.map { ($0, weight(of: $0)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .map(\.0)
    }
}
