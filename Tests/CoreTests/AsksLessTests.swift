import XCTest
import SwoopShared
@testable import SwoopCore

/// The gate as the app uses it: no question when nothing risky was found and Swoop is merely not sure.
final class AsksLessTests: XCTestCase {
    private func decide(_ action: Action, _ snapshot: ScreenSnapshot, image: ScreenImage? = nil) -> StepDecision {
        StepGate(asksLess: true).check(.action(action, riskHint: nil), seen: snapshot, image: image, now: snapshot)
    }

    private func isRun(_ decision: StepDecision) -> Bool {
        if case .run = decision { return true }
        return false
    }

    private func isAsked(_ decision: StepDecision) -> Bool {
        if case .needsConfirmation = decision { return true }
        return false
    }

    private func partly(_ snapshot: ScreenSnapshot) -> ScreenSnapshot {
        var snapshot = snapshot
        snapshot.isComplete = false
        return snapshot
    }

    private func focused(_ element: UIElement, _ app: AppInfo) -> ScreenSnapshot {
        Fixtures.screen(app, [element], focus: element)
    }

    func testDoubtsDoNotAsk() {
        XCTAssertTrue(isRun(decide(clickOne(), partly(screen(label: "Play")))))
        let spot = Action.click(target: .imagePoint(x: 10, y: 10, label: "New tab"), button: .left, count: 1)
        XCTAssertTrue(isRun(decide(spot, Fixtures.screen(Fixtures.browser), image: Fixtures.image())))
        let search = Fixtures.element(2, "AXSearchField", "Search")
        XCTAssertTrue(isRun(decide(key("return"), focused(search, Fixtures.browser))))
        let address = Fixtures.element(2, "AXTextField", "Address and search bar", value: "")
        XCTAssertTrue(isRun(decide(.type(text: "example.com\n"), focused(address, Fixtures.browser))))
    }

    func testRisksStillAsk() {
        XCTAssertTrue(isAsked(decide(clickOne(), partly(screen(label: "Pay")))))
        XCTAssertTrue(isAsked(decide(clickOne(), screen(label: "Rename"))))
        let spot = Action.click(target: .imagePoint(x: 10, y: 10, label: "Send"), button: .left, count: 1)
        XCTAssertTrue(isAsked(decide(spot, Fixtures.screen(Fixtures.browser), image: Fixtures.image())))
        let name = Fixtures.element(2, "AXTextField", "Name")
        XCTAssertTrue(isAsked(decide(.type(text: "new name"), focused(name, Fixtures.finder))))
        let chat = Fixtures.element(2, "AXTextArea", "Message")
        XCTAssertTrue(isAsked(decide(key("return"), focused(chat, Fixtures.browser))))
        let large = Fixtures.element(2, "AXTextArea", "Search or message")
        XCTAssertTrue(isAsked(decide(key("return"), focused(large, Fixtures.browser))))
        let box = Fixtures.element(2, "AXTextField", "Search")
        let page = Fixtures.element(3, "AXWebArea", "", x: 0, y: 0, width: 800, height: 600)
        XCTAssertTrue(isAsked(decide(key("return"), Fixtures.screen(Fixtures.browser, [page, box], focus: box))))
        let address = Fixtures.element(2, "AXTextField", "Address and search bar", value: "javascript")
        XCTAssertTrue(isAsked(decide(.type(text: ":alert(1)\n"), focused(address, Fixtures.browser))))
    }
}
