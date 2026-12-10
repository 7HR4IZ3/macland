package dev.macland.core.session

import dev.macland.core.model.NodeState
import dev.macland.core.model.Value
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.NodeAction
import dev.macland.proto.v1.NodeFlag

/**
 * An immutable copy of a window's tree as the user should see it (model + predictions), safe to hand to
 * a renderer on another thread. Frames are relative to the parent, in Mac points (D12).
 */
data class ViewNode(
    val id: Int,
    val kind: Kind,
    val flags: Int,
    val actions: Int,
    val label: String?,
    val text: String?,
    val on: Boolean?,
    val num: Value.Num?,
    val placeholder: String?,
    val x: Int, val y: Int, val w: Int, val h: Int,
    val children: List<ViewNode>,
) {
    fun has(f: NodeFlag) = flags and f.value != 0

    /** Things a dwell can act on. */
    val interactive: Boolean get() = !has(NodeFlag.NODE_FLAG_DISABLED) && (kind in INTERACTIVE_KINDS || actions and PRESSABLE != 0)

    /** The deepest interactive node under a point in this node's coordinates, or null. */
    fun hitTest(px: Float, py: Float): ViewNode? {
        if (px < x || py < y || px > x + w || py > y + h) return null
        for (c in children.asReversed()) c.hitTest(px - x, py - y)?.let { return it }
        return if (interactive) this else null
    }

    companion object {
        val INTERACTIVE_KINDS = setOf(Kind.KIND_BUTTON, Kind.KIND_TOGGLE, Kind.KIND_RADIO, Kind.KIND_POPUP, Kind.KIND_COMBO_BOX,
            Kind.KIND_SLIDER, Kind.KIND_STEPPER, Kind.KIND_DISCLOSURE, Kind.KIND_TEXT_FIELD, Kind.KIND_TEXT_AREA, Kind.KIND_SECURE_FIELD,
            Kind.KIND_ROW, Kind.KIND_TAB, Kind.KIND_LINK, Kind.KIND_MENU_ITEM)
        private val PRESSABLE = NodeAction.NODE_ACTION_PRESS.value or NodeAction.NODE_ACTION_OPEN.value
    }
}

/** Builds the view of one window, or null until its first snapshot arrives. */
fun ClientSession.view(windowId: Int): ViewNode? {
    val model = models[windowId]?.takeIf { it.rev >= 0 } ?: return null
    fun build(n: NodeState): ViewNode = ViewNode(
        id = n.id, kind = n.kind, flags = n.flags, actions = n.actions, label = n.label,
        text = displayedText(windowId, n), on = displayedOn(windowId, n), num = n.value as? Value.Num,
        placeholder = n.placeholder, x = n.x, y = n.y, w = n.w, h = n.h,
        children = n.children.mapNotNull { model[it]?.let(::build) },
    )
    return model[model.root]?.let(::build)
}
