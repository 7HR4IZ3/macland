// Two-step ID matching (D23): a fresh read gets the IDs of the previous read's nodes.
//   1. Same AXUIElementRef (CFEqual) → same ID.
//   2. Otherwise a keyed match: same matched parent, kind, identifier or label, and position among
//      same-kind siblings. Elements that apps recreate on every change (common) keep their IDs this way.
// Anything left gets a new ID. IDs are never reused within a window's life (D8).

import MLProtocol

public final class IDAssigner {
    public private(set) var nextID: UInt32 = 1

    public init() {}

    /// Assigns IDs to `fresh` (all ids 0), reusing those of `previous` where the nodes match.
    public func assign(_ fresh: CNode, previous: CNode?) {
        guard let previous else {
            fresh.walk { n, _ in n.id = take() }
            return
        }
        var byRef: [ElementRef: CNode] = [:]
        var parentOf: [UInt32: UInt32] = [:]
        previous.walk { n, p in
            if let r = n.ref { byRef[r] = n }
            parentOf[n.id] = p?.id ?? 0
        }
        var used = Set<UInt32>()

        // Step 1: same element.
        fresh.walk { n, _ in
            if let r = n.ref, let old = byRef[r], !used.contains(old.id) { n.id = old.id; used.insert(old.id) }
        }

        // Step 2: keyed match, top-down so parents are settled before their children.
        var byKey: [Key: [CNode]] = [:]
        previous.walk { n, p in
            guard !used.contains(n.id) else { return }
            for k in Self.keys(n, parentID: p?.id ?? 0, siblings: p?.children ?? []) { byKey[k, default: []].append(n) }
        }
        fresh.walk { n, p in
            if n.id == 0 {
                if p == nil, !used.contains(previous.id) {
                    n.id = previous.id   // the window itself
                } else {
                    for k in Self.keys(n, parentID: p?.id ?? 0, siblings: p?.children ?? []) {
                        if let old = byKey[k]?.first(where: { !used.contains($0.id) }) { n.id = old.id; break }
                    }
                }
                if n.id != 0 { used.insert(n.id) } else { n.id = take() }
            }
        }
    }

    private func take() -> UInt32 { defer { nextID += 1 }; return nextID }

    struct Key: Hashable {
        let parent: UInt32
        let kind: MLKind
        let name: String
        let index: Int
    }

    /// Strongest key first: identifier, then label, then position alone among same-kind siblings.
    static func keys(_ n: CNode, parentID: UInt32, siblings: [CNode]) -> [Key] {
        let sameKind = siblings.filter { $0.kind == n.kind }
        let index = sameKind.firstIndex { $0 === n } ?? 0
        var out: [Key] = []
        if let id = n.identifier, !id.isEmpty { out.append(Key(parent: parentID, kind: n.kind, name: "#" + id, index: 0)) }
        if let label = n.label, !label.isEmpty {
            let sameLabel = sameKind.filter { $0.label == label }
            out.append(Key(parent: parentID, kind: n.kind, name: "=" + label, index: sameLabel.firstIndex { $0 === n } ?? 0))
        }
        out.append(Key(parent: parentID, kind: n.kind, name: "", index: index))
        return out
    }
}
