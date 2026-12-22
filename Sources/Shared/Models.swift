import Foundation

/// A Claude model tier that Swoop can ask to answer a request.
/// Automatic escalation goes from Haiku to Sonnet to Opus and stops there. It never picks Fable.
/// Use `nextAutomaticTier` for it, not the order of `allCases`.
public enum ModelTier: String, CaseIterable, Codable, Sendable {
    /// Fastest tier, used by default for simple requests.
    case haiku
    /// Middle tier for multi-step work.
    case sonnet
    /// Strongest common tier for hard work.
    case opus
    /// Only used when the user asks for it by name, never by automatic escalation; may bill extra.
    case fable

    /// Reasoning effort requested for this tier.
    public var effort: String {
        switch self {
        case .haiku: return "low"
        case .sonnet: return "medium"
        case .opus, .fable: return "high"
        }
    }

    /// The tier automatic escalation goes to from this one. Nil when it stops here.
    public var nextAutomaticTier: ModelTier? {
        switch self {
        case .haiku: return .sonnet
        case .sonnet: return .opus
        case .opus, .fable: return nil
        }
    }

    /// Name shown to the user.
    public var displayName: String {
        switch self {
        case .haiku: return "Haiku"
        case .sonnet: return "Sonnet"
        case .opus: return "Opus"
        case .fable: return "Fable"
        }
    }
}

/// What the user chose for model selection.
public enum ModelChoice: Equatable, Sendable {
    /// Swoop picks the tier itself, starting from the cheapest.
    case auto
    /// The user pinned one tier.
    case fixed(ModelTier)
}

/// A point in global display coordinates (origin at the top-left of the main display, CGEvent space).
public struct ScreenPoint: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A rectangle in global display coordinates (origin at the top-left of the main display).
public struct ScreenRect: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// The middle of the rectangle.
    public var center: ScreenPoint {
        ScreenPoint(x: x + width / 2, y: y + height / 2)
    }

    /// True when the point lies inside the rectangle. The left and top edges are included; the right and bottom edges are not.
    public func contains(_ p: ScreenPoint) -> Bool {
        p.x >= x && p.x < x + width && p.y >= y && p.y < y + height
    }
}

/// One on-screen element from the accessibility tree.
public struct UIElement: Equatable, Identifiable, Sendable {
    /// Number the model uses to refer to this element.
    public var id: Int
    /// Accessibility role, such as "AXButton".
    public var role: String
    /// Visible text or title of the element.
    public var label: String
    /// Current value. Always nil when `isSecure` is true, which is why neither can be changed after `init`.
    public let value: String?
    /// Where the element sits on screen.
    public var frame: ScreenRect
    /// Whether the element accepts input.
    public var isEnabled: Bool
    /// True for password and other secure fields. Their value is never kept.
    public let isSecure: Bool

    /// `isSecure` has no default, so a reader cannot forget it.
    public init(
        id: Int,
        role: String,
        label: String,
        value: String? = nil,
        frame: ScreenRect,
        isEnabled: Bool = true,
        isSecure: Bool
    ) {
        self.id = id
        self.role = role
        self.label = label
        self.value = isSecure ? nil : value
        self.frame = frame
        self.isEnabled = isEnabled
        self.isSecure = isSecure
    }
}

/// The app that owns the front window.
public struct AppInfo: Equatable, Sendable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// A text-and-structure view of the screen taken at one moment.
public struct ScreenSnapshot: Equatable, Sendable {
    /// Front app, if known.
    public var app: AppInfo?
    /// Title of the front window, if known.
    public var windowTitle: String?
    /// Elements in the front window.
    public var elements: [UIElement]
    /// The element with keyboard focus, if any.
    public var focused: UIElement?
    /// False when Accessibility is not granted, so `elements` may be empty.
    public var isAccessibilityAvailable: Bool
    /// True when the system has secure keyboard entry turned on.
    public var isSecureInputActive: Bool
    /// False when any part of the window could not be read, timed out or was cut off, and when Accessibility is not
    /// granted. Something missing from an incomplete snapshot may still be on the screen, a password field included,
    /// so "nothing risky was found" must then never count as safe.
    public var isComplete: Bool

    /// The three safety flags have no defaults, so a reader cannot forget them.
    public init(
        app: AppInfo? = nil,
        windowTitle: String? = nil,
        elements: [UIElement] = [],
        focused: UIElement? = nil,
        isAccessibilityAvailable: Bool,
        isSecureInputActive: Bool,
        isComplete: Bool
    ) {
        self.app = app
        self.windowTitle = windowTitle
        self.elements = elements
        self.focused = focused
        self.isAccessibilityAvailable = isAccessibilityAvailable
        self.isSecureInputActive = isSecureInputActive
        self.isComplete = isComplete
    }

    /// The element with the given id, if present.
    public func element(id: Int) -> UIElement? {
        elements.first { $0.id == id }
    }

    /// True when any secure element, the focused one included, contains the point, whatever else lies there. Use this to
    /// find out whether a click could land in a password field: `element(at:)` may return a smaller label inside it.
    public func hasSecureElement(at point: ScreenPoint) -> Bool {
        if let focused, focused.isSecure, focused.frame.contains(point) { return true }
        return elements.contains { $0.isSecure && $0.frame.contains(point) }
    }

    /// The smallest-area element whose frame contains the point. When areas are equal, a secure element wins, so that
    /// a password field is never hidden behind another element of the same size.
    public func element(at point: ScreenPoint) -> UIElement? {
        var best: UIElement?
        var bestArea = Double.infinity
        for element in elements where element.frame.contains(point) {
            let area = element.frame.width * element.frame.height
            if area < bestArea || (area == bestArea && element.isSecure && best?.isSecure != true) {
                best = element
                bestArea = area
            }
        }
        return best
    }
}

/// A JPEG of the screen, with the screen area it shows.
public struct ScreenImage: Equatable, Sendable {
    /// JPEG bytes.
    public var jpeg: Data
    /// Width of the JPEG in pixels.
    public var pixelWidth: Int
    /// Height of the JPEG in pixels.
    public var pixelHeight: Int
    /// The screen area the image shows, in global display coordinates.
    public var screenFrame: ScreenRect

    public init(jpeg: Data, pixelWidth: Int, pixelHeight: Int, screenFrame: ScreenRect) {
        self.jpeg = jpeg
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.screenFrame = screenFrame
    }

    /// Maps a pixel in the image to a global screen point.
    /// Returns nil when the pixel is outside the image, or when the image or `screenFrame` is empty or not finite.
    public func screenPoint(imageX: Double, imageY: Double) -> ScreenPoint? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        guard screenFrame.width > 0, screenFrame.height > 0 else { return nil }
        let width = Double(pixelWidth)
        let height = Double(pixelHeight)
        guard imageX >= 0, imageX < width, imageY >= 0, imageY < height else { return nil }
        let x = screenFrame.x + (imageX / width) * screenFrame.width
        let y = screenFrame.y + (imageY / height) * screenFrame.height
        guard x.isFinite, y.isFinite else { return nil }
        return ScreenPoint(x: x, y: y)
    }
}
