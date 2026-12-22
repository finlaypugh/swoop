import CoreGraphics
import ImageIO
import SwoopShared
import XCTest
@testable import SwoopSeeing

final class GeometryTests: XCTestCase {
    private let display = ScreenRect(x: 0, y: 0, width: 1440, height: 900)

    func testWholeRetinaDisplayIsShrunkToTheLongEdge() throws {
        let plan = try XCTUnwrap(Geometry.plan(window: nil, display: display, frameWidth: 2880, frameHeight: 1800))
        XCTAssertEqual(plan.source, PixelRect(x: 0, y: 0, width: 2880, height: 1800))
        XCTAssertEqual(plan.outputWidth, 1280)
        XCTAssertEqual(plan.outputHeight, 800)
        XCTAssertEqual(plan.screenFrame, display)
    }

    func testSmallWindowIsCroppedInPixelsAndNotEnlarged() throws {
        let window = ScreenRect(x: 100, y: 50, width: 400, height: 300)
        let plan = try XCTUnwrap(Geometry.plan(window: window, display: display, frameWidth: 2880, frameHeight: 1800))
        XCTAssertEqual(plan.source, PixelRect(x: 200, y: 100, width: 800, height: 600))
        XCTAssertEqual(plan.outputWidth, 800)
        XCTAssertEqual(plan.outputHeight, 600)
        XCTAssertEqual(plan.screenFrame, window)
    }

    func testWindowOnASecondDisplayWithNegativeOrigin() throws {
        let left = ScreenRect(x: -1920, y: -200, width: 1920, height: 1080)
        let window = ScreenRect(x: -1820, y: -100, width: 800, height: 600)
        XCTAssertEqual(Geometry.displayIndex(for: window, displays: [display, left]), 1)
        let plan = try XCTUnwrap(Geometry.plan(window: window, display: left, frameWidth: 1920, frameHeight: 1080))
        XCTAssertEqual(plan.source, PixelRect(x: 100, y: 100, width: 800, height: 600))
        XCTAssertEqual(plan.screenFrame, window)
    }

    func testWindowHangingOffTheEdgeIsClipped() throws {
        let window = ScreenRect(x: 1200, y: -20, width: 600, height: 400)
        let plan = try XCTUnwrap(Geometry.plan(window: window, display: display, frameWidth: 1440, frameHeight: 900))
        XCTAssertEqual(plan.screenFrame, ScreenRect(x: 1200, y: 0, width: 240, height: 380))
    }

    func testNoCropWhenTheSavingIsSmallOrTheWindowIsTinyOrElsewhere() throws {
        let windows = [
            ScreenRect(x: 0, y: 25, width: 1440, height: 875),
            ScreenRect(x: 10, y: 10, width: 20, height: 20),
            ScreenRect(x: 5000, y: 0, width: 400, height: 300),
        ]
        for window in windows {
            let plan = try XCTUnwrap(Geometry.plan(window: window, display: display, frameWidth: 1440, frameHeight: 900))
            XCTAssertEqual(plan.screenFrame, display)
        }
    }

    func testBadSizesGiveNoPlan() {
        XCTAssertNil(Geometry.plan(window: nil, display: display, frameWidth: 0, frameHeight: 900))
        XCTAssertNil(Geometry.plan(
            window: nil, display: ScreenRect(x: 0, y: 0, width: 0, height: 0), frameWidth: 10, frameHeight: 10))
    }

    func testDisplayChoiceAndUnion() {
        XCTAssertNil(Geometry.displayIndex(for: nil, displays: [display]))
        XCTAssertNil(Geometry.displayIndex(
            for: ScreenRect(x: 4000, y: 0, width: 10, height: 10), displays: [display]))
        let union = Geometry.union(
            ScreenRect(x: 10, y: 10, width: 10, height: 10), ScreenRect(x: 0, y: 15, width: 5, height: 30))
        XCTAssertEqual(union, ScreenRect(x: 0, y: 10, width: 20, height: 35))
    }

    func testEncodesTheCroppedPartAsJPEG() throws {
        // Left half black; right half white above and mid-grey below. The crop is the right half.
        let image = try XCTUnwrap(makeImage(width: 200, height: 100))
        let plan = CropPlan(
            source: PixelRect(x: 100, y: 0, width: 100, height: 100),
            outputWidth: 50,
            outputHeight: 50,
            screenFrame: ScreenRect(x: 1, y: 2, width: 3, height: 4)
        )
        let result = try ImageEncoder.encode(image, plan: plan)
        XCTAssertEqual(result.screenFrame, plan.screenFrame)
        XCTAssertEqual(Array(result.jpeg.prefix(2)), [0xFF, 0xD8])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(result.jpeg as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, 50)
        XCTAssertEqual(decoded.height, 50)
        let bytes = try XCTUnwrap(decoded.dataProvider?.data as Data?)
        // Close to the left edge, which would be black without the crop.
        func brightness(row: Int) -> UInt8 {
            bytes[decoded.bytesPerRow * row + 5 * decoded.bitsPerPixel / 8 + 1]
        }
        XCTAssertGreaterThan(brightness(row: 10), 230)
        XCTAssertTrue((90...165).contains(brightness(row: 40)))
    }

    func testCropBelowTheTopStartsThere() throws {
        // The bottom right quarter, which is all mid-grey.
        let plan = CropPlan(
            source: PixelRect(x: 100, y: 50, width: 100, height: 50), outputWidth: 50, outputHeight: 25,
            screenFrame: display)
        let result = try ImageEncoder.encode(try XCTUnwrap(makeImage(width: 200, height: 100)), plan: plan)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(result.jpeg as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let bytes = try XCTUnwrap(decoded.dataProvider?.data as Data?)
        for row in [3, 21] {
            let brightness = bytes[decoded.bytesPerRow * row + 25 * decoded.bitsPerPixel / 8 + 1]
            XCTAssertTrue((90...165).contains(brightness), "\(brightness)")
        }
    }

    func testAnyWindowButMenusAndSmallOnesCounts() {
        let large = ScreenRect(x: 0, y: 0, width: 300, height: 200)
        let icon = ScreenRect(x: 0, y: 0, width: 30, height: 24)
        XCTAssertTrue(Geometry.showsWindow([ListedWindow(level: 8, frame: large)], menuLevel: 101))
        XCTAssertFalse(Geometry.showsWindow(
            [ListedWindow(level: 101, frame: large), ListedWindow(level: 25, frame: icon)], menuLevel: 101))
        XCTAssertFalse(Geometry.showsWindow([], menuLevel: 101))
    }

    func testCropOutsideTheImageFails() throws {
        let image = try XCTUnwrap(makeImage(width: 10, height: 10))
        let plan = CropPlan(
            source: PixelRect(x: 50, y: 50, width: 10, height: 10),
            outputWidth: 10,
            outputHeight: 10,
            screenFrame: display
        )
        XCTAssertThrowsError(try ImageEncoder.encode(image, plan: plan)) { error in
            XCTAssertEqual(error as? ScreenReadingError, .encodingFailed)
        }
    }
}

extension GeometryTests {
    private var onScreen: [ListedWindow] {
        [
            ListedWindow(level: 101, frame: ScreenRect(x: 90, y: 380, width: 50, height: 100)),
            ListedWindow(level: 0, frame: ScreenRect(x: 0, y: 0, width: 10, height: 10)),
            ListedWindow(level: 0, frame: ScreenRect(x: 100, y: 100, width: 300, height: 300)),
            ListedWindow(level: 0, frame: ScreenRect(x: 500, y: 100, width: 300, height: 300)),
        ]
    }

    func testReportedWindowIsUsedOnlyWhenOnScreen() {
        let second = ScreenRect(x: 501, y: 100, width: 300, height: 300)
        XCTAssertEqual(Geometry.frontWindow(reported: second, onScreen: onScreen, menuLevel: 200), second)
        // Minimised or on another Space: the frontmost window that is really there.
        let gone = ScreenRect(x: 900, y: 0, width: 300, height: 300)
        for reported in [gone, nil] {
            XCTAssertEqual(
                Geometry.frontWindow(reported: reported, onScreen: onScreen, menuLevel: 200),
                ScreenRect(x: 100, y: 100, width: 300, height: 300))
        }
        XCTAssertNil(Geometry.frontWindow(reported: gone, onScreen: [], menuLevel: 200))
    }

    func testOpenMenusWidenTheWindow() {
        XCTAssertEqual(
            Geometry.frontWindow(reported: nil, onScreen: onScreen, menuLevel: 101),
            ScreenRect(x: 90, y: 100, width: 310, height: 380))
    }
}

/// A made-up picture: left half black, right half white above and mid-grey below.
func makeImage(width: Int, height: Int) -> CGImage? {
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return nil }
    context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
    // Drawing starts at the bottom left.
    context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
    context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height / 2))
    return context.makeImage()
}
