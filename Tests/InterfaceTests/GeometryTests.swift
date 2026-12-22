import Carbon.HIToolbox
import SwoopShared
import XCTest
@testable import SwoopInterface

final class GeometryTests: XCTestCase {
    private let height: CGFloat = 900

    private func convert(_ x: Double, _ y: Double) -> CGPoint {
        ScreenGeometry.appKitPoint(from: ScreenPoint(x: x, y: y), mainDisplayHeight: height)
    }

    func testMainDisplayCorners() {
        XCTAssertEqual(convert(0, 0), CGPoint(x: 0, y: 900))
        XCTAssertEqual(convert(100, 900), CGPoint(x: 100, y: 0))
    }

    func testSecondaryDisplays() {
        // Above the main display: negative y here, above its height in AppKit.
        XCTAssertEqual(convert(200, -500), CGPoint(x: 200, y: 1400))
        // Below.
        XCTAssertEqual(convert(200, 1500), CGPoint(x: 200, y: -600))
        // Left and right.
        XCTAssertEqual(convert(-1000, 100), CGPoint(x: -1000, y: 800))
        XCTAssertEqual(convert(2000, 100), CGPoint(x: 2000, y: 800))
    }

    func testMarkerIsCentredOnThePoint() {
        let frame = ScreenGeometry.markerFrame(
            at: ScreenPoint(x: -300, y: -40), diameter: 48, mainDisplayHeight: height
        )
        XCTAssertEqual(frame, CGRect(x: -324, y: 916, width: 48, height: 48))
    }

    func testHoldKeyMatchesExactly() {
        let key = HoldKey.standard
        XCTAssertTrue(key.matches(keyCode: 49, modifiers: [.control, .shift]))
        XCTAssertFalse(key.matches(keyCode: 49, modifiers: [.control]))
        XCTAssertFalse(key.matches(keyCode: 49, modifiers: [.control, .shift, .command]))
        XCTAssertFalse(key.matches(keyCode: 53, modifiers: [.control, .shift]))
        XCTAssertEqual(key.carbonModifiers, UInt32(controlKey | shiftKey))
    }
}
