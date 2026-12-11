// One captured window: the latest tree, its revision, and the IDs it has handed out (D7, D8, D23, D24).
// A new read becomes one patch (D11); if the root changed, the next message must be a snapshot.

import MLProtocol

public final class WindowTracker {
    public let windowID: UInt32
    public private(set) var tree: CNode?
    public private(set) var rev: UInt32 = 0
    private let ids = IDAssigner()
    private var nodes: [UInt32: CNode] = [:]
    /// Fills and patch hashes from the latest sampled frame, by node ID (D16, D25). Pixels don't come
    /// with AX reads, so each read takes them from here; they change through `setPixels`.
    private var pixels: [UInt32: PixelFields] = [:]

    public init(windowID: UInt32) { self.windowID = windowID }

    public enum Change {
        case unchanged
        case patch(MLPatch)
        /// First read, or the root changed: send a snapshot of `tree`.
        case snapshot
    }

    /// Takes a fresh read, matches IDs (D23), and returns what changed since the last read.
    public func update(_ fresh: CNode) -> Change {
        ids.assign(fresh, previous: tree)
        fresh.walk { n, _ in if let p = pixels[n.id] { n.fill = p.fill; n.icon = p.icon } }
        defer {
            tree = fresh
            nodes.removeAll(keepingCapacity: true)
            fresh.walk { n, _ in nodes[n.id] = n }
            pixels = pixels.filter { nodes[$0.key] != nil }
        }
        guard let old = tree else { rev += 1; return .snapshot }
        guard let ops = TreeDiff.ops(old: old, new: fresh) else { rev += 1; return .snapshot }
        if ops.isEmpty { return .unchanged }
        var p = MLPatch()
        p.windowID = windowID
        p.baseRev = rev
        rev += 1
        p.rev = rev
        p.ops = ops
        return .patch(p)
    }

    /// A patch with no ops, to deliver acked action seqs when an action changed nothing (D32).
    public func emptyPatch() -> MLPatch {
        var p = MLPatch()
        p.windowID = windowID
        p.baseRev = rev
        rev += 1
        p.rev = rev
        return p
    }

    /// Takes a sampled frame's fills and patches; a patch with the nodes whose pixels changed, if any.
    public func setPixels(_ fresh: [UInt32: PixelFields]) -> MLPatch? {
        guard let tree else { return nil }
        var ops: [MLOp] = []
        tree.walk { n, _ in
            let p = fresh[n.id] ?? PixelFields()
            guard p.fill != n.fill || p.icon != n.icon else { return }
            var u = MLNode(); u.id = n.id
            if p.fill != n.fill { u.fill = p.fill; n.fill = p.fill }
            if p.icon != n.icon { u.iconHash = p.icon; n.icon = p.icon }
            var op = MLOp(); op.op = .update(u); ops.append(op)
        }
        pixels = fresh.filter { nodes[$0.key] != nil }
        guard !ops.isEmpty else { return nil }
        var p = MLPatch()
        p.windowID = windowID
        p.baseRev = rev
        rev += 1
        p.rev = rev
        p.ops = ops
        return p
    }

    public func snapshot() -> MLSnapshot? { tree?.snapshot(windowID: windowID, rev: rev) }

    /// The node with this ID in the latest read (for actions, D70).
    public subscript(id: UInt32) -> CNode? { nodes[id] }
}
