import CoreGraphics
import XCTest
import os
import SwoopShared
@testable import SwoopActing

private final class FakeSource: InputSource {
    private struct State: Sendable {
        var isAlive = false
        var stops = 0
        var onEvent: (@Sendable (InterruptEvent) -> Void)?
        var onCheck: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let works: Bool

    init(works: Bool = true) { self.works = works }

    func start(
        onEvent: @escaping @Sendable (InterruptEvent) -> Void, onCheck: @escaping @Sendable () -> Void
    ) throws {
        state.withLock {
            $0.isAlive = works
            $0.onEvent = onEvent
            $0.onCheck = onCheck
        }
    }

    var isAlive: Bool { state.withLock { $0.isAlive } }
    var stops: Int { state.withLock { $0.stops } }

    func stop() {
        state.withLock {
            $0.isAlive = false
            $0.stops += 1
        }
    }

    func die() { state.withLock { $0.isAlive = false } }

    func send(_ event: InterruptEvent) {
        let onEvent = state.withLock { $0.onEvent }
        onEvent?(event)
    }

    func check() {
        let onCheck = state.withLock { $0.onCheck }
        onCheck?()
    }
}

private final class FakeWindows: OwnWindowChecking {
    private let own = OSAllocatedUnfairLock(initialState: false)
    func set(_ isOwn: Bool) { own.withLock { $0 = isOwn } }
    func received(_ event: InterruptEvent) -> Bool { own.withLock { $0 } }
    func refresh() {}
}

final class MonitorTests: XCTestCase {
    private final class Setup: Sendable {
        let gate = StopGate()
        let source: FakeSource
        let windows = FakeWindows()
        let trusted = OSAllocatedUnfairLock(initialState: true)
        let seen = OSAllocatedUnfairLock(initialState: [UserInterrupt]())

        init(works: Bool = true) { source = FakeSource(works: works) }

        var interrupts: [UserInterrupt] { seen.withLock { $0 } }

        func monitor() -> InterruptMonitor {
            InterruptMonitor(
                gate: gate, isTrusted: { [trusted] in trusted.withLock { $0 } }, ownWindows: windows,
                makeSource: { [source] in source }, deliver: { $0() })
        }

        func start(_ monitor: InterruptMonitor) throws {
            try monitor.start(handler: { [seen] interrupt in seen.withLock { $0.append(interrupt) } })
        }
    }

    private func mouse(_ kind: InterruptEvent.Kind, at time: Double) -> InterruptEvent {
        InterruptEvent(kind: kind, time: time, location: point)
    }

    // MARK: Input elsewhere

    func testFirmInputIsAClickScrollOrKeyElsewhereAndNeverAMovement() throws {
        let setup = Setup()
        let monitor = setup.monitor()
        XCTAssertTrue(monitor.hasFirmInput(since: 0), "nothing is watching")
        try setup.start(monitor)
        setup.gate.reset()
        XCTAssertFalse(monitor.hasFirmInput(since: 0))

        // Moving pauses, but says nothing about what the user did.
        setup.source.send(mouse(.mouseMoved(x: 0, y: 0), at: 1))
        setup.source.send(mouse(.mouseMoved(x: 90, y: 0), at: 1.1))
        XCTAssertEqual(setup.interrupts, [.userInput])
        XCTAssertFalse(monitor.hasFirmInput(since: 0))

        // A click on Swoop's own window.
        setup.windows.set(true)
        setup.source.send(mouse(.mouseDown, at: 2))
        XCTAssertFalse(monitor.hasFirmInput(since: 0))

        // Counted although the gate is already closed.
        setup.windows.set(false)
        for (offset, kind) in [
            InterruptEvent.Kind.mouseDown, .scroll, .keyDown(code: 0, modifiers: [], isRepeat: false),
        ].enumerated() {
            let time = 3 + Double(offset)
            setup.source.send(mouse(kind, at: time))
            XCTAssertTrue(monitor.hasFirmInput(since: time))
            XCTAssertFalse(monitor.hasFirmInput(since: time + 0.1))
        }
        // Swoop's own input is not the user's.
        setup.source.send(InterruptEvent(kind: .mouseDown, time: 9, tag: SwoopEventTag.value, location: point))
        XCTAssertFalse(monitor.hasFirmInput(since: 8))
    }

    // MARK: Losing sight of the user

    func testLostPermissionClosesTheGateAndIsReportedOnce() throws {
        let setup = Setup()
        let monitor = setup.monitor()
        try setup.start(monitor)
        setup.gate.reset()
        setup.source.check()
        XCTAssertEqual(setup.gate.state, .open)

        setup.trusted.withLock { $0 = false }
        setup.source.check()
        setup.source.check()
        XCTAssertEqual(setup.gate.state, .closed)
        XCTAssertEqual(setup.interrupts, [.monitoringLost])
        XCTAssertEqual(setup.source.stops, 1)
        XCTAssertThrowsError(try setup.gate.open(since: setup.gate.mark)) {
            XCTAssertEqual($0 as? ActingError, .notMonitoring)
        }

        // Starting again brings it back.
        setup.trusted.withLock { $0 = true }
        try setup.start(monitor)
        setup.gate.reset()
        XCTAssertEqual(setup.gate.state, .open)
    }

    func testDeadTapIsFoundWhenATaskBegins() throws {
        let setup = Setup()
        let monitor = setup.monitor()
        try setup.start(monitor)
        setup.source.die()
        XCTAssertThrowsError(try setup.gate.open(since: setup.gate.mark)) {
            XCTAssertEqual($0 as? ActingError, .notMonitoring)
        }
        XCTAssertEqual(setup.interrupts, [.monitoringLost])
        monitor.stop()
        XCTAssertEqual(setup.interrupts, [.monitoringLost])
    }

    func testFailedStartLeavesTheGateClosed() {
        let setup = Setup(works: false)
        let monitor = setup.monitor()
        XCTAssertThrowsError(try setup.start(monitor)) {
            XCTAssertEqual($0 as? InterruptMonitorError, .unavailable)
        }
        XCTAssertThrowsError(try setup.gate.open(since: setup.gate.mark))
        XCTAssertEqual(setup.gate.state, .closed)
        XCTAssertEqual(setup.interrupts, [])
    }

    func testStopAndReleaseCloseTheGate() throws {
        let setup = Setup()
        var monitor: InterruptMonitor? = setup.monitor()
        try setup.start(XCTUnwrap(monitor))
        setup.gate.reset()
        monitor?.stop()
        XCTAssertEqual(setup.gate.state, .closed)
        XCTAssertEqual(setup.source.stops, 1)

        try setup.start(XCTUnwrap(monitor))
        setup.gate.reset()
        XCTAssertEqual(setup.gate.state, .open)
        monitor = nil
        XCTAssertEqual(setup.gate.state, .closed)
        XCTAssertEqual(setup.source.stops, 2)
    }

    func testAReplacedSourceIsNotHeard() throws {
        let gate = StopGate()
        let sources = OSAllocatedUnfairLock(initialState: [FakeSource]())
        let seen = OSAllocatedUnfairLock(initialState: [UserInterrupt]())
        let monitor = InterruptMonitor(gate: gate, isTrusted: { true }, makeSource: {
            let source = FakeSource()
            sources.withLock { $0.append(source) }
            return source
        }, deliver: { $0() })
        for _ in 0..<2 {
            try monitor.start(handler: { interrupt in seen.withLock { $0.append(interrupt) } })
        }
        gate.reset()
        let made = sources.withLock { $0 }
        XCTAssertEqual(made.map { $0.stops }, [1, 0])
        // One press must not arrive twice and become a stop.
        for source in made { source.send(escape(at: 1)) }
        XCTAssertEqual(seen.withLock { $0 }, [.userInput])
        XCTAssertEqual(gate.state, .paused)
        withExtendedLifetime(monitor) {}
    }

    func testCallbacksMayUseTheMonitor() throws {
        let gate = StopGate()
        let source = FakeSource()
        let box = OSAllocatedUnfairLock<InterruptMonitor?>(initialState: nil)
        let monitor = InterruptMonitor(
            gate: gate,
            ignoring: { _ in
                box.withLock { $0 }?.setHandler({ _ in box.withLock { $0 }?.stop() })
                return false
            },
            isTrusted: { true }, makeSource: { source }, deliver: { $0() })
        box.withLock { $0 = monitor }
        try monitor.start(handler: { _ in })
        gate.reset()
        source.send(InterruptEvent(kind: .mouseDown, time: 1))
        XCTAssertEqual(gate.state, .closed)
        XCTAssertEqual(source.stops, 1)
        box.withLock { $0 = nil }
    }

    func testATapThatDiesDuringStartIsReported() throws {
        let setup = Setup()
        let trust = OSAllocatedUnfairLock(initialState: [false, true])
        // Trusted when asked first, no longer right after.
        let monitor = InterruptMonitor(
            gate: setup.gate, isTrusted: { trust.withLock { $0.popLast() ?? false } },
            makeSource: { setup.source }, deliver: { $0() })
        try setup.start(monitor)
        XCTAssertEqual(setup.interrupts, [.monitoringLost])
        XCTAssertEqual(setup.gate.state, .closed)
    }

    // MARK: The event tap

    func testTheTapWatchesEverythingThatCounts() {
        XCTAssertEqual(Set(EventTapSource.types.map { $0.rawValue }), Set([
            CGEventType.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
        ].map { $0.rawValue }))
    }

    func testADisabledTapIsCheckedAtOnce() throws {
        let event = try XCTUnwrap(CGEventPoster.makeCGEvent(.key(code: 53, down: true, modifiers: [])))
        let events = OSAllocatedUnfairLock(initialState: 0)
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let source = EventTapSource()
        source.listen(onEvent: { _ in events.withLock { $0 += 1 } }, onCheck: { checks.withLock { $0 += 1 } })
        source.handle(event, type: .tapDisabledByTimeout)
        source.handle(event, type: .tapDisabledByUserInput)
        XCTAssertEqual(checks.withLock { $0 }, 2)
        XCTAssertEqual(events.withLock { $0 }, 0)
        source.handle(event, type: .keyDown)
        XCTAssertEqual(events.withLock { $0 }, 1)
        XCTAssertFalse(source.isAlive)
    }

    // MARK: Reports

    func testASlowHandlerDoesNotDelayTheStop() {
        let gate = openGate()
        let monitor = InterruptMonitor(
            gate: gate, isTrusted: { true }, makeSource: { FakeSource() }, deliver: InterruptMonitor.serialDelivery())
        let seen = OSAllocatedUnfairLock(initialState: [UserInterrupt]())
        let release = DispatchSemaphore(value: 0)
        let both = expectation(description: "both reported")
        both.expectedFulfillmentCount = 2
        monitor.setHandler { interrupt in
            release.wait()
            seen.withLock { $0.append(interrupt) }
            both.fulfill()
        }
        monitor.receive(escape(at: 1))
        monitor.receive(escape(at: 1.4))
        XCTAssertEqual(gate.state, .stopped)
        XCTAssertEqual(seen.withLock { $0 }, [])
        release.signal()
        release.signal()
        wait(for: [both], timeout: 10)
        XCTAssertEqual(seen.withLock { $0 }, [.userInput, .stop])
    }

    func testTheGateIsClosedBeforeTheHandlerIsCalled() throws {
        let setup = Setup()
        let monitor = setup.monitor()
        let gate = setup.gate
        let states = OSAllocatedUnfairLock(initialState: [StopGate.State]())
        try monitor.start(handler: { _ in
            let state = gate.state
            states.withLock { $0.append(state) }
        })
        gate.reset()
        setup.source.send(escape(at: 1))
        setup.source.send(escape(at: 1.2))
        gate.reset()
        setup.source.die()
        setup.source.check()
        XCTAssertEqual(states.withLock { $0 }, [.paused, .stopped, .closed])
        withExtendedLifetime(monitor) {}
    }

    func testPauseIsReportedOnceAndNeverAfterAStop() throws {
        let setup = Setup()
        let monitor = setup.monitor()
        try setup.start(monitor)
        setup.gate.reset()
        setup.source.send(mouse(.mouseDown, at: 1))
        setup.source.send(mouse(.mouseDown, at: 2))
        setup.source.send(mouse(.scroll, at: 3))
        XCTAssertEqual(setup.interrupts, [.userInput])
        setup.gate.stop()
        setup.source.send(mouse(.mouseDown, at: 4))
        setup.source.send(escape(at: 5))
        XCTAssertEqual(setup.interrupts, [.userInput])
        setup.source.send(escape(at: 5.5))
        XCTAssertEqual(setup.interrupts, [.userInput, .stop])
        withExtendedLifetime(monitor) {}
    }

    // MARK: Swoop's own windows

    func testInputInOwnWindowsDoesNotPause() throws {
        let setup = Setup()
        let monitor = setup.monitor()
        try setup.start(monitor)
        setup.gate.reset()
        setup.windows.set(true)
        setup.source.send(mouse(.mouseDown, at: 1))
        setup.source.send(InterruptEvent(kind: .keyDown(code: 0, modifiers: [], isRepeat: false), time: 1.1))
        setup.source.send(mouse(.scroll, at: 1.2))
        XCTAssertEqual(setup.gate.state, .open)

        // Moving away from the button is fine for a moment, a click elsewhere is not.
        setup.windows.set(false)
        setup.source.send(mouse(.mouseMoved(x: 100, y: 0), at: 1.3))
        setup.source.send(mouse(.mouseMoved(x: 300, y: 0), at: 1.4))
        XCTAssertEqual(setup.gate.state, .open)
        setup.source.send(mouse(.mouseDown, at: 1.5))
        XCTAssertEqual(setup.gate.state, .paused)

        setup.gate.reset()
        setup.source.send(mouse(.mouseMoved(x: 300, y: 0), at: 3))
        setup.source.send(mouse(.mouseMoved(x: 310, y: 0), at: 3.1))
        XCTAssertEqual(setup.gate.state, .paused)
        withExtendedLifetime(monitor) {}
    }

    func testDoubleEscapeCountsInOwnWindowsToo() throws {
        let setup = Setup()
        let monitor = setup.monitor()
        try setup.start(monitor)
        setup.gate.reset()
        setup.windows.set(true)
        setup.source.send(escape(at: 1))
        XCTAssertEqual(setup.gate.state, .open)
        setup.source.send(escape(at: 1.3))
        XCTAssertEqual(setup.gate.state, .stopped)
        XCTAssertEqual(setup.interrupts, [.stop])
        withExtendedLifetime(monitor) {}
    }

    func testWhichWindowIsInFront() {
        let display = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let small = CGRect(x: 100, y: 100, width: 200, height: 100)
        let marker = ScreenWindow(number: 1, processID: 5, layer: 1_000, frame: display)
        let dock = ScreenWindow(number: 2, processID: 6, layer: 20, frame: display)
        let panel = ScreenWindow(number: 3, processID: 5, layer: 3, frame: small)
        let other = ScreenWindow(number: 4, processID: 7, layer: 0, frame: display)
        func isOwn(_ windows: [ScreenWindow], x: Double) -> Bool {
            ScreenWindow.isInFront([3], of: 5, at: CGPoint(x: x, y: 150), windows: windows, display: display)
        }
        XCTAssertTrue(isOwn([marker, dock, panel, other], x: 150))
        XCTAssertFalse(isOwn([marker, dock, panel, other], x: 500))
        XCTAssertFalse(isOwn([marker, dock, other, panel], x: 150))
        XCTAssertFalse(isOwn([], x: 150))

        // Under Swoop's own marker, and past the Dock's see-through window.
        func front(_ windows: [ScreenWindow]) -> Int? {
            ScreenWindow.front(at: CGPoint(x: 150, y: 150), except: 5, windows: windows, display: display)?.number
        }
        XCTAssertEqual(front([marker, dock, other]), 4)
        XCTAssertNil(front([marker, dock]))

        // Swoop itself keeps away from its windows even when they are covered, and when it cannot tell.
        let inside = CGPoint(x: 150, y: 150)
        func mayTouch(_ place: CGPoint?, _ windows: [ScreenWindow]?) -> Bool {
            ScreenWindow.mayTouch([3], of: 5, at: place, windows: windows)
        }
        XCTAssertTrue(mayTouch(inside, [other, panel]))
        XCTAssertFalse(mayTouch(inside, [marker, other]))
        XCTAssertFalse(mayTouch(CGPoint(x: 500, y: 150), [other, panel]))
        XCTAssertTrue(mayTouch(nil, [other]))
        XCTAssertTrue(mayTouch(inside, nil))
    }

    // MARK: Classification

    private func classify(_ events: [InterruptEvent]) -> [UserInterrupt?] {
        var classifier = InterruptClassifier()
        return events.map { classifier.classify($0) }
    }

    func testMovementCountsWhileSwoopTypesAndScrolls() {
        var events: [InterruptEvent] = []
        for step in 0..<6 {
            let time = 1 + Double(step) * 0.02
            let own: InterruptEvent.Kind = step % 2 == 0 ? .scroll : .keyDown(code: 0, modifiers: [], isRepeat: false)
            events.append(InterruptEvent(kind: .mouseMoved(x: Double(step) * 2, y: 0), time: time))
            events.append(InterruptEvent(kind: own, time: time + 0.01, tag: SwoopEventTag.value))
        }
        XCTAssertEqual(classify(events).compactMap { $0 }, [.userInput])
    }

    func testMovementIsMeasuredFromWhereSwoopPutThePointer() {
        XCTAssertEqual(classify([
            InterruptEvent(kind: .mouseMoved(x: 0, y: 0), time: 1),
            InterruptEvent(kind: .mouseMoved(x: 500, y: 0), time: 1.1, tag: SwoopEventTag.value),
            InterruptEvent(kind: .mouseDown, time: 1.15, tag: SwoopEventTag.value),
            InterruptEvent(kind: .mouseMoved(x: 502, y: 0), time: 1.2),
            InterruptEvent(kind: .mouseMoved(x: 505, y: 0), time: 1.3),
        ]), [nil, nil, nil, nil, .userInput])
    }

    func testJitterLimitAndFirstMoveAfterAQuietSpell() {
        XCTAssertEqual(classify([
            InterruptEvent(kind: .mouseMoved(x: 0, y: 0), time: 1),
            InterruptEvent(kind: .mouseMoved(x: 4, y: 0), time: 1.1),
            InterruptEvent(kind: .mouseMoved(x: 7, y: 0), time: 5),
            InterruptEvent(kind: .mouseMoved(x: 80, y: 0), time: 9),
        ]), [nil, nil, nil, .userInput])
    }

    func testDoubleEscapeWindow() {
        XCTAssertEqual(classify([escape(at: 1), escape(at: 1.5)]), [.userInput, .stop])
        XCTAssertEqual(classify([escape(at: 1), escape(at: 1.51)]), [.userInput, .userInput])
    }

    func testModifiers() {
        func change(_ code: UInt16, _ held: Set<KeyModifier>) -> InterruptEvent {
            InterruptEvent(kind: .modifiersChanged(code: code, modifiers: held), time: 1)
        }
        XCTAssertEqual(
            classify([
                change(55, [.command]), change(56, [.command, .shift]), change(55, [.shift]), change(56, []),
                change(FixedKeyCodes.capsLock, []), change(FixedKeyCodes.function, []),
            ]),
            [.userInput, .userInput, nil, nil, .userInput, .userInput])
    }

    // MARK: Conversion of real events

    private func convert(_ event: SyntheticEvent) throws -> InterruptEvent {
        let made = try XCTUnwrap(CGEventPoster.makeCGEvent(event))
        return try XCTUnwrap(EventTapSource.convert(made, type: made.type, time: 2))
    }

    func testConversion() throws {
        let press = try convert(.key(code: 53, down: true, modifiers: [.command, .option]))
        XCTAssertEqual(press.kind, .keyDown(code: 53, modifiers: [.command, .option], isRepeat: false))
        XCTAssertTrue(press.isEscape)
        XCTAssertEqual(press.time, 2)
        XCTAssertNil(press.location)

        for button in [MouseButton.left, .right] {
            let click = try convert(.mouseDown(button: button, at: point, clickState: 1))
            XCTAssertEqual(click.kind, .mouseDown)
            XCTAssertEqual(click.location, point)
        }
        XCTAssertEqual(try convert(.mouseMoved(to: point)).kind, .mouseMoved(x: 10, y: 20))
        XCTAssertEqual(try convert(.scroll(vertical: 3, horizontal: 0)).kind, .scroll)

        let release = try XCTUnwrap(CGEventPoster.makeCGEvent(.key(code: 1, down: false, modifiers: [])))
        XCTAssertNil(EventTapSource.convert(release, type: release.type, time: 0))
    }

    func testConversionOfModifiersRepeatsAndMomentum() throws {
        let key = try XCTUnwrap(CGEventPoster.makeCGEvent(.key(code: 56, down: true, modifiers: [.shift])))
        XCTAssertEqual(
            EventTapSource.convert(key, type: .flagsChanged, time: 0)?.kind,
            .modifiersChanged(code: 56, modifiers: [.shift]))
        key.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertEqual(
            EventTapSource.convert(key, type: .keyDown, time: 0)?.kind,
            .keyDown(code: 56, modifiers: [.shift], isRepeat: true))

        let function = try XCTUnwrap(CGEventPoster.makeCGEvent(.key(code: 63, down: true, modifiers: [])))
        XCTAssertNil(EventTapSource.convert(function, type: .flagsChanged, time: 0))
        function.flags = .maskSecondaryFn
        XCTAssertNotNil(EventTapSource.convert(function, type: .flagsChanged, time: 0))

        let scroll = try XCTUnwrap(CGEventPoster.makeCGEvent(.scroll(vertical: 3, horizontal: 0)))
        scroll.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
        XCTAssertNil(EventTapSource.convert(scroll, type: .scrollWheel, time: 0))
        let resting = try XCTUnwrap(CGEventPoster.makeCGEvent(.scroll(vertical: 0, horizontal: 0)))
        XCTAssertNil(EventTapSource.convert(resting, type: .scrollWheel, time: 0))
    }
}
