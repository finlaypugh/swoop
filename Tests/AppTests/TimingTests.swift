import XCTest
import SwoopShared
@testable import Swoop

@MainActor
final class TimingTests: XCTestCase {
    func testTheLastTaskIsTimedFromLettingGoOfTheKey() async {
        let clock = FakeClock()
        let harness = Harness([nil], now: { clock.now })
        harness.coordinator.talkReleased()
        clock.advance(.milliseconds(400))
        harness.coordinator.submit("start the music")
        await harness.until { harness.model.requests.count == 1 }
        clock.advance(.seconds(1))
        harness.model.finishOpenReply([#"{"cmd":"click","id":1}"#, #"{"cmd":"done"}"#])
        await harness.until { !harness.coordinator.isRunning }
        XCTAssertEqual(harness.coordinator.lastTimings?.toText, .milliseconds(400))
        XCTAssertEqual(harness.coordinator.lastTimings?.toCommand, .milliseconds(1400))
        XCTAssertEqual(harness.coordinator.lastTimings?.toAction, .milliseconds(1400))
        XCTAssertEqual(harness.coordinator.lastTimings?.steps, [.milliseconds(1000)])
        XCTAssertEqual(harness.coordinator.lastTimings?.summary, "Last task: text 0.4 s; model 1.4 s; first step 1.4 s")
    }

    func testAReleaseThatLedToNoRequestIsNotCountedLater() async {
        let harness = Harness()
        harness.coordinator.talkReleased()
        harness.coordinator.forgetRelease()
        await harness.run("scroll down")
        XCTAssertNil(harness.coordinator.lastTimings?.toText)
    }

    func testATypedRequestHasNoTimeToTheText() async {
        let harness = Harness()
        await harness.run("scroll down")
        XCTAssertNotNil(harness.coordinator.lastTimings?.toAction)
        XCTAssertNil(harness.coordinator.lastTimings?.toText)
    }
}
