import AppKit
import SwoopShared
import XCTest
@testable import SwoopInterface

/// The real windows, with made-up content.
@MainActor
final class WindowTests: XCTestCase {
    private func makeWindows() throws -> (AssistantViewModel, AppKitWindows) {
        _ = NSApplication.shared
        _ = try XCTUnwrap(NSScreen.screens.first, "needs a display")
        let model = AssistantViewModel()
        return (model, AppKitWindows(model: model))
    }

    /// The middle of the command bar, as the App would give it.
    private func middle(of bar: NSPanel) throws -> ScreenPoint {
        let height = try XCTUnwrap(NSScreen.screens.first).frame.height
        return ScreenPoint(x: Double(bar.frame.midX), y: Double(height - bar.frame.midY))
    }

    func testTheBarStaysAwayFromTheMarkerWhateverAsksForIt() throws {
        let (_, windows) = try makeWindows()
        windows.showCommandBar(takingKeyboard: false)
        let bar = try XCTUnwrap(windows.bar)
        XCTAssertTrue(bar.isVisible)
        windows.showMarker(at: try middle(of: bar), label: "Example")
        XCTAssertFalse(bar.isVisible)
        windows.showCommandBar(takingKeyboard: true)
        windows.releaseKeyboard()
        XCTAssertFalse(bar.isVisible)
        XCTAssertTrue(windows.isCommandBarVisible)
        windows.hideMarker()
        XCTAssertTrue(bar.isVisible)
        windows.hideCommandBar()
        XCTAssertFalse(bar.isVisible)
    }

    func testAMarkerElsewhereLeavesTheBar() throws {
        let (_, windows) = try makeWindows()
        windows.showCommandBar(takingKeyboard: false)
        windows.showMarker(at: ScreenPoint(x: 1, y: 1), label: "Example")
        XCTAssertEqual(windows.bar?.isVisible, true)
        XCTAssertEqual(windows.marker?.ignoresMouseEvents, true)
        XCTAssertEqual(windows.marker?.canBecomeKey, false)
        windows.hideMarker()
        XCTAssertEqual(windows.marker?.isVisible, false)
        windows.hideCommandBar()
    }

    func testTheBarCannotTakeTheKeyboardDuringATask() throws {
        let (model, windows) = try makeWindows()
        windows.showCommandBar(takingKeyboard: false)
        let bar = try XCTUnwrap(windows.bar)
        XCTAssertTrue(bar.canBecomeKey)
        for status in [AssistantStatus.thinking, .acting("Typing"), .awaitingConfirmation(exampleRequest())] {
            model.apply(status: status)
            XCTAssertFalse(bar.canBecomeKey)
        }
        model.apply(status: .paused(""))
        XCTAssertTrue(bar.canBecomeKey)
        windows.hideCommandBar()
    }

    func testTheBarGrowsDownwardsWithItsContent() async throws {
        let (model, windows) = try makeWindows()
        windows.showCommandBar(takingKeyboard: false)
        let bar = try XCTUnwrap(windows.bar)
        let isMeasured = await until { bar.frame.height != 320 }
        XCTAssertTrue(isMeasured)
        let top = bar.frame.maxY
        let height = bar.frame.height
        model.apply(status: .finished(String(repeating: "Example words. ", count: 25)))
        model.notify("An example notice that is shown below the status.")
        let hasGrown = await until { bar.frame.height > height + 40 }
        XCTAssertTrue(hasGrown)
        XCTAssertEqual(bar.frame.maxY, top, accuracy: 1)
        windows.hideCommandBar()
    }

    func testEachQuestionHasItsOwnWindowAboveTheBar() throws {
        let (_, windows) = try makeWindows()
        windows.showCommandBar(takingKeyboard: false)
        windows.showConfirmation(exampleRequest())
        let first = try XCTUnwrap(windows.card)
        XCTAssertTrue(first.isVisible)
        XCTAssertTrue(first.canBecomeKey)
        XCTAssertGreaterThan(first.level.rawValue, try XCTUnwrap(windows.bar).level.rawValue)
        windows.showConfirmation(exampleRequest())
        let second = try XCTUnwrap(windows.card)
        XCTAssertFalse(first === second)
        XCTAssertFalse(first.isVisible)
        windows.hideConfirmation()
        XCTAssertFalse(second.isVisible)
        XCTAssertNil(windows.card)
        windows.hideCommandBar()
    }

    func testABarOffScreenComesBackWhenDisplaysChange() throws {
        let (_, windows) = try makeWindows()
        windows.showCommandBar(takingKeyboard: false)
        let bar = try XCTUnwrap(windows.bar)
        let home = bar.frame.origin
        bar.setFrameOrigin(CGPoint(x: -9000, y: -9000))
        windows.displaysChanged()
        XCTAssertEqual(bar.frame.origin.x, home.x, accuracy: 1)
        windows.hideCommandBar()
    }

    func testOnScreenCheck() {
        let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
        XCTAssertTrue(
            ScreenGeometry.isOnScreen(CGRect(x: -20, y: 0, width: 300, height: 200), margin: 24, screens: screens)
        )
        XCTAssertFalse(
            ScreenGeometry.isOnScreen(CGRect(x: 900, y: 0, width: 300, height: 200), margin: 24, screens: screens)
        )
        XCTAssertFalse(ScreenGeometry.isOnScreen(.zero, margin: 0, screens: []))
    }

    func testLongStatusScrolls() {
        XCTAssertFalse(CommandBarView.needsScrolling("Done"))
        XCTAssertTrue(CommandBarView.needsScrolling(String(repeating: "a", count: 401)))
        XCTAssertTrue(CommandBarView.needsScrolling(String(repeating: "\n", count: 7)))
    }
}
