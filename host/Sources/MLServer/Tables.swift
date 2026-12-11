// Font and style table entries for one session (D15): each entry goes to the client before, or with,
// the first message that uses it, and only once per window. Tracking per window (not per session)
// keeps this right across lanes: a window's patches never overtake its snapshot (D30), but another
// window's messages may.
//
// Clients without CAPABILITY_STYLES get no tables and no style or fill fields, and clients without
// CAPABILITY_PIXEL_PATCHES no patch hashes (D96).

import MLProtocol

public struct StyleLookup {
    public var style: (UInt32) -> MLStyle?
    public var font: (UInt32) -> MLFont?
    public init(style: @escaping (UInt32) -> MLStyle?, font: @escaping (UInt32) -> MLFont?) { self.style = style; self.font = font }
    public static let none = StyleLookup(style: { _ in nil }, font: { _ in nil })
}

struct SessionTables {
    var enabled = false
    var pixels = false
    var lookup = StyleLookup.none
    private var sentStyles: [UInt32: Set<UInt32>] = [:]
    private var sentFonts: [UInt32: Set<UInt32>] = [:]

    mutating func forget(_ windowID: UInt32) { sentStyles[windowID] = nil; sentFonts[windowID] = nil }

    /// Adds the entries the snapshot's nodes use (all of them: a snapshot starts the window over).
    mutating func prepare(_ s: inout MLSnapshot) {
        forget(s.windowID)
        if !enabled || !pixels { s.nodes = s.nodes.map(strip) }
        guard enabled else { return }
        var ids = Set<UInt32>()
        s.nodes.forEach { Self.collect($0, into: &ids) }
        (s.fonts, s.styles) = entries(ids, window: s.windowID)
    }

    /// Adds the entries the patch's inserts and updates use that this window hasn't had yet.
    mutating func prepare(_ p: inout MLPatch) {
        var ids = Set<UInt32>()
        for i in p.ops.indices {
            switch p.ops[i].op {
            case .insert(var ins)?:
                if !enabled || !pixels { ins.node = strip(ins.node); p.ops[i].op = .insert(ins) }
                if enabled { Self.collect(ins.node, into: &ids) }
            case .update(let u)?:
                if !enabled || !pixels { p.ops[i].op = .update(strip(u)) }
                if enabled { Self.collect(u, into: &ids) }
            default: break
            }
        }
        guard enabled else { return }
        let (fonts, styles) = entries(ids, window: p.windowID)
        p.fonts += fonts
        p.styles += styles
    }

    private mutating func entries(_ ids: Set<UInt32>, window w: UInt32) -> ([MLFont], [MLStyle]) {
        var fonts: [MLFont] = [], styles: [MLStyle] = []
        for id in ids.sorted() where !(sentStyles[w]?.contains(id) ?? false) {
            guard let st = lookup.style(id) else { continue }
            styles.append(st)
            sentStyles[w, default: []].insert(id)
            if !(sentFonts[w]?.contains(st.font) ?? false), let f = lookup.font(st.font) {
                fonts.append(f)
                sentFonts[w, default: []].insert(st.font)
            }
        }
        return (fonts, styles)
    }

    static func collect(_ n: MLNode, into ids: inout Set<UInt32>) {
        if n.hasStyle && n.style != 0 { ids.insert(n.style) }
        for r in n.runs where r.style != 0 { ids.insert(r.style) }
    }

    func strip(_ n: MLNode) -> MLNode {
        var m = n
        if !enabled && (n.hasStyle || !n.runs.isEmpty || n.hasFill) { m.clearStyle(); m.runs = []; m.clearFill() }
        if !pixels && n.hasIconHash { m.clearIconHash() }
        return m
    }
}
