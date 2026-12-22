import Carbon.HIToolbox
import CoreGraphics
import XCTest
import os
import SwoopShared
@testable import SwoopActing

/// What can go wrong part way through an action, and the events themselves.
final class InputTests: XCTestCase {
    private func assertThrows(
        _ expected: ActingError, _ rig: Rig, _ action: ResolvedAction, line: UInt = #line
    ) async {
        let error = await rig.performInTask(action)
        XCTAssertEqual(error as? ActingError, expected, line: line)
    }

    private let chord = ResolvedAction.key(KeyStroke(key: "s", modifiers: [.command]))

    // MARK: Interrupted part way

    func testStopPartWayThroughAScroll() async {
        let gate = openGate()
        let rig = Rig(gate: gate, onPost: { if $0 == 3 { gate.stop() } })
        await assertThrows(.stopped, rig, .scroll(direction: .down, amount: 10, at: nil))
        XCTAssertEqual(rig.poster.events.count, 3)
    }

    func testStopPartWayThroughAWait() async {
        let gate = openGate()
        let naps = OSAllocatedUnfairLock(initialState: 0)
        let rig = Rig(gate: gate, sleep: { _ in
            let count = naps.withLock { naps -> Int in
                naps += 1
                return naps
            }
            if count == 2 { gate.stop() }
        })
        await assertThrows(.stopped, rig, .wait(seconds: 5))
        XCTAssertEqual(naps.withLock { $0 }, 2)
    }

    func testStopDuringTheLastGapIsNotSuccess() async {
        let gate = openGate()
        let rig = Rig(gate: gate, onPost: { if $0 == 2 { gate.stop() } })
        await assertThrows(.stopped, rig, .type(text: "a"))
    }

    func testStopOrSecureInputPartWayThroughAChordReleasesIt() async {
        let released: [SyntheticEvent] = [
            .key(code: 55, down: true, modifiers: [.command]), .key(code: 55, down: false, modifiers: []),
        ]
        let gate = openGate()
        let stopped = Rig(gate: gate, onPost: { if $0 == 1 { gate.stop() } })
        await assertThrows(.stopped, stopped, chord)
        XCTAssertEqual(stopped.poster.events, released)

        let flag = OSAllocatedUnfairLock(initialState: false)
        let secure = Rig(secure: { flag.withLock { $0 } }, onPost: { _ in flag.withLock { $0 = true } })
        await assertThrows(.secureInputActive, secure, chord)
        XCTAssertEqual(secure.poster.events, released)
    }

    func testMovingOnToAPasswordFieldIsStillSuccess() async {
        let flag = OSAllocatedUnfairLock(initialState: false)
        let rig = Rig(secure: { flag.withLock { $0 } }, onPost: { if $0 == 4 { flag.withLock { $0 = true } } })
        let error = await rig.performInTask(.type(text: "a\t"))
        XCTAssertNil(error)
    }

    // MARK: Where the input goes

    func testKeysStopWhenAnotherAppComesToTheFront() async {
        for next in [KeyTarget.app(processID: 8), .unknown, .swoop] {
            let hook = OSAllocatedUnfairLock<FakeSurroundings?>(initialState: nil)
            let rig = Rig(onPost: { _ in hook.withLock { $0 }?.setTarget(next) })
            hook.withLock { $0 = rig.surroundings }
            await assertThrows(next == .swoop ? .ownWindow : .focusChanged, rig, .type(text: "abc"))
            XCTAssertEqual(rig.poster.events, [.text("a", down: true), .text("a", down: false)])
        }
        let unknown = Rig()
        unknown.surroundings.setTarget(.unknown)
        await assertThrows(.focusChanged, unknown, chord)
        XCTAssertEqual(unknown.poster.events, [])
    }

    func testNothingGoesToOwnWindows() async {
        let mouse = Rig()
        mouse.surroundings.setOwn(true)
        await assertThrows(.ownWindow, mouse, .click(at: point, button: .left, count: 1))
        await assertThrows(.ownWindow, mouse, .scroll(direction: .down, amount: 1, at: point))
        await assertThrows(.ownWindow, mouse, .scroll(direction: .down, amount: 1, at: nil))
        XCTAssertEqual(mouse.poster.events, [])

        let keys = Rig()
        keys.surroundings.setTarget(.swoop)
        await assertThrows(.ownWindow, keys, .type(text: "a"))
        await assertThrows(.ownWindow, keys, chord)
        XCTAssertEqual(keys.poster.events, [])
    }

    func testOwnWindowThatAppearsBeforeTheClickIsSpared() async {
        let hook = OSAllocatedUnfairLock<FakeSurroundings?>(initialState: nil)
        let rig = Rig(onPost: { _ in hook.withLock { $0 }?.setOwn(true) })
        hook.withLock { $0 = rig.surroundings }
        await assertThrows(.ownWindow, rig, .click(at: point, button: .left, count: 1))
        XCTAssertEqual(rig.poster.events, [.mouseMoved(to: point)])
    }

    // MARK: Failures

    func testMissingPermissionIsAnError() async {
        let rig = Rig(inputAllowed: false)
        for action in everyAction.prefix(5) {
            await assertThrows(.inputNotAllowed, rig, action)
        }
        XCTAssertEqual(rig.poster.events, [])
    }

    func testAReleaseThatCannotBeMadeMeansNoPress() async {
        let click = Rig(isBroken: { if case .mouseUp = $0 { return true } else { return false } })
        await assertThrows(.eventUnavailable, click, .click(at: point, button: .left, count: 1))
        XCTAssertEqual(click.poster.events, [.mouseMoved(to: point)])

        let isKeyUp: @Sendable (SyntheticEvent) -> Bool = {
            switch $0 {
            case .key(_, let down, _), .text(_, let down): return !down
            default: return false
            }
        }
        for action in [chord, .type(text: "a"), .type(text: "\n")] {
            let rig = Rig(isBroken: isKeyUp)
            await assertThrows(.eventUnavailable, rig, action)
            XCTAssertEqual(rig.poster.events, [])
        }
    }

    func testAppErrorsAreForwarded() async {
        await assertThrows(.appRefused("Broken"), Rig(), .openApp(name: "Broken"))
    }

    func testActionsNeverOverlap() async throws {
        let rig = Rig(sleep: { _ in try await Task.sleep(for: .milliseconds(1)) })
        let performer = rig.performer
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await performer.perform(.key(KeyStroke(key: "s", modifiers: [.command, .shift]))) }
            group.addTask { try await performer.perform(.type(text: "aaaa")) }
            try await group.waitForAll()
        }
        let events = rig.poster.events
        XCTAssertEqual(events.count, 14)
        let isText = events.map { event -> Bool in
            if case .text = event { return true }
            return false
        }
        // All of one, then all of the other.
        XCTAssertEqual(zip(isText, isText.dropFirst()).filter { $0 != $1 }.count, 1)
    }

    // MARK: Practice mode

    func testSwitchingPracticeModeEndsTheRunningAction() async {
        for switches in [[true], [true, false]] {
            let hook = OSAllocatedUnfairLock<InputPerformer?>(initialState: nil)
            let rig = Rig(onPost: { _ in
                for on in switches { hook.withLock { $0 }?.setPracticeMode(on) }
            })
            hook.withLock { $0 = rig.performer.base }
            await assertThrows(.practiceModeChanged, rig, .type(text: "abc"))
            XCTAssertEqual(rig.poster.events.count, 2)
            hook.withLock { $0 = nil }
        }
    }

    func testPracticeModeSwitchedOnLater() async throws {
        let told = OSAllocatedUnfairLock(initialState: 0)
        let rig = Rig(onPractice: { _ in told.withLock { $0 += 1 } })
        try await rig.performer.perform(.type(text: "a"))
        rig.performer.setPracticeMode(true)
        XCTAssertTrue(rig.performer.base.isPracticeMode)
        for _ in 0..<(InputPerformer.practiceLogLimit + 5) {
            try await rig.performer.perform(.type(text: "b"))
        }
        XCTAssertEqual(rig.poster.events.count, 2)
        XCTAssertEqual(told.withLock { $0 }, InputPerformer.practiceLogLimit + 5)
        XCTAssertEqual(rig.performer.practiceLog.count, InputPerformer.practiceLogLimit)
        rig.performer.base.clearPracticeLog()
        XCTAssertEqual(rig.performer.practiceLog, [])
    }

    func testPracticeModeRefusesKeysThatWouldNotWork() async {
        let rig = Rig(practice: true)
        await assertThrows(.unsupportedKey("%"), rig, .key(KeyStroke(key: "%")))
        XCTAssertEqual(rig.performer.practiceLog, [])
    }

    // MARK: Keys

    func testShiftIsAddedWhenTheCharacterNeedsIt() async throws {
        let rig = Rig()
        try await rig.performer.perform(.key(KeyStroke(key: "?")))
        XCTAssertEqual(rig.poster.events, [
            .key(code: 56, down: true, modifiers: [.shift]),
            .key(code: 44, down: true, modifiers: [.shift]),
            .key(code: 44, down: false, modifiers: [.shift]),
            .key(code: 56, down: false, modifiers: []),
        ])
    }

    func testKeysOutsideTheContractAreRefused() async {
        let rig = Rig()
        for key in ["", "return ", "\u{0B}", "\u{2028}", "\u{F700}", "é", "ss"] {
            await assertThrows(.unsupportedKey(key), rig, .key(KeyStroke(key: key)))
        }
        XCTAssertEqual(rig.poster.events, [])
    }

    func testEverySpellingPressesTheKeyTheSafetyCheckSaw() async throws {
        let spellings: [(String, UInt16)] = [
            ("Return", 36), ("enter", 36), ("\n", 36), ("\r", 36), ("\t", 48), ("Esc", 53), (" ", 49), ("S", 1),
        ]
        for (key, code) in spellings {
            let rig = Rig()
            try await rig.performer.perform(.key(KeyStroke(key: key)))
            XCTAssertEqual(rig.poster.events, [
                .key(code: code, down: true, modifiers: []), .key(code: code, down: false, modifiers: []),
            ])
        }
        XCTAssertEqual(InputPerformer.summary(of: .key(KeyStroke(key: "\n"))), "Would press return")
    }

    func testKeyCodes() {
        XCTAssertEqual(Set(FixedKeyCodes.named.keys), Set(KeyStroke.namedKeys))
        XCTAssertEqual(Set(FixedKeyCodes.modifiers.map { $0.modifier }), Set(KeyModifier.allCases))
        let expected: [String: Int] = [
            "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "escape": kVK_Escape,
            "forwarddelete": kVK_ForwardDelete, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "down": kVK_DownArrow, "up": kVK_UpArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp,
            "pagedown": kVK_PageDown,
        ]
        XCTAssertEqual(FixedKeyCodes.named.mapValues { Int($0) }, expected)
    }

    func testLayoutSearch() {
        /// Three keys of a layout: what each gives plain, with Shift, with Command, and with both.
        func find(
            _ character: String, _ modifiers: Set<KeyModifier>, in keys: [UInt16: [String]]
        ) -> KeyMatch? {
            KeySearch.find(character, modifiers: modifiers) { code, layer in
                let place: Int
                switch layer {
                case .base: place = 0
                case .shift: place = 1
                case .command: place = 2
                case .commandShift: place = 3
                }
                return keys[code]?[place]
            }
        }
        let american: [UInt16: [String]] = [0: ["a", "A", "a", "a"], 24: ["=", "+", "=", "="]]
        XCTAssertEqual(find("a", [.command], in: american), KeyMatch(code: 0, needsShift: false))
        XCTAssertEqual(find("+", [], in: american), KeyMatch(code: 24, needsShift: true))
        XCTAssertEqual(find("+", [.command], in: american), KeyMatch(code: 24, needsShift: true))
        XCTAssertNil(find("z", [], in: american))

        let french: [UInt16: [String]] = [0: ["q", "Q", "q", "q"], 12: ["a", "A", "a", "a"], 18: ["&", "1", "&", "1"]]
        XCTAssertEqual(find("a", [.command], in: french), KeyMatch(code: 12, needsShift: false))
        XCTAssertEqual(find("1", [.command], in: french), KeyMatch(code: 18, needsShift: true))

        let russian: [UInt16: [String]] = [8: ["с", "С", "c", "c"], 26: ["7", "?", "7", "&"], 44: [".", ",", "/", "?"]]
        XCTAssertEqual(find("c", [.control], in: russian), KeyMatch(code: 8, needsShift: false))
        XCTAssertNil(find("c", [], in: russian))
        XCTAssertEqual(find("?", [.command], in: russian), KeyMatch(code: 44, needsShift: true))
        // Command turns this key into another one, so its Shift character is not to be trusted.
        XCTAssertNil(find(",", [.command], in: russian))
        // The number pad is never used.
        XCTAssertNil(find("7", [], in: [89: ["7", "7", "7", "7"]]))
    }

    // MARK: Real events, never posted

    private func make(_ event: SyntheticEvent) throws -> CGEvent {
        let made = try XCTUnwrap(CGEventPoster.makeCGEvent(event))
        XCTAssertEqual(made.getIntegerValueField(.eventSourceUserData), SwoopEventTag.value)
        return made
    }

    func testMouseEvents() throws {
        let place = CGPoint(x: 10, y: 20)
        let cases: [(SyntheticEvent, CGEventType, Int64, Int64)] = [
            (.mouseDown(button: .left, at: point, clickState: 1), .leftMouseDown, 0, 1),
            (.mouseUp(button: .left, at: point, clickState: 2), .leftMouseUp, 0, 2),
            (.mouseDown(button: .right, at: point, clickState: 2), .rightMouseDown, 1, 2),
            (.mouseUp(button: .right, at: point, clickState: 1), .rightMouseUp, 1, 1),
        ]
        for (event, type, button, clicks) in cases {
            let made = try make(event)
            XCTAssertEqual(made.type, type)
            XCTAssertEqual(made.location, place)
            XCTAssertEqual(made.getIntegerValueField(.mouseEventButtonNumber), button)
            XCTAssertEqual(made.getIntegerValueField(.mouseEventClickState), clicks)
            XCTAssertEqual(made.flags, [])
        }
        let move = try make(.mouseMoved(to: point))
        XCTAssertEqual(move.type, .mouseMoved)
        XCTAssertEqual(move.location, place)
    }

    func testKeyEvents() throws {
        let down = try make(.key(code: 1, down: true, modifiers: [.command, .option]))
        XCTAssertEqual(down.type, .keyDown)
        XCTAssertEqual(down.getIntegerValueField(.keyboardEventKeycode), 1)
        XCTAssertEqual(down.flags, [.maskCommand, .maskAlternate])
        XCTAssertEqual(try make(.key(code: 1, down: false, modifiers: [.shift])).type, .keyUp)
        XCTAssertEqual(
            try make(.key(code: 123, down: true, modifiers: [.shift])).flags,
            [.maskShift, .maskSecondaryFn, .maskNumericPad])
        XCTAssertEqual(try make(.key(code: 117, down: true, modifiers: [])).flags, .maskSecondaryFn)
    }

    func testTextAndScrollEvents() throws {
        for text in ["é", "👍", "👨‍👩‍👧‍👦"] {
            let made = try make(.text(text, down: true))
            var length = 0
            var units = [UniChar](repeating: 0, count: 32)
            made.keyboardGetUnicodeString(maxStringLength: 32, actualStringLength: &length, unicodeString: &units)
            XCTAssertEqual(String(utf16CodeUnits: units, count: length), text)
        }
        let scroll = try make(.scroll(vertical: 3, horizontal: -3))
        XCTAssertEqual(scroll.type, .scrollWheel)
        XCTAssertEqual(scroll.getIntegerValueField(.scrollWheelEventDeltaAxis1), 3)
        XCTAssertEqual(scroll.getIntegerValueField(.scrollWheelEventDeltaAxis2), -3)
    }
}
