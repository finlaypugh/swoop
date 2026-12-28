import XCTest
import SwoopShared
@testable import Swoop

@MainActor
final class ReachTests: XCTestCase {
    private let back = ResolvedAction.key(KeyStroke(key: "[", modifiers: [.command]))

    func testGoToOpensOnlyAnInstalledApp() async {
        let harness = Harness()
        await harness.run("switch to Chrome")
        XCTAssertEqual(harness.hands.performed, [.openApp(name: "Chrome")])
        XCTAssertEqual(harness.model.requests.count, 0)

        let other = Harness()
        await other.run("go to Accounts")
        XCTAssertEqual(other.hands.performed, [])
        XCTAssertEqual(other.model.requests.first?.text, "go to Accounts")
    }

    func testGoBackOutsideABrowserIsForTheModel() async {
        let harness = Harness()
        await harness.run("go back")
        XCTAssertEqual(harness.hands.performed, [])
        XCTAssertEqual(harness.model.requests.first?.text, "go back")
    }

    func testGoBackInABrowserNeedsNoModel() async {
        let safari = ScreenSnapshot(
            app: AppInfo(bundleID: "com.apple.Safari", name: "Safari"), windowTitle: "Example",
            isAccessibilityAvailable: true, isSecureInputActive: false, isComplete: true)
        let harness = Harness(screen: FakeScreen(safari))
        await harness.run("go back")
        XCTAssertEqual(harness.hands.performed, [back])
        XCTAssertEqual(harness.model.requests.count, 0)
    }
}
