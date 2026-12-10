import XCTest
@testable import MLProtocol

/// Same cases as the Kotlin FramingTest, plus the shared vectors in fixtures/frames/v1.txt.
final class FramingTests: XCTestCase {
    private var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    private func hex(_ s: Substring) -> [UInt8] {
        if s == "-" { return [] }
        var out = [UInt8](); var i = s.startIndex
        while i < s.endIndex { let j = s.index(i, offsetBy: 2); out.append(UInt8(s[i..<j], radix: 16)!); i = j }
        return out
    }

    private func vectors() throws -> [[Substring]] {
        try String(contentsOf: repo.appendingPathComponent("fixtures/frames/v1.txt"), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.isEmpty }.map { $0.split(separator: " ") }
    }

    func testSharedVectors() throws {
        let frames = try vectors().filter { $0[0] == "frame" }
        XCTAssertEqual(frames.count, 7)
        for v in frames {
            let f = Frame(lane: Lane(rawValue: UInt8(v[1])!)!, payload: hex(v[5]), messageID: UInt64(v[2])!, chunkIndex: Int(v[3])!, isLast: v[4] == "1")
            XCTAssertEqual(f.encoded(), hex(v[6]), "encode \(v)")
            XCTAssertEqual(try FrameDecoder().feed(hex(v[6])), [f])
        }
    }

    func testCompressedSnapshotFromKotlinSideDecodes() throws {
        let bytes = hex(try vectors().first { $0[0] == "snapshot" }![1])
        let golden = try MLSnapshotLane(serializedBytes: Data(contentsOf: repo.appendingPathComponent("fixtures/golden/v1.0/snapshot_small.bin"))).snapshot
        guard case .snapshot(let s) = try Messages.decode(.snapshot, bytes) else { return XCTFail("not a snapshot") }
        XCTAssertEqual(s, golden)
        guard case .snapshot(let again) = try Messages.decode(.snapshot, try Messages.encodeSnapshot(golden)) else { return XCTFail() }
        XCTAssertEqual(again, golden)
    }

    func testDecoderHandlesAnySplit() throws {
        let frames = [
            Frame(lane: .action, payload: [1]),
            Frame(lane: .snapshot, payload: (0..<20_000).map { UInt8(truncatingIfNeeded: $0) }, messageID: 3, chunkIndex: 0, isLast: false),
            Frame(lane: .patch, payload: [UInt8](repeating: 7, count: 300)),
            Frame(lane: .snapshot, payload: [1, 1, 1, 1, 1], messageID: 3, chunkIndex: 1, isLast: true),
        ]
        var stream = [UInt8](); frames.forEach { $0.encode(into: &stream) }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<50 {
            let d = FrameDecoder(); var got = [Frame](); var i = 0
            while i < stream.count { let n = min(Int.random(in: 1...2000, using: &rng), stream.count - i); got += try d.feed(Array(stream[i..<i + n])); i += n }
            XCTAssertEqual(got, frames); XCTAssertEqual(d.buffered, 0)
        }
    }

    func testMalformedInputThrows() {
        XCTAssertThrowsError(try FrameDecoder().feed([2, 9, 0]))
        XCTAssertThrowsError(try FrameDecoder().feed([0]))
        XCTAssertThrowsError(try FrameDecoder(maxFrameBytes: 10).feed([50]))
        XCTAssertThrowsError(try FrameDecoder().feed([2, 4, 0x80]))
    }

    func testFuzzNeverCrashes() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let junk = (0..<Int.random(in: 0..<64, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            let r = Reassembler()
            if let frames = try? FrameDecoder(maxFrameBytes: 1 << 16).feed(junk) { for f in frames { _ = try? r.accept(f) } }
        }
    }

    func testChunkingAndReassembly() throws {
        let msg = (0..<40_000).map { UInt8(truncatingIfNeeded: $0 * 31) }
        let parts = chunk(lane: .blob, messageID: 5, message: msg, maxChunk: 16_384)
        XCTAssertEqual(parts.count, 3)
        let r = Reassembler()
        XCTAssertNil(try r.accept(parts[0])); XCTAssertNil(try r.accept(parts[1]))
        XCTAssertEqual(try r.accept(parts[2]), msg)
        XCTAssertThrowsError(try Reassembler().accept(parts[1]))
    }

    func testSchedulerPutsActionsBetweenChunks() {
        let s = LaneScheduler(maxChunk: 1000)
        s.send(.snapshot, [UInt8](repeating: 0, count: 3500))
        XCTAssertEqual(s.poll()?.chunkIndex, 0)
        s.send(.action, [1]); s.send(.control, [2])
        XCTAssertEqual(s.poll()?.lane, .action)
        XCTAssertEqual(s.poll()?.lane, .control)
        XCTAssertEqual(s.poll()?.chunkIndex, 1)
    }

    func testCancelOnlyUnstartedMessages() {
        let s = LaneScheduler(maxChunk: 10)
        let a = s.send(.blob, [UInt8](repeating: 0, count: 30)), b = s.send(.blob, [UInt8](repeating: 0, count: 30))
        _ = s.poll()
        XCTAssertFalse(s.cancel(.blob, messageID: a))
        XCTAssertTrue(s.cancel(.blob, messageID: b))
        var n = 0; while s.poll() != nil { n += 1 }
        XCTAssertEqual(n, 2)
    }
}
