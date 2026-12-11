// One captured window: the latest tree, its revision, and the IDs it has handed out (D7, D8, D23, D24).
// A new read becomes one patch (D11); if the root changed, the next message must be a snapshot.

import MLProtocol

public final class WindowTracker {
    public let windowID: UInt32
    public private(set) var tree: CNode?
    public private(set) var rev: UInt32 = 0
    private let ids = IDAssigner()
    private var nodes: [UInt32: CNode] = [:]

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
        defer {
            tree = fresh
            nodes.removeAll(keepingCapacity: true)
            fresh.walk { n, _ in nodes[n.id] = n }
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

    public func snapshot() -> MLSnapshot? { tree?.snapshot(windowID: windowID, rev: rev) }

    /// The node with this ID in the latest read (for actions, D70).
    public subscript(id: UInt32) -> CNode? { nodes[id] }
}
