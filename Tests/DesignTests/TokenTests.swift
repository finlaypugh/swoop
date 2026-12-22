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
        for name in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            XCTAssertGreaterThanOrEqual(Palette.accentFill(for: appearance).contrast(with: .white), 4.5)
            // The real accent converts, so the fallback is not what was just tested.
            let accent = try XCTUnwrap(resolve(.controlAccentColor, in: name))
            XCTAssertEqual(Palette.accentFill(for: appearance), accent.rgb.darkenedForWhiteText())
        }
    }

    func testSystemColourConversion() throws {
        let known = try XCTUnwrap(RGB(NSColor(srgbRed: 0.9, green: 0.5, blue: 0.1, alpha: 1)))
        assertEqual(known, RGB(red: 0.9, green: 0.5, blue: 0.1))
        let converted = try XCTUnwrap(RGB(NSColor(deviceCyan: 0, magenta: 0, yellow: 0, black: 0, alpha: 1)))
        XCTAssertGreaterThan(converted.luminance, 0.9)
        XCTAssertNil(RGB(NSColor(patternImage: NSImage(size: NSSize(width: 1, height: 1)))))
    }

    func testAdaptiveColourFollowsAppearance() throws {
        for colour in [Palette.danger, Palette.success, Palette.surface] {
            let light = try XCTUnwrap(resolve(NSColor(colour.color), in: .aqua))
            let dark = try XCTUnwrap(resolve(NSColor(colour.color), in: .darkAqua))
            assertEqual(light.rgb, colour.light)
            assertEqual(dark.rgb, colour.dark)
        }
    }

    func testButtonTextPassesAtRestHoveredAndPressed() throws {
        let light = try XCTUnwrap(resolve(.labelColor, in: .aqua))
        let dark = try XCTUnwrap(resolve(.labelColor, in: .darkAqua))
        for opacity in [0, Palette.hoverOpacity, Palette.pressedOpacity] {
            let onLight = Palette.secondaryShade.light.composited(over: Palette.surface.light, opacity: opacity)
            let onDark = Palette.secondaryShade.dark.composited(over: Palette.surface.dark, opacity: opacity)
            for (label, fill) in [(light, onLight), (dark, onDark)] {
                let text = label.rgb.composited(over: fill, opacity: label.alpha)
                XCTAssertGreaterThanOrEqual(text.contrast(with: fill), 4.5)
            }
            XCTAssertGreaterThanOrEqual(Palette.danger.light.contrast(with: onLight), 4.5)
            XCTAssertGreaterThanOrEqual(Palette.danger.dark.contrast(with: onDark), 4.5)

            for fill in [Palette.dangerFill, Palette.fallbackAccent.darkenedForWhiteText()] {
                let shaded = RGB.black.composited(over: fill, opacity: opacity)
                XCTAssertGreaterThanOrEqual(shaded.contrast(with: .white), 4.5)
            }
        }
    }

    func testPanelTextPassesOverAnyBackdrop() throws {
        for (name, surface) in [(NSAppearance.Name.aqua, Palette.surface.light), (.darkAqua, Palette.surface.dark)] {
            let label = try XCTUnwrap(resolve(.labelColor, in: name))
            for backdrop in [RGB.black, .white] {
                let panel = surface.composited(over: backdrop, opacity: Palette.surfaceOpacity)
                let text = label.rgb.composited(over: panel, opacity: label.alpha)
                XCTAssertGreaterThanOrEqual(text.contrast(with: panel), 4.5)
            }
        }
    }

    func testHoverAndPressShowInBothAppearances() {
        for (shade, surface) in [
            (Palette.secondaryShade.light, Palette.surface.light),
            (Palette.secondaryShade.dark, Palette.surface.dark),
        ] {
            let hovered = shade.composited(over: surface, opacity: Palette.hoverOpacity)
            let pressed = shade.composited(over: surface, opacity: Palette.pressedOpacity)
            XCTAssertGreaterThan(hovered.contrast(with: surface), 1.15)
            XCTAssertGreaterThan(pressed.contrast(with: hovered), 1.15)
        }
    }

    func testPanelShadowFitsInTheAdvisedMargin() {
        XCTAssertLessThanOrEqual(Elevation.panel.radius + Elevation.panel.y, Spacing.extraLarge)
    }

    // MARK: Helpers

    private let appearances = [NSAppearance.Name.aqua, .darkAqua]

    private func resolve(_ colour: NSColor, in name: NSAppearance.Name) -> (rgb: RGB, alpha: Double)? {
        var result: (rgb: RGB, alpha: Double)?
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            guard let converted = colour.usingColorSpace(.sRGB), let rgb = RGB(converted) else { return }
            result = (rgb, Double(converted.alphaComponent))
        }
        return result
    }

    private func assertEqual(_ actual: RGB, _ expected: RGB, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.red, expected.red, accuracy: 0.005, "red", file: file, line: line)
        XCTAssertEqual(actual.green, expected.green, accuracy: 0.005, "green", file: file, line: line)
        XCTAssertEqual(actual.blue, expected.blue, accuracy: 0.005, "blue", file: file, line: line)
    }
}
