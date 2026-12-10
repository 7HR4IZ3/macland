// Framing, chunking, reassembly and the lane scheduler (D28–D29, docs/channels.md).
// Mirrors client/shared-core's dev.macland.core.protocol; fixtures/frames/v1.txt keeps them byte-identical.
//
//   varint  length        of everything after this field
//   uint8   lane
//   varint  message_id    chunked lanes (4, 5) only
//   varint  chunk         chunked lanes only: index << 1 | last
//   bytes   payload

import Compression
import Foundation
import SwiftProtobuf

/// Malformed input from the other side. The session closes the connection; nothing crashes.
public struct ProtocolError: Error, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public enum Varint {
    public static func size(_ value: UInt64) -> Int {
        var v = value, n = 1
        while v >= 0x80 { v >>= 7; n += 1 }
        return n
    }

    public static func append(_ value: UInt64, to out: inout [UInt8]) {
        var v = value
        while v >= 0x80 { out.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        out.append(UInt8(v))
    }

    /// The value and the index after it, or nil if more bytes are needed.
    public static func read(_ buf: [UInt8], at pos: Int, limit: Int) throws -> (value: UInt64, next: Int)? {
        var result: UInt64 = 0, shift: UInt64 = 0, p = pos
        while p < limit {
            let b = buf[p]; p += 1
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return (result, p) }
            shift += 7
            if shift >= 63 { throw ProtocolError("varint too long") }
        }
        return nil
    }
}

public extension ProtocolInfo {
    /// Largest frame either side accepts (unchunked lanes carry whole messages).
    static let maxFrameBytes = 4 * 1024 * 1024
    /// Largest reassembled message (snapshots, blobs).
    static let maxMessageBytes = 32 * 1024 * 1024
}

public struct Frame: Equatable, Sendable {
    public let lane: Lane
    public let payload: [UInt8]
    public let messageID: UInt64
    public let chunkIndex: Int
    public let isLast: Bool

    public init(lane: Lane, payload: [UInt8], messageID: UInt64 = 0, chunkIndex: Int = 0, isLast: Bool = true) {
        precondition(lane.isChunked || (messageID == 0 && chunkIndex == 0 && isLast), "lane \(lane.rawValue) is not chunked")
        self.lane = lane; self.payload = payload; self.messageID = messageID; self.chunkIndex = chunkIndex; self.isLast = isLast
    }

    public func encode(into out: inout [UInt8]) {
        let chunkField = UInt64(chunkIndex) << 1 | (isLast ? 1 : 0)
        var body = 1 + payload.count
        if lane.isChunked { body += Varint.size(messageID) + Varint.size(chunkField) }
        Varint.append(UInt64(body), to: &out)
        out.append(lane.rawValue)
        if lane.isChunked {
            Varint.append(messageID, to: &out)
            Varint.append(chunkField, to: &out)
        }
        out.append(contentsOf: payload)
    }

    public func encoded() -> [UInt8] {
        var out = [UInt8](); out.reserveCapacity(payload.count + 16)
        encode(into: &out)
        return out
    }
}

/// Incremental parser: feed bytes in any split, get complete frames back.
public final class FrameDecoder {
    private var buf = [UInt8]()
    private var start = 0
    private let maxFrameBytes: Int

    public init(maxFrameBytes: Int = ProtocolInfo.maxFrameBytes) { self.maxFrameBytes = maxFrameBytes }

    public var buffered: Int { buf.count - start }

    public func feed(_ data: [UInt8]) throws -> [Frame] {
        buf.append(contentsOf: data)
        var frames = [Frame]()
        while let header = try Varint.read(buf, at: start, limit: buf.count) {
            let len = header.value, bodyStart = header.next
            guard len >= 1, len <= UInt64(maxFrameBytes) else { throw ProtocolError("bad frame length \(len)") }
            let bodyEnd = bodyStart + Int(len)
            guard bodyEnd <= buf.count else { break }
            frames.append(try parseBody(bodyStart, bodyEnd))
            start = bodyEnd
        }
        if start == buf.count { buf.removeAll(keepingCapacity: true); start = 0 }
        else if start > 64 * 1024 { buf.removeFirst(start); start = 0 }
        return frames
    }

    private func parseBody(_ from: Int, _ to: Int) throws -> Frame {
        guard let lane = Lane(rawValue: buf[from]) else { throw ProtocolError("unknown lane \(buf[from])") }
        var p = from + 1
        var messageID: UInt64 = 0, chunkIndex = 0, isLast = true
        if lane.isChunked {
            guard let id = try Varint.read(buf, at: p, limit: to) else { throw ProtocolError("truncated message id") }
            messageID = id.value; p = id.next
            guard let chunk = try Varint.read(buf, at: p, limit: to) else { throw ProtocolError("truncated chunk field") }
            guard chunk.value >> 1 <= UInt64(Int32.max) else { throw ProtocolError("chunk index too large") }
            chunkIndex = Int(chunk.value >> 1); isLast = chunk.value & 1 == 1; p = chunk.next
        }
        return Frame(lane: lane, payload: Array(buf[p..<to]), messageID: messageID, chunkIndex: chunkIndex, isLast: isLast)
    }
}

/// Splits a message for a chunked lane into ≤ `maxChunk`-byte frames.
public func chunk(lane: Lane, messageID: UInt64, message: [UInt8], maxChunk: Int = ProtocolInfo.maxChunkBytes) -> [Frame] {
    precondition(lane.isChunked)
    if message.isEmpty { return [Frame(lane: lane, payload: [], messageID: messageID)] }
    let count = (message.count + maxChunk - 1) / maxChunk
    return (0..<count).map { i in
        let from = i * maxChunk
        return Frame(lane: lane, payload: Array(message[from..<min(message.count, from + maxChunk)]),
                     messageID: messageID, chunkIndex: i, isLast: i == count - 1)
    }
}

/// Puts chunked messages back together; whole messages on unchunked lanes pass straight through.
public final class Reassembler {
    private struct Key: Hashable { let lane: Lane; let id: UInt64 }
    private var partials = [Key: (next: Int, bytes: [UInt8])]()
    private let maxMessageBytes: Int

    public init(maxMessageBytes: Int = ProtocolInfo.maxMessageBytes) { self.maxMessageBytes = maxMessageBytes }

    public var pendingMessages: Int { partials.count }

    public func accept(_ f: Frame) throws -> [UInt8]? {
        guard f.lane.isChunked else { return f.payload }
        let key = Key(lane: f.lane, id: f.messageID)
        var p = partials[key] ?? (0, [])
        if partials[key] == nil, f.chunkIndex != 0 { throw ProtocolError("chunk \(f.chunkIndex) without chunk 0") }
        guard f.chunkIndex == p.next else { throw ProtocolError("chunk \(f.chunkIndex), expected \(p.next)") }
        guard p.bytes.count + f.payload.count <= maxMessageBytes else { throw ProtocolError("message too large") }
        p.next += 1; p.bytes.append(contentsOf: f.payload)
        if f.isLast { partials[key] = nil; return p.bytes }
        partials[key] = p
        return nil
    }

    public func cancel(lane: Lane, messageID: UInt64) { partials[Key(lane: lane, id: messageID)] = nil }
}

/// Outgoing queue with strict lane priority; big messages on lanes 4–5 go out in 16 KB chunks,
/// so an action waits behind at most one chunk (D29).
public final class LaneScheduler {
    private var queues = [[Frame]](repeating: [], count: Lane.allCases.count)
    private var heads = [Int](repeating: 0, count: Lane.allCases.count)
    private var nextMessageID: UInt64 = 1
    private let maxChunk: Int

    public init(maxChunk: Int = ProtocolInfo.maxChunkBytes) { self.maxChunk = maxChunk }

    /// Queues a message; returns its message id on chunked lanes (0 otherwise).
    @discardableResult
    public func send(_ lane: Lane, _ message: [UInt8]) -> UInt64 {
        let i = Int(lane.rawValue)
        guard lane.isChunked else { queues[i].append(Frame(lane: lane, payload: message)); return 0 }
        let id = nextMessageID; nextMessageID += 1
        queues[i].append(contentsOf: chunk(lane: lane, messageID: id, message: message, maxChunk: maxChunk))
        return id
    }

    public func poll() -> Frame? {
        for i in queues.indices where heads[i] < queues[i].count {
            let f = queues[i][heads[i]]; heads[i] += 1
            if heads[i] == queues[i].count { queues[i].removeAll(keepingCapacity: true); heads[i] = 0 }
            else if heads[i] > 1024 { queues[i].removeFirst(heads[i]); heads[i] = 0 }
            return f
        }
        return nil
    }

    /// Drops a queued message that hasn't started sending (D31). A partly sent one is left to finish.
    @discardableResult
    public func cancel(_ lane: Lane, messageID: UInt64) -> Bool {
        let i = Int(lane.rawValue)
        let live = queues[i][heads[i]...]
        guard let first = live.firstIndex(where: { $0.messageID == messageID }), queues[i][first].chunkIndex == 0 else { return false }
        queues[i] = Array(live.filter { $0.messageID != messageID }); heads[i] = 0
        return true
    }

    public var isEmpty: Bool { queues.indices.allSatisfy { heads[$0] >= queues[$0].count } }

    public func drain() -> [UInt8] {
        var out = [UInt8]()
        while let f = poll() { f.encode(into: &out) }
        return out
    }
}

// MARK: - Lane messages

public enum Message {
    case action(MLAction)
    case fast(MLFastLane)
    case control(MLControlLane)
    case patch(MLPatch)
    case snapshot(MLSnapshot)
    case blob(MLBlob)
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
    func send(blob b: MLBlob) throws { var m = MLBlobLane(); m.blob = b; send(.blob, try m.serializedBytes()) }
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
