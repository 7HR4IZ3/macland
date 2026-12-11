// The last few seconds of a window's patches (D33), so a client that reconnects with a resume token
// catches up from its revision without a snapshot. A snapshot clears it: older patches don't apply to it.

import Foundation
import MLProtocol

public struct PatchRing {
    public let seconds: TimeInterval
    public let maxCount: Int
    private var items: [(at: Date, patch: MLPatch)] = []

    public init(seconds: TimeInterval = 10, maxCount: Int = 512) {
        self.seconds = seconds; self.maxCount = maxCount
    }

    public var count: Int { items.count }

    public mutating func append(_ p: MLPatch, now: Date = Date()) {
        items.append((now, p))
        let cutoff = now.addingTimeInterval(-seconds)
        if let i = items.firstIndex(where: { $0.at >= cutoff }), i > 0 { items.removeFirst(i) }
        if items.count > maxCount { items.removeFirst(items.count - maxCount) }
    }

    public mutating func clear() { items.removeAll() }

    /// The patches that take a client from `rev` to `current`, or nil if any of them is gone.
    public func patches(from rev: UInt32, to current: UInt32) -> [MLPatch]? {
        if rev == current { return [] }
        guard let i = items.firstIndex(where: { $0.patch.baseRev == rev }) else { return nil }
        var r = rev
        var out: [MLPatch] = []
        for (_, p) in items[i...] {
            guard p.baseRev == r else { return nil }
            out.append(p); r = p.rev
        }
        return r == current ? out : nil
    }
}
