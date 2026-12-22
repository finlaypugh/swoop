import AppKit
import SwiftUI
import XCTest
@testable import SwoopDesign

@MainActor
final class ComponentTests: XCTestCase {
    func testStatusSymbolsExist() {
        for tone in StatusTone.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: tone.defaultSymbol, accessibilityDescription: nil))
        }
        XCTAssertEqual(Set(StatusTone.allCases.map(\.defaultSymbol)).count, StatusTone.allCases.count)
    }

    func testVoiceOverWording() {
        XCTAssertEqual(StatusTone.neutral.spoken("Ready"), "Ready")
        XCTAssertEqual(StatusTone.success.spoken("Done"), "Done")
        XCTAssertEqual(StatusTone.warning.spoken("Slow"), "Warning: Slow")
        XCTAssertEqual(StatusTone.danger.spoken("Stopped"), "Error: Stopped")
        XCTAssertEqual(ModelBadge.spokenLabel(name: "Haiku", detail: nil), "Model: Haiku")
        XCTAssertEqual(ModelBadge.spokenLabel(name: "Haiku", detail: "Auto"), "Model: Haiku, Auto")
        XCTAssertEqual(ClickMarker.spokenLabel(target: "Save"), "About to click Save")
        XCTAssertEqual(ClickMarker.spokenLabel(target: ""), "About to click here")
        XCTAssertEqual(ClickMarker.spokenLabel(target: nil), "About to click here")
    }

    func testClickMarkerKeepsItsSizeSoTheCentreIsTheClickPoint() {
        let size = NSHostingView(rootView: ClickMarker(target: "Save")).fittingSize
        XCTAssertEqual(size, CGSize(width: ClickMarker.diameter, height: ClickMarker.diameter))
    }

    func testLongConfirmationDetailScrolls() {
        XCTAssertFalse(ConfirmationCard.needsScrolling("Send one short message."))
        XCTAssertTrue(ConfirmationCard.needsScrolling(String(repeating: "a", count: 301)))
        XCTAssertTrue(ConfirmationCard.needsScrolling(String(repeating: "\n", count: 7)))

        let long = NSHostingView(rootView: card(detail: String(repeating: "word ", count: 2000)))
        XCTAssertLessThan(long.fittingSize.height, 400)
    }

    // MARK: Keyboard

    func testConfirmationShortcuts() {
        XCTAssertNil(ConfirmationCard.confirmShortcut)
        XCTAssertEqual(ConfirmationCard.cancelShortcut, .cancelAction)
    }

    /// Shows that `press` really reaches SwiftUI shortcuts, so the next test means something.
    func testReturnTriggersAnOrdinaryDefaultButton() {
        var count = 0
        let button = Button("Continue") { count += 1 }
            .buttonStyle(.swoopPrimary)
            .keyboardShortcut(.defaultAction)
        press(.returnKey, in: button)
        XCTAssertEqual(count, 1)
    }

    func testReturnAndEnterNeverConfirm() {
        var confirmed = 0
        for key in [Key.returnKey, .enter] {
            press(key, in: card(onConfirm: { confirmed += 1 }))
        }
        XCTAssertEqual(confirmed, 0)
    }

    func testEscapeCancels() {
        var confirmed = 0
        var cancelled = 0
        press(.escape, in: card(onConfirm: { confirmed += 1 }, onCancel: { cancelled += 1 }))
        XCTAssertEqual(confirmed, 0)
        XCTAssertEqual(cancelled, 1)
    }

    private func card(
        detail: String = "An example.",
        onConfirm: @escaping () -> Void = {},
        onCancel: @escaping () -> Void = {}
    ) -> ConfirmationCard {
        ConfirmationCard(
            title: "Send this message?",
            detail: detail,
            confirmTitle: "Send",
            onConfirm: onConfirm,
            onCancel: onCancel
        )
    }

    private enum Key {
        case returnKey, enter, escape

        var characters: String {
            switch self {
            case .returnKey: return "\r"
            case .enter: return "\u{3}"
            case .escape: return "\u{1b}"
            }
        }

        var code: UInt16 {
            switch self {
            case .returnKey: return 36
            case .enter: return 76
            case .escape: return 53
            }
        }
    }

    /// Hands a made-up key event straight to an off-screen window. Nothing is sent to the system.
    private func press<Content: View>(_ key: Key, in view: Content) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: key.characters,
            charactersIgnoringModifiers: key.characters,
            isARepeat: false,
            keyCode: key.code
        ) else {
            return XCTFail("could not make a key event")
        }
        if !host.performKeyEquivalent(with: event) {
            window.sendEvent(event)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        window.close()
    }
}
