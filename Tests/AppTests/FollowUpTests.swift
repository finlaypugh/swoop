import XCTest
import SwoopShared
@testable import Swoop

@MainActor
final class FollowUpTests: XCTestCase {
    private let scrollLine = #"{"cmd":"scroll","direction":"down","amount":3}"#

    func testACorrectionKeepsTheStepCountOfTheTask() async {
        let harness = Harness([[scrollLine, scrollLine], nil, Array(repeating: scrollLine, count: 45)])
        harness.coordinator.submit("keep going down")
        await harness.until { harness.model.requests.count == 2 }
        harness.coordinator.talkOver()
        harness.coordinator.submit("no, the other way")
        await harness.until { !harness.coordinator.isRunning }
        XCTAssertEqual(harness.hands.performed.count, TaskLimits.maxSteps)
        XCTAssertEqual(harness.model.requests.last?.text, "no, the other way" + TaskCoordinator.amendedNote)
        XCTAssertEqual(harness.model.requests.last?.taskSummary?.contains("keep going down"), true)
    }

    func testACorrectionThatLooksSimpleStillGoesToTheModel() async {
        let harness = Harness([nil])
        harness.coordinator.submit("start the music")
        await harness.until { harness.model.requests.count == 1 }
        harness.coordinator.talkOver()
        harness.coordinator.submit("also scroll down")
        await harness.until { !harness.coordinator.isRunning }
        XCTAssertEqual(harness.model.requests.count, 2)
        XCTAssertEqual(harness.hands.performed, [])
    }

    func testAQuestionOnScreenIsNotChangedByWords() async {
        let harness = Harness([[#"{"cmd":"click","id":1}"#]], labels: ["Send"])
        harness.coordinator.submit("send the note")
        await harness.until { harness.presenter.question != nil }
        harness.coordinator.talkOver()
        XCTAssertNotNil(harness.presenter.question)
        XCTAssertEqual(harness.hands.performed, [])
        harness.coordinator.stop()
    }

    func testEarlierRequestsAreTheUsersWordsOnlyAndExpire() async {
        let clock = FakeClock()
        let harness = Harness(
            [[#"{"cmd":"say","text":"Words of the model."}"#], [#"{"cmd":"done"}"#], [#"{"cmd":"done"}"#]],
            labels: ["Words on the screen"], now: { clock.now })
        await harness.run("tell me what is here")
        await harness.run("now close it")
        let summary = harness.model.requests.last?.taskSummary ?? ""
        XCTAssertTrue(summary.contains("tell me what is here"))
        XCTAssertFalse(summary.contains("Words of the model"))
        XCTAssertFalse(summary.contains("Words on the screen"))
        clock.advance(RecentRequests.maxAge + .seconds(1))
        await harness.run("and again")
        XCTAssertNil(harness.model.requests.last?.taskSummary)
    }

    func testOnlyCertainOpeningsMakeACorrection() {
        for text in ["No, the other one", "actually the second", "instead use Notes", "please also copy it"] {
            XCTAssertTrue(Correction.isOne(text), text)
        }
        for text in ["", "open Notes", "nothing else", "now close it"] {
            XCTAssertFalse(Correction.isOne(text), text)
        }
    }
}
