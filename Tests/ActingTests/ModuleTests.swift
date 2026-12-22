import XCTest
@testable import SwoopActing

final class ModuleTests: XCTestCase {
    func testModuleTypeIsReachable() {
        XCTAssertEqual(String(describing: SwoopActingModule.self), "SwoopActingModule")
    }
}
