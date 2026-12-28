import SwoopShared
import XCTest
@testable import SwoopInterface

/// Words said over a task.
@MainActor
final class OverTaskTests: XCTestCase {
    func testCallingItOffAfterNoOrActuallyStops() {
        for text in ["actually, cancel", "No, stop it.", "no, stop that", "actually stop that", "no, cancel it"] {
            let rig = Rig()
            rig.ui.show(status: .thinking)
            XCTAssertTrue(rig.model.submitOverTask(text), text)
            XCTAssertEqual(rig.delegate.calls, ["stop"], text)
        }
    }

    func testTheAppHearsThatSpokenWordsWereDealtWith() {
        let rig = Rig()
        var count = 0
        rig.ui.onSpokenHandled = { count += 1 }
        rig.ui.show(status: .thinking)
        _ = rig.ui.send(spoken: "wait")
        XCTAssertEqual(count, 1)
    }
}
