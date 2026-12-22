import XCTest
@testable import SwoopSeeing

final class ModuleTests: XCTestCase {
    func testModuleTypeIsReachable() {
        XCTAssertEqual(String(describing: SwoopSeeingModule.self), "SwoopSeeingModule")
    }
}
