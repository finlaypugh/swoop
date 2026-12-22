import SwoopShared

/// A rectangle of whole pixels, origin at the top-left of the captured frame.
struct PixelRect: Equatable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}

/// What to cut from a captured frame, how big to make it, and which part of the screen that is.
struct CropPlan: Equatable, Sendable {
    var source: PixelRect
    var outputWidth: Int
    var outputHeight: Int
    var screenFrame: ScreenRect
}

enum Geometry {
    static let maxLongEdge = 1280
    /// Crop to the window only when it covers at most this share of the display.
    static let cropThreshold = 0.75
    private static let minimumWindowSide = 50.0

    static func intersection(_ a: ScreenRect, _ b: ScreenRect) -> ScreenRect? {
        let left = max(a.x, b.x)
        let top = max(a.y, b.y)
        let right = min(a.x + a.width, b.x + b.width)
        let bottom = min(a.y + a.height, b.y + b.height)
        guard right > left, bottom > top else { return nil }
        return ScreenRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    static func union(_ a: ScreenRect, _ b: ScreenRect) -> ScreenRect {
        let left = min(a.x, b.x)
        let top = min(a.y, b.y)
        let right = max(a.x + a.width, b.x + b.width)
        let bottom = max(a.y + a.height, b.y + b.height)
        return ScreenRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// True when a window with this frame, give or take a few points, is in the list.
    static func isListed(_ frame: ScreenRect, in windows: [ListedWindow]) -> Bool {
        windows.contains { window in
            abs(window.frame.x - frame.x) <= 4 && abs(window.frame.y - frame.y) <= 4
                && abs(window.frame.width - frame.width) <= 4 && abs(window.frame.height - frame.height) <= 4
        }
    }

    /// The front window of an app joined with its open menus. `reported` is what the app says its window is. It only
    /// counts when that window is on screen; otherwise the first ordinary window in `onScreen` (front to back) is used.
    static func frontWindow(reported: ScreenRect?, onScreen: [ListedWindow], menuLevel: Int) -> ScreenRect? {
        let ordinary = onScreen.first {
            $0.level == 0 && $0.frame.width >= minimumWindowSide && $0.frame.height >= minimumWindowSide
        }
        let main = reported.flatMap { isListed($0, in: onScreen) ? $0 : nil } ?? ordinary?.frame
        return main.map { onScreen.filter { $0.level == menuLevel }.map(\.frame).reduce($0, union) }
    }

    /// True when the app shows a window of any kind other than a menu. Small ones, such as menu bar icons, do not count.
    static func showsWindow(_ onScreen: [ListedWindow], menuLevel: Int) -> Bool {
        onScreen.contains {
            $0.level != menuLevel && $0.frame.width >= minimumWindowSide && $0.frame.height >= minimumWindowSide
        }
    }

    /// Index of the display showing most of the window, or nil when none of it is on any display.
    static func displayIndex(for window: ScreenRect?, displays: [ScreenRect]) -> Int? {
        guard let window else { return nil }
        var best: Int?
        var bestArea = 0.0
        for (index, display) in displays.enumerated() {
            guard let overlap = intersection(window, display) else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                best = index
                bestArea = area
            }
        }
        return best
    }

    /// Plans the image for a frame of `frameWidth` by `frameHeight` pixels showing `display`.
    /// Returns nil when any size is not positive.
    static func plan(window: ScreenRect?, display: ScreenRect, frameWidth: Int, frameHeight: Int) -> CropPlan? {
        guard frameWidth > 0, frameHeight > 0, display.width > 0, display.height > 0 else { return nil }
        let scaleX = Double(frameWidth) / display.width
        let scaleY = Double(frameHeight) / display.height
        var source = PixelRect(x: 0, y: 0, width: frameWidth, height: frameHeight)

        if let window, let visible = intersection(window, display),
           visible.width >= minimumWindowSide, visible.height >= minimumWindowSide,
           visible.width * visible.height <= cropThreshold * display.width * display.height {
            let left = max(0, Int(((visible.x - display.x) * scaleX).rounded(.down)))
            let top = max(0, Int(((visible.y - display.y) * scaleY).rounded(.down)))
            let right = min(frameWidth, Int(((visible.x + visible.width - display.x) * scaleX).rounded(.up)))
            let bottom = min(frameHeight, Int(((visible.y + visible.height - display.y) * scaleY).rounded(.up)))
            source = PixelRect(x: left, y: top, width: right - left, height: bottom - top)
        }

        // Shrink so the long edge fits; never enlarge.
        let ratio = min(1.0, Double(maxLongEdge) / Double(max(source.width, source.height)))
        return CropPlan(
            source: source,
            outputWidth: max(1, Int((Double(source.width) * ratio).rounded())),
            outputHeight: max(1, Int((Double(source.height) * ratio).rounded())),
            screenFrame: ScreenRect(
                x: display.x + Double(source.x) / scaleX,
                y: display.y + Double(source.y) / scaleY,
                width: Double(source.width) / scaleX,
                height: Double(source.height) / scaleY
            )
        )
    }
}
