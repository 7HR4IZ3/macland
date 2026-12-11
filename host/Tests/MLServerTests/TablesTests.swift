import MLProtocol
import XCTest
@testable import MLServer

// Style table entries go to each window once, with the first message that uses them (D15), and not at
// all to clients without the styles capability (D96).
final class TablesTests: XCTestCase {
    func lookup() -> StyleLookup {
        StyleLookup(style: { id in var s = MLStyle(); s.id = id; s.font = id <= 2 ? 1 : 2; s.size = 13; return s },
                    font: { id in var f = MLFont(); f.id = id; f.family = "F\(id)"; return f })
    }

    func node(_ id: UInt32, style: UInt32, runs: [UInt32] = []) -> MLNode {
        var n = MLNode(); n.id = id; n.style = style
        n.runs = runs.map { var r = MLRun(); r.len = 1; r.style = $0; return r }
        return n
    }

    func testEntriesGoOncePerWindow() {
        var t = SessionTables(); t.enabled = true; t.lookup = lookup()
        var snap = MLSnapshot(); snap.windowID = 7; snap.nodes = [node(1, style: 1), node(2, style: 1, runs: [2])]
        t.prepare(&snap)
        XCTAssertEqual(snap.styles.map(\.id), [1, 2])
        XCTAssertEqual(snap.fonts.map(\.id), [1])

        var p = MLPatch(); p.windowID = 7
        var u = MLOp(); u.op = .update(node(2, style: 3))
        var i = MLOp(); var ins = MLInsert(); ins.node = node(3, style: 1); i.op = .insert(ins)
        p.ops = [u, i]
        t.prepare(&p)
        XCTAssertEqual(p.styles.map(\.id), [3])        // 1 was sent with the snapshot
        XCTAssertEqual(p.fonts.map(\.id), [2])

        // Another window gets its own copy; a new snapshot starts the window over.
        var other = MLSnapshot(); other.windowID = 8; other.nodes = [node(1, style: 1)]
        t.prepare(&other)
        XCTAssertEqual(other.styles.map(\.id), [1])
        t.prepare(&snap)
        XCTAssertEqual(snap.styles.map(\.id), [1, 2])
    }

    func testClientsWithoutStylesGetNone() {
        var t = SessionTables(); t.enabled = false; t.lookup = lookup()
        var snap = MLSnapshot(); snap.windowID = 7; snap.nodes = [node(1, style: 1, runs: [2])]
        t.prepare(&snap)
        XCTAssertTrue(snap.styles.isEmpty)
        XCTAssertFalse(snap.nodes[0].hasStyle)
        XCTAssertTrue(snap.nodes[0].runs.isEmpty)
    }
}
