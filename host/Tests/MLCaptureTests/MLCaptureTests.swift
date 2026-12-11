import ApplicationServices
import MLProtocol
import SwiftProtobuf
import XCTest
@testable import MLCapture

// Capture logic without a live app: diffs checked against a copy of the client's patch rules
// (shared-core WindowModel), ID matching, role mapping. AX integration runs locally (`macland-host capture`).

/// The client's view of a window, applying snapshots and patches the way shared-core WindowModel does.
struct ClientModel {
    var nodes: [UInt32: MLNode] = [:]
    var parent: [UInt32: UInt32] = [:]
    var children: [UInt32: [UInt32]] = [:]
    var root: UInt32 = 0

    init(_ s: MLSnapshot) {
        var stack: [(UInt32, Int)] = []
        for n in s.nodes {
            nodes[n.id] = n; children[n.id] = []
            while let last = stack.last, last.1 == 0 { stack.removeLast() }
            if let (p, left) = stack.popLast() {
                children[p]!.append(n.id); parent[n.id] = p
                stack.append((p, left - 1))
            } else { root = n.id }
            if n.childCount > 0 { stack.append((n.id, Int(n.childCount))) }
        }
    }

    mutating func apply(_ ops: [MLOp]) throws {
        for op in ops {
            switch op.op {
            case .insert(let i)?:
                guard children[i.parent] != nil, nodes[i.node.id] == nil else { throw ProtocolError("bad insert \(i.node.id)") }
                nodes[i.node.id] = i.node; children[i.node.id] = []; parent[i.node.id] = i.parent
                children[i.parent]!.insert(i.node.id, at: min(Int(i.index), children[i.parent]!.count))
            case .remove(let id)?:
                guard nodes[id] != nil, id != root else { throw ProtocolError("bad remove \(id)") }
                children[parent[id]!]!.removeAll { $0 == id }
                var todo = [id]
                while let x = todo.popLast() { todo += children[x] ?? []; nodes[x] = nil; children[x] = nil; parent[x] = nil }
            case .update(let u)?:
                guard var n = nodes[u.id] else { throw ProtocolError("bad update \(u.id)") }
                if u.value != nil { n.value = nil }   // the oneof is replaced, not merged
                if !u.runs.isEmpty { n.runs = [] }    // repeated fields are replaced when present
                try n.merge(serializedBytes: try u.serializedBytes() as [UInt8])
                nodes[u.id] = n
            case .move(let m)?:
                guard nodes[m.id] != nil, children[m.parent] != nil else { throw ProtocolError("bad move \(m.id)") }
                var p: UInt32? = m.parent
                while let x = p { if x == m.id { throw ProtocolError("move into own subtree") }; p = parent[x] }
                children[parent[m.id]!]!.removeAll { $0 == m.id }
                children[m.parent]!.insert(m.id, at: min(Int(m.index), children[m.parent]!.count)); parent[m.id] = m.parent
            case .textEdit(let t)?:
                guard var n = nodes[t.id] else { throw ProtocolError("bad edit") }
                var s: [UInt16] = []
                if case .text(let old)? = n.value { s = Array(old.utf16) }
                let o = Int(t.edit.offset), d = Int(t.edit.deleteCount)
                guard o + d <= s.count else { throw ProtocolError("edit out of range") }
                s.replaceSubrange(o..<o + d, with: Array(t.edit.insert.utf16))
                n.value = .text(String(decoding: s, as: UTF16.self))
                nodes[t.id] = n
            case nil: break
            }
        }
    }

    /// Fields as the client sees them, tree in pre-order (child counts and empty-vs-absent ignored).
    func describe() -> [String] {
        var out: [String] = []
        func go(_ id: UInt32, _ depth: Int) {
            let n = nodes[id]!
            var v = "-"
            switch n.value {
            case .text(let s)?: v = "t:" + s
            case .num(let r)?: v = "n:\(r.value)/\(r.min)/\(r.max)"
            case .on(let b)?: v = "o:\(b)"
            default: break
            }
            out.append("\(depth) #\(id) k\(n.kind.rawValue) f\(n.flags) a\(n.actions) [\(n.label)] \(v) \(n.x),\(n.y),\(n.w),\(n.h) v\(n.variant) l\(n.level) r\(n.totalRows) p[\(n.placeholder)] h[\(n.help)] s\(n.style) runs\(Self.runs(n))")
            children[id]!.forEach { go($0, depth + 1) }
        }
        go(root, 0)
        return out
    }

    /// One run over everything in the node's own style is the same as no runs.
    static func runs(_ n: MLNode) -> String {
        if n.runs.count == 1 && n.runs[0].style == n.style { return "[]" }
        return "\(n.runs.map { "\($0.len):\($0.style)" })"
    }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

func copyTree(_ n: CNode) -> CNode {
    let c = CNode(kind: n.kind, label: n.label, value: n.value, frame: n.frame, children: n.children.map(copyTree))
    c.id = n.id; c.flags = n.flags; c.actions = n.actions; c.variant = n.variant; c.level = n.level
    c.placeholder = n.placeholder; c.help = n.help; c.totalRows = n.totalRows; c.ref = n.ref; c.identifier = n.identifier
    c.style = n.style; c.runs = n.runs
    return c
}

final class TreeDiffTests: XCTestCase {
    var rng = SplitMix(state: 42)
    var nextID: UInt32 = 1

    func randomNode() -> CNode {
        let kinds: [MLKind] = [.group, .button, .text, .textArea, .toggle, .list, .row]
        let n = CNode(kind: kinds.randomElement(using: &rng)!)
        n.id = nextID; nextID += 1
        n.label = Bool.random(using: &rng) ? "L\(Int.random(in: 0..<5, using: &rng))" : nil
        n.frame = CGRect(x: Int.random(in: 0..<500, using: &rng), y: Int.random(in: 0..<500, using: &rng), width: 40, height: 20)
        if n.kind == .text || n.kind == .textArea { n.value = .text(String(repeating: "abc😀 ", count: Int.random(in: 0..<30, using: &rng))) }
        if n.kind == .toggle { n.value = .on(Bool.random(using: &rng)) }
        return n
    }

    func randomTree(size: Int) -> CNode {
        let root = CNode(kind: .window); root.id = nextID; nextID += 1
        var all = [root]
        for _ in 0..<size {
            let n = randomNode()
            let p = all.randomElement(using: &rng)!
            p.children.insert(n, at: Int.random(in: 0...p.children.count, using: &rng))
            all.append(n)
        }
        return root
    }

    func nodes(_ t: CNode) -> [(CNode, CNode?)] { var out: [(CNode, CNode?)] = []; t.walk { out.append(($0, $1)) }; return out }

    func mutate(_ t: CNode) {
        for _ in 0..<Int.random(in: 1...8, using: &rng) {
            let all = nodes(t)
            let (n, p) = all.randomElement(using: &rng)!
            switch Int.random(in: 0..<8, using: &rng) {
            case 6:                                                                        // container recreated
                guard let p, !n.children.isEmpty else { break }
                let replacement = randomNode()
                replacement.children = n.children
                p.children[p.children.firstIndex { $0 === n }!] = replacement
            case 0: if let p { p.children.removeAll { $0 === n } }                     // remove subtree
            case 1: n.children.insert(randomNode(), at: Int.random(in: 0...n.children.count, using: &rng))   // insert
            case 2:                                                                        // move elsewhere
                guard let p else { break }
                var inSubtree = Set<UInt32>(); n.walk { x, _ in inSubtree.insert(x.id) }
                let targets = all.map(\.0).filter { !inSubtree.contains($0.id) }
                guard let dest = targets.randomElement(using: &rng) else { break }
                p.children.removeAll { $0 === n }
                dest.children.insert(n, at: Int.random(in: 0...dest.children.count, using: &rng))
            case 3: n.children.shuffle(using: &rng)                                        // reorder
            case 4:                                                                        // text change
                if case .text(var s) = n.value { s.insert(contentsOf: "XY😀", at: s.index(s.startIndex, offsetBy: s.count / 2)); n.value = .text(s) }
                else { n.label = "changed" }
            case 5:                                                                        // style and runs
                n.style = UInt32.random(in: 0..<4, using: &rng)
                n.runs = n.value.textLength > 2 && Bool.random(using: &rng) ? [.init(len: 2, style: 9), .init(len: UInt32(n.value.textLength - 2), style: n.style)] : []
            default: n.frame.origin.x += 7; n.flags.formSymmetricDifference(.selected)    // fields
            }
        }
    }

    func testRandomDiffsReproduceTheNewTree() throws {
        var opCounts: [String: Int] = [:]
        defer {
            // The mutations must exercise every op kind, or this test proves little.
            for k in ["insert", "remove", "update", "move", "textEdit"] { XCTAssertGreaterThan(opCounts[k] ?? 0, 100, k) }
        }
        for round in 0..<1000 {
            let old = randomTree(size: Int.random(in: 0..<40, using: &rng))
            let new = copyTree(old)
            mutate(new)
            let ops = try XCTUnwrap(TreeDiff.ops(old: old, new: new))
            for o in ops {
                switch o.op {
                case .insert?: opCounts["insert", default: 0] += 1
                case .remove?: opCounts["remove", default: 0] += 1
                case .update?: opCounts["update", default: 0] += 1
                case .move?: opCounts["move", default: 0] += 1
                case .textEdit?: opCounts["textEdit", default: 0] += 1
                case nil: break
                }
            }
            var client = ClientModel(old.snapshot(windowID: 1, rev: 1))
            try client.apply(ops)
            XCTAssertEqual(client.describe(), ClientModel(new.snapshot(windowID: 1, rev: 2)).describe(), "round \(round)")
        }
    }

    func testUnchangedTreeHasNoOps() throws {
        let t = randomTree(size: 30)
        XCTAssertEqual(try XCTUnwrap(TreeDiff.ops(old: t, new: copyTree(t))).count, 0)
    }

    func testOneMoveForRotation() throws {
        let root = CNode(kind: .list); root.id = 1
        root.children = (2...6).map { i in let c = CNode(kind: .row); c.id = UInt32(i); return c }
        let new = copyTree(root)
        new.children.append(new.children.removeFirst())   // a, b, c, d, e → b, c, d, e, a
        let ops = try XCTUnwrap(TreeDiff.ops(old: root, new: new))
        XCTAssertEqual(ops.count, 1)
        guard case .move(let m)? = ops.first?.op else { return XCTFail("expected a move") }
        XCTAssertEqual(m.id, 2); XCTAssertEqual(m.index, 4)
    }

    func testTextEditKeepsSurrogatePairsWhole() {
        let e = TreeDiff.textEdit("a😀b", "a😃b")   // same lead surrogate, different trail
        XCTAssertEqual(e.offset, 1); XCTAssertEqual(e.deleteCount, 2); XCTAssertEqual(e.insert, "😃")
        let ins = TreeDiff.textEdit("hello world", "hello brave world")
        XCTAssertEqual(ins.offset, 6); XCTAssertEqual(ins.deleteCount, 0); XCTAssertEqual(ins.insert, "brave ")
    }

    func testRecreatedContainerKeepsItsChildren() throws {
        let root = CNode(kind: .window); root.id = 1
        let group = CNode(kind: .group); group.id = 2
        group.children = (3...7).map { i in let c = CNode(kind: .button, label: "B\(i)"); c.id = UInt32(i); return c }
        root.children = [group]
        let new = copyTree(root)
        let replacement = CNode(kind: .group); replacement.id = 8
        replacement.children = new.children[0].children
        new.children = [replacement]
        let ops = try XCTUnwrap(TreeDiff.ops(old: root, new: new))
        var inserts = 0, moves = 0, removes = 0
        for o in ops { switch o.op { case .insert?: inserts += 1; case .move?: moves += 1; case .remove?: removes += 1; default: break } }
        XCTAssertEqual([inserts, moves, removes], [1, 5, 1])   // the new group, five moves, the old group
        var client = ClientModel(root.snapshot(windowID: 1, rev: 1))
        try client.apply(ops)
        XCTAssertEqual(client.describe(), ClientModel(new.snapshot(windowID: 1, rev: 2)).describe())
    }

    func testRootChangeAsksForSnapshot() {
        let a = CNode(kind: .window); a.id = 1
        let b = CNode(kind: .window); b.id = 2
        XCTAssertNil(TreeDiff.ops(old: a, new: b))
    }
}

final class IDAssignerTests: XCTestCase {
    func tree(_ labels: [String], refs: [ElementRef?]) -> CNode {
        let root = CNode(kind: .window)
        root.children = zip(labels, refs).map { l, r in let c = CNode(kind: .button, label: l); c.ref = r; return c }
        return root
    }

    func testSameElementKeepsItsID() {
        let ids = IDAssigner()
        let r1 = ElementRef(AXUIElementCreateApplication(101)), r2 = ElementRef(AXUIElementCreateApplication(102))
        let first = tree(["A", "B"], refs: [r1, r2])
        ids.assign(first, previous: nil)
        // Same elements, swapped order and new labels: identity wins.
        let second = tree(["Y", "X"], refs: [ElementRef(AXUIElementCreateApplication(102)), ElementRef(AXUIElementCreateApplication(101))])
        ids.assign(second, previous: first)
        XCTAssertEqual(second.children[0].id, first.children[1].id)
        XCTAssertEqual(second.children[1].id, first.children[0].id)
        XCTAssertEqual(second.id, first.id)
    }

    func testRecreatedElementsMatchByLabelThenPosition() {
        let ids = IDAssigner()
        let first = tree(["Save", "Cancel", "Help"], refs: [nil, nil, nil])
        ids.assign(first, previous: nil)
        let second = tree(["Cancel", "Save", "New"], refs: [nil, nil, nil])
        ids.assign(second, previous: first)
        XCTAssertEqual(second.children[0].id, first.children[1].id)   // Cancel by label
        XCTAssertEqual(second.children[1].id, first.children[0].id)   // Save by label
        XCTAssertEqual(second.children[2].id, first.children[2].id)   // New takes Help's slot by position
    }

    func testNewNodesGetFreshIDsNeverReused() {
        let ids = IDAssigner()
        let first = tree(["A"], refs: [nil])
        ids.assign(first, previous: nil)
        let gone = first.children[0].id
        let second = tree([], refs: [])
        ids.assign(second, previous: first)
        let third = CNode(kind: .window); third.children = [CNode(kind: .toggle, label: "T")]
        ids.assign(third, previous: second)
        XCTAssertNotEqual(third.children[0].id, gone)
        XCTAssertGreaterThan(third.children[0].id, gone)
    }
}

final class RoleMapTests: XCTestCase {
    func testKinds() {
        XCTAssertEqual(RoleMap.kind(role: "AXButton", subrole: "AXCloseButton", hasChildren: false, needsPixels: false).0, .button)
        XCTAssertEqual(RoleMap.kind(role: "AXButton", subrole: "AXCloseButton", hasChildren: false, needsPixels: false).1, UInt32(MLButtonVariant.close.rawValue))
        XCTAssertEqual(RoleMap.kind(role: "AXTextField", subrole: "AXSecureTextField", hasChildren: false, needsPixels: false).0, .secureField)
        XCTAssertEqual(RoleMap.kind(role: "AXRadioButton", subrole: "AXTabButton", hasChildren: false, needsPixels: false).0, .tab)
        XCTAssertEqual(RoleMap.kind(role: "AXSomethingNew", subrole: nil, hasChildren: true, needsPixels: false).0, .group)
        XCTAssertEqual(RoleMap.kind(role: "AXSomethingNew", subrole: nil, hasChildren: false, needsPixels: false).0, .opaque)
    }

    func testActions() {
        var custom: [String] = []
        let a = RoleMap.actions(["AXPress", "AXShowMenu", "Name:Archive", "AXPrivateThing"], kind: .button, custom: &custom)
        XCTAssertEqual(a, [.press, .showMenu])
        XCTAssertEqual(custom, ["Name:Archive"])
        XCTAssertTrue(RoleMap.actions([], kind: .textField, custom: &custom).contains([.setValue, .focus]))
    }

    func testPruneCollapsesWrappers() {
        let leaf = CNode(kind: .button, label: "OK")
        let wrapper = CNode(kind: .group, children: [leaf])
        XCTAssertTrue(AXReader.prune(wrapper, isRoot: false) === leaf)
        XCTAssertNil(AXReader.prune(CNode(kind: .group), isRoot: false))
        let labelled = CNode(kind: .group, label: "Sidebar", children: [leaf])
        XCTAssertTrue(AXReader.prune(labelled, isRoot: false) === labelled)
    }
}

final class StyleTests: XCTestCase {
    func font(_ name: String, _ family: String, _ size: Double) -> [String: Any] {
        ["AXFontName": name, "AXFontFamily": family, "AXFontSize": NSNumber(value: size)]
    }

    func testSystemFontWeightsComeFromTheName() {
        XCTAssertEqual(StyleReader.describe(name: ".SFNS-Semibold", family: ".AppleSystemUIFont", size: 13).2, 600)
        XCTAssertEqual(StyleReader.describe(name: ".SFNS-Bold", family: ".AppleSystemUIFont", size: 13).2, 700)
        XCTAssertEqual(StyleReader.describe(name: ".SFNS-Regular", family: ".AppleSystemUIFont", size: 13).1, .system)
        XCTAssertEqual(StyleReader.describe(name: ".SFNS-RegularItalic", family: ".AppleSystemUIFont", size: 13).3, true)
        XCTAssertEqual(StyleReader.describe(name: "Menlo-Regular", family: "Menlo", size: 12).1, .mono)
        XCTAssertEqual(StyleReader.describe(name: "Georgia", family: "Georgia", size: 12).1, .serif)
        XCTAssertEqual(StyleReader.describe(name: "Helvetica-Bold", family: "Helvetica", size: 12).1, .sans)
        XCTAssertEqual(StyleReader.describe(name: "Helvetica-Bold", family: "Helvetica", size: 12).2, 700)
    }

    func testAttributedStringBecomesStyleAndRuns() {
        let table = TextStyleTable()
        let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let a = NSMutableAttributedString(string: "Hello world", attributes: [
            NSAttributedString.Key("AXFont"): font(".SFNS-Regular", ".AppleSystemUIFont", 13),
        ])
        // "world" in red: two runs, and the second style is the same object for both halves of the red run.
        a.addAttribute(NSAttributedString.Key("AXForegroundColor"), value: red, range: NSRange(location: 6, length: 5))
        let s = StyleReader.styled(a, table: table, defaultFG: 0x000000FF)!
        XCTAssertEqual(s.runs.map(\.len), [6, 5])
        XCTAssertEqual(s.style, s.runs[0].style)
        XCTAssertEqual(table.style(s.runs[1].style)?.fg, 0xFF0000FF)
        XCTAssertEqual(table.style(s.runs[0].style)?.fg, 0x000000FF)
        XCTAssertEqual(table.font(table.style(s.style)!.font)?.family, "SF Pro")
        XCTAssertEqual(table.count, 2)

        // One style throughout: no runs, and the same ID as before.
        let plain = NSAttributedString(string: "Hi", attributes: [NSAttributedString.Key("AXFont"): font(".SFNS-Regular", ".AppleSystemUIFont", 13)])
        let p = StyleReader.styled(plain, table: table, defaultFG: 0x000000FF)!
        XCTAssertEqual(p.runs, [])
        XCTAssertEqual(p.style, s.style)
    }

    func testStyleChangesAreFieldUpdates() throws {
        let old = CNode(kind: .window); old.id = 1
        let t = CNode(kind: .text, value: .text("Hello")); t.id = 2; t.style = 1; t.runs = [.init(len: 2, style: 3), .init(len: 3, style: 1)]
        old.children = [t]
        let new = copyTree(old)
        new.children[0].runs = []
        let ops = try XCTUnwrap(TreeDiff.ops(old: old, new: new))
        guard case .update(let u)? = ops.first?.op else { return XCTFail("expected an update") }
        XCTAssertFalse(u.hasStyle)                         // unchanged
        XCTAssertEqual(u.runs.map(\.len), [5])            // cleared: one run over everything
        XCTAssertEqual(u.runs.map(\.style), [1])
    }
}

final class PixelTests: XCTestCase {
    /// A 100×60-point window at 2 px/pt, origin (500, 300): grey background, a white sidebar on the left
    /// (0–30 pt), and a 16×16-pt red icon at (40, 10).
    func frame() -> PixelImage {
        let scale = 2, w = 100 * scale, h = 60 * scale
        var data = Data(count: w * h * 4)
        data.withUnsafeMutableBytes { b in
            for y in 0..<h { for x in 0..<w {
                let i = (y * w + x) * 4
                var (r, g, bl): (UInt8, UInt8, UInt8) = (0x80, 0x80, 0x80)
                if x < 30 * scale { (r, g, bl) = (0xFF, 0xFF, 0xFF) }
                if x >= 40 * scale && x < 56 * scale && y >= 10 * scale && y < 26 * scale { (r, g, bl) = (0xFF, 0, 0) }
                b[i] = bl; b[i + 1] = g; b[i + 2] = r; b[i + 3] = 0xFF   // BGRA
            } }
        }
        return PixelImage(width: w, height: h, bytesPerRow: w * 4, data: data, scale: 2, origin: CGPoint(x: 500, y: 300))
    }

    func tree() -> CNode {
        let win = CNode(kind: .window, frame: CGRect(x: 500, y: 300, width: 100, height: 60)); win.id = 1
        let sidebar = CNode(kind: .group, label: "Sidebar", frame: CGRect(x: 500, y: 300, width: 30, height: 60)); sidebar.id = 2
        let content = CNode(kind: .group, label: "Content", frame: CGRect(x: 530, y: 300, width: 70, height: 60)); content.id = 3
        let icon = CNode(kind: .button, label: "Share", frame: CGRect(x: 540, y: 310, width: 16, height: 16)); icon.id = 4   // no title
        let titled = CNode(kind: .button, label: "OK", frame: CGRect(x: 570, y: 310, width: 20, height: 16)); titled.id = 5
        titled.hasTitle = true
        content.children = [icon, titled]
        win.children = [sidebar, content]
        return win
    }

    func testFillsDifferFromTheParentAndIconsArePatches() throws {
        let store = BlobStore()
        let f = PixelSampler.sample(frame(), PixelSampler.regions(tree()), store: store)
        XCTAssertEqual(f[1]?.fill, 0x808080FF)             // window: grey (the sidebar is a smaller share)
        XCTAssertEqual(f[2]?.fill, 0xFFFFFFFF)             // sidebar differs: white
        XCTAssertNil(f[3])                                 // content is grey like the window: no fill
        XCTAssertEqual(f[4]?.icon.count, 16)               // icon-only button: a patch
        XCTAssertEqual(f[5]?.icon, nil)                    // titled button: drawn, not patched
        let blob = try XCTUnwrap(store.get(f[4]!.icon))
        XCTAssertEqual(blob.format, .png)
        XCTAssertEqual([blob.width, blob.height], [32, 32])
        XCTAssertEqual(store.count, 1)

        // The same pixels give the same hash and aren't stored twice.
        let again = PixelSampler.sample(frame(), PixelSampler.regions(tree()), store: store)
        XCTAssertEqual(again[4]?.icon, f[4]?.icon)
        XCTAssertEqual(store.count, 1)
    }

    func testTrackerSendsOnlyChangedPixels() throws {
        let t = WindowTracker(windowID: 9)
        _ = t.update(tree())
        let p = try XCTUnwrap(t.setPixels([1: PixelFields(fill: 0x808080FF), 4: PixelFields(icon: Data([1, 2]))]))
        XCTAssertEqual(p.ops.count, 2)
        XCTAssertNil(t.setPixels([1: PixelFields(fill: 0x808080FF), 4: PixelFields(icon: Data([1, 2]))]))
        // A fresh AX read keeps the pixels (no ops), and a cleared fill is an update to 0.
        guard case .unchanged = t.update(tree()) else { return XCTFail("pixels should survive a read") }
        let cleared = try XCTUnwrap(t.setPixels([4: PixelFields(icon: Data([1, 2]))]))
        guard case .update(let u)? = cleared.ops.first?.op else { return XCTFail() }
        XCTAssertEqual(u.id, 1); XCTAssertTrue(u.hasFill); XCTAssertEqual(u.fill, 0)
    }

    func testBlobStoreDropsLeastRecentlyUsed() {
        let s = BlobStore(limit: 10)
        func blob(_ h: UInt8) -> MLBlob { var b = MLBlob(); b.hash = Data([h]); b.data = Data(count: 4); return b }
        s.put(blob(1)); s.put(blob(2))
        _ = s.get(Data([1]))
        s.put(blob(3))                                   // 12 bytes > 10: drops 2, the least recently used
        XCTAssertTrue(s.contains(Data([1]))); XCTAssertFalse(s.contains(Data([2]))); XCTAssertTrue(s.contains(Data([3])))
    }
}

final class SubtreeTests: XCTestCase {
    func ref() -> ElementRef { ElementRef(AXUIElementCreateApplication(pid_t.random(in: 50_000...90_000))) }

    /// window > scroll > [row > text, row]
    func tree() -> (CNode, [ElementRef]) {
        let refs = (0..<5).map { _ in ref() }
        let win = CNode(kind: .window, frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let scroll = CNode(kind: .scroll, frame: CGRect(x: 0, y: 50, width: 400, height: 200))
        let r1 = CNode(kind: .row, frame: CGRect(x: 0, y: 50, width: 400, height: 20))
        let text = CNode(kind: .text, value: .text("a"), frame: CGRect(x: 4, y: 52, width: 100, height: 16))
        let r2 = CNode(kind: .row, frame: CGRect(x: 0, y: 70, width: 400, height: 20))
        r1.children = [text]; scroll.children = [r1, r2]; win.children = [scroll]
        for (n, r) in zip([win, scroll, r1, text, r2], refs) { n.ref = r }
        IDAssigner().assign(win, previous: nil)
        return (win, refs)
    }

    func testIndexKnowsParentsAndClips() {
        let (t, _) = tree()
        let idx = TreeIndex(t)
        let scroll = t.children[0], row = scroll.children[0], text = row.children[0]
        XCTAssertEqual(idx.clipOf[text.id], CGRect(x: 0, y: 50, width: 400, height: 200))   // window ∩ scroll
        XCTAssertNil(idx.clipOf[t.id])
        XCTAssertEqual(idx.outermost([text.id, row.id, scroll.children[1].id]), [row.id, scroll.children[1].id])
    }

    func testSplicedSubtreeKeepsIDsAndDiffsToOneUpdate() throws {
        let (t, refs) = tree()
        let tracker = WindowTracker(windowID: 1)
        _ = tracker.update(t)
        let row = t.children[0].children[0]
        // The row re-read: same elements, new text.
        let freshText = CNode(kind: .text, value: .text("b"), frame: CGRect(x: 4, y: 52, width: 100, height: 16)); freshText.ref = refs[3]
        let freshRow = CNode(kind: .row, frame: row.frame, children: [freshText]); freshRow.ref = refs[2]
        let spliced = try XCTUnwrap(Subtrees.splice(tracker.tree!, [row.id: freshRow]))
        guard case .patch(let p) = tracker.update(spliced) else { return XCTFail("expected a patch") }
        XCTAssertEqual(p.ops.count, 1)
        guard case .update(let u)? = p.ops[0].op else { return XCTFail("expected an update") }
        XCTAssertEqual(u.id, row.children[0].id)
        XCTAssertEqual(u.text, "b")
        XCTAssertNil(Subtrees.splice(tracker.tree!, [999: freshRow]))   // gone meanwhile: read it all
    }
}
