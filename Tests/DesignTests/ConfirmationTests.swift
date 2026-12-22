import AppKit
import SwiftUI
import XCTest
@testable import SwoopDesign

@MainActor
final class ConfirmationTests: XCTestCase {
    private var confirmed = 0
    private var cancelled = 0
    /// Return and Enter presses that got past the view under test.
    private var escapedReturns = 0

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
        XCTAssertFalse(gate.accepts(.confirm, at: AnswerGate.confirmDelay - 0.01))
        XCTAssertTrue(gate.accepts(.confirm, at: AnswerGate.confirmDelay))
        XCTAssertFalse(AnswerGate().accepts(.confirm, at: 10), "not on screen yet")
    }

    func testAppearingAgainDoesNotRestartTheDelay() {
        let gate = shownGate()
        gate.cardAppeared(at: 9.9)
        XCTAssertTrue(gate.accepts(.confirm, at: 10))
    }

    private func shownGate() -> AnswerGate {
        let gate = AnswerGate()
        gate.cardAppeared(at: 0)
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

        // A blank card is drawn with the fallback wording, so it is as big as one that spells it out.
        let blank = NSHostingView(rootView: card(title: " ", detail: "", confirmTitle: "\n"))
        let spelledOut = NSHostingView(rootView: card(
            title: "Allow this action?",
            detail: "Swoop did not say what this will do.",
            confirmTitle: "Allow"
        ))
        XCTAssertEqual(blank.fittingSize, spelledOut.fittingSize)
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

    /// Shows that Return and Enter reach a focused view's parents when nothing ignores them.
    func testReturnAndEnterPassAnOrdinaryFocusedButton() {
        let window = TestWindow(countingReturns(FocusedButton()))
        defer { window.close() }
        window.press(.returnKey)
        XCTAssertTrue(window.wait { self.escapedReturns == 1 }, window.state)
        window.press(.enter)
        XCTAssertTrue(window.wait { self.escapedReturns == 2 }, window.state)
    }

    func testReturnAndEnterDoNothingEvenWithConfirmFocused() {
        for focus in [ConfirmationCard.Field.confirm, .cancel] {
            confirmed = 0
            cancelled = 0
            let window = TestWindow(countingReturns(card(focus: focus)))
            window.waitUntilConfirmWorks()
            window.press(.returnKey)
            window.press(.enter)
            window.settle()
            XCTAssertEqual(confirmed, 0)
            XCTAssertEqual(cancelled, 0)
            XCTAssertEqual(escapedReturns, 0, "the card let Return through")

            // The focus really was where this test says, so Return had something to press.
            window.press(.space)
            XCTAssertTrue(window.wait { self.confirmed + self.cancelled == 1 }, window.state)
            XCTAssertEqual(confirmed, focus == .confirm ? 1 : 0)
            window.close()
        }
    }

    func testConfirmingCallsConfirmOnceAndNeverCancel() {
        let window = TestWindow(card(focus: .confirm))
        defer { window.close() }
        window.waitUntilConfirmWorks()
        window.press(.space)
        XCTAssertTrue(window.wait { self.confirmed == 1 }, window.state)
        window.press(.space)
        window.press(.escape)
        window.settle()
        XCTAssertEqual(confirmed, 1)
        XCTAssertEqual(cancelled, 0)
    }

    func testClickingConfirmTwiceConfirmsOnce() {
        let view = card()
        let window = TestWindow(view, size: NSHostingView(rootView: view).fittingSize)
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

    /// The main action sits in the bottom right corner of the card.
    private func clickConfirm<Content: View>(in window: TestWindow<Content>) {
        window.click(fromRight: Spacing.large + 20, fromBottom: Spacing.large + 12)
    }

    func testSpaceCancelsBecauseCancelStartsFocused() {
        let window = TestWindow(card())
        defer { window.close() }
        window.press(.space)
        XCTAssertTrue(window.wait { self.cancelled == 1 }, window.state)
        XCTAssertEqual(confirmed, 0)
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

    /// The same view shows a second request: it must accept a new answer and must not confirm early.
    func testANewRequestStartsAgain() {
        let window = TestWindow(card(requestID: 1))
        defer { window.close() }
        window.press(.escape)
        XCTAssertTrue(window.wait { self.cancelled == 1 }, window.state)

        window.show(card(requestID: 2))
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
        confirmTitle: String = "Send",
        focus: ConfirmationCard.Field = .cancel
    ) -> ConfirmationCard {
        var card = ConfirmationCard(
            requestID: requestID,
            title: title,
            detail: detail,
            confirmTitle: confirmTitle,
            isDestructive: false,
            onConfirm: { self.confirmed += 1 },
            onCancel: { self.cancelled += 1 }
        )
        card.initialFocus = focus
        return card
    }

    private func countingReturns<Content: View>(_ view: Content) -> some View {
        view.onKeyPress(keys: [.return, KeyEquivalent("\u{3}")]) { _ in
            self.escapedReturns += 1
            return .handled
        }
    }
}

private struct FocusedButton: View {
    @FocusState private var isFocused: Bool

    var body: some View {
        Button("Example") {}
            .buttonStyle(.swoopSecondary)
            .focused($isFocused)
            .onAppear { isFocused = true }
    }
}
