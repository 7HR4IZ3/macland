// The host's model of one window's UI: a tree of nodes read from the AX API, mapped to protocol
// kinds (docs/semantic-streaming.md), with session IDs assigned by IDAssigner (D8, D23).
//
// Frames are kept in absolute screen points here and made parent-relative (D12) when a node is
// turned into a protocol message.

import ApplicationServices
import Foundation
import MLProtocol

/// A node's value (the `value` oneof in node.proto).
public enum NodeValue: Equatable, Sendable {
    case none
    case text(String)
    case num(value: Double, min: Double, max: Double)
    case on(Bool)
}

/// An AX element as a dictionary key: CFHash + CFEqual, so two references to the same element match (D23 step 1).
public struct ElementRef: Hashable, @unchecked Sendable {
    public let element: AXUIElement
    public init(_ element: AXUIElement) { self.element = element }
    public static func == (a: ElementRef, b: ElementRef) -> Bool { CFEqual(a.element, b.element) }
    public func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
}

/// NodeFlag bits (node.proto).
public struct NodeFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let disabled = NodeFlags(rawValue: 1 << 0)
    public static let focused = NodeFlags(rawValue: 1 << 1)
    public static let selected = NodeFlags(rawValue: 1 << 2)
    public static let checked = NodeFlags(rawValue: 1 << 3)
    public static let expanded = NodeFlags(rawValue: 1 << 4)
    public static let editable = NodeFlags(rawValue: 1 << 5)
    public static let needsPixels = NodeFlags(rawValue: 1 << 6)
    public static let mixed = NodeFlags(rawValue: 1 << 7)
    public static let expandable = NodeFlags(rawValue: 1 << 8)
    public static let busy = NodeFlags(rawValue: 1 << 9)
    public static let scrollX = NodeFlags(rawValue: 1 << 10)
    public static let scrollY = NodeFlags(rawValue: 1 << 11)
    public static let modal = NodeFlags(rawValue: 1 << 12)
    public static let hasPopup = NodeFlags(rawValue: 1 << 13)
    public static let required = NodeFlags(rawValue: 1 << 14)
    public static let invalid = NodeFlags(rawValue: 1 << 15)
    public static let visited = NodeFlags(rawValue: 1 << 16)
    public static let defaultButton = NodeFlags(rawValue: 1 << 17)
    public static let cancelButton = NodeFlags(rawValue: 1 << 18)
    public static let destructive = NodeFlags(rawValue: 1 << 19)
    public static let multiline = NodeFlags(rawValue: 1 << 20)
    public static let secure = NodeFlags(rawValue: 1 << 21)
}

/// NodeAction bits (node.proto).
public struct NodeActions: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let press = NodeActions(rawValue: 1)
    public static let open = NodeActions(rawValue: 2)
    public static let setValue = NodeActions(rawValue: 4)
    public static let focus = NodeActions(rawValue: 8)
    public static let select = NodeActions(rawValue: 16)
    public static let increment = NodeActions(rawValue: 32)
    public static let decrement = NodeActions(rawValue: 64)
    public static let showMenu = NodeActions(rawValue: 128)
    public static let confirm = NodeActions(rawValue: 256)
    public static let cancel = NodeActions(rawValue: 512)
    public static let raise = NodeActions(rawValue: 1024)
    public static let pick = NodeActions(rawValue: 2048)
    public static let scrollToVisible = NodeActions(rawValue: 4096)
}

/// One node of a captured window. `id` is 0 until IDAssigner gives it one.
public final class CNode {
    public var id: UInt32 = 0
    public var kind: MLKind
    public var variant: UInt32 = 0
    public var level: UInt32 = 0
    public var flags: NodeFlags = []
    public var actions: NodeActions = []
    public var label: String?
    public var value: NodeValue = .none
    public var placeholder: String?
    public var help: String?
    public var totalRows: UInt32 = 0
    /// Text style table ID (D15; 0 = the kind's default) and runs for mixed text, from 0, in UTF-16 units.
    public var style: UInt32 = 0
    public var runs: [StyledText.Run] = []
    /// From the window capture (D16, D25), kept per ID by WindowTracker: background and patch hash.
    public var fill: UInt32 = 0
    public var icon = Data()
    /// Absolute frame in screen points.
    public var frame: CGRect = .zero
    public var children: [CNode] = []

    // Host-only, for ID matching (D23) and actions (D70).
    public var ref: ElementRef?
    public var role: String = ""
    public var identifier: String?
    /// The label came from AXTitle (shown text) rather than AXDescription (icon-only controls).
    public var hasTitle = false
    public var customActions: [String] = []

    public init(kind: MLKind, label: String? = nil, value: NodeValue = .none, frame: CGRect = .zero, children: [CNode] = []) {
        self.kind = kind; self.label = label; self.value = value; self.frame = frame; self.children = children
    }

    /// A deep copy with IDs cleared, for splicing a re-read subtree into (IDAssigner matches it back
    /// by element, D23). Pixel fields are left out: the tracker puts them back by ID.
    public func copy(deep: Bool = true) -> CNode {
        let c = CNode(kind: kind, label: label, value: value, frame: frame, children: deep ? children.map { $0.copy() } : [])
        c.variant = variant; c.level = level; c.flags = flags; c.actions = actions; c.placeholder = placeholder; c.help = help
        c.totalRows = totalRows; c.style = style; c.runs = runs; c.ref = ref; c.role = role; c.identifier = identifier
        c.hasTitle = hasTitle; c.customActions = customActions
        return c
    }

    /// Pre-order walk.
    public func walk(_ visit: (CNode, CNode?) -> Void) {
        func go(_ n: CNode, _ parent: CNode?) { visit(n, parent); n.children.forEach { go($0, n) } }
        go(self, nil)
    }

    public var count: Int { 1 + children.reduce(0) { $0 + $1.count } }

    /// Parent-relative frame in whole points (D12).
    func relative(to parent: CNode?) -> (x: Int32, y: Int32, w: UInt32, h: UInt32) {
        let ox = parent?.frame.minX ?? frame.minX, oy = parent?.frame.minY ?? frame.minY
        return (Int32((frame.minX - ox).rounded()), Int32((frame.minY - oy).rounded()),
                UInt32(max(0, frame.width.rounded())), UInt32(max(0, frame.height.rounded())))
    }

    /// The full protocol node (snapshots and inserts). Defaults are left out to keep messages small.
    public func proto(parent: CNode?, withChildCount: Bool) -> MLNode {
        var n = MLNode()
        n.id = id
        n.kind = kind
        if !flags.isEmpty { n.flags = flags.rawValue }
        if !actions.isEmpty { n.actions = actions.rawValue }
        if let label { n.label = label }
        if let v = Self.protoValue(value) { n.value = v }
        let r = relative(to: parent)
        if r.x != 0 { n.x = r.x }
        if r.y != 0 { n.y = r.y }
        n.w = r.w; n.h = r.h
        if withChildCount && !children.isEmpty { n.childCount = UInt32(children.count) }
        if variant != 0 { n.variant = variant }
        if level != 0 { n.level = level }
        if totalRows != 0 { n.totalRows = totalRows }
        if let placeholder { n.placeholder = placeholder }
        if let help { n.help = help }
        if !customActions.isEmpty { n.customActions = customActions }
        if style != 0 { n.style = style }
        if !runs.isEmpty { n.runs = Self.protoRuns(runs) }
        if fill != 0 { n.fill = fill }
        if !icon.isEmpty { n.iconHash = icon }
        return n
    }

    static func protoRuns(_ runs: [StyledText.Run]) -> [MLRun] {
        runs.map { r in var m = MLRun(); m.len = r.len; m.style = r.style; return m }
    }

    static func protoValue(_ v: NodeValue) -> MLNode.OneOf_Value? {
        switch v {
        case .none: return nil
        case .text(let s): return .text(s)
        case .num(let value, let min, let max):
            var r = MLNumRange(); r.value = value; r.min = min; r.max = max
            return .num(r)
        case .on(let b): return .on(b)
        }
    }
}

public extension CNode {
    /// The window as a snapshot: tree pre-order with child counts (D7).
    func snapshot(windowID: UInt32, rev: UInt32) -> MLSnapshot {
        var s = MLSnapshot()
        s.windowID = windowID
        s.rev = rev
        walk { n, parent in s.nodes.append(n.proto(parent: parent, withChildCount: true)) }
        return s
    }
}

extension NodeValue {
    /// Length of a text value in UTF-16 code units (0 for other values).
    var textLength: Int { if case .text(let s) = self { return s.utf16.count } else { return 0 } }
}
