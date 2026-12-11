// Field-level diffs between two reads of a window (D24), as patch ops the client applies in order
// (shared-core WindowModel.applyPatch):
//   1. walk the new tree in pre-order and put each parent's children in order: children on the longest
//      increasing run of their current positions stay (LIS, minimal moves), the rest are moved or
//      inserted right after their new predecessor. Nodes that survive inside a container that's gone are
//      moved out first, so they keep their IDs and state on the client;
//   2. field updates carry only the changed fields; long or multi-line text goes as a text edit (D13);
//   3. remove what's gone, last (topmost only; by then those subtrees hold only removed nodes).
// Insert and move indices are positions at the moment the op is applied, as the client applies them.

import MLProtocol

public enum TreeDiff {
    /// Ops that turn `old` into `new`, or nil if the root itself changed (send a snapshot instead).
    public static func ops(old: CNode, new: CNode) -> [MLOp]? {
        guard old.id == new.id else { return nil }
        var ops: [MLOp] = []

        var newNodes: [UInt32: CNode] = [:]
        new.walk { n, _ in newNodes[n.id] = n }

        // The client's tree as the ops are applied: child lists and parents, starting from the old tree.
        var oldNodes: [UInt32: (node: CNode, parent: CNode?)] = [:]
        var oldOrder: [UInt32] = []
        var cur: [UInt32: [UInt32]] = [:]
        var curParent: [UInt32: UInt32] = [:]
        old.walk { n, parent in
            oldNodes[n.id] = (n, parent)
            oldOrder.append(n.id)
            cur[n.id] = n.children.map(\.id)
            if let parent { curParent[n.id] = parent.id }
        }

        // 1 + 2. Child order and fields, top-down. Every parent is in its final place before its children
        // are placed, so a move can never go into the moved node's own subtree.
        func visitNew(_ p: CNode, _ parent: CNode?) {
            if let o = oldNodes[p.id] {
                ops += updates(old: o.node, oldParent: o.parent, new: p, newParent: parent)
            }
            let target = p.children.map(\.id)
            let list = cur[p.id] ?? []
            // Children already under p, by their current position; the LIS of those positions stays put.
            let position = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1, $0) })
            let candidates = target.filter { curParent[$0] == p.id }
            let stay = longestIncreasing(candidates, by: { position[$0]! })
            for (i, c) in target.enumerated() where !stay.contains(c) {
                // Take c out of wherever it is now, then place it right after its new predecessor.
                if let from = curParent[c] { cur[from]?.removeAll { $0 == c } }
                let index = i == 0 ? 0 : (cur[p.id]!.firstIndex(of: target[i - 1])! + 1)
                cur[p.id]!.insert(c, at: index)
                if curParent[c] != nil {
                    var m = MLMove(); m.id = c; m.parent = p.id; m.index = UInt32(index)
                    ops.append(op(.move(m)))
                } else {
                    var ins = MLInsert(); ins.node = newNodes[c]!.proto(parent: p, withChildCount: false)
                    ins.parent = p.id; ins.index = UInt32(index)
                    ops.append(op(.insert(ins)))
                    cur[c] = []
                }
                curParent[c] = p.id
            }
            p.children.forEach { visitNew($0, p) }
        }
        visitNew(new, nil)

        // 3. Removes: a gone node whose current parent stays (its subtree goes with it).
        for id in oldOrder where newNodes[id] == nil {
            if let parent = curParent[id], newNodes[parent] != nil { ops.append(op(.remove(id))) }
        }
        return ops
    }

    static func op(_ o: MLOp.OneOf_Op) -> MLOp { var m = MLOp(); m.op = o; return m }

    /// An update op with only the fields that changed and/or a text edit; empty if nothing changed.
    static func updates(old o: CNode, oldParent: CNode?, new n: CNode, newParent: CNode?) -> [MLOp] {
        var u = MLNode()
        u.id = n.id
        var changed = false
        if o.kind != n.kind { u.kind = n.kind; changed = true }
        if o.flags != n.flags { u.flags = n.flags.rawValue; changed = true }
        if o.actions != n.actions { u.actions = n.actions.rawValue; changed = true }
        if o.label != n.label { u.label = n.label ?? ""; changed = true }
        if o.placeholder != n.placeholder { u.placeholder = n.placeholder ?? ""; changed = true }
        if o.help != n.help { u.help = n.help ?? ""; changed = true }
        if o.variant != n.variant { u.variant = n.variant; changed = true }
        if o.level != n.level { u.level = n.level; changed = true }
        if o.totalRows != n.totalRows { u.totalRows = n.totalRows; changed = true }
        if o.customActions != n.customActions && !n.customActions.isEmpty { u.customActions = n.customActions; changed = true }
        if o.style != n.style { u.style = n.style; changed = true }
        if o.fill != n.fill { u.fill = n.fill; changed = true }
        if o.icon != n.icon { u.iconHash = n.icon; changed = true }
        if o.runs != n.runs {
            // An empty repeated field means "unchanged", so plain text again is one run over everything.
            u.runs = n.runs.isEmpty ? CNode.protoRuns([.init(len: UInt32(n.value.textLength), style: n.style)]) : CNode.protoRuns(n.runs)
            changed = true
        }
        let a = o.relative(to: oldParent), b = n.relative(to: newParent)
        if a.x != b.x { u.x = b.x; changed = true }
        if a.y != b.y { u.y = b.y; changed = true }
        if a.w != b.w { u.w = b.w; changed = true }
        if a.h != b.h { u.h = b.h; changed = true }

        var out: [MLOp] = []
        if o.value != n.value {
            if case .text(let before) = o.value, case .text(let after) = n.value, n.kind == .textArea || before.utf16.count > 64 {
                var t = MLNodeTextEdit(); t.id = n.id; t.edit = textEdit(before, after)
                out.append(op(.textEdit(t)))
            } else {
                u.value = CNode.protoValue(n.value) ?? .none(MLNoValue())
                changed = true
            }
        }
        if changed { out.append(op(.update(u))) }
        return out
    }

    /// The smallest single edit (common prefix and suffix) in UTF-16 code units (D13).
    static func textEdit(_ before: String, _ after: String) -> MLTextEdit {
        let a = Array(before.utf16), b = Array(after.utf16)
        var start = 0
        while start < a.count && start < b.count && a[start] == b[start] { start += 1 }
        var endA = a.count, endB = b.count
        while endA > start && endB > start && a[endA - 1] == b[endB - 1] { endA -= 1; endB -= 1 }
        // Don't split a surrogate pair at either end of the edit.
        if start > 0 && ((start < a.count && UTF16.isTrailSurrogate(a[start])) || (start < b.count && UTF16.isTrailSurrogate(b[start]))) {
            start -= 1
        }
        if endA < a.count && UTF16.isTrailSurrogate(a[endA]) { endA += 1; endB += 1 }
        var e = MLTextEdit()
        e.offset = UInt32(start)
        e.deleteCount = UInt32(endA - start)
        e.insert = String(decoding: b[start..<endB], as: UTF16.self)
        return e
    }

    /// Elements of `items` on a longest run with increasing `key` (patience sorting, O(n log n)).
    static func longestIncreasing<T: Hashable>(_ items: [T], by key: (T) -> Int) -> Set<T> {
        var tails: [Int] = []          // index into items of the smallest tail for each length
        var prev = [Int](repeating: -1, count: items.count)
        for (i, item) in items.enumerated() {
            let k = key(item)
            var lo = 0, hi = tails.count
            while lo < hi { let mid = (lo + hi) / 2; if key(items[tails[mid]]) < k { lo = mid + 1 } else { hi = mid } }
            if lo > 0 { prev[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var out = Set<T>()
        var i = tails.last ?? -1
        while i >= 0 { out.insert(items[i]); i = prev[i] }
        return out
    }
}
