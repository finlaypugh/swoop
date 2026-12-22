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

    func testLimits() async {
        let bad = ScreenPoint(x: .nan, y: 0)
        let longest = TaskLimits.maxTypedCharacters
        let refused: [(ResolvedAction, String)] = [
            (.click(at: bad, button: .left, count: 1), "the position is not a number"),
            (.scroll(direction: .up, amount: 1, at: bad), "the position is not a number"),
            (.click(at: offScreen, button: .left, count: 1), "the position is not on a display"),
            (.scroll(direction: .up, amount: 1, at: offScreen), "the position is not on a display"),
            (.click(at: point, button: .left, count: 0), "only single and double clicks"),
            (.click(at: point, button: .left, count: 3), "only single and double clicks"),
            (.scroll(direction: .up, amount: 0, at: nil), "the scroll distance is out of range"),
            (.scroll(direction: .up, amount: -5, at: nil), "the scroll distance is out of range"),
            (.scroll(direction: .up, amount: 21, at: nil), "the scroll distance is out of range"),
            (.wait(seconds: -0.1), "the wait is out of range"),
            (.wait(seconds: 10.1), "the wait is out of range"),
            (.wait(seconds: .nan), "the wait is out of range"),
            (.wait(seconds: .infinity), "the wait is out of range"),
            (.type(text: ""), "there is no text to type"),
            (.type(text: String(repeating: "a", count: longest + 1)), "the text is too long"),
            // Counted in Unicode scalars, so this is one too many.
            (.type(text: String(repeating: "e\u{301}", count: longest / 2) + "a"), "the text is too long"),
        ]
        let rig = Rig()
        for (action, why) in refused {
            await assertThrows(.invalidAction(why), rig, action)
        }
        XCTAssertEqual(rig.poster.events, [])

        let accepted: [(ResolvedAction, Int)] = [
            (.click(at: point, button: .left, count: 1), 3),
            (.click(at: point, button: .left, count: 2), 5),
            (.scroll(direction: .up, amount: 1, at: nil), 1),
            (.scroll(direction: .up, amount: 20, at: nil), 20),
            (.wait(seconds: 0), 0),
            (.wait(seconds: 10), 0),
            (.type(text: String(repeating: "a", count: longest)), 2 * longest),
        ]
        for (action, events) in accepted {
            let rig = Rig()
            let error = await rig.performInTask(action)
            XCTAssertNil(error)
            XCTAssertEqual(rig.poster.events.count, events)
        }
    }

    func testTextThatIsRefused() async {
        let rig = Rig()
        for text in ["a\tb", "a\nb", "a\r\nb", "\n\n", "\t\n"] {
            await assertThrows(
                .invalidAction("text after a line break or tab must be a new action"), rig, .type(text: text))
        }
        for text in ["\u{F700}", "\u{F8FF}", "a\u{2028}", "a\u{2029}", "\u{202E}a", "a\u{2066}", "\u{85}", "\u{0B}",
                     "a\u{200B}", "\u{200E}a", "a\u{E0041}"] {
            await assertThrows(.invalidAction("the text holds control characters"), rig, .type(text: text))
        }
        let pile = "e" + String(repeating: "\u{301}", count: 20)
        await assertThrows(.invalidAction("the text holds a character that is too long"), rig, .type(text: pile))
        XCTAssertEqual(rig.poster.events, [])
    }

    func testTextMayEndWithOneLineBreakOrTab() async throws {
        let cases: [(String, UInt16)] = [("\r\n", 36), ("\r", 36), ("\n", 36), ("\t", 48)]
        for (text, code) in cases {
            let rig = Rig()
            try await rig.performer.perform(.type(text: text))
            XCTAssertEqual(rig.poster.events, [
                .key(code: code, down: true, modifiers: []), .key(code: code, down: false, modifiers: []),
            ])
        }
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
            XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        }
        XCTAssertEqual(rig.poster.events, [])
        XCTAssertEqual(rig.apps.calls, [])
    }

    func testStaleActionStaysDeadAfterReset() async {
        let gate = openGate()
        let rig = Rig(gate: gate, onPost: { _ in
            gate.stop()
            gate.reset()
        })
        await assertThrows(.stopped, rig, .type(text: "abc"))
        XCTAssertEqual(rig.poster.events, [.text("a", down: true), .text("a", down: false)])
    }

    func testPauseAndResumeDuringAnActionIsNotCalledAStop() async {
        let gate = openGate()
        let rig = Rig(gate: gate, onPost: { _ in
            gate.pause()
            gate.reset()
        })
        await assertThrows(.superseded, rig, .type(text: "abc"))
        XCTAssertEqual(rig.poster.events.count, 2)
    }

    func testPauseNeverDowngradesStop() {
        let gate = openGate()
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
        XCTAssertEqual(summaries[4], "Would scroll down 2 at (10.0, 20.0)")
    }
}
