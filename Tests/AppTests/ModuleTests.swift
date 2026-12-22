import XCTest
@testable import Swoop

final class ModuleTests: XCTestCase {
    func testLaunchModeReadsTheSelfTestFlag() {
        XCTAssertEqual(LaunchMode(arguments: ["Swoop", "--self-test"]), .selfTest)
        XCTAssertEqual(LaunchMode(arguments: ["Swoop"]), .app)
        XCTAssertEqual(LaunchMode(arguments: ["--self-test"]), .app)
        XCTAssertEqual(LaunchMode(arguments: []), .app)
    }

    private let goodInfo: [String: Any] = [
        "LSUIElement": true,
        "NSMicrophoneUsageDescription": "why",
        "NSSpeechRecognitionUsageDescription": "why",
    ]

    func testSelfTestAcceptsAGoodBundle() {
        XCTAssertEqual(SelfTest.problems(bundleID: "app.swoop.Swoop", info: goodInfo), [])
    }

    func testSelfTestReportsWhatIsMissing() {
        XCTAssertEqual(SelfTest.problems(bundleID: nil, info: [:]).count, 4)
        XCTAssertEqual(SelfTest.problems(bundleID: "other", info: goodInfo).count, 1)
        var info = goodInfo
        info["NSMicrophoneUsageDescription"] = ""
        XCTAssertEqual(SelfTest.problems(bundleID: "app.swoop.Swoop", info: info).count, 1)
    }
}
