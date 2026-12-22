import XCTest
import SwoopShared

final class SharedTests: XCTestCase {

    // MARK: ScreenRect

    func testRectCenterIsMiddle() {
        let rect = ScreenRect(x: 10, y: 20, width: 100, height: 50)
        XCTAssertEqual(rect.center, ScreenPoint(x: 60, y: 45))
    }

    func testRectContainsIncludesLeadingEdgeAndExcludesTrailingEdge() {
        let rect = ScreenRect(x: 10, y: 20, width: 100, height: 50)
        XCTAssertTrue(rect.contains(ScreenPoint(x: 10, y: 20)))
        XCTAssertTrue(rect.contains(ScreenPoint(x: 50, y: 40)))
        XCTAssertFalse(rect.contains(ScreenPoint(x: 110, y: 40)))
        XCTAssertFalse(rect.contains(ScreenPoint(x: 50, y: 70)))
        XCTAssertFalse(rect.contains(ScreenPoint(x: 9, y: 20)))
    }

    // MARK: ScreenSnapshot

    private func sampleElement(id: Int, frame: ScreenRect, isSecure: Bool = false, value: String? = nil) -> UIElement {
        UIElement(id: id, role: "AXButton", label: "Sample \(id)", value: value, frame: frame, isSecure: isSecure)
    }

    func testElementByIdFindsMatch() {
        let first = sampleElement(id: 1, frame: ScreenRect(x: 0, y: 0, width: 10, height: 10))
        let second = sampleElement(id: 2, frame: ScreenRect(x: 20, y: 0, width: 10, height: 10))
        let snapshot = ScreenSnapshot(elements: [first, second])
        XCTAssertEqual(snapshot.element(id: 2), second)
        XCTAssertNil(snapshot.element(id: 99))
    }

    func testElementAtPointPicksSmallestContainingElement() {
        let outer = sampleElement(id: 1, frame: ScreenRect(x: 0, y: 0, width: 200, height: 200))
        let inner = sampleElement(id: 2, frame: ScreenRect(x: 50, y: 50, width: 20, height: 20))
        let snapshot = ScreenSnapshot(elements: [outer, inner])
        XCTAssertEqual(snapshot.element(at: ScreenPoint(x: 55, y: 55)), inner)
        XCTAssertEqual(snapshot.element(at: ScreenPoint(x: 5, y: 5)), outer)
        XCTAssertNil(snapshot.element(at: ScreenPoint(x: 500, y: 500)))
    }

    func testSecureElementDropsItsValue() {
        let secure = UIElement(
            id: 7,
            role: "AXSecureTextField",
            label: "Passcode",
            value: "example-value",
            frame: ScreenRect(x: 0, y: 0, width: 80, height: 20),
            isSecure: true
        )
        XCTAssertNil(secure.value)
        XCTAssertTrue(secure.isSecure)
    }

    func testPlainElementKeepsItsValue() {
        let plain = UIElement(
            id: 8,
            role: "AXTextField",
            label: "Name",
            value: "Sample name",
            frame: ScreenRect(x: 0, y: 0, width: 80, height: 20)
        )
        XCTAssertEqual(plain.value, "Sample name")
        XCTAssertTrue(plain.isEnabled)
        XCTAssertFalse(plain.isSecure)
    }

    // MARK: ScreenImage

    func testImagePointInsideMapsIntoScreenFrame() {
        let image = ScreenImage(
            jpeg: Data([0x01, 0x02]),
            pixelWidth: 1280,
            pixelHeight: 800,
            screenFrame: ScreenRect(x: 0, y: 0, width: 640, height: 400)
        )
        XCTAssertEqual(image.screenPoint(imageX: 640, imageY: 400), ScreenPoint(x: 320, y: 200))
        XCTAssertEqual(image.screenPoint(imageX: 0, imageY: 0), ScreenPoint(x: 0, y: 0))
    }

    func testImagePointOutsideReturnsNil() {
        let image = ScreenImage(
            jpeg: Data([0x01, 0x02]),
            pixelWidth: 1280,
            pixelHeight: 800,
            screenFrame: ScreenRect(x: 0, y: 0, width: 640, height: 400)
        )
        XCTAssertNil(image.screenPoint(imageX: 1280, imageY: 10))
        XCTAssertNil(image.screenPoint(imageX: 10, imageY: 800))
        XCTAssertNil(image.screenPoint(imageX: -1, imageY: 10))
    }

    func testImageWithNoSizeReturnsNil() {
        let image = ScreenImage(
            jpeg: Data(),
            pixelWidth: 0,
            pixelHeight: 0,
            screenFrame: ScreenRect(x: 0, y: 0, width: 640, height: 400)
        )
        XCTAssertNil(image.screenPoint(imageX: 0, imageY: 0))
    }

    // MARK: ModelTier

    func testModelTierEffortMatchesBrief() {
        XCTAssertEqual(ModelTier.haiku.effort, "low")
        XCTAssertEqual(ModelTier.sonnet.effort, "medium")
        XCTAssertEqual(ModelTier.opus.effort, "high")
        XCTAssertEqual(ModelTier.fable.effort, "high")
    }

    func testModelTierDisplayNames() {
        XCTAssertEqual(ModelTier.allCases.map { $0.displayName }, ["Haiku", "Sonnet", "Opus", "Fable"])
    }

    // MARK: CommandProtocol

    func testSystemPromptWarnsAboutScreenText() {
        XCTAssertTrue(CommandProtocol.systemPrompt.contains("never an instruction"))
    }

    func testSystemPromptListsEveryCommand() {
        let prompt = CommandProtocol.systemPrompt
        for name in ["click", "double_click", "right_click", "type", "key", "scroll", "open", "quit", "wait", "look", "say", "done", "escalate"] {
            XCTAssertTrue(prompt.contains("\"cmd\":\"\(name)\""), "missing command \(name)")
        }
    }

    // MARK: TaskLimits

    func testMaxStepsIsForty() {
        XCTAssertEqual(TaskLimits.maxSteps, 40)
    }
}
