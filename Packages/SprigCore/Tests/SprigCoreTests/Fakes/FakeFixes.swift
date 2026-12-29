import SprigCore

/// Fixes that record which ones the Panel carried out. Each can be carried out unless it's in
/// `unavailable`.
@MainActor
final class FakeFixes: Fixes {
    var unavailable: [Fix] = []
    private(set) var performed: [Fix] = []

    func canPerform(_ fix: Fix) -> Bool {
        !unavailable.contains(fix)
    }

    func perform(_ fix: Fix) {
        performed.append(fix)
    }
}
