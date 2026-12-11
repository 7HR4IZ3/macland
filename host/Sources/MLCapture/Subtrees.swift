// Subtree re-reads (D22, docs/capture.md §3.2): a notification names an element; the host re-reads only
// the node it belongs to (the element itself or its nearest ancestor in the tree), splices the fresh
// subtree into a copy of the window, and diffs that like any read. IDs come back through IDAssigner,
// which matches the copy by element (D23).

import ApplicationServices
import CoreGraphics
import Foundation

/// What the host knows about a tree for planning subtree reads, built on the host queue.
public struct TreeIndex: @unchecked Sendable {
    public let rootID: UInt32
    public let idOf: [ElementRef: UInt32]
    public let refOf: [UInt32: ElementRef]
    public let parentOf: [UInt32: UInt32]
    /// The visible area each node sits in: the intersection of its ancestors' scroll views and windows,
    /// as AXReader clips it.
    public let clipOf: [UInt32: CGRect]

    public init(_ tree: CNode) {
        rootID = tree.id
        var idOf: [ElementRef: UInt32] = [:], refOf: [UInt32: ElementRef] = [:], parentOf: [UInt32: UInt32] = [:], clipOf: [UInt32: CGRect] = [:]
        func go(_ n: CNode, _ parent: CNode?, _ clip: CGRect?) {
            if let r = n.ref { idOf[r] = n.id; refOf[n.id] = r }
            if let parent { parentOf[n.id] = parent.id }
            if let clip { clipOf[n.id] = clip }
            var childClip = clip
            if n.kind == .scroll || n.kind == .window || n.kind == .modal { childClip = clip.map { $0.intersection(n.frame) } ?? n.frame }
            n.children.forEach { go($0, n, childClip) }
        }
        go(tree, nil, nil)
        self.idOf = idOf; self.refOf = refOf; self.parentOf = parentOf; self.clipOf = clipOf
    }

    /// Targets without those inside another target's subtree.
    public func outermost(_ ids: Set<UInt32>) -> Set<UInt32> {
        ids.filter { id in
            var p = parentOf[id]
            while let x = p { if ids.contains(x) { return false }; p = parentOf[x] }
            return true
        }
    }
}

public enum Subtrees {
    public enum Owner: Equatable { case node(UInt32), elsewhere, unknown }

    /// The node an element belongs to: itself, or its nearest ancestor in the tree (up to 12 levels).
    /// `elsewhere` when the walk reaches the application without passing this window (another window of
    /// the same app); `unknown` when the element is gone or doesn't answer. Runs on the app's queue.
    public static func owner(of ref: ElementRef, in index: TreeIndex, pid: pid_t) -> Owner {
        let app = AXUIElementCreateApplication(pid)
        var el = ref.element
        for _ in 0..<12 {
            if let id = index.idOf[ElementRef(el)] { return .node(id) }
            if CFEqual(el, app) { return .elsewhere }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, "AXParent" as CFString, &parent) == .success,
                  let p = AX.element(parent) else { return .unknown }
            el = p
        }
        return .unknown
    }

    /// A copy of `tree` with the nodes in `parts` replaced by their fresh subtrees; nil if one of them
    /// isn't in the tree any more.
    public static func splice(_ tree: CNode, _ parts: [UInt32: CNode]) -> CNode? {
        var found = 0
        func build(_ n: CNode) -> CNode {
            if let fresh = parts[n.id] { found += 1; return fresh }
            let c = n.copy(deep: false)
            c.children = n.children.map(build)
            return c
        }
        let out = build(tree)
        return found == parts.count ? out : nil
    }
}
