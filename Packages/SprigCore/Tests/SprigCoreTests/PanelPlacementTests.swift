import CoreGraphics
import Testing
import SprigCore

/// Screens in AppKit's global coordinates: the main screen's bottom-left corner is the origin
/// and y goes up. Each has a 24 pt menu bar and a hidden Dock.
private let builtIn = PanelPlacement.Screen(
    frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
    visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
)
/// Arranged above the built-in display.
private let externalAbove = PanelPlacement.Screen(
    frame: CGRect(x: 0, y: 900, width: 2560, height: 1440),
    visibleFrame: CGRect(x: 0, y: 900, width: 2560, height: 1416)
)
/// Arranged to the right of the built-in display.
private let externalRight = PanelPlacement.Screen(
    frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
    visibleFrame: CGRect(x: 1440, y: 0, width: 2560, height: 1416)
)
private let size = CGSize(width: 640, height: 72)

@Suite struct PanelPlacementTests {
    /// Centred across the screen, its top a quarter of the way down.
    @Test func spotlightStyleOnTheMainScreenWhenNothingElseIsKnown() {
        let frame = PanelPlacement.frame(size: size, screens: [builtIn, externalRight])
        #expect(frame == CGRect(x: 400, y: 585, width: 640, height: 72))
    }

    /// The window server lists windows with the origin at the main screen's top-left and y going
    /// down: this window is on the screen above the built-in one.
    @Test func onTheScreenWithTheFrontWindow() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn, externalAbove],
            frontWindow: CGRect(x: 100, y: -1000, width: 800, height: 600),
            pointer: CGPoint(x: 700, y: 400)
        )
        #expect(frame == CGRect(x: 960, y: 1890, width: 640, height: 72))
    }

    @Test func frontWindowAcrossTwoScreensGoesToTheOneHoldingMoreOfIt() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn, externalRight],
            frontWindow: CGRect(x: 1240, y: 100, width: 1000, height: 600)
        )
        #expect(frame == CGRect(x: 2400, y: 990, width: 640, height: 72))
    }

    @Test func pointerScreenWhenThereIsNoFrontWindow() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn, externalRight],
            pointer: CGPoint(x: 3000, y: 700)
        )
        #expect(frame == CGRect(x: 2400, y: 990, width: 640, height: 72))
    }

    @Test func pointerScreenWhenTheFrontWindowIsOffEveryScreen() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn, externalRight],
            frontWindow: CGRect(x: -5000, y: 0, width: 800, height: 600),
            pointer: CGPoint(x: 3000, y: 700)
        )
        #expect(frame == CGRect(x: 2400, y: 990, width: 640, height: 72))
    }

    // Selection bounds come from Accessibility in the window server's coordinates, like the
    // front window's.

    /// Its top just under the Selection, its left edge in line with the Selection's.
    @Test func underTheSelection() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn, externalRight],
            selection: CGRect(x: 200, y: 300, width: 180, height: 34)
        )
        #expect(frame == CGRect(x: 200, y: 486, width: 640, height: 72))
    }

    @Test func overTheSelectionWhenThereIsNoRoomUnderIt() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn],
            selection: CGRect(x: 300, y: 850, width: 100, height: 20)
        )
        #expect(frame == CGRect(x: 300, y: 58, width: 640, height: 72))
    }

    @Test func besideTheSelectionButKeptOnItsScreen() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn, externalRight],
            selection: CGRect(x: 1200, y: 300, width: 180, height: 34)
        )
        #expect(frame == CGRect(x: 792, y: 486, width: 640, height: 72))
    }

    /// The Selection's screen wins over the front window's.
    @Test func onTheSelectionsScreen() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn, externalRight],
            selection: CGRect(x: 2000, y: 400, width: 100, height: 20),
            frontWindow: CGRect(x: 100, y: 100, width: 800, height: 600)
        )
        #expect(frame == CGRect(x: 2000, y: 400, width: 640, height: 72))
    }

    @Test func spotlightStyleOnTheSelectionsScreenWhenItFillsTheScreen() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn, externalRight],
            selection: CGRect(x: 1500, y: -530, width: 1000, height: 1420),
            frontWindow: CGRect(x: 100, y: 100, width: 800, height: 600)
        )
        #expect(frame == CGRect(x: 2400, y: 990, width: 640, height: 72))
    }

    @Test func selectionOffEveryScreenIsIgnored() {
        let frame = PanelPlacement.frame(
            size: size,
            screens: [builtIn, externalRight],
            selection: CGRect(x: -5000, y: 0, width: 100, height: 20)
        )
        #expect(frame == CGRect(x: 400, y: 585, width: 640, height: 72))
    }

    @Test func noScreensNoPlace() {
        #expect(PanelPlacement.frame(size: size, screens: []) == nil)
    }

    /// A long answer makes the Panel grow downwards from its top, at most to 20 pt above the
    /// bottom of the screen's free area; past that it scrolls.
    @Test func thePanelGrowsNoFurtherThanTheBottomOfItsScreen() {
        #expect(PanelPlacement.maxHeight(top: 657, on: builtIn) == 637)
        #expect(PanelPlacement.maxHeight(top: 1962, on: externalAbove) == 1042)
    }

    @Test func aPanelWithItsTopAtTheBottomOfTheScreenHasNoRoomToGrow() {
        #expect(PanelPlacement.maxHeight(top: 10, on: builtIn) == 0)
    }

    /// Under a Selection high up, the Panel has the room down to the bottom of its screen.
    @Test func placedHighBesideASelectionThePanelGrowsToTheBottomOfItsScreen() {
        let frame = CGRect(x: 200, y: 694, width: 640, height: 106)
        #expect(PanelPlacement.maxHeight(placedAt: frame, on: builtIn) == 780)
    }

    /// Under a Selection near the bottom, the Panel may still grow as tall as a Spotlight-style
    /// one, moving up as it does.
    @Test func placedLowBesideASelectionThePanelStillGrowsAsTallAsASpotlightOne() {
        let frame = CGRect(x: 200, y: 20, width: 640, height: 106)
        #expect(PanelPlacement.maxHeight(placedAt: frame, on: builtIn) == 637)
    }
}
