import XCTest
import MLProtocol
@testable import MLServer

final class ResumeTests: XCTestCase {
    func testTokenWorksOnceForItsDeviceWithinLifetime() {
        let store = ResumeStore()
        var sub = MLSubscribe(); sub.windowID = 7; sub.detail = .full
        let t0 = Date()
        let token = ResumeStore.newToken()
        XCTAssertEqual(token.count, 16)
        store.park(token: token, deviceID: "a", subscriptions: [7: sub], now: t0)
        XCTAssertNil(store.take(token: token, deviceID: "b", now: t0))           // another device's token
        XCTAssertEqual(store.take(token: token, deviceID: "a", now: t0)?.subscriptions[7]?.detail, .full)
        XCTAssertNil(store.take(token: token, deviceID: "a", now: t0))           // used

        store.park(token: token, deviceID: "a", subscriptions: [:], now: t0)
        XCTAssertNil(store.take(token: token, deviceID: "a", now: t0.addingTimeInterval(ResumeStore.lifetime + 1)))

        store.park(token: token, deviceID: "a", subscriptions: [:], now: t0)
        XCTAssertEqual(store.expire(now: t0.addingTimeInterval(ResumeStore.lifetime + 1)), [token])
        XCTAssertEqual(store.count, 0)
    }
}
