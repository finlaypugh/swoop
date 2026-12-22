import AppKit
import SwiftUI
import XCTest
@testable import SwoopDesign

@MainActor
final class ConfirmationTests: XCTestCase {
    private var confirmed = 0
    private var cancelled = 0

    // MARK: Which answer counts

    func testOnlyTheFirstAnswerCounts() {
        let gate = shownGate()
        XCTAssertTrue(gate.accepts(.confirm, at: 10))
        XCTAssertFalse(gate.accepts(.confirm, at: 10))
        XCTAssertFalse(gate.accepts(.cancel, at: 11))

        let other = shownGate()
        XCTAssertTrue(other.accepts(.cancel, at: 0))
        XCTAssertFalse(other.accepts(.cancel, at: 10))
        XCTAssertFalse(other.accepts(.confirm, at: 10))
    }

    func testEarlyConfirmIsIgnoredButALaterOneWorks() {
        let gate = shownGate()
        XCTAssertFalse(gate.accepts(.confirm, at: -1), "made before the card was shown")
        XCTAssertFalse(gate.accepts(.confirm, at: 0.4))
        XCTAssertTrue(gate.accepts(.confirm, at: 0.6))
        XCTAssertFalse(AnswerGate().accepts(.confirm, at: 10), "not on screen yet")
    }

    func testShowingAgainRestartsTheDelayButKeepsTheAnswer() {
        let gate = shownGate()
        gate.cardShown(at: 9.8)
        XCTAssertFalse(gate.accepts(.confirm, at: 10))
        XCTAssertTrue(gate.accepts(.confirm, at: 11))
        gate.cardShown(at: 20)
        XCTAssertFalse(gate.accepts(.confirm, at: 30))
    }

    private func shownGate() -> AnswerGate {
        let gate = AnswerGate()
        gate.cardShown(at: 0)
        return gate
    }

    // MARK: Text

    func testScrollLimits() {
        XCTAssertFalse(ConfirmationLayout.needsScrolling(String(repeating: "a", count: 300)))
        XCTAssertTrue(ConfirmationLayout.needsScrolling(String(repeating: "a", count: 301)))
        XCTAssertFalse(ConfirmationLayout.needsScrolling(String(repeating: "\n", count: 6)))
        XCTAssertTrue(ConfirmationLayout.needsScrolling(String(repeating: "\n", count: 7)))
    }

    func testBlankText() {
        XCTAssertNil("".nilIfBlank)
        XCTAssertNil(" \n\t\u{200B}".nilIfBlank)
        XCTAssertEqual(" Send ".nilIfBlank, "Send")

        for blank in ["", " \n", "\u{3164}", "\u{2800}\u{2800}", "\u{202E}\u{3164} "] {
            let card = ConfirmationCard(
                title: blank, detail: blank, confirmTitle: blank, cancelTitle: blank, isDestructive: true,
                onConfirm: {}, onCancel: {}
            )
            XCTAssertEqual(card.wording.title, "Allow this action?")
            XCTAssertEqual(card.wording.detail, "Swoop did not say what this will do.")
            XCTAssertEqual(card.wording.confirmTitle, "Allow")
            XCTAssertEqual(card.cancelTitle, "Cancel")
        }
    }

    func testDirectionCharactersAreMarkedInAllText() {
        for hidden in ["\u{061C}", "\u{200E}", "\u{200F}", "\u{202A}", "\u{202E}", "\u{2066}", "\u{2069}"] {
            let text = "a\(hidden)b"
            let card = ConfirmationCard(
                title: text, detail: text, confirmTitle: text, cancelTitle: text, isDestructive: true,
                onConfirm: {}, onCancel: {}
            )
            let shown = [card.wording.title, card.wording.detail, card.wording.confirmTitle, card.cancelTitle]
            XCTAssertEqual(shown, Array(repeating: "a\u{FFFD}b", count: 4))
        }
        XCTAssertEqual("Café 日本 שלום 👩‍👧".markingDirectionControls, "Café 日本 שלום 👩‍👧")
    }

    // MARK: Keyboard

    func testShortcuts() {
        XCTAssertNil(ConfirmationCard.confirmShortcut)
        XCTAssertEqual(ConfirmationCard.cancelShortcut, .cancelAction)
    }

    /// Shows that the made-up Return key really reaches SwiftUI shortcuts.
    func testReturnTriggersAnOrdinaryDefaultButton() {
        let window = TestWindow(
            Button("Continue") { self.confirmed += 1 }
                .buttonStyle(.swoopPrimary)
                .keyboardShortcut(.defaultAction)
        )
        defer { window.close() }
        window.press(.returnKey)
        XCTAssertTrue(window.wait { self.confirmed == 1 }, window.state)
    }

    /// Shows that Return and Enter are left unhandled by a focused view that does not ignore them.
    func testAnOrdinaryFocusedViewLeavesReturnAndEnterUnhandled() {
        let window = TestWindow(FocusedView())
        defer { window.close() }
        window.press(.returnKey)
        window.press(.enter)
        XCTAssertTrue(window.wait { window.unhandledKeys == [.returnKey, .enter] }, "\(window.unhandledKeys)")
    }

    func testReturnEnterAndSpaceAnswerNothing() {
        let window = TestWindow(card())
        defer { window.close() }
        window.waitUntilConfirmWorks()
        window.press(.returnKey)
        window.press(.enter)
        window.press(.space)
        // Only Space is left over: the focused card swallowed Return and Enter.
        XCTAssertTrue(window.wait { window.unhandledKeys == [.space] }, "\(window.unhandledKeys) \(window.state)")
        XCTAssertEqual(confirmed, 0)
        XCTAssertEqual(cancelled, 0)

        // The card still works: none of those keys used up its one answer.
        window.press(.escape)
        XCTAssertTrue(window.wait { self.cancelled == 1 }, window.state)
        XCTAssertEqual(confirmed, 0)
    }

    func testClickingConfirmTwiceConfirmsOnce() {
        let window = fittedWindow(card())
        defer { window.close() }
        window.waitUntilConfirmWorks()
        clickConfirm(in: window)
        XCTAssertTrue(window.wait { self.confirmed == 1 }, window.state)
        clickConfirm(in: window)
        window.press(.escape)
        window.settle()
        XCTAssertEqual(confirmed, 1)
        XCTAssertEqual(cancelled, 0)
    }

    func testAnEarlyClickIsIgnoredEvenWhenHandledLate() {
        let start = ProcessInfo.processInfo.systemUptime
        let window = fittedWindow(card())
        defer { window.close() }
        checkOnlyALateClickConfirms(in: window, shownAfter: start)
    }

    func testShowingTheWindowAgainRestartsTheDelay() {
        let window = fittedWindow(card())
        defer { window.close() }
        window.waitUntilConfirmWorks()
        let start = ProcessInfo.processInfo.systemUptime
        window.becomeKey()
        checkOnlyALateClickConfirms(in: window, shownAfter: start)
    }

    func testChangedTextRestartsTheDelay() {
        let window = fittedWindow(card(requestID: 1))
        defer { window.close() }
        window.waitUntilConfirmWorks()
        let start = ProcessInfo.processInfo.systemUptime
        window.show(card(requestID: 1, detail: "Another one."))
        checkOnlyALateClickConfirms(in: window, shownAfter: start)
    }

    /// The card was shown at `start` or later, so a click made 0.4 seconds after `start` is too early.
    private func checkOnlyALateClickConfirms(
        in window: TestWindow<ConfirmationCard>, shownAfter start: TimeInterval, line: UInt = #line
    ) {
        window.waitUntilConfirmWorks()
        clickConfirm(in: window, at: start + 0.4)
        window.settle()
        XCTAssertEqual(confirmed, 0, line: line)
        clickConfirm(in: window)
        XCTAssertTrue(window.wait { self.confirmed == 1 }, window.state, line: line)
        XCTAssertEqual(cancelled, 0, line: line)
    }

    private func fittedWindow(_ card: ConfirmationCard) -> TestWindow<ConfirmationCard> {
        TestWindow(card, size: NSHostingView(rootView: card).fittingSize)
    }

    /// The main action sits in the bottom right corner of the card.
    private func clickConfirm(in window: TestWindow<ConfirmationCard>, at time: TimeInterval? = nil) {
        window.click(fromRight: Spacing.large + 20, fromBottom: Spacing.large + 12, at: time)
    }

    func testEscapeCancelsOnce() {
        let window = TestWindow(card())
        defer { window.close() }
        window.press(.escape)
        XCTAssertTrue(window.wait { self.cancelled == 1 }, window.state)
        window.press(.escape)
        window.settle()
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(confirmed, 0)
    }

    /// The same view shows a second request: it accepts a new answer, but not an early Confirm.
    func testANewRequestStartsAgain() {
        let window = fittedWindow(card(requestID: 1))
        defer { window.close() }
        window.press(.escape)
        XCTAssertTrue(window.wait { self.cancelled == 1 }, window.state)

        cancelled = 0
        let start = ProcessInfo.processInfo.systemUptime
        window.show(card(requestID: 2))
        checkOnlyALateClickConfirms(in: window, shownAfter: start)
    }

    func testARequestKeepsItsAnswerWhenItsTextChanges() {
        let window = fittedWindow(card(requestID: 1))
        defer { window.close() }
        window.press(.escape)
        XCTAssertTrue(window.wait { self.cancelled == 1 }, window.state)

        window.show(card(requestID: 1, detail: "Another one."))
        window.waitUntilConfirmWorks()
        clickConfirm(in: window)
        window.press(.escape)
        window.settle()
        XCTAssertEqual(confirmed, 0)
        XCTAssertEqual(cancelled, 1)
    }

    func testWithoutAnIDNewTextIsANewRequest() {
        let window = fittedWindow(card())
        defer { window.close() }
        window.press(.escape)
        XCTAssertTrue(window.wait { self.cancelled == 1 }, window.state)

        window.show(card(detail: "Another one."))
        window.settle()
        window.press(.escape)
        XCTAssertTrue(window.wait { self.cancelled == 2 }, window.state)
        XCTAssertEqual(confirmed, 0)
    }

    // MARK: Helpers

    private func card(
        requestID: Int? = nil,
        title: String = "Send this message?",
        detail: String = "An example.",
        confirmTitle: String = "Send"
    ) -> ConfirmationCard {
        ConfirmationCard(
            requestID: requestID,
            title: title,
            detail: detail,
            confirmTitle: confirmTitle,
            isDestructive: false,
            onConfirm: { self.confirmed += 1 },
            onCancel: { self.cancelled += 1 }
        )
    }
}

private struct FocusedView: View {
    @FocusState private var isFocused: Bool

    var body: some View {
        Text("Example")
            .focusable(interactions: .edit)
            .focused($isFocused)
            .onAppear { isFocused = true }
    }
}
