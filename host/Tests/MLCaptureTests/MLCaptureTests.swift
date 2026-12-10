import XCTest
@testable import MLCapture

/// Placeholder. AX integration tests run locally against TestApp (D82), not in CI.
final class MLCaptureTests: XCTestCase {
    func testModuleLoads() {
        XCTAssertEqual(MLCaptureInfo.module, "MLCapture")
    }
}
