import XCTest
@testable import SwoopDesign

final class ModuleTests: XCTestCase {
    func testModuleTypeIsReachable() {
        XCTAssertEqual(String(describing: SwoopDesignModule.self), "SwoopDesignModule")
    }
}
