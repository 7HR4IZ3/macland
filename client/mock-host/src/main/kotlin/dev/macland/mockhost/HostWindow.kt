package dev.macland.mockhost

import dev.macland.core.model.Value
import dev.macland.proto.v1.AckStatus
import dev.macland.proto.v1.Action
import dev.macland.proto.v1.ActionType
import dev.macland.proto.v1.Insert
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.Node
import dev.macland.proto.v1.NodeAction
import dev.macland.proto.v1.NodeFlag
import dev.macland.proto.v1.NodeTextEdit
import dev.macland.proto.v1.NumRange
import dev.macland.proto.v1.Op
import dev.macland.proto.v1.Patch
import dev.macland.proto.v1.Snapshot
import dev.macland.proto.v1.TextEdit
import dev.macland.proto.v1.WindowInfo

/** A node on the (mock) Mac. Frames are relative to the parent (D12). */
class HostNode(val id: Int, var kind: Kind) {
    var flags = 0
    var actions = 0
    var label: String? = null
    var value: Value = Value.None
    var x = 0; var y = 0; var w = 0; var h = 0
    var placeholder: String? = null
    var variant = 0
    var parent: HostNode? = null
    val children = ArrayList<HostNode>()

    fun has(f: NodeFlag) = flags and f.value != 0
    fun set(f: NodeFlag, on: Boolean) { flags = if (on) flags or f.value else flags and f.value.inv() }

    fun toProto(withChildCount: Boolean = true) = Node(
        id = id, kind = kind,
        flags = flags.takeIf { it != 0 }, actions = actions.takeIf { it != 0 }, label = label,
        text = (value as? Value.Text)?.text, num = (value as? Value.Num)?.let { NumRange(it.value, it.min, it.max) }, on = (value as? Value.On)?.on,
        x = x, y = y, w = w, h = h, placeholder = placeholder, variant = variant.takeIf { it != 0 },
        child_count = if (withChildCount && children.isNotEmpty()) children.size else null,
    )
}

/**
 * One window on the mock Mac: its tree, its revision, and the ops waiting for the next tick (D11).
 * Actions change the tree the way the real app would, so the client sees real patches (D32).
 */
class HostWindow(var info: WindowInfo, val root: HostNode) {
    var rev = 1
        private set
    private val byId = HashMap<Int, HostNode>()
    private val pending = ArrayList<Op>()
    private val acked = ArrayList<Int>()
    private var nextId: Int

    init { index(root); nextId = (byId.keys.maxOrNull() ?: 0) + 1 }
    private fun index(n: HostNode) { byId[n.id] = n; n.children.forEach { it.parent = n; index(it) } }

    operator fun get(id: Int) = byId[id]

    fun snapshot(): Snapshot {
        val out = ArrayList<Node>()
        fun walk(n: HostNode) { out += n.toProto(); n.children.forEach(::walk) }
        walk(root)
        return Snapshot(window_id = info.window_id, rev = rev, nodes = out)
    }

    /** The ops since the last tick as one patch, or null if nothing changed. */
    fun takePatch(): Patch? {
        if (pending.isEmpty() && acked.isEmpty()) return null
        val p = Patch(window_id = info.window_id, base_rev = rev, rev = rev + 1, ops = pending.toList(), acked_seqs = acked.toList())
        rev++; pending.clear(); acked.clear()
        return p
    }

    fun setText(n: HostNode, text: String) { n.value = Value.Text(text); pending += Op(update = Node(id = n.id, text = text)) }

    fun handle(a: Action): AckStatus {
        val n = byId[a.node] ?: return AckStatus.ACK_STATUS_TARGET_GONE      // never guess (D71)
        if (n.has(NodeFlag.NODE_FLAG_DISABLED)) return AckStatus.ACK_STATUS_UNSUPPORTED
        val ok = when (a.type) {
            ActionType.ACTION_TYPE_PRESS -> press(n)
            ActionType.ACTION_TYPE_SELECT -> select(n)
            ActionType.ACTION_TYPE_FOCUS -> focus(n)
            ActionType.ACTION_TYPE_SET_VALUE -> when {
                a.text != null && n.kind in TEXT_KINDS -> { replaceText(n, a.text!!); true }
                a.on != null && n.kind == Kind.KIND_TOGGLE -> { setOn(n, a.on!!); true }
                a.number != null && n.value is Value.Num -> { setNum(n, a.number!!); true }
                else -> false
            }
            ActionType.ACTION_TYPE_TYPE_TEXT -> if (a.text != null && n.kind in TEXT_KINDS) {
                val old = (n.value as? Value.Text)?.text ?: ""
                n.value = Value.Text(old + a.text!!)
                pending += Op(text_edit = NodeTextEdit(id = n.id, edit = TextEdit(offset = old.length, delete_count = 0, insert = a.text!!)))
                true
            } else false
            ActionType.ACTION_TYPE_INCREMENT, ActionType.ACTION_TYPE_DECREMENT -> (n.value as? Value.Num)?.let {
                val step = (it.max - it.min) / 10
                setNum(n, it.value + if (a.type == ActionType.ACTION_TYPE_INCREMENT) step else -step); true
            } ?: false
            ActionType.ACTION_TYPE_CONFIRM -> n.kind in TEXT_KINDS
            else -> false
        }
        if (!ok) return AckStatus.ACK_STATUS_UNSUPPORTED
        acked += a.seq
        return AckStatus.ACK_STATUS_OK
    }

    private fun press(n: HostNode): Boolean = when (n.kind) {
        Kind.KIND_TOGGLE -> { setOn(n, !((n.value as? Value.On)?.on ?: false)); true }
        Kind.KIND_RADIO, Kind.KIND_ROW, Kind.KIND_TAB -> select(n)
        Kind.KIND_DISCLOSURE -> { n.set(NodeFlag.NODE_FLAG_EXPANDED, !n.has(NodeFlag.NODE_FLAG_EXPANDED)); update(n); true }
        Kind.KIND_BUTTON -> { if (n.label == "New Item") addItem(); true }   // scripted: the sample's "New Item" adds a row
        else -> n.actions and NodeAction.NODE_ACTION_PRESS.value != 0
    }

    private fun select(n: HostNode): Boolean {
        val siblings = n.parent?.children ?: return false
        for (s in siblings) if (s !== n && s.has(NodeFlag.NODE_FLAG_SELECTED)) { s.set(NodeFlag.NODE_FLAG_SELECTED, false); update(s) }
        if (!n.has(NodeFlag.NODE_FLAG_SELECTED)) { n.set(NodeFlag.NODE_FLAG_SELECTED, true); update(n) }
        return true
    }

    private fun focus(n: HostNode): Boolean {
        byId.values.filter { it !== n && it.has(NodeFlag.NODE_FLAG_FOCUSED) }.forEach { it.set(NodeFlag.NODE_FLAG_FOCUSED, false); update(it) }
        n.set(NodeFlag.NODE_FLAG_FOCUSED, true); update(n); return true
    }

    private fun setOn(n: HostNode, on: Boolean) { n.value = Value.On(on); n.set(NodeFlag.NODE_FLAG_CHECKED, on); pending += Op(update = Node(id = n.id, on = on, flags = n.flags)) }
    private fun setNum(n: HostNode, v: Double) {
        val r = n.value as Value.Num; val c = v.coerceIn(r.min, r.max)
        n.value = r.copy(value = c); pending += Op(update = Node(id = n.id, num = NumRange(c, r.min, r.max)))
    }
    private fun replaceText(n: HostNode, text: String) {
        val old = (n.value as? Value.Text)?.text ?: ""
        n.value = Value.Text(text)
        pending += Op(text_edit = NodeTextEdit(id = n.id, edit = TextEdit(offset = 0, delete_count = old.length, insert = text)))
    }
    private fun update(n: HostNode) { pending += Op(update = Node(id = n.id, flags = n.flags)) }

    /** Adds a checklist row to the first list, the way Notes would after "New Item". */
    private fun addItem() {
        val list = byId.values.firstOrNull { it.kind == Kind.KIND_LIST } ?: return
        val last = list.children.lastOrNull()
        val item = HostNode(nextId++, Kind.KIND_TOGGLE).apply {
            label = "New item ${list.children.size + 1}"; value = Value.On(false); actions = NodeAction.NODE_ACTION_PRESS.value
            x = last?.x ?: 0; y = (last?.y ?: 0) + (last?.h ?: 28) + 6; w = last?.w ?: list.w; h = last?.h ?: 28; parent = list
        }
        list.children += item; byId[item.id] = item
        list.h = item.y + item.h; pending += Op(update = Node(id = list.id, h = list.h))
        pending += Op(insert = Insert(node = item.toProto(withChildCount = false), parent = list.id, index = list.children.size - 1))
    }

    companion object {
        val TEXT_KINDS = setOf(Kind.KIND_TEXT_FIELD, Kind.KIND_TEXT_AREA, Kind.KIND_COMBO_BOX)
    }
}
