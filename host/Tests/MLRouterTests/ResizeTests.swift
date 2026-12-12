@testable import MLRouter
import XCTest

final class ResizeTests: XCTestCase {
    func testTargetKeepsTheWindowsOwnSideWhereTheBudgetHasNone() {
        XCTAssertEqual(Resizer.target(budget: CGSize(width: 600, height: 0), current: CGSize(width: 920, height: 436)), CGSize(width: 600, height: 436))
        XCTAssertEqual(Resizer.target(budget: CGSize(width: 600, height: 500), current: CGSize(width: 920, height: 436)), CGSize(width: 600, height: 500))
    }

    func testFramesSurviveARestartAndKeepTheFirstOriginal() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("frames-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let a = WindowFrames(file: file)
        a.saveOriginal(7, .init(pid: 42, bundleID: "com.example", original: CGRect(x: 10, y: 20, width: 900, height: 500)))
        a.saveOriginal(7, .init(pid: 42, bundleID: "com.example", original: CGRect(x: 0, y: 0, width: 600, height: 500)))
        a.setApplied(7, CGSize(width: 640, height: 500))
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)

        let b = WindowFrames(file: file)   // as after a crash
        XCTAssertEqual(b[7]?.original, CGRect(x: 10, y: 20, width: 900, height: 500), "the first original is kept")
        XCTAssertEqual(b[7]?.applied, CGSize(width: 640, height: 500))
        XCTAssertNotNil(b.remove(7))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "no file when nothing is resized")
    }
}
