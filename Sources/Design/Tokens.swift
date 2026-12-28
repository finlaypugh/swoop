import SwiftUI

/// Distances between and inside views. Use these instead of raw numbers.
public enum Spacing {
    /// Inside compact items such as badges.
    public static let small: CGFloat = 4
    /// Between related items, such as a row's icon and its text.
    public static let medium: CGFloat = 8
    /// Inside cards and between groups.
    public static let large: CGFloat = 16
    /// Between sections.
    public static let extraLarge: CGFloat = 24
}

/// Corner radii. All corners use the continuous curve.
public enum Radius {
    public static let control: CGFloat = 8
    public static let panel: CGFloat = 20
    /// The command bar, which floats like a soft pill.
    public static let pill: CGFloat = 26
}

/// System font styles by role.
public enum Typography {
    /// Text typed or spoken into the command bar.
    public static let command = Font.title3
    /// Card and section titles.
    public static let title = Font.title3.weight(.semibold)
    public static let body = Font.body
    /// Badges and supporting text. This is the system callout style, because the system caption style is
    /// small for text the user has to read.
    public static let caption = Font.callout
}

/// A soft shadow.
public struct Elevation: Equatable, Sendable {
    public let opacity: Double
    public let radius: CGFloat
    public let y: CGFloat

    /// Floating panels and cards. Reaches at most `Spacing.extraLarge` past the edge.
    public static let panel = Elevation(opacity: 0.18, radius: 16, y: 8)
    /// Small floating items such as the click marker.
    public static let marker = Elevation(opacity: 0.35, radius: 3, y: 1)
}

extension View {
    public func elevation(_ elevation: Elevation) -> some View {
        shadow(color: .black.opacity(elevation.opacity), radius: elevation.radius, y: elevation.y)
    }
}

/// The animations Swoop uses. Apply them with `motion(_:value:)`, or pass them through
/// `animation(_:reduceMotion:)`, so that Reduce Motion is respected; using one directly skips that check.
public enum Motion {
    /// Hover, press and other direct feedback.
    public static let quick = Animation.easeOut(duration: 0.15)
    /// Views appearing, leaving or resizing.
    public static let standard = Animation.easeInOut(duration: 0.25)
    /// One breath of the ring that shows the microphone is on.
    public static let breathing = Animation.easeInOut(duration: 0.9)
    /// The click marker's repeating pulse.
    public static let pulse = Animation.easeOut(duration: 1).repeatForever(autoreverses: false)

    /// The animation to use, or nil when Reduce Motion is on.
    public static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

extension View {
    /// Like `animation(_:value:)`, but when Reduce Motion is on the change happens at once, even if an outer
    /// view asked for an animation.
    public func motion<Value: Equatable>(_ animation: Animation = Motion.standard, value: Value) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }
}

private struct MotionModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: Value

    func body(content: Content) -> some View {
        content.animation(Motion.animation(animation, reduceMotion: reduceMotion), value: value)
    }
}
