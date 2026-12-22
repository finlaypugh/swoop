import CoreGraphics
import SwoopShared

/// Converts between `ScreenPoint` space and AppKit window space.
///
/// `ScreenPoint` has its origin at the top-left of the main display with y growing downwards.
/// AppKit has its origin at the bottom-left of the main display with y growing upwards. Both are
/// global, so only the main display's height is needed, whichever display the point is on.
enum ScreenGeometry {
    static func appKitPoint(from point: ScreenPoint, mainDisplayHeight: CGFloat) -> CGPoint {
        CGPoint(x: CGFloat(point.x), y: mainDisplayHeight - CGFloat(point.y))
    }

    /// The window frame that puts the centre of a square of side `diameter` on `point`.
    static func markerFrame(at point: ScreenPoint, diameter: CGFloat, mainDisplayHeight: CGFloat) -> CGRect {
        let centre = appKitPoint(from: point, mainDisplayHeight: mainDisplayHeight)
        return CGRect(x: centre.x - diameter / 2, y: centre.y - diameter / 2, width: diameter, height: diameter)
    }

    /// Whether a window can be seen whole on one display. `margin` is clear space around its content.
    static func isOnScreen(_ frame: CGRect, margin: CGFloat, screens: [CGRect]) -> Bool {
        let content = frame.insetBy(dx: margin, dy: margin)
        return screens.contains { $0.contains(content) }
    }
}
