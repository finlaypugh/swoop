import XCTest
import SwoopShared
@testable import SwoopCore

final class ActionResolverTests: XCTestCase {
    private func click(_ target: ClickTarget) -> Action { .click(target: target, button: .left, count: 1) }

    private func failure(_ action: Action, _ snapshot: ScreenSnapshot, _ image: ScreenImage? = nil) -> ResolutionFailure? {
        guard case let .failure(failure) = ActionResolver.resolve(action, snapshot: snapshot, image: image) else { return nil }
        XCTAssertFalse(failure.reason.isEmpty)
        return failure
    }

    func testElementResolvesToItsCentre() throws {
        let snapshot = Fixtures.screen(Fixtures.editor, [Fixtures.element(4)])
        XCTAssertEqual(try ActionResolver.resolve(click(.element(id: 4)), snapshot: snapshot, image: nil).get(),
                       .click(at: ScreenPoint(x: 140, y: 110), button: .left, count: 1))
        XCTAssertEqual(
            try ActionResolver.resolve(.scroll(direction: .up, amount: 2, target: .element(id: 4)), snapshot: snapshot, image: nil).get(),
            .scroll(direction: .up, amount: 2, at: ScreenPoint(x: 140, y: 110)))
    }

    func testImagePointResolvesToTheScreen() throws {
        XCTAssertEqual(
            try ActionResolver.resolve(click(.imagePoint(x: 500, y: 100, label: "Play")), snapshot: Fixtures.screen(), image: Fixtures.image()).get(),
            .click(at: ScreenPoint(x: 1000, y: 200), button: .left, count: 1))
    }

    func testOtherActionsPassThrough() throws {
        let pairs: [(Action, ResolvedAction)] = [
            (.type(text: "a"), .type(text: "a")), (.key(KeyStroke(key: "a")), .key(KeyStroke(key: "a"))),
            (.scroll(direction: .down, amount: 1, target: nil), .scroll(direction: .down, amount: 1, at: nil)),
            (.openApp(name: "Notes"), .openApp(name: "Notes")), (.quitApp(name: "Notes"), .quitApp(name: "Notes")),
            (.wait(seconds: 1), .wait(seconds: 1)),
        ]
        for (action, resolved) in pairs {
            XCTAssertEqual(try ActionResolver.resolve(action, snapshot: Fixtures.screen(), image: nil).get(), resolved)
        }
    }

    func testFailures() {
        let one = Fixtures.element(1)
        let click1 = click(.element(id: 1))
        XCTAssertEqual(failure(click(.element(id: 9)), Fixtures.screen(Fixtures.editor, [one])), .unknownElement)
        XCTAssertEqual(failure(click1, Fixtures.screen(Fixtures.editor, [one, one])), .repeatedElement)
        XCTAssertEqual(failure(click1, Fixtures.screen(Fixtures.editor, [Fixtures.element(1, enabled: false)])), .disabledElement)
        XCTAssertEqual(failure(click1, Fixtures.screen(Fixtures.editor, [Fixtures.element(1, width: 0)])), .noVisibleArea)
        XCTAssertEqual(failure(click1, Fixtures.screen(Fixtures.editor, [Fixtures.element(1, x: .nan)])), .noVisibleArea)
        XCTAssertEqual(failure(click(.imagePoint(x: 1, y: 1, label: "Play")), Fixtures.screen()), .noImage)
        XCTAssertEqual(failure(click(.imagePoint(x: 1000, y: 1, label: "Play")), Fixtures.screen(), Fixtures.image()), .outsideImage)
        let flat = ScreenImage(jpeg: Data(), pixelWidth: 10, pixelHeight: 10, screenFrame: ScreenRect(x: 0, y: 0, width: 0, height: 5))
        XCTAssertEqual(failure(click(.imagePoint(x: 1, y: 1, label: "Play")), Fixtures.screen(), flat), .noVisibleArea)
        let off = Fixtures.screen(Fixtures.editor, [Fixtures.element(1, enabled: false)])
        XCTAssertEqual(failure(click(.imagePoint(x: 70, y: 55, label: "Play")), off, Fixtures.image()), .disabledElement)
    }
}
