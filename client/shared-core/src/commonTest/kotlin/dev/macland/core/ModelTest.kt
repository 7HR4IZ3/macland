package dev.macland.core

import dev.macland.core.model.PatchResult
import dev.macland.core.model.Value
import dev.macland.core.model.WindowModel
import dev.macland.proto.v1.Insert
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.Move
import dev.macland.proto.v1.Node
import dev.macland.proto.v1.NodeTextEdit
import dev.macland.proto.v1.Op
import dev.macland.proto.v1.Patch
import dev.macland.proto.v1.Snapshot
import dev.macland.proto.v1.TextEdit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull

class ModelTest {
    // window(1) ─┬─ text(2)
    //            └─ list(3) ─┬─ row(4)
    //                        └─ row(5)
    private fun snapshot() = Snapshot(window_id = 9, rev = 1, nodes = listOf(
        Node(id = 1, kind = Kind.KIND_WINDOW, child_count = 2),
        Node(id = 2, kind = Kind.KIND_TEXT, text = "Hello"),
        Node(id = 3, kind = Kind.KIND_LIST, child_count = 2),
        Node(id = 4, kind = Kind.KIND_ROW, label = "A"),
        Node(id = 5, kind = Kind.KIND_ROW, label = "B"),
    ))

    private fun model() = WindowModel(9).apply { applySnapshot(snapshot()) }
    private fun patch(base: Int, vararg ops: Op) = Patch(window_id = 9, base_rev = base, rev = base + 1, ops = ops.toList())

    @Test fun snapshotBuildsTree() {
        val m = model()
        assertEquals(1, m.root); assertEquals(listOf(2, 3), m[1]!!.children); assertEquals(listOf(4, 5), m[3]!!.children)
        assertEquals(3, m[5]!!.parent); assertEquals(Value.Text("Hello"), m[2]!!.value)
        val order = ArrayList<Int>(); m.walk { n, _ -> order += n.id }; assertEquals(listOf(1, 2, 3, 4, 5), order)
    }

    @Test fun badSnapshotsAreRejected() {
        assertFailsWith<IllegalArgumentException> { WindowModel(9).applySnapshot(Snapshot(window_id = 9, nodes = listOf(Node(id = 1, child_count = 2), Node(id = 2)))) }
        assertFailsWith<IllegalArgumentException> { WindowModel(9).applySnapshot(Snapshot(window_id = 9, nodes = listOf(Node(id = 1, child_count = 1), Node(id = 1)))) }
    }

    @Test fun unknownKindFallsBack() {
        val m = WindowModel(9).apply { applySnapshot(Snapshot(window_id = 9, nodes = listOf(Node(id = 1, child_count = 1), Node(id = 2)))) }
        assertEquals(Kind.KIND_GROUP, m[1]!!.kind); assertEquals(Kind.KIND_OPAQUE, m[2]!!.kind)   // D91
    }

    @Test fun patchOps() {
        val m = model()
        val r = m.applyPatch(patch(1,
            Op(update = Node(id = 4, label = "A2", on = true)),
            Op(insert = Insert(node = Node(id = 6, kind = Kind.KIND_ROW, label = "C"), parent = 3, index = 0)),
            Op(move = Move(id = 5, parent = 1, index = 0)),
            Op(text_edit = NodeTextEdit(id = 2, edit = TextEdit(offset = 5, delete_count = 0, insert = ", world"))),
        ))
        assertEquals(PatchResult.APPLIED, r); assertEquals(2, m.rev)
        assertEquals("A2", m[4]!!.label); assertEquals(Value.On(true), m[4]!!.value); assertEquals(Kind.KIND_ROW, m[4]!!.kind)
        assertEquals(listOf(6, 4), m[3]!!.children); assertEquals(listOf(5, 2, 3), m[1]!!.children)
        assertEquals(Value.Text("Hello, world"), m[2]!!.value)
        assertEquals(PatchResult.APPLIED, m.applyPatch(patch(2, Op(remove = 3))))
        assertNull(m[4]); assertNull(m[6]); assertEquals(listOf(5, 2), m[1]!!.children)
    }

    @Test fun gapsAndBadOpsAskForResync() {
        val m = model()
        assertEquals(PatchResult.STALE, m.applyPatch(Patch(window_id = 9, base_rev = 0, rev = 1)))
        assertEquals(PatchResult.NEEDS_RESYNC, m.applyPatch(patch(5)))
        assertEquals(PatchResult.NEEDS_RESYNC, model().applyPatch(patch(1, Op(update = Node(id = 99, label = "?")))))
        assertEquals(PatchResult.NEEDS_RESYNC, model().applyPatch(patch(1, Op(move = Move(id = 3, parent = 4)))))   // into its own subtree
        assertEquals(PatchResult.NEEDS_RESYNC, model().applyPatch(patch(1, Op(text_edit = NodeTextEdit(id = 2, edit = TextEdit(offset = 9, delete_count = 1))))))
    }
}
