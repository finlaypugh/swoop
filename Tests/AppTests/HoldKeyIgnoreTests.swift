import SwoopActing
import SwoopInterface
import SwoopShared
import XCTest
@testable import Swoop

final class HoldKeyIgnoreTests: XCTestCase {
    private func changed(_ code: UInt16, _ modifiers: Set<KeyModifier>) -> InterruptEvent {
        InterruptEvent(kind: .modifiersChanged(code: code, modifiers: modifiers), time: 1)
    }

    private func key(_ code: UInt16, _ modifiers: Set<KeyModifier> = [], isRepeat: Bool = false) -> InterruptEvent {
        InterruptEvent(kind: .keyDown(code: code, modifiers: modifiers, isRepeat: isRepeat), time: 1)
    }

    func testAPressThatNobodyWatchedStillBelongsToTheTalkKey() {
        // Without being told, a repeat with one modifier already up looks like input.
        XCTAssertFalse(HoldKeyIgnore(.standard).ignores(key(49, [.shift], isRepeat: true)))

        let ignore = HoldKeyIgnore(.standard)
        ignore.talkKeyIsDown()
        XCTAssertTrue(ignore.ignores(key(49, [.shift], isRepeat: true)))
        XCTAssertTrue(ignore.ignores(changed(59, [.shift])))
        XCTAssertTrue(ignore.ignores(changed(56, [])))
        // Anything else is still the user's input.
        XCTAssertFalse(ignore.ignores(changed(56, [.shift])))
        XCTAssertFalse(ignore.ignores(key(0)))
        XCTAssertFalse(ignore.ignores(InterruptEvent(kind: .mouseDown, time: 1)))
    }

    func testTheModifiersAreUpOnlyWhenBothAre() {
        let ignore = HoldKeyIgnore(.standard)
        XCTAssertTrue(ignore.areModifiersUp)
        ignore.talkKeyIsDown()
        XCTAssertFalse(ignore.areModifiersUp)
        _ = ignore.ignores(changed(59, [.shift]))
        XCTAssertFalse(ignore.areModifiersUp)
        // The mouse says nothing about them.
        _ = ignore.ignores(InterruptEvent(kind: .mouseDown, time: 1))
        XCTAssertFalse(ignore.areModifiersUp)
        _ = ignore.ignores(changed(56, []))
        XCTAssertTrue(ignore.areModifiersUp)
    }
}
