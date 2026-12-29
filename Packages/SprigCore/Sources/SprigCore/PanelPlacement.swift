import CoreGraphics

/// Where the Panel appears: next to the Selection when sprig knows where it is, otherwise
/// Spotlight-style on the screen in use.
public enum PanelPlacement {
    /// A screen in AppKit's global coordinates: the main screen's bottom-left corner is the
    /// origin and y goes up, as `NSScreen` reports it.
    public struct Screen: Equatable, Sendable {
        public var frame: CGRect
        /// The part the menu bar and the Dock leave free.
        public var visibleFrame: CGRect

        public init(frame: CGRect, visibleFrame: CGRect) {
            self.frame = frame
            self.visibleFrame = visibleFrame
        }
    }

    /// How far down the screen's free area the Panel's top sits. It grows downwards from there.
    static let topFraction: CGFloat = 0.25
    /// The space between the Panel and the Selection, and the least between the Panel and the
    /// edges of the screen's free area.
    static let gap: CGFloat = 8

    /// The Panel's frame, or nil with no screens.
    ///
    /// With the Selection's bounds, the Panel sits under the Selection, or over it when there is
    /// no room under it, lined up with its left edge and kept on the Selection's screen. When it
    /// fits neither way, it goes Spotlight-style on that screen.
    ///
    /// Otherwise it goes Spotlight-style, centred across the screen in use with its top a quarter
    /// of the way down. The screen in use is the one holding most of the front window, else the
    /// one under the pointer, else the main screen.
    /// - Parameters:
    ///   - screens: in `NSScreen.screens` order, so the main screen comes first.
    ///   - selection: the Selection's bounds, in the window server's coordinates (the main
    ///     screen's top-left corner is the origin and y goes down), as Accessibility reports them.
    ///   - frontWindow: the frontmost app's frontmost window, in the window server's coordinates,
    ///     as `CGWindowListCopyWindowInfo` reports it.
    ///   - pointer: the mouse pointer, in AppKit's coordinates, as `NSEvent.mouseLocation` reports it.
    public static func frame(
        size: CGSize,
        screens: [Screen],
        selection: CGRect? = nil,
        frontWindow: CGRect? = nil,
        pointer: CGPoint? = nil
    ) -> CGRect? {
        guard let main = screens.first else { return nil }
        if let selection {
            let bounds = appKit(selection, mainHeight: main.frame.height)
            if let screen = screenHolding(bounds, in: screens) {
                return frame(size: size, beside: bounds, on: screen) ?? spotlight(size: size, on: screen)
            }
        }
        let screen = frontWindow.flatMap { screenHolding(appKit($0, mainHeight: main.frame.height), in: screens) }
            ?? pointer.flatMap { point in screens.first { $0.frame.contains(point) } }
            ?? main
        return spotlight(size: size, on: screen)
    }

    private static func spotlight(size: CGSize, on screen: Screen) -> CGRect {
        let free = screen.visibleFrame
        let top = free.maxY - free.height * topFraction
        return CGRect(
            x: (free.midX - size.width / 2).rounded(),
            y: (top - size.height).rounded(),
            width: size.width,
            height: size.height
        )
    }

    /// The space the Panel keeps below itself on its screen.
    static let bottomMargin: CGFloat = 20

    /// The tallest the Panel may grow, downwards from `top`, before it reaches the bottom of the
    /// screen's free area less a margin. Past that, the Conversation scrolls.
    public static func maxHeight(top: CGFloat, on screen: Screen) -> CGFloat {
        max(top - screen.visibleFrame.minY - bottomMargin, 0)
    }

    /// The tallest the Panel placed at `frame` may grow: down to the bottom of its screen's free
    /// area less a margin, as `maxHeight(top:on:)`, but never less than a Spotlight-style Panel
    /// gets there. A Panel opened low beside a Selection moves up as it grows past the bottom.
    public static func maxHeight(placedAt frame: CGRect, on screen: Screen) -> CGFloat {
        let free = screen.visibleFrame
        let spotlightTop = free.maxY - free.height * topFraction
        return maxHeight(top: max(frame.maxY, spotlightTop), on: screen)
    }

    /// Under `selection`, else over it; nil when neither fits on `screen`. Both in AppKit's
    /// coordinates.
    private static func frame(size: CGSize, beside selection: CGRect, on screen: Screen) -> CGRect? {
        let free = screen.visibleFrame
        let x = min(max(selection.minX, free.minX + gap), free.maxX - gap - size.width)
        let under = selection.minY - gap - size.height
        let over = selection.maxY + gap
        let y: CGFloat
        if under >= free.minY + gap {
            y = under
        } else if over + size.height <= free.maxY - gap {
            y = over
        } else {
            return nil
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    /// The screen with the largest share of `window`, if any has some.
    private static func screenHolding(_ window: CGRect, in screens: [Screen]) -> Screen? {
        let shares = screens.map { screen -> (Screen, CGFloat) in
            let overlap = screen.frame.intersection(window)
            return (screen, overlap.isNull ? 0 : overlap.width * overlap.height)
        }
        guard let best = shares.max(by: { $0.1 < $1.1 }), best.1 > 0 else { return nil }
        return best.0
    }

    /// A window-server rectangle in AppKit's coordinates.
    private static func appKit(_ rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
