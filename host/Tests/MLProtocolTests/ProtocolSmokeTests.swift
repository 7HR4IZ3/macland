import XCTest
@testable import MLProtocol

/// Proves the swift-protobuf plugin pipeline works and sizes match docs/protocol.md.
final class ProtocolSmokeTests: XCTestCase {

    func testButtonNodeEncodesTo27Bytes() throws {
        var node = MLNode()
        node.id = 412
        node.kind = .button
        node.flags = 0
        node.actions = UInt32(MLNodeAction.press.rawValue)
        node.label = "Send"
        node.x = 12
        node.y = 8
        node.w = 64
        node.h = 24
        node.childCount = 0
        node.style = 3

        let data = try node.serializedData()
        XCTAssertEqual(data.count, 27)
        XCTAssertEqual(try MLNode(serializedBytes: data), node)
    }

    func testLanes() {
        XCTAssertEqual(Lane.allCases.map(\.rawValue), [0, 1, 2, 3, 4, 5, 6])
        XCTAssertTrue(Lane.video.isChunked)
        XCTAssertTrue(Lane.snapshot.isChunked)
        XCTAssertFalse(Lane.action.isChunked)
    }
}
