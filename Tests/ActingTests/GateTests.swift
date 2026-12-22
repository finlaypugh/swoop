import XCTest
import os
import SwoopShared
@testable import SwoopActing

final class GateTests: XCTestCase {
    private func assertThrows(_ expected: ActingError, _ body: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? ActingError, expected, line: line) }
    }

    func testStaysClosedWithoutAMonitor() {
        let gate = StopGate()
        XCTAssertEqual(gate.state, .closed)
        assertThrows(.notMonitoring) { _ = try gate.open(since: gate.mark) }
        XCTAssertEqual(gate.state, .closed)

        _ = gate.monitoringBegan(isAlive: { false })
        assertThrows(.notMonitoring) { _ = try gate.open(since: gate.mark) }
        XCTAssertEqual(gate.state, .closed)
    }

    func testOpeningCannotEraseANewerStop() throws {
        let gate = openGate()
        gate.pause()
        let mark = gate.mark
        gate.stop()
        assertThrows(.stopped) { _ = try gate.open(since: mark) }
        XCTAssertEqual(gate.state, .stopped)
        // A new task, with a mark from after the stop.
        _ = try gate.open(since: gate.mark)
        XCTAssertEqual(gate.state, .open)
    }

    func testPausesAfterTheMarkAreForgiven() throws {
        let gate = openGate()
        let mark = gate.mark
        XCTAssertTrue(gate.pause())
        XCTAssertFalse(gate.pause())
        _ = try gate.open(since: mark)
        XCTAssertEqual(gate.state, .open)
    }

    func testAnActionQueuedByAnEarlierTaskNeverRuns() async throws {
        let rig = Rig()
        let old = try XCTUnwrap(rig.performer.input)
        let new = try rig.performer.base.begin(since: rig.gate.mark)
        do {
            try await old.perform(.type(text: "a"))
            XCTFail("the old task acted")
        } catch {
            XCTAssertEqual(error as? ActingError, .superseded)
        }
        XCTAssertEqual(rig.poster.events, [])
        try await new.perform(.type(text: "a"))
        XCTAssertEqual(rig.poster.events.count, 2)

        rig.gate.stop()
        _ = try rig.performer.base.begin(since: rig.gate.mark)
        do {
            try await new.perform(.type(text: "a"))
            XCTFail("the stopped task acted")
        } catch {
            XCTAssertEqual(error as? ActingError, .stopped)
        }
        XCTAssertEqual(rig.poster.events.count, 2)
    }

    func testEndOfMonitoringClosesTheGate() throws {
        let gate = StopGate()
        let first = gate.monitoringBegan(isAlive: { true })
        let mark = gate.mark
        let pass = try gate.open(since: mark)
        let second = gate.monitoringBegan(isAlive: { true })
        XCTAssertEqual(gate.state, .closed)
        _ = try gate.open(since: mark)
        // The end of a monitor that was already replaced changes nothing.
        gate.monitoringEnded(first)
        XCTAssertEqual(gate.state, .open)
        gate.monitoringEnded(second)
        XCTAssertEqual(gate.state, .closed)
        assertThrows(.notMonitoring) { try gate.validate(pass) }
        assertThrows(.notMonitoring) { _ = try gate.open(since: gate.mark) }
        // An old Resume must not work once monitoring is back.
        _ = gate.monitoringBegan(isAlive: { true })
        assertThrows(.stopped) { _ = try gate.open(since: mark) }
    }
}
