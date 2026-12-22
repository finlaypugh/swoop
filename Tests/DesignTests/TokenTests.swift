import AppKit
import SwiftUI
import XCTest
@testable import SwoopDesign

final class TokenTests: XCTestCase {
    func testSpacingScale() {
        XCTAssertEqual([Spacing.small, Spacing.medium, Spacing.large, Spacing.extraLarge], [4, 8, 16, 24])
    }

    func testReduceMotionRemovesEveryAnimation() {
        for animation in [Motion.quick, Motion.standard, Motion.pulse] {
            XCTAssertNil(Motion.animation(animation, reduceMotion: true))
            XCTAssertEqual(Motion.animation(animation, reduceMotion: false), animation)
        }
    }

    func testContrastMatchesKnownValues() {
        XCTAssertEqual(RGB.white.contrast(with: .black), 21, accuracy: 0.001)
        XCTAssertEqual(RGB.black.contrast(with: .white), 21, accuracy: 0.001)
        XCTAssertEqual(RGB.white.contrast(with: .white), 1, accuracy: 0.001)
        // #767676 is the well-known lightest grey that passes on white; #777777 just fails.
        XCTAssertEqual(RGB(hex: 0x767676).contrast(with: .white), 4.54, accuracy: 0.01)
        XCTAssertLessThan(RGB(hex: 0x777777).contrast(with: .white), 4.5)
    }

    func testCompositing() {
        XCTAssertEqual(RGB.white.composited(over: .black, opacity: 1), .white)
        XCTAssertEqual(RGB.white.composited(over: .black, opacity: 0), .black)
        XCTAssertEqual(RGB.white.composited(over: .black, opacity: 0.25).green, 0.25, accuracy: 0.001)
    }

    /// Even if the blur let pure black or white straight through, text must stay readable.
    func testTextColoursPassOverAnyBackdrop() {
        let colours = [
            "secondaryText": Palette.secondaryText,
            "success": Palette.success,
            "warning": Palette.warning,
            "danger": Palette.danger,
        ]
        for (name, colour) in colours {
            for backdrop in [RGB.black, .white] {
                let light = Palette.surface.light.composited(over: backdrop, opacity: Palette.surfaceOpacity)
                let dark = Palette.surface.dark.composited(over: backdrop, opacity: Palette.surfaceOpacity)
                XCTAssertGreaterThanOrEqual(colour.light.contrast(with: light), 4.5, "\(name), light")
                XCTAssertGreaterThanOrEqual(colour.dark.contrast(with: dark), 4.5, "\(name), dark")
            }
        }
    }

    func testDangerFillPassesWithWhiteText() {
        XCTAssertGreaterThanOrEqual(Palette.dangerFill.contrast(with: .white), 4.5)
    }

    func testAccentIsDarkenedOnlyWhenNeeded() {
        for hex: UInt32 in [0x007AFF, 0xFFCC00, 0xFF9500, 0x34C759, 0x8E8E93, 0xFFFFFF] {
            let fill = RGB(hex: hex).darkenedForWhiteText()
            XCTAssertGreaterThanOrEqual(fill.contrast(with: .white), 4.5, String(hex, radix: 16))
            XCTAssertLessThan(fill.contrast(with: .white), 5, "darker than needed: \(String(hex, radix: 16))")
        }
        let navy = RGB(hex: 0x003366)
        XCTAssertEqual(navy.darkenedForWhiteText(), navy)
    }

    func testSystemAccentFillPassesInLightAndDark() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            XCTAssertGreaterThanOrEqual(Palette.accentFill(for: appearance).contrast(with: .white), 4.5)
        }
    }

    func testAdaptiveColourFollowsAppearance() throws {
        let colour = NSColor(Palette.surface.color)
        for (name, expected) in [(NSAppearance.Name.aqua, Palette.surface.light), (.darkAqua, Palette.surface.dark)] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            var red: CGFloat?
            appearance.performAsCurrentDrawingAppearance {
                red = colour.usingColorSpace(.sRGB)?.redComponent
            }
            XCTAssertEqual(Double(try XCTUnwrap(red)), expected.red, accuracy: 0.005)
        }
    }
}
