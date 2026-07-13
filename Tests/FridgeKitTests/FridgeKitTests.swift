import XCTest
@testable import FridgeKit

final class FridgeKitTests: XCTestCase {
    func testVersionIsNonEmpty() {
        XCTAssertFalse(FridgeKit.version.isEmpty)
    }
}