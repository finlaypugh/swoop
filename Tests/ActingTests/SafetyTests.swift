import CoreGraphics
import XCTest
import os
import SwoopShared
@testable import SwoopActing

final class SafetyTests: XCTestCase {
    private func monitor(
        for rig: Rig,
        ignoring ignore: @escaping @Sendable (InterruptEvent) -> Bool = { _ in false }
    ) -> (InterruptMonitor, OSAllocatedUnfairLock<[UserInterrupt]>) {
        let seen = OSAllocatedUnfairLock(initialState: [UserInterrupt]())
        let monitor = InterruptMonitor(
            gate: rig.gate, ignoring: ignore, isTrusted: { true }, makeSource: { EventTapSource() },
            deliver: { $0() })
        monitor.setHandler { interrupt in seen.withLock { $0.append(interrupt) } }
        return (monitor, seen)
    }

    private func assertEverythingRefused(_ rig: Rig, with expected: ActingError) async {
        for action in everyAction {
            let error = await rig.performInTask(action)
            XCTAssertEqual(error as? ActingError, expected)
        }
        XCTAssertEqual(rig.poster.events, [])
        XCTAssertEqual(rig.apps.calls, [])
    }

    func testRule_doubleEscape_isBlockedOrAsks() async {
        let rig = Rig()
        let (monitor, seen) = monitor(for: rig, ignoring: { _ in true })
        monitor.receive(escape(at: 1))
        monitor.receive(escape(at: 1.4))
        XCTAssertEqual(seen.withLock { $0 }, [.userInput, .stop])
        await assertEverythingRefused(rig, with: .stopped)
    }

    func testRule_doubleEscape_harmlessActionPasses() async throws {
        let rig = Rig()
        let (monitor, seen) = monitor(for: rig)
        // Swoop's own Escape presses, then a held key, never stop anything.
        monitor.receive(escape(at: 1, tag: SwoopEventTag.value))
        monitor.receive(escape(at: 1.1, tag: SwoopEventTag.value))
        XCTAssertEqual(seen.withLock { $0 }, [])
        try await rig.performer.perform(.key(KeyStroke(key: "escape")))
        monitor.receive(escape(at: 2))
        monitor.receive(escape(at: 2.3, isRepeat: true))
        monitor.receive(escape(at: 3))
        XCTAssertEqual(seen.withLock { $0 }, [.userInput, .userInput])
        XCTAssertEqual(rig.gate.state, .paused)
    }

    func testRule_userInput_isBlockedOrAsks() async {
        let kinds: [InterruptEvent.Kind] = [
            .keyDown(code: 0, modifiers: [], isRepeat: false),
            .modifiersChanged(code: 55, modifiers: [.command]),
            .mouseDown,
            .scroll,
        ]
        for kind in kinds {
            let rig = Rig()
            let (monitor, seen) = monitor(for: rig)
            monitor.receive(InterruptEvent(kind: kind, time: 1))
            XCTAssertEqual(seen.withLock { $0 }, [.userInput])
            await assertEverythingRefused(rig, with: .paused)
        }

        // Moving the mouse counts too, however the events are spread.
        let rig = Rig()
        let (monitor, seen) = monitor(for: rig)
        monitor.receive(InterruptEvent(kind: .mouseMoved(x: 0, y: 0), time: 1))
        monitor.receive(InterruptEvent(kind: .mouseMoved(x: 3, y: 0), time: 1.1))
        monitor.receive(InterruptEvent(kind: .mouseMoved(x: 6, y: 0), time: 1.2))
        XCTAssertEqual(seen.withLock { $0 }, [.userInput])
        await assertEverythingRefused(rig, with: .paused)
    }

    func testRule_userInput_harmlessActionPasses() async throws {
        let rig = Rig()
        let (monitor, seen) = monitor(for: rig, ignoring: {
            if case .modifiersChanged(61, _) = $0.kind { return true }
            return false
        })
        monitor.receive(InterruptEvent(kind: .mouseDown, time: 1, tag: SwoopEventTag.value))
        monitor.receive(InterruptEvent(kind: .mouseMoved(x: 100, y: 100), time: 2))
        monitor.receive(InterruptEvent(kind: .mouseMoved(x: 102, y: 101), time: 2.1))
        monitor.receive(InterruptEvent(kind: .mouseMoved(x: 100, y: 99), time: 2.2))
        monitor.receive(InterruptEvent(kind: .modifiersChanged(code: 61, modifiers: [.option]), time: 3))
        monitor.receive(InterruptEvent(kind: .modifiersChanged(code: 56, modifiers: []), time: 3.1))
        XCTAssertEqual(seen.withLock { $0 }, [])
        try await rig.performer.perform(.click(at: point, button: .left, count: 1))
        XCTAssertEqual(rig.poster.events.count, 3)
    }

    func testRealMouseMovementPauses() {
        var classifier = InterruptClassifier()
        XCTAssertNil(classifier.classify(InterruptEvent(kind: .mouseMoved(x: 0, y: 0), time: 1)))
        XCTAssertNil(classifier.classify(InterruptEvent(kind: .mouseMoved(x: 3, y: 0), time: 1.1)))
        let moved = classifier.classify(InterruptEvent(kind: .mouseMoved(x: 6, y: 0), time: 1.2))
        XCTAssertEqual(moved, .userInput)
    }

    func testMonitorNeedsPermission() {
        let monitor = InterruptMonitor(
            gate: StopGate(), isTrusted: { false }, makeSource: { EventTapSource() }, deliver: { $0() })
        XCTAssertThrowsError(try monitor.start(handler: { _ in })) {
            XCTAssertEqual($0 as? InterruptMonitorError, .notTrusted)
        }
    }

    func testTagSurvivesConversionFromAnEvent() throws {
        let made = try XCTUnwrap(CGEventPoster.makeCGEvent(.key(code: 53, down: true, modifiers: [])))
        let converted = try XCTUnwrap(EventTapSource.convert(made, type: made.type, time: 0))
        XCTAssertEqual(converted.tag, SwoopEventTag.value)
        var classifier = InterruptClassifier()
        XCTAssertNil(classifier.classify(converted))
    }

    func testRule_practiceMode_isBlockedOrAsks() async throws {
        let rig = Rig(practice: true)
        for action in everyAction {
            try await rig.performer.perform(action)
        }
        XCTAssertEqual(rig.poster.events, [])
        XCTAssertEqual(rig.apps.calls, [])
        XCTAssertEqual(rig.performer.practiceLog.map(\.action), everyAction)
    }

    func testRule_practiceMode_harmlessActionPasses() async throws {
        let rig = Rig(practice: true)
        rig.performer.setPracticeMode(false)
        // What was begun in practice mode never turns real.
        for action in everyAction {
            let error = await rig.performInTask(action)
            XCTAssertEqual(error as? ActingError, .practiceModeChanged)
        }
        XCTAssertEqual(rig.poster.events, [])
        XCTAssertEqual(rig.apps.calls, [])
        let input = try rig.performer.base.begin(since: rig.gate.mark)
        try await input.perform(.scroll(direction: .down, amount: 1, at: nil))
        XCTAssertEqual(rig.poster.events.count, 1)
        XCTAssertEqual(rig.performer.practiceLog, [])
    }

    func testRule_secureInput_isBlockedOrAsks() async {
        let rig = Rig(secure: { true })
        // Everything, because double Escape cannot be seen while secure input is on.
        for action: ResolvedAction in everyAction + [
            .type(text: "abc"), .type(text: "\n"), .key(KeyStroke(key: "return")),
            .key(KeyStroke(key: "v", modifiers: [.command])),
        ] {
            let error = await rig.performInTask(action)
            XCTAssertEqual(error as? ActingError, .secureInputActive)
        }
        XCTAssertEqual(rig.poster.events, [])
        XCTAssertEqual(rig.apps.calls, [])

        // Turning on part way through typing stops the rest.
        let flag = OSAllocatedUnfairLock(initialState: false)
        let later = Rig(secure: { flag.withLock { $0 } }, onPost: { _ in flag.withLock { $0 = true } })
        let error = await later.performInTask(.type(text: "abc"))
        XCTAssertEqual(error as? ActingError, .secureInputActive)
        XCTAssertEqual(later.poster.events.count, 2)
    }

    func testRule_secureInput_harmlessActionPasses() async throws {
        let flag = OSAllocatedUnfairLock(initialState: true)
        let scrolling = Rig(secure: { flag.withLock { $0 } })
        let refusal = await scrolling.performInTask(.scroll(direction: .up, amount: 1, at: nil))
        XCTAssertEqual(refusal as? ActingError, .secureInputActive)
        flag.withLock { $0 = false }
        try await scrolling.performer.perform(.scroll(direction: .up, amount: 1, at: nil))
        XCTAssertEqual(scrolling.poster.events.count, 1)
        let normal = Rig()
        try await normal.performer.perform(.type(text: "a"))
        XCTAssertEqual(normal.poster.events.count, 2)
    }
}
