import AppKit
import SwiftUI

/// An opaque sRGB colour with the WCAG contrast maths. Components run from 0 to 1.
struct RGB: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    static let white = RGB(hex: 0xFFFFFF)
    static let black = RGB(hex: 0x000000)

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Nil when the colour cannot be converted to sRGB. Transparency is dropped.
    init?(_ color: NSColor) {
        guard let converted = color.usingColorSpace(.sRGB) else { return nil }
        red = Double(converted.redComponent)
        green = Double(converted.greenComponent)
        blue = Double(converted.blueComponent)
    }

    init(hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio, from 1 to 21.
    func contrast(with other: RGB) -> Double {
        let lighter = max(luminance, other.luminance)
        let darker = min(luminance, other.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// This colour drawn at `opacity` on top of `background`.
    func composited(over background: RGB, opacity: Double) -> RGB {
        func mix(_ top: Double, _ bottom: Double) -> Double { top * opacity + bottom * (1 - opacity) }
        return RGB(
            red: mix(red, background.red),
            green: mix(green, background.green),
            blue: mix(blue, background.blue)
        )
    }

    /// This colour, darkened only as far as white text on it needs.
    func darkenedForWhiteText() -> RGB {
        var opacity = 1.0
        var result = self
        while result.contrast(with: .white) < Palette.minimumContrast {
            opacity -= 0.02
            result = composited(over: .black, opacity: opacity)
        }
        return result
    }

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}

/// A colour with a light and a dark value.
struct AdaptiveRGB: Equatable, Sendable {
    let light: RGB
    let dark: RGB

    var color: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.isDark ? dark.nsColor : light.nsColor
        })
    }
}

extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

/// Raw values behind `SwoopColor`. The tests check the text colours on panels and on buttons, including
/// hovered and pressed ones.
enum Palette {
    /// WCAG AA for normal text.
    static let minimumContrast = 4.5

    static let surface = AdaptiveRGB(light: RGB(hex: 0xF6F6F6), dark: RGB(hex: 0x1E1E1E))
    /// Opacity of `surface` over the blur. High enough that text stays readable over any backdrop.
    static let surfaceOpacity = 0.8

    static let secondaryText = AdaptiveRGB(light: RGB(hex: 0x4B4B50), dark: RGB(hex: 0xC7C7CC))
    static let success = AdaptiveRGB(light: RGB(hex: 0x0A5C2B), dark: RGB(hex: 0x7FE09A))
    static let warning = AdaptiveRGB(light: RGB(hex: 0x7A3E00), dark: RGB(hex: 0xFFC266))
    static let danger = AdaptiveRGB(light: RGB(hex: 0x9C1010), dark: RGB(hex: 0xFFB3AB))

    /// Laid over a secondary button on hover and press: darker in light mode, lighter in dark mode.
    static let secondaryShade = AdaptiveRGB(light: .black, dark: .white)
    static let hoverOpacity = 0.08
    static let pressedOpacity = 0.2

    /// Used if the system accent cannot be converted to sRGB.
    static let fallbackAccent = RGB(hex: 0x007AFF)
    /// Fill behind white text on a destructive button, in both appearances.
    static let dangerFill = RGB(hex: 0xB3261E)

    static func accentFill(for appearance: NSAppearance) -> RGB {
        var accent = fallbackAccent
        appearance.performAsCurrentDrawingAppearance {
            if let system = RGB(.controlAccentColor) { accent = system }
        }
        return accent.darkenedForWhiteText()
    }
}

/// Colours by meaning. Text colours reach 4.5:1 on `FloatingPanel` in light and dark.
public enum SwoopColor {
    public static let text = Color.primary
    public static let secondaryText = Palette.secondaryText.color
    /// The user's accent colour. Its contrast is not checked (yellow is faint on a light panel), so use it
    /// only for decoration, never for text or for an icon that carries meaning by itself.
    public static let accent = Color.accentColor
    /// The user's accent colour, darkened where needed so white text on it is readable.
    public static let accentFill = Color(nsColor: NSColor(name: nil) { appearance in
        Palette.accentFill(for: appearance).nsColor
    })
    public static let success = Palette.success.color
    public static let warning = Palette.warning.color
    public static let danger = Palette.danger.color
    /// Background for a destructive button with white text.
    public static let dangerFill = Color(nsColor: Palette.dangerFill.nsColor)
    public static let surface = Palette.surface.color
    public static let border = Color(nsColor: .separatorColor)

    /// The border to draw, which is much stronger when Increase Contrast is on.
    static func border(_ contrast: ColorSchemeContrast) -> Color {
        contrast == .increased ? text : border
    }
}

/// Outlines a shape, following the Increase Contrast setting.
struct AdaptiveBorder<Outline: InsettableShape>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: Outline
    /// Draw nothing unless Increase Contrast is on, for shapes whose fill is already clear.
    var onlyWhenIncreased = false

    var body: some View {
        shape
            .strokeBorder(onlyWhenIncreased && contrast != .increased ? Color.clear : SwoopColor.border(contrast))
            .allowsHitTesting(false)
    }
}
