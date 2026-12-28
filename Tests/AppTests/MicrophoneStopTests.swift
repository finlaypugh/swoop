import XCTest
import SwoopShared
@testable import Swoop

/// What the App does for a microphone that no key release turns off, and for a pointer resting on the command bar.
@MainActor
final class MicrophoneStopTests: XCTestCase {
    func testDoubleEscapeIsPassedOnWithAndWithoutATask() async {
        let harness = Harness([nil])
        var stops = 0
        // As the interface does when it throws a recording away.
        harness.coordinator.onEmergencyStop = {
            stops += 1
            harness.coordinator.voiceEnded(unsent: nil)
        }
        harness.coordinator.voiceBegan()
        harness.monitor.send(.userInput)
        harness.monitor.send(.stop)
        await harness.until { stops == 1 }
        XCTAssertNil(harness.coordinator.listening)
        XCTAssertEqual(harness.presenter.last, .finished("Stopped."))

        harness.coordinator.submit("start the music")
        await harness.until { harness.model.requests.count == 1 }
        harness.monitor.send(.stop)
        await harness.until { stops == 2 }
        XCTAssertFalse(harness.coordinator.isRunning)

        harness.monitor.send(.monitoringLost)
        await harness.until { stops == 3 }
        XCTAssertEqual(harness.hands.performed, [])
    }

    func testOrdinaryInputLeavesTheMicrophoneOn() {
        let harness = Harness()
        var stops = 0
        harness.coordinator.onEmergencyStop = { stops += 1 }
        harness.coordinator.voiceBegan()
        harness.coordinator.interrupted(.userInput)
        XCTAssertEqual(stops, 0)
        XCTAssertNotNil(harness.coordinator.listening)
    }

    func testAScrollMarksThePointerSoThatTheBarMovesAway() async {
        let pointer = ScreenPoint(x: 5, y: 6)
        let harness = Harness(pointer: { pointer })
        await harness.run("scroll down")
        XCTAssertEqual(harness.presenter.markers, [pointer])
        XCTAssertEqual(harness.hands.performed, [.scroll(direction: .down, amount: 3, at: nil)])
    }
}
