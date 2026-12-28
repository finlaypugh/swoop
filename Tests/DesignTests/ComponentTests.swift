import AppKit
import SwiftUI
import XCTest
@testable import SwoopDesign

@MainActor
final class ComponentTests: XCTestCase {
    func testStatusSymbols() {
        for tone in StatusTone.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: tone.defaultSymbol, accessibilityDescription: nil))
            XCTAssertEqual(StatusRow.resolvedSymbol(nil, tone: tone), tone.defaultSymbol)
            XCTAssertEqual(StatusRow.resolvedSymbol("eye", tone: tone), "eye")
            XCTAssertEqual(StatusRow.resolvedSymbol("not.a.real.symbol", tone: tone), tone.defaultSymbol)
        }
        XCTAssertEqual(Set(StatusTone.allCases.map(\.defaultSymbol)).count, StatusTone.allCases.count)
    }

    func testToneColours() {
        XCTAssertEqual(StatusTone.neutral.color, SwoopColor.secondaryText)
        XCTAssertEqual(StatusTone.success.color, SwoopColor.success)
        XCTAssertEqual(StatusTone.warning.color, SwoopColor.warning)
        XCTAssertEqual(StatusTone.danger.color, SwoopColor.danger)
        XCTAssertNotEqual(StatusTone.success.color, StatusTone.danger.color)
    }

    func testDestructiveButtonsLookDestructive() {
        XCTAssertEqual(PrimaryButtonStyle.fill(for: .destructive), SwoopColor.dangerFill)
        XCTAssertEqual(PrimaryButtonStyle.fill(for: nil), SwoopColor.accentFill)
        XCTAssertEqual(PrimaryButtonStyle.fill(for: .cancel), SwoopColor.accentFill)
        XCTAssertEqual(SecondaryButtonStyle.foreground(for: .destructive), SwoopColor.danger)
        XCTAssertEqual(SecondaryButtonStyle.foreground(for: nil), SwoopColor.text)
        XCTAssertNotEqual(SwoopColor.dangerFill, SwoopColor.accentFill)
    }

    func testIncreaseContrastStrengthensBorders() {
        XCTAssertEqual(SwoopColor.border(.increased), SwoopColor.text)
        XCTAssertEqual(SwoopColor.border(.standard), SwoopColor.border)
    }

    func testVoiceOverWording() {
        XCTAssertEqual(StatusTone.neutral.spoken("Ready"), "Ready")
        XCTAssertEqual(StatusTone.success.spoken("Done"), "Done")
        XCTAssertEqual(StatusTone.warning.spoken("Slow"), "Warning: Slow")
        XCTAssertEqual(StatusTone.danger.spoken("Stopped"), "Error: Stopped")
        XCTAssertEqual(ModelBadge.spokenLabel(name: "Haiku", detail: "Auto"), "Model: Haiku, Auto")
        for blank in [nil, "", "  "] {
            XCTAssertEqual(ModelBadge.spokenLabel(name: "Haiku", detail: blank), "Model: Haiku")
        }
        XCTAssertEqual(ClickMarker.spokenLabel(target: " Save\n"), "About to click Save")
        for blank in [nil, "", " \n ", "\u{200B}"] {
            XCTAssertEqual(ClickMarker.spokenLabel(target: blank), "About to click here")
        }
    }

    func testHeardWordsSayThatTheMicrophoneIsOn() {
        XCTAssertEqual(HeardText.spokenLabel("open the example app"), "Microphone on. open the example app")
    }

    func testStateOrbKeepsItsSizeInEveryState() {
        for activity in [StateOrb.Activity.still, .working, .listening] {
            let size = NSHostingView(rootView: StateOrb(symbol: nil, activity: activity)).fittingSize
            XCTAssertEqual(size, CGSize(width: StateOrb.diameter, height: StateOrb.diameter))
        }
    }

    func testClickMarkerRingIsCentredInItsFixedSize() throws {
        let size = NSHostingView(rootView: ClickMarker(target: "Save")).fittingSize
        XCTAssertEqual(size, CGSize(width: ClickMarker.diameter, height: ClickMarker.diameter))

        let bitmap = try render(ClickMarker(target: "Save"))
        // The ring is solid; its shadow and dark outline are not.
        let ring = try XCTUnwrap(bounds(in: bitmap) { $0.alphaComponent > 0.9 })
        XCTAssertGreaterThan(ring.width, CGFloat(bitmap.pixelsWide) / 2)
        XCTAssertEqual(ring.midX, CGFloat(bitmap.pixelsWide) / 2, accuracy: 1)
        XCTAssertEqual(ring.midY, CGFloat(bitmap.pixelsHigh) / 2, accuracy: 1)
    }

    // MARK: Rendering

    private func render<Content: View>(_ view: Content) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    }

    /// The smallest rectangle, in pixels from the top left, holding every matching pixel.
    private func bounds(in bitmap: NSBitmapImageRep, where matches: (NSColor) -> Bool) -> CGRect? {
        var result: CGRect?
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let colour = bitmap.colorAt(x: x, y: y), matches(colour) else { continue }
                let pixel = CGRect(x: x, y: y, width: 1, height: 1)
                result = result?.union(pixel) ?? pixel
            }
        }
        return result
    }

    func testConfirmButtonStaysInsideTheCardWithAnyText() throws {
        let long = String(repeating: "word ", count: 2000)
        let tall = String(repeating: "x\n", count: 500)
        let cases = [
            ("short", "Delete?", "An example.", "Delete"),
            ("long detail", "Delete?", long, "Delete"),
            ("long title", long, "An example.", "Delete"),
            ("long button", "Delete?", "An example.", long),
            ("tall everything", tall, tall, tall),
        ]
        for (name, title, detail, confirm) in cases {
            let card = ConfirmationCard(
                title: title, detail: detail, confirmTitle: confirm, isDestructive: true, onConfirm: {}, onCancel: {}
            )
            let size = NSHostingView(rootView: card).fittingSize
            XCTAssertEqual(size.width, ConfirmationLayout.contentWidth + 2 * Spacing.large, name)
            XCTAssertLessThan(size.height, 340, name)

            let window = TestWindow(card, size: size)
            defer { window.close() }
            let bitmap = try XCTUnwrap(window.bitmap())
            let scale = CGFloat(bitmap.pixelsWide) / size.width
            let button = try XCTUnwrap(bounds(in: bitmap) { isDangerFill($0, in: bitmap.colorSpace) }, name)
            XCTAssertEqual(button.maxX / scale, size.width - Spacing.large, accuracy: 2, name)
            XCTAssertEqual(button.maxY / scale, size.height - Spacing.large, accuracy: 2, name)
            // Room is left for Cancel.
            XCTAssertGreaterThan(button.minX / scale, Spacing.large + 60, name)
        }
    }

    /// The bitmap's numbers may be sRGB ones or ones converted for the display, so either counts.
    private func isDangerFill(_ colour: NSColor, in space: NSColorSpace) -> Bool {
        let raw = Palette.dangerFill
        let converted = raw.nsColor.usingColorSpace(space)
        let candidates = [(raw.red, raw.green, raw.blue)]
            + (converted.map { [(Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent))] } ?? [])
        return candidates.contains { red, green, blue in
            abs(Double(colour.redComponent) - red) < 0.05
                && abs(Double(colour.greenComponent) - green) < 0.05
                && abs(Double(colour.blueComponent) - blue) < 0.05
        }
    }
}
