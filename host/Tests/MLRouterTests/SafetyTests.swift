import MLCapture
import MLProtocol
@testable import MLRouter
import XCTest

final class SafetyTests: XCTestCase {
    func testRateLimitAllowsABurstThenTwentyASecond() {
        let r = RateLimiter(perSecond: 20, burst: 20)
        XCTAssertEqual((0..<25).filter { _ in r.allow(1, now: 100) }.count, 20)
        XCTAssertFalse(r.allow(1, now: 100))
        XCTAssertTrue(r.allow(2, now: 100), "apps have their own buckets")
        XCTAssertEqual((0..<5).filter { _ in r.allow(1, now: 100.125) }.count, 2, "1/8 s refills two and a half")
        XCTAssertEqual((0..<30).filter { _ in r.allow(1, now: 200) }.count, 20, "never more than the burst")
    }

    func testDestructiveLabels() {
        for l in ["Delete", "Delete Note…", "Move to Trash", "Don’t Save", "don't save", "Erase...", "Empty Bin", "Quit"] {
            XCTAssertTrue(Safety.isDestructive(l), l)
        }
        for l in ["Deleted Items", "Save", "Quite", "Remover", "", "Restarted"] {
            XCTAssertFalse(Safety.isDestructive(l), l)
        }
        XCTAssertFalse(Safety.isDestructive(nil))
    }

    func testDestructivePressNeedsConfirmation() {
        let n = CNode(kind: .button, label: "Delete")
        n.ref = ElementRef(AXUIElementCreateApplication(getpid()))
        var a = MLAction()
        a.type = .press
        let t = Router.Target(window: nil, windowID: 0, pid: getpid())
        XCTAssertEqual(Router.perform(a, on: n, in: t).status, .needsConfirm)
        a.type = .focus
        XCTAssertNotEqual(Router.perform(a, on: n, in: t).status, .needsConfirm, "only triggering actions")
    }

    func testFallbackChainStopsAtTheFirstThatWorks() {
        var calls = 0
        let r = Router.first([{ calls += 1; return Router.Result(.unsupported) },
                              { calls += 1; return Router.Result(.ok, fallback: "click") },
                              { calls += 1; return .ok }])
        XCTAssertEqual(r.status, .ok); XCTAssertEqual(r.fallback, "click"); XCTAssertEqual(calls, 2)
        XCTAssertEqual(Router.first([{ Router.Result(.targetGone) }, { .ok }]).status, .targetGone, "a gone element stops the chain")
        XCTAssertEqual(Router.first([{ Router.Result(.error, "AX error") }, { Router.Result(.unsupported) }]).reason, "AX error", "keeps the more telling answer")
    }
}
