import XCTest
@testable import SwoopInterface

final class ModuleTests: XCTestCase {
    func testModuleTypeIsReachable() {
        XCTAssertEqual(String(describing: SwoopInterfaceModule.self), "SwoopInterfaceModule")
    }
}
