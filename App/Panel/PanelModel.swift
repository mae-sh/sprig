import CoreGraphics
import Observation
import SprigCore

/// What the Panel is showing: one of its three faces, each with its own state in SprigCore, and
/// what its window adds: a request for the caret in the input, its width, and the tallest it may
/// grow. The keys go to the face that shows.
@MainActor
@Observable
final class PanelModel {
    enum Face {
        /// Claude: a fresh start about the Selection, or a Conversation.
        case ask
        case search
        case clips
    }

    let state: PanelState
    let search: SearchState
    let clips: ClipListState
    var face = Face.ask
    /// Set as the Panel shows, and kept until it hides, so asking from Search doesn't move it.
    var width = PanelView.askWidth
    /// Goes up each time the Panel shows, to put the caret in the input.
    private(set) var focusRequests = 0
    /// The tallest the Panel may grow on its screen, from where it shows.
    var maxHeight: CGFloat = 600

    init(state: PanelState, search: SearchState, clips: ClipListState) {
        self.state = state
        self.search = search
        self.clips = clips
    }

    /// Puts the caret in the input, as the Panel shows.
    func focusInput() {
        focusRequests += 1
    }

    // MARK: Keys

    // Each returns whether the face took the key, so it goes no further.

    func arrowKey(_ direction: PanelState.Direction) -> Bool {
        switch face {
        case .ask: return state.arrowKey(direction)
        case .search: search.arrowKey(direction)
        case .clips: clips.arrowKey(direction)
        }
        return true
    }

    /// Numbers run an Action. In Search and the Clipboard history they're typed.
    func numberKey(_ number: Int) -> Bool {
        face == .ask && state.numberKey(number)
    }

    /// Enter. On Claude's face the input handles it.
    func returnKey() -> Bool {
        switch face {
        case .ask: return false
        case .search: search.enter()
        case .clips: clips.enter()
        }
        return true
    }

    func commandReturn() -> Bool {
        switch face {
        case .ask: state.enter(.rewrite)
        case .search: search.reveal()
        case .clips: clips.copyMarked()
        }
        return true
    }

    func tabKey() -> Bool {
        guard face == .search else { return false }
        search.tab()
        return true
    }

    func commandK() -> Bool {
        guard face == .search else { return false }
        return search.toggleActions()
    }

    func escapeKey() -> Bool {
        guard face == .search else { return false }
        return search.escape()
    }

    func backspaceKey() -> Bool {
        guard face == .search else { return false }
        return search.backspaceWhenEmpty()
    }
}
