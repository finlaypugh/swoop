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
        for next in [KeyTarget.app(processID: 8, bundleID: "test.front"), .unknown, .swoop] {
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

    func testKeysOnlyGoToTheAppThatWasChecked() async throws {
        let rig = Rig()
        let input = try XCTUnwrap(rig.performer.input)
        let others = [AppInfo(bundleID: "test.other", name: "Other"), AppInfo(bundleID: "", name: ""), nil]
        for app in others {
            for action in [ResolvedAction.type(text: "a"), chord] {
                do {
                    try await input.perform(action, checkedIn: app)
                    XCTFail("the keys went to an unchecked app")
                } catch {
                    XCTAssertEqual(error as? ActingError, .focusChanged)
                }
            }
        }
        rig.surroundings.setTarget(.app(processID: 7, bundleID: ""))
        do {
            try await input.perform(.type(text: "a"), checkedIn: AppInfo(bundleID: "", name: ""))
            XCTFail("an app without an identifier was accepted")
        } catch {
            XCTAssertEqual(error as? ActingError, .focusChanged)
        }
        XCTAssertEqual(rig.poster.events, [])

        rig.surroundings.setTarget(.app(processID: 7, bundleID: "test.front"))
        try await input.perform(.type(text: "a"), checkedIn: AppInfo(bundleID: "test.front", name: "Front"))
        XCTAssertEqual(rig.poster.events.count, 2)
    }

    /// A stop, or secure input, while the performer waits for the main thread must still prevent the press.
    func testNothingFollowsAStopDuringTheLastQuestion() async {
        // Keys ask once to learn the app and once more right before the press.
        let cases: [(ResolvedAction, Int)] = [
            (.click(at: point, button: .left, count: 1), 1), (.scroll(direction: .down, amount: 1, at: nil), 1),
            (.type(text: "a"), 2), (chord, 2),
        ]
        for (action, question) in cases {
            let gate = openGate()
            let stopped = Rig(gate: gate)
            stopped.surroundings.setHook { if $0 == question { gate.stop() } }
            await assertThrows(.stopped, stopped, action)
            XCTAssertEqual(stopped.poster.events, [])

            let flag = OSAllocatedUnfairLock(initialState: false)
            let secure = Rig(secure: { flag.withLock { $0 } })
            secure.surroundings.setHook { if $0 == question { flag.withLock { $0 = true } } }
            await assertThrows(.secureInputActive, secure, action)
            XCTAssertEqual(secure.poster.events, [])
        }
    }

    func testNoClickOnAPasswordFieldOrAnUnreadablePlace() async {
        let cases: [(ClickPlace, ActingError)] = [
            (.passwordField, .passwordField), (.unreadable, .placeUnreadable),
        ]
        for (place, expected) in cases {
            for button in [MouseButton.left, .right] {
                let rig = Rig()
                rig.surroundings.setPlace(place)
                await assertThrows(expected, rig, .click(at: point, button: button, count: 2))
                XCTAssertEqual(rig.poster.events, [.mouseMoved(to: point)])
            }
        }
        // One that appears after the first click of two.
        let hook = OSAllocatedUnfairLock<FakeSurroundings?>(initialState: nil)
        let rig = Rig(onPost: { if $0 == 3 { hook.withLock { $0 }?.setPlace(.passwordField) } })
        hook.withLock { $0 = rig.surroundings }
        await assertThrows(.passwordField, rig, .click(at: point, button: .left, count: 2))
        XCTAssertEqual(rig.poster.events.count, 3)
    }

    func testAStopWhileThePlaceIsReadPreventsTheClick() async {
        let gate = openGate()
        let rig = Rig(gate: gate)
        // Two questions about Swoop's own windows come first, for the move and for the press.
        rig.surroundings.setHook { if $0 == 3 { gate.stop() } }
        await assertThrows(.stopped, rig, .click(at: point, button: .left, count: 1))
        XCTAssertEqual(rig.poster.events, [.mouseMoved(to: point)])
    }

    func testNoClickOnAWindowOfSwoopThatOpensWhileThePlaceIsRead() async {
        for button in [MouseButton.left, .right] {
            let rig = Rig()
            let surroundings = OSAllocatedUnfairLock<FakeSurroundings?>(initialState: rig.surroundings)
            // Two questions about Swoop's own windows come first, then the place.
            rig.surroundings.setHook { if $0 == 3 { surroundings.withLock { $0 }?.setOwn(true) } }
            await assertThrows(.ownWindow, rig, .click(at: point, button: button, count: 1))
            XCTAssertEqual(rig.poster.events, [.mouseMoved(to: point)])
        }
    }

    func testAStopDuringTheQuestionAfterThePlacePreventsTheClick() async {
        let gate = openGate()
        let rig = Rig(gate: gate)
        rig.surroundings.setHook { if $0 == 4 { gate.stop() } }
        await assertThrows(.stopped, rig, .click(at: point, button: .left, count: 1))
        XCTAssertEqual(rig.poster.events, [.mouseMoved(to: point)])
    }

    func testThePlaceIsNeverAskedOfSwoop() {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let marker = ScreenWindow(number: 1, processID: 7, layer: 25, frame: frame)
        let other = ScreenWindow(number: 2, processID: 8, layer: 0, frame: frame)
        func asked(_ windows: [ScreenWindow]?) -> [Int32] {
            var asked: [Int32] = []
            let hit: Int32? = ClickPlace.frontHit(
                at: CGPoint(x: 10, y: 20), except: 7, windows: windows, display: nil,
                ask: {
                    asked.append($0)
                    return $0
                })
            XCTAssertEqual(hit, asked.first)
            return asked
        }
        XCTAssertEqual(asked([marker, other]), [8])
        XCTAssertEqual(asked([marker]), [])
        XCTAssertEqual(asked(nil), [])
    }

    func testTheMenuBarIsAskedOfTheAppThatOwnsItsMenus() {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 30)
        let bar = ScreenWindow(number: 1, processID: 3, layer: 24, frame: frame, isMenuBar: true)
        let statusItem = ScreenWindow(number: 2, processID: 9, layer: 25, frame: frame)
        func asked(_ windows: [ScreenWindow], owner: Int32?) -> Int32? {
            ClickPlace.frontHit(
                at: CGPoint(x: 10, y: 20), except: 7, windows: windows, display: nil, menuBarOwner: owner,
                ask: { $0 })
        }
        XCTAssertEqual(asked([bar], owner: 8), 8)
        XCTAssertEqual(asked([statusItem, bar], owner: 8), 9)
        XCTAssertNil(asked([bar], owner: nil))
        XCTAssertNil(asked([bar], owner: 7))
    }

    func testWhatCountsAsAPasswordField() {
        /// Elements are numbers, and each lies inside the next one.
        func judge(secure: Int?, unreadable: Int? = nil, last: Int, isCutOff: Bool = false) -> ClickPlace {
            ClickPlace.judge(
                0, isSecure: { $0 == unreadable ? nil : $0 == secure },
                parent: { $0 < last ? .value($0 + 1) : (isCutOff ? .failed : .nothing) })
        }
        XCTAssertEqual(judge(secure: nil, last: 3), .harmless)
        XCTAssertEqual(judge(secure: nil, last: 100), .harmless)
        XCTAssertEqual(judge(secure: 0, last: 3), .passwordField)
        XCTAssertEqual(judge(secure: 2, last: 3), .passwordField)
        XCTAssertEqual(judge(secure: nil, unreadable: 0, last: 3), .unreadable)
        XCTAssertEqual(judge(secure: nil, last: 1, isCutOff: true), .unreadable)

        XCTAssertEqual(ClickPlace.isSecure([.value("AXSecureTextField"), .failed]), true)
        XCTAssertEqual(ClickPlace.isSecure([.nothing, .value("AXSecureTextField")]), true)
        XCTAssertEqual(ClickPlace.isSecure([.nothing, .value("AXButton")]), false)
        XCTAssertNil(ClickPlace.isSecure([.failed, .value("AXTextField")]))
    }

    func testNoQuestionIsAskedWhileModifiersAreHeld() async throws {
        let poster = OSAllocatedUnfairLock<RecordingPoster?>(initialState: nil)
        let rig = Rig()
        poster.withLock { $0 = rig.poster }
        let posted = OSAllocatedUnfairLock(initialState: [Int]())
        rig.surroundings.setHook { _ in
            let count = poster.withLock { $0 }?.events.count ?? -1
            posted.withLock { $0.append(count) }
        }
        try await rig.performer.perform(chord)
        XCTAssertEqual(posted.withLock { $0 }, [0, 0])
        XCTAssertEqual(rig.poster.events.count, 4)
    }

    func testOnlyThePlaceOfTheActionCounts() async throws {
        let rig = Rig()
        rig.surroundings.setOwnFrame(ScreenRect(x: 0, y: 0, width: 100, height: 100))
        let free = ScreenPoint(x: 500, y: 500)
        await assertThrows(.ownWindow, rig, .click(at: point, button: .left, count: 1))
        await assertThrows(.ownWindow, rig, .scroll(direction: .down, amount: 1, at: point))
        XCTAssertEqual(rig.poster.events, [])

        try await rig.performer.perform(.click(at: free, button: .right, count: 1))
        try await rig.performer.perform(.scroll(direction: .down, amount: 1, at: free))
        XCTAssertEqual(rig.poster.events, [
            .mouseMoved(to: free),
            .mouseDown(button: .right, at: free, clickState: 1),
            .mouseUp(button: .right, at: free, clickState: 1),
            .mouseMoved(to: free),
            .scroll(vertical: -3, horizontal: 0),
        ])

        // A scroll goes to the pointer, wherever it was sent before.
        rig.surroundings.setPointer(point)
        await assertThrows(.ownWindow, rig, .scroll(direction: .down, amount: 1, at: nil))
        await assertThrows(.ownWindow, rig, .scroll(direction: .down, amount: 1, at: free))
        XCTAssertEqual(rig.poster.events.count, 6)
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
        await assertThrows(.practiceModeChanged, rig, .type(text: "a"))
        let input = try rig.performer.base.begin(since: rig.gate.mark)
        for number in 0..<(InputPerformer.practiceLogLimit + 5) {
            try await input.perform(.type(text: "\(number)"))
        }
        XCTAssertEqual(rig.performer.practiceLog.first?.action, .type(text: "5"))
        XCTAssertEqual(rig.performer.practiceLog.last?.action, .type(text: "204"))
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
        // The layout is asked with the modifiers that will be held.
        await assertThrows(.unsupportedKey("1"), rig, .key(KeyStroke(key: "1")))
        try await rig.performer.perform(.key(KeyStroke(key: "1", modifiers: [.command])))
        XCTAssertTrue(rig.poster.events.contains(.key(code: 18, down: true, modifiers: [.command, .shift])))
    }

    func testWaitTakesTheWholeTimeInShortSlices() async throws {
        let naps = OSAllocatedUnfairLock(initialState: [Double]())
        let rig = Rig(sleep: { time in naps.withLock { $0.append(time) } })
        try await rig.performer.perform(.wait(seconds: 0.25))
        let taken = naps.withLock { $0 }
        XCTAssertEqual(taken.reduce(0, +), 0.25, accuracy: 0.001)
        XCTAssertLessThanOrEqual(taken.max() ?? 1, 0.1)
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
        let modifiers: [KeyModifier: Int] = [
            .command: kVK_Command, .shift: kVK_Shift, .option: kVK_Option, .control: kVK_Control,
        ]
        for entry in FixedKeyCodes.modifiers {
            XCTAssertEqual(Int(entry.code), modifiers[entry.modifier])
        }
        XCTAssertEqual(KeySearch.Layer.allCases.map { SystemKeyLayout.modifierState($0) }, [0, 2, 1, 3])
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

    func testPostingDoesNotHoldBackTheUsersInput() throws {
        let source = try XCTUnwrap(CGEventPoster.makeSource())
        XCTAssertEqual(source.localEventsSuppressionInterval, 0)
        let everything: CGEventFilterMask = [
            .permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents,
        ]
        for state in [CGEventSuppressionState.eventSuppressionStateSuppressionInterval,
                      .eventSuppressionStateRemoteMouseDrag] {
            XCTAssertEqual(source.getLocalEventsFilterDuringSuppressionState(state), everything)
        }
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
