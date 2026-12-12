// Lane message encoding on top of the framing (docs/protocol.md): protobuf messages per lane,
// DEFLATE-compressed snapshots, and a frames → messages reader.

import Compression
import Foundation
import SwiftProtobuf

// MARK: - Lane messages

public enum Message {
    case action(MLAction)
    case fast(MLFastLane)
    case control(MLControlLane)
    case patch(MLPatch)
    case snapshot(MLSnapshot)
    case blob(MLBlob)
    case video(MLVideoFrame)
}

public enum Messages {
    public static func decode(_ lane: Lane, _ bytes: [UInt8]) throws -> Message {
        do {
            switch lane {
            case .action: return .action(try MLActionLane(serializedBytes: bytes).action)
            case .fast: return .fast(try MLFastLane(serializedBytes: bytes))
            case .control: return .control(try MLControlLane(serializedBytes: bytes))
            case .patch: return .patch(try MLPatchLane(serializedBytes: bytes).patch)
            case .snapshot: return .snapshot(try MLSnapshotLane(serializedBytes: try inflateSnapshot(bytes)).snapshot)
            case .blob: return .blob(try MLBlobLane(serializedBytes: bytes).blob)
            case .video: return .video(try MLVideoLane(serializedBytes: bytes).frame)
            }
        } catch let e as ProtocolError { throw e } catch { throw ProtocolError("undecodable lane \(lane.rawValue) message: \(error)") }
    }

    /// Snapshots go out as `varint raw_length` + raw DEFLATE (COMPRESSION_ZLIB is RFC 1951 without a header).
    public static func encodeSnapshot(_ s: MLSnapshot) throws -> [UInt8] {
        var lane = MLSnapshotLane(); lane.snapshot = s
        let raw: [UInt8] = try lane.serializedBytes()
        var out = [UInt8]()
        Varint.append(UInt64(raw.count), to: &out)
        out.append(contentsOf: try Deflate.compress(raw))
        return out
    }

    static func inflateSnapshot(_ bytes: [UInt8]) throws -> [UInt8] {
        guard let header = try Varint.read(bytes, at: 0, limit: bytes.count) else { throw ProtocolError("truncated snapshot") }
        let len = header.value, at = header.next
        guard len <= UInt64(ProtocolInfo.maxMessageBytes) else { throw ProtocolError("snapshot too large") }
        return try Deflate.decompress(Array(bytes[at...]), size: Int(len))
    }
}

enum Deflate {
    static func compress(_ src: [UInt8]) throws -> [UInt8] {
        if src.isEmpty { return [0x03, 0x00] }   // an empty final block
        var capacity = src.count + src.count / 8 + 1024
        while capacity <= 256 * 1024 * 1024 {
            var dst = [UInt8](repeating: 0, count: capacity)
            let n = src.withUnsafeBufferPointer { s in
                dst.withUnsafeMutableBufferPointer { d in
                    compression_encode_buffer(d.baseAddress!, capacity, s.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
                }
            }
            if n > 0 { return Array(dst[..<n]) }
            capacity *= 2
        }
        throw ProtocolError("deflate failed")
    }

    static func decompress(_ src: [UInt8], size: Int) throws -> [UInt8] {
        if size == 0 { return [] }
        guard !src.isEmpty else { throw ProtocolError("empty deflate data") }
        var dst = [UInt8](repeating: 0, count: size)
        let n = src.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                compression_decode_buffer(d.baseAddress!, size, s.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == size else { throw ProtocolError("snapshot size mismatch") }
        return dst
    }
}

public extension LaneScheduler {
    func send(action a: MLAction) throws { var m = MLActionLane(); m.action = a; send(.action, try m.serializedBytes()) }
    func send(fast m: MLFastLane) throws { send(.fast, try m.serializedBytes()) }
    func send(control m: MLControlLane) throws { send(.control, try m.serializedBytes()) }
    func send(patch p: MLPatch) throws { var m = MLPatchLane(); m.patch = p; send(.patch, try m.serializedBytes()) }
    @discardableResult func send(snapshot s: MLSnapshot) throws -> UInt64 { send(.snapshot, try Messages.encodeSnapshot(s)) }
    @discardableResult func send(blob b: MLBlob) throws -> UInt64 { var m = MLBlobLane(); m.blob = b; return send(.blob, try m.serializedBytes()) }
    @discardableResult func send(video f: MLVideoFrame) throws -> UInt64 { var m = MLVideoLane(); m.frame = f; return send(.video, try m.serializedBytes()) }
}

/// Frames → whole messages for one connection.
public final class MessageReader {
    private let frames = FrameDecoder()
    private let chunks = Reassembler()
    public init() {}

    public func feed(_ data: [UInt8]) throws -> [Message] {
        try frames.feed(data).compactMap { f in try chunks.accept(f).map { try Messages.decode(f.lane, $0) } }
    }
}
