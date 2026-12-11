import XCTest
import MLProtocol
@testable import MLCapture

final class PatchRingTests: XCTestCase {
    private func patch(_ base: UInt32, _ rev: UInt32) -> MLPatch { var p = MLPatch(); p.windowID = 1; p.baseRev = base; p.rev = rev; return p }

    func testReplaysTheGap() {
        var ring = PatchRing()
        for r in UInt32(1)...5 { ring.append(patch(r - 1, r)) }
        XCTAssertEqual(ring.patches(from: 2, to: 5)?.map(\.rev), [3, 4, 5])
        XCTAssertEqual(ring.patches(from: 5, to: 5)?.count, 0)        // up to date
        XCTAssertNil(ring.patches(from: 7, to: 5))                     // ahead of the host: snapshot
    }

    func testMergedPatchesChainByBaseRev() {
        var ring = PatchRing()
        ring.append(patch(0, 1)); ring.append(patch(1, 4)); ring.append(patch(4, 5))   // 1→4 was merged
        XCTAssertEqual(ring.patches(from: 1, to: 5)?.map(\.rev), [4, 5])
        XCTAssertNil(ring.patches(from: 2, to: 5))                     // inside a merged patch: no clean start
    }

    func testGapsAndAgeNeedASnapshot() {
        var ring = PatchRing(seconds: 10, maxCount: 3)
        let t0 = Date()
        for r in UInt32(1)...5 { ring.append(patch(r - 1, r), now: t0) }
        XCTAssertEqual(ring.count, 3)
        XCTAssertNil(ring.patches(from: 1, to: 5))                     // 2 fell out
        XCTAssertEqual(ring.patches(from: 2, to: 5)?.count, 3)
        ring.append(patch(5, 6), now: t0.addingTimeInterval(11))
        XCTAssertEqual(ring.count, 1)                                  // older than 10 s
        XCTAssertNil(ring.patches(from: 4, to: 6))
        ring.clear()
        XCTAssertNil(ring.patches(from: 5, to: 6))
    }
}
