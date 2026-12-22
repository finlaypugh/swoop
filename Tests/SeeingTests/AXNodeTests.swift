import ApplicationServices
import SwoopShared
import XCTest
@testable import SwoopSeeing

final class AXNodeTests: XCTestCase {
    private func boxed(_ error: AXError) throws -> AnyObject {
        var error = error
        return try XCTUnwrap(AXValueCreate(.axError, &error))
    }

    /// An answer in which every attribute is missing.
    private func blank() throws -> [AnyObject] {
        let none = try boxed(.noValue)
        return AXNode.attributes.map { _ in none }
    }

    func testDecodesAFullAnswer() throws {
        var origin = CGPoint(x: -5, y: 7)
        var size = CGSize(width: 30, height: 40)
        let values: [AnyObject] = [
            "AXTextField" as NSString, "AXSearchField" as NSString, "Find" as NSString, "detail" as NSString,
            "search field" as NSString, "Type here" as NSString, "help" as NSString, "id" as NSString,
            ["one", "two"] as NSArray, try XCTUnwrap(AXValueCreate(.cgPoint, &origin)),
            try XCTUnwrap(AXValueCreate(.cgSize, &size)), false as NSNumber, true as NSNumber,
        ]
        let info = AXNode.decode(values)
        XCTAssertEqual(info, NodeInfo(
            role: "AXTextField", subrole: "AXSearchField", title: "Find", detail: "detail",
            roleDescription: "search field", placeholder: "Type here", help: "help", hints: ["id", "one", "two"],
            frame: ScreenRect(x: -5, y: 7, width: 30, height: 40), isEnabled: false, isSelected: true))
    }

    func testMissingAttributesAreNotFailures() throws {
        let info = AXNode.decode(try blank())
        XCTAssertFalse(info.isSubroleUnknown)
        XCTAssertNil(info.frame)
        XCTAssertTrue(info.isEnabled)
        XCTAssertFalse(info.isSelected)
    }

    func testUnreadableRoleOrSubroleAndAShortAnswerAreUnknown() throws {
        for index in 0...1 {
            var values = try blank()
            values[index] = try boxed(.cannotComplete)
            XCTAssertTrue(AXNode.decode(values).isSubroleUnknown)
        }
        XCTAssertTrue(AXNode.decode([]).isSubroleUnknown)
        XCTAssertTrue(ElementFlattener.isSecure(AXNode.decode([])))
    }

    func testBothEndsOfALongListAreRead() {
        let ends = AXNode.ends(count: 1000, limit: 301)
        XCTAssertEqual(ends.firstCount, 150)
        XCTAssertEqual(ends.lastStart, 849)
        XCTAssertEqual(ends.lastCount, 151)
    }
}
