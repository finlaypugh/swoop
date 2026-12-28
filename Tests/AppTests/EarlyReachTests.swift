import XCTest
import SwoopShared
@testable import Swoop

/// The pause never ends by itself here, so only words that show a name is complete open anything.
@MainActor
final class EarlyReachTests: XCTestCase {
    private func makeHarness() -> Harness {
        Harness(waitForPause: { _ in try await Task.sleep(for: .seconds(600)) })
    }

    private let all: [ResolvedAction] = [.openApp(name: "Chrome"), .openApp(name: "Spotify"), .openSite(.youtube)]

    func testEachClauseIsDoneInOrderAndOnlyOnce() async {
        let harness = makeHarness()
        harness.coordinator.voiceBegan()
        harness.coordinator.voiceHeard("open Chrome, then switch to")
        harness.coordinator.voiceHeard("open Chrome, then switch to Spotify, and go to YouTube and")
        await harness.until { harness.hands.performed == all }
        await harness.run("open Chrome, then switch to Spotify, and go to YouTube.")
        XCTAssertEqual(harness.hands.performed, all)
        XCTAssertEqual(harness.model.requests.count, 0)
    }

    func testNothingAfterAnUnknownPlaceIsDoneEarly() async {
        let harness = makeHarness()
        harness.coordinator.voiceBegan()
        harness.coordinator.voiceHeard("go to Accounts and open Chrome and")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(harness.hands.performed, [])
    }

    func testPracticeModeSendsNothingEarly() async {
        let harness = makeHarness()
        harness.coordinator.setPracticeMode(true)
        harness.coordinator.voiceBegan()
        harness.coordinator.voiceHeard("switch to Chrome and")
        await harness.run("switch to Chrome")
        XCTAssertEqual(harness.hands.performed, [])
    }

    func testTheUsersMouseOrKeyboardEndsEarlyActions() async {
        let harness = makeHarness()
        harness.coordinator.voiceBegan()
        harness.coordinator.interrupted(.userInput)
        harness.coordinator.voiceHeard("switch to Chrome and")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(harness.hands.performed, [])
    }

    func testOnlyOpenMayRunUnfinished() {
        XCTAssertFalse(makeHarness().coordinator.mayRunUnfinished("go to Chrome"))
    }
}
