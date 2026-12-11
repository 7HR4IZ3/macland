package dev.macland.core.model

import dev.macland.proto.v1.Font
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.Node
import dev.macland.proto.v1.NodeFlag
import dev.macland.proto.v1.Patch
import dev.macland.proto.v1.Run
import dev.macland.proto.v1.Snapshot
import dev.macland.proto.v1.Style

// Node tables per window: applying snapshots and patches (D7–D13), session font and style tables (D15).

sealed interface Value {
    data object None : Value
    data class Text(val text: String) : Value
    data class Num(val value: Double, val min: Double, val max: Double) : Value
    data class On(val on: Boolean) : Value
}

/** One node as the client knows it. Mutable; owned by the logic thread. */
class NodeState(val id: Int) {
    var kind: Kind = Kind.KIND_GROUP
    var flags = 0
    var actions = 0
    var label: String? = null
    var value: Value = Value.None
    var x = 0; var y = 0; var w = 0; var h = 0
    var style: Int? = null
    /** Rich-text runs from offset 0 (UTF-16 units); text past them takes [style]. Empty = all [style]. */
    var runs: List<Run> = emptyList()
    var fill: Int? = null
    var variant = 0
    var level = 0
    var placeholder: String? = null
    var help: String? = null
    var scrollX = 0; var scrollY = 0; var contentW = 0; var contentH = 0; var totalRows = 0
    var parent = 0
    val children = ArrayList<Int>()

    fun has(flag: NodeFlag) = flags and flag.value != 0

    /** Applies the fields present in [n] (absent = unchanged, as in Update ops). */
    fun merge(n: Node) {
        n.kind?.let { kind = it }
        n.flags?.let { flags = it }
        n.actions?.let { actions = it }
        n.label?.let { label = it }
        when {
            n.text != null -> value = Value.Text(n.text!!)
            n.num != null -> value = n.num!!.let { Value.Num(it.value_, it.min, it.max) }
            n.on != null -> value = Value.On(n.on!!)
            n.none != null -> value = Value.None
        }
        n.x?.let { x = it }; n.y?.let { y = it }; n.w?.let { w = it }; n.h?.let { h = it }
        n.style?.let { style = it }; n.fill?.let { fill = it }
        // A repeated field can't be "absent", so empty means unchanged and the host sends one run to clear.
        if (n.runs.isNotEmpty()) runs = if (n.runs.size == 1 && n.runs[0].style == (style ?: 0)) emptyList() else n.runs
        n.variant?.let { variant = it }; n.level?.let { level = it }
        n.placeholder?.let { placeholder = it }; n.help?.let { help = it }
        n.scroll_x?.let { scrollX = it }; n.scroll_y?.let { scrollY = it }
        n.content_w?.let { contentW = it }; n.content_h?.let { contentH = it }; n.total_rows?.let { totalRows = it }
    }
}

/** Fonts and styles live for the session and survive a resume (D15, D33). */
class StyleTables {
    val fonts = HashMap<Int, Font>()
    val styles = HashMap<Int, Style>()
    fun add(fonts: List<Font>, styles: List<Style>) {
        fonts.forEach { this.fonts[it.id] = it }
        styles.forEach { this.styles[it.id] = it }
    }
    fun clear() { fonts.clear(); styles.clear() }
}

enum class PatchResult { APPLIED, STALE, NEEDS_RESYNC }

class WindowModel(val windowId: Int) {
    /** Revision of the last applied snapshot or patch; -1 until the first snapshot. */
    var rev = -1
        private set
    var root = 0
        private set
    val nodes = HashMap<Int, NodeState>()

    operator fun get(id: Int): NodeState? = nodes[id]

    /** Replaces the whole table from a tree in pre-order with child counts (D7). */
    fun applySnapshot(s: Snapshot) {
        require(s.window_id == windowId)
        val fresh = HashMap<Int, NodeState>(s.nodes.size * 2)
        // Stack of (node, children still to read).
        val stack = ArrayList<Pair<NodeState, Int>>()
        var newRoot = 0
        for (n in s.nodes) {
            if (n.id == 0 || fresh.containsKey(n.id)) throw IllegalArgumentException("bad or duplicate node id ${n.id}")
            val st = NodeState(n.id).apply { merge(n); kind = n.kind ?: fallbackKind(n) }
            fresh[n.id] = st
            while (stack.isNotEmpty() && stack.last().second == 0) stack.removeAt(stack.lastIndex)
            if (stack.isEmpty()) {
                if (newRoot != 0) throw IllegalArgumentException("snapshot has more than one root")
                newRoot = n.id
            } else {
                val (parent, left) = stack.removeAt(stack.lastIndex)
                parent.children += n.id; st.parent = parent.id
                stack += parent to left - 1
            }
            val count = n.child_count ?: 0
            if (count > 0) stack += st to count
        }
        if (stack.any { it.second > 0 }) throw IllegalArgumentException("snapshot ended inside a subtree")
        nodes.clear(); nodes.putAll(fresh); root = newRoot; rev = s.rev
    }

    /**
     * Applies one tick's ops (D11). A patch for another base revision, or one that references unknown
     * nodes, asks for a fresh snapshot instead of guessing (D7, D30).
     */
    fun applyPatch(p: Patch): PatchResult {
        if (rev < 0) return PatchResult.NEEDS_RESYNC
        if (p.rev <= rev) return PatchResult.STALE
        if (p.base_rev != rev) return PatchResult.NEEDS_RESYNC
        for (op in p.ops) {
            val ok = when {
                op.insert != null -> insert(op.insert!!.node, op.insert!!.parent, op.insert!!.index)
                op.remove != null -> remove(op.remove!!)
                op.update != null -> nodes[op.update!!.id]?.let { it.merge(op.update!!); true } ?: false
                op.move != null -> move(op.move!!.id, op.move!!.parent, op.move!!.index)
                op.text_edit != null -> textEdit(op.text_edit!!.id, op.text_edit!!.edit?.offset ?: 0, op.text_edit!!.edit?.delete_count ?: 0, op.text_edit!!.edit?.insert ?: "")
                else -> true   // unknown op from a newer minor version: ignore (D96)
            }
            if (!ok) { rev = -1; return PatchResult.NEEDS_RESYNC }
        }
        rev = p.rev
        return PatchResult.APPLIED
    }

    private fun insert(n: Node?, parentId: Int, index: Int): Boolean {
        n ?: return false
        val parent = nodes[parentId] ?: return false
        if (n.id == 0 || nodes.containsKey(n.id)) return false
        val st = NodeState(n.id).apply { merge(n); kind = n.kind ?: fallbackKind(n); this.parent = parentId }
        nodes[n.id] = st
        parent.children.add(index.coerceIn(0, parent.children.size), n.id)
        return true
    }

    private fun remove(id: Int): Boolean {
        val n = nodes[id] ?: return false
        if (id == root) return false
        nodes[n.parent]?.children?.remove(id)
        val todo = arrayListOf(id)
        while (todo.isNotEmpty()) { nodes.remove(todo.removeAt(todo.lastIndex))?.let { todo += it.children } }
        return true
    }

    private fun move(id: Int, parentId: Int, index: Int): Boolean {
        val n = nodes[id] ?: return false
        val parent = nodes[parentId] ?: return false
        // A node can't move into its own subtree.
        var p: NodeState? = parent
        while (p != null) { if (p.id == id) return false; p = if (p.id == root) null else nodes[p.parent] }
        nodes[n.parent]?.children?.remove(id)
        parent.children.add(index.coerceIn(0, parent.children.size), id)
        n.parent = parentId
        return true
    }

    /** Offsets are UTF-16 code units, which is what Kotlin strings index by (D13). */
    private fun textEdit(id: Int, offset: Int, deleteCount: Int, insert: String): Boolean {
        val n = nodes[id] ?: return false
        val old = (n.value as? Value.Text)?.text ?: if (n.value == Value.None) "" else return false
        if (offset < 0 || deleteCount < 0 || offset + deleteCount > old.length) return false
        n.value = Value.Text(old.substring(0, offset) + insert + old.substring(offset + deleteCount))
        return true
    }

    /** Pre-order walk from the root. */
    fun walk(visit: (node: NodeState, depth: Int) -> Unit) {
        fun go(id: Int, d: Int) { val n = nodes[id] ?: return; visit(n, d); n.children.forEach { go(it, d + 1) } }
        if (root != 0) go(root, 0)
    }

    private fun fallbackKind(n: Node) = if ((n.child_count ?: 0) > 0) Kind.KIND_GROUP else Kind.KIND_OPAQUE   // D91
}
