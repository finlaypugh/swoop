import XCTest
@testable import SwoopBrain

final class ModuleTests: XCTestCase {
    func testModuleTypeIsReachable() {
        XCTAssertEqual(String(describing: SwoopBrainModule.self), "SwoopBrainModule")
    }
}
