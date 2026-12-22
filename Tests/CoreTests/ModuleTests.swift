import XCTest
@testable import SwoopCore

final class ModuleTests: XCTestCase {
    func testModuleTypeIsReachable() {
        XCTAssertEqual(String(describing: SwoopCoreModule.self), "SwoopCoreModule")
    }
}
