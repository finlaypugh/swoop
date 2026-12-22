import XCTest
import SwoopShared
@testable import SwoopActing

final class PerformerTests: XCTestCase {
    private func assertThrows(
        _ expected: ActingError, _ rig: Rig, _ action: ResolvedAction,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        let error = await rig.performInTask(action)
        XCTAssertEqual(error as? ActingError, expected, file: file, line: line)
    }

    func testDoubleClick() async throws {
        let rig = Rig()
        try await rig.performer.perform(.click(at: point, button: .left, count: 2))
        XCTAssertEqual(rig.poster.events, [
            .mouseMoved(to: point),
            .mouseDown(button: .left, at: point, clickState: 1),
            .mouseUp(button: .left, at: point, clickState: 1),
            .mouseDown(button: .left, at: point, clickState: 2),
            .mouseUp(button: .left, at: point, clickState: 2),
        ])
    }

    func testTypesUnicodeAndLineBreaks() async throws {
        let rig = Rig()
        try await rig.performer.perform(.type(text: "é👍\n"))
        XCTAssertEqual(rig.poster.events, [
            .text("é", down: true), .text("é", down: false),
            .text("👍", down: true), .text("👍", down: false),
            .key(code: 36, down: true, modifiers: []), .key(code: 36, down: false, modifiers: []),
        ])
    }

    func testControlCharactersTypeNothing() async {
        let rig = Rig()
        await assertThrows(.invalidAction("the text holds control characters"), rig, .type(text: "ok\u{1b}"))
        XCTAssertEqual(rig.poster.events, [])
    }

    func testKeyStrokeHoldsAndReleasesModifiers() async throws {
        let rig = Rig()
        try await rig.performer.perform(.key(KeyStroke(key: "s", modifiers: [.command, .shift])))
        XCTAssertEqual(rig.poster.events, [
            .key(code: 56, down: true, modifiers: [.shift]),
            .key(code: 55, down: true, modifiers: [.shift, .command]),
            .key(code: 1, down: true, modifiers: [.shift, .command]),
            .key(code: 1, down: false, modifiers: [.shift, .command]),
            .key(code: 55, down: false, modifiers: [.shift]),
            .key(code: 56, down: false, modifiers: []),
        ])
    }

    func testUnknownKeyPressesNothing() async {
        let rig = Rig()
        await assertThrows(.unsupportedKey("f19"), rig, .key(KeyStroke(key: "f19", modifiers: [.command])))
        await assertThrows(.unsupportedKey("%"), rig, .key(KeyStroke(key: "%")))
        XCTAssertEqual(rig.poster.events, [])
    }

    func testScrollDirections() async throws {
        let cases: [(ScrollDirection, Int, Int)] = [(.up, 3, 0), (.down, -3, 0), (.left, 0, 3), (.right, 0, -3)]
        for (direction, vertical, horizontal) in cases {
            let rig = Rig()
            try await rig.performer.perform(.scroll(direction: direction, amount: 1, at: nil))
            XCTAssertEqual(rig.poster.events, [.scroll(vertical: vertical, horizontal: horizontal)])
        }
    }

    func testAppActions() async throws {
        let rig = Rig()
        try await rig.performer.perform(.openApp(name: "Notes"))
        try await rig.performer.perform(.quitApp(name: "Notes"))
        XCTAssertEqual(rig.apps.calls, ["open Notes", "quit Notes"])
    }

    func testInvalidNumbersAreRefused() async {
        let rig = Rig()
        let bad = ScreenPoint(x: .nan, y: 0)
        for action: ResolvedAction in [
            .click(at: bad, button: .left, count: 1),
            .click(at: point, button: .left, count: 3),
            .scroll(direction: .up, amount: 1, at: bad),
            .wait(seconds: .infinity),
        ] {
            let error = await rig.performInTask(action)
            XCTAssertNotNil(error as? ActingError)
        }
        XCTAssertEqual(rig.poster.events, [])
    }

    func testCancelAfterMouseDownReleasesButton() async {
        let rig = Rig(onPost: { if $0 == 2 { cancelCurrentTask() } })
        let error = await rig.performInTask(.click(at: point, button: .left, count: 2))
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(rig.poster.events, [
            .mouseMoved(to: point),
            .mouseDown(button: .left, at: point, clickState: 1),
            .mouseUp(button: .left, at: point, clickState: 1),
        ])
    }

    func testCancelBetweenTypedCharacters() async {
        let rig = Rig(onPost: { if $0 == 2 { cancelCurrentTask() } })
        let error = await rig.performInTask(.type(text: "abc"))
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(rig.poster.events, [.text("a", down: true), .text("a", down: false)])
    }

    func testCancelWithModifiersHeldReleasesThem() async {
        let rig = Rig(onPost: { if $0 == 2 { cancelCurrentTask() } })
        let error = await rig.performInTask(.key(KeyStroke(key: "s", modifiers: [.command, .shift])))
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(rig.poster.events, [
            .key(code: 56, down: true, modifiers: [.shift]),
            .key(code: 55, down: true, modifiers: [.shift, .command]),
            .key(code: 55, down: false, modifiers: [.shift]),
            .key(code: 56, down: false, modifiers: []),
        ])
    }

    func testCancelledTaskDoesNothing() async {
        let rig = Rig()
        let performer = rig.performer
        for action in everyAction {
            let task = Task {
                cancelCurrentTask()
                try await performer.perform(action)
            }
            let result = await task.result
            XCTAssertThrowsError(try result.get())
        }
        XCTAssertEqual(rig.poster.events, [])
        XCTAssertEqual(rig.apps.calls, [])
    }

    func testStaleActionStaysDeadAfterReset() async {
        let gate = StopGate()
        let poster = RecordingPoster(onPost: { _ in
            gate.stop()
            gate.reset()
        })
        let performer = InputPerformer(
            gate: gate, poster: poster, apps: RecordingApps(), layout: FakeLayout(),
            isSecureInputActive: { false }, sleep: { _ in })
        do {
            try await performer.perform(.type(text: "abc"))
            XCTFail("expected a stop")
        } catch {
            XCTAssertEqual(error as? ActingError, .stopped)
        }
        XCTAssertEqual(poster.events, [.text("a", down: true), .text("a", down: false)])
    }

    func testPauseNeverDowngradesStop() {
        let gate = StopGate()
        gate.stop()
        gate.pause()
        XCTAssertEqual(gate.state, .stopped)
        gate.reset()
        XCTAssertEqual(gate.state, .open)
    }

    func testSummaries() {
        let summaries = everyAction.map { InputPerformer.summary(of: $0) }
        XCTAssertTrue(summaries.allSatisfy { $0.hasPrefix("Would ") })
        XCTAssertEqual(summaries[3], "Would press command+s")
    }

    func testAppNames() {
        XCTAssertEqual(AppLocator.cleanName(" Notes.app "), "Notes")
        XCTAssertNil(AppLocator.cleanName("../Notes"))
        XCTAssertNil(AppLocator.cleanName("/usr/bin/true"))
        XCTAssertNil(AppLocator.cleanName(""))
        let found = AppLocator.find("notes", in: ["/one", "/two"]) { $0 == "/two" ? ["Notes.app"] : ["Other.app"] }
        XCTAssertEqual(found, "/two/Notes.app")
        XCTAssertNil(AppLocator.find("Mail", in: ["/one"]) { _ in [] })
    }

    func testEveryCGEventIsTagged() throws {
        let events: [SyntheticEvent] = [
            .mouseMoved(to: point),
            .mouseDown(button: .right, at: point, clickState: 1),
            .mouseUp(button: .left, at: point, clickState: 2),
            .key(code: 1, down: true, modifiers: [.command]),
            .text("a", down: false),
            .scroll(vertical: 3, horizontal: 0),
        ]
        for event in events {
            let made = try XCTUnwrap(CGEventPoster.makeCGEvent(event))
            XCTAssertEqual(made.getIntegerValueField(.eventSourceUserData), SwoopEventTag.value)
        }
        let key = try XCTUnwrap(CGEventPoster.makeCGEvent(events[3]))
        XCTAssertTrue(key.flags.contains(.maskCommand))
    }

    func testSystemLayoutReadsTheCurrentKeyboard() async {
        let code = await SystemKeyLayout().keyCode(for: "a", command: true)
        XCTAssertNotNil(code)
    }
}
