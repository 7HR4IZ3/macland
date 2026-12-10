package dev.macland.mockhost

import dev.macland.core.model.Value
import dev.macland.proto.v1.ButtonVariant
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.ModalVariant
import dev.macland.proto.v1.NodeAction
import dev.macland.proto.v1.NodeFlag
import dev.macland.proto.v1.Rect
import dev.macland.proto.v1.TextVariant
import dev.macland.proto.v1.WindowInfo
import java.io.File

/**
 * Loads ax-explorer dumps (tools/ax-explorer, spike S1) into mock windows, applying the AX role → kind
 * mapping from docs/semantic-streaming.md. Node IDs are assigned in pre-order, so they're stable per file.
 */
object AxDump {
    fun load(file: File, firstWindowId: Int): List<HostWindow> {
        @Suppress("UNCHECKED_CAST")
        val dump = Json.parse(file.readText()) as Map<String, Any?>
        val app = dump["app"] as? String ?: file.nameWithoutExtension
        val bundle = dump["bundleId"] as? String ?: ""
        val windows = dump["windows"] as? List<*> ?: emptyList<Any>()
        return windows.mapIndexedNotNull { i, w ->
            @Suppress("UNCHECKED_CAST")
            val wm = w as? Map<String, Any?> ?: return@mapIndexedNotNull null
            @Suppress("UNCHECKED_CAST")
            val tree = wm["tree"] as? Map<String, Any?> ?: return@mapIndexedNotNull null
            val frame = frameOf(wm["frame"]) ?: frameOf(tree["frame"]) ?: doubleArrayOf(0.0, 0.0, 800.0, 600.0)
            var id = 1
            fun build(m: Map<String, Any?>, px: Double, py: Double): HostNode {
                val f = frameOf(m["frame"]) ?: doubleArrayOf(px, py, 0.0, 0.0)
                val n = node(id++, m, f, px, py)
                @Suppress("UNCHECKED_CAST")
                (m["children"] as? List<Map<String, Any?>>)?.forEach { c -> n.children += build(c, f[0], f[1]).also { it.parent = n } }
                return n
            }
            val root = build(tree, frame[0], frame[1])
            val title = wm["title"] as? String ?: tree["title"] as? String ?: app
            HostWindow(WindowInfo(
                window_id = firstWindowId + i, bundle_id = bundle, app_name = app, title = title,
                bounds = Rect(frame[0].toInt(), frame[1].toInt(), frame[2].toInt(), frame[3].toInt()),
            ), root)
        }
    }

    private fun frameOf(v: Any?): DoubleArray? = (v as? List<*>)?.mapNotNull { (it as? Number)?.toDouble() }?.takeIf { it.size == 4 }?.toDoubleArray()

    private fun node(id: Int, m: Map<String, Any?>, f: DoubleArray, px: Double, py: Double): HostNode {
        val role = m["role"] as? String ?: ""
        val subrole = m["subrole"] as? String
        val hasChildren = ((m["childCount"] as? Number)?.toInt() ?: 0) > 0
        val (kind, variant) = kindOf(role, subrole, hasChildren, m["needsPixels"] == true)
        val n = HostNode(id, kind)
        n.variant = variant
        n.x = (f[0] - px).toInt(); n.y = (f[1] - py).toInt(); n.w = f[2].toInt(); n.h = f[3].toInt()
        val title = m["title"] as? String
        val desc = m["label"] as? String
        val raw = m["value"] as? String
        n.label = title ?: desc
        n.placeholder = m["placeholder"] as? String
        if (m["disabled"] == true) n.set(NodeFlag.NODE_FLAG_DISABLED, true)
        if (m["focused"] == true) n.set(NodeFlag.NODE_FLAG_FOCUSED, true)
        if (m["selected"] == true) n.set(NodeFlag.NODE_FLAG_SELECTED, true)
        if (m["needsPixels"] == true) n.set(NodeFlag.NODE_FLAG_NEEDS_PIXELS, true)
        n.value = when (kind) {
            Kind.KIND_TOGGLE, Kind.KIND_RADIO -> Value.On(raw == "1").also { if (it.on) n.set(NodeFlag.NODE_FLAG_CHECKED, true) }
            Kind.KIND_SLIDER, Kind.KIND_STEPPER, Kind.KIND_PROGRESS -> raw?.toDoubleOrNull()?.let { Value.Num(it, 0.0, if (it > 1) 100.0 else 1.0) } ?: Value.None
            Kind.KIND_TEXT, Kind.KIND_TEXT_FIELD, Kind.KIND_TEXT_AREA, Kind.KIND_COMBO_BOX, Kind.KIND_LINK -> raw?.let { Value.Text(it) } ?: Value.None
            Kind.KIND_SECURE_FIELD -> Value.None                                  // value is never sent
            else -> Value.None
        }
        if (kind == Kind.KIND_TEXT && n.label == null && raw != null) n.value = Value.Text(raw)
        @Suppress("UNCHECKED_CAST")
        val axActions = (m["actions"] as? List<String>).orEmpty()
        var bits = 0
        for (a in axActions) bits = bits or when (a) {
            "AXPress" -> NodeAction.NODE_ACTION_PRESS.value; "AXIncrement" -> NodeAction.NODE_ACTION_INCREMENT.value
            "AXDecrement" -> NodeAction.NODE_ACTION_DECREMENT.value; "AXShowMenu" -> NodeAction.NODE_ACTION_SHOW_MENU.value
            "AXConfirm" -> NodeAction.NODE_ACTION_CONFIRM.value; "AXCancel" -> NodeAction.NODE_ACTION_CANCEL.value
            "AXRaise" -> NodeAction.NODE_ACTION_RAISE.value; "AXPick" -> NodeAction.NODE_ACTION_PICK.value
            "AXScrollToVisible" -> NodeAction.NODE_ACTION_SCROLL_TO_VISIBLE.value; else -> 0
        }
        if (kind in HostWindow.TEXT_KINDS) { bits = bits or NodeAction.NODE_ACTION_SET_VALUE.value or NodeAction.NODE_ACTION_FOCUS.value; n.set(NodeFlag.NODE_FLAG_EDITABLE, true) }
        if (kind == Kind.KIND_ROW || kind == Kind.KIND_TAB) bits = bits or NodeAction.NODE_ACTION_SELECT.value
        if (kind == Kind.KIND_TOGGLE) bits = bits or NodeAction.NODE_ACTION_PRESS.value
        n.actions = bits
        return n
    }

    /** AX role (subrole) → kind and variant (docs/semantic-streaming.md). */
    fun kindOf(role: String, subrole: String?, hasChildren: Boolean, needsPixels: Boolean): Pair<Kind, Int> = when (role) {
        "AXWindow" -> if (subrole == "AXDialog" || subrole == "AXSystemDialog") Kind.KIND_MODAL to ModalVariant.MODAL_VARIANT_DIALOG.value else Kind.KIND_WINDOW to 0
        "AXSheet" -> Kind.KIND_MODAL to ModalVariant.MODAL_VARIANT_SHEET.value
        "AXPopover" -> Kind.KIND_MODAL to ModalVariant.MODAL_VARIANT_POPOVER.value
        "AXToolbar" -> Kind.KIND_TOOLBAR to 0
        "AXButton" -> Kind.KIND_BUTTON to when (subrole) {
            "AXCloseButton" -> ButtonVariant.BUTTON_VARIANT_CLOSE.value; "AXMinimizeButton" -> ButtonVariant.BUTTON_VARIANT_MINIMIZE.value
            "AXZoomButton", "AXFullScreenButton" -> ButtonVariant.BUTTON_VARIANT_ZOOM.value; "AXHelpButton" -> ButtonVariant.BUTTON_VARIANT_HELP.value
            else -> 0
        }
        "AXCheckBox" -> Kind.KIND_TOGGLE to 0
        "AXRadioButton" -> (if (subrole == "AXTabButton") Kind.KIND_TAB else Kind.KIND_RADIO) to 0
        "AXPopUpButton", "AXMenuButton" -> Kind.KIND_POPUP to 0
        "AXComboBox" -> Kind.KIND_COMBO_BOX to 0
        "AXTextField" -> (if (subrole == "AXSecureTextField") Kind.KIND_SECURE_FIELD else Kind.KIND_TEXT_FIELD) to 0
        "AXSecureTextField" -> Kind.KIND_SECURE_FIELD to 0
        "AXTextArea" -> Kind.KIND_TEXT_AREA to 0
        "AXStaticText" -> Kind.KIND_TEXT to TextVariant.TEXT_VARIANT_UNSPECIFIED.value
        "AXHeading" -> Kind.KIND_TEXT to TextVariant.TEXT_VARIANT_HEADING.value
        "AXLink" -> Kind.KIND_LINK to 0
        "AXImage" -> (if (needsPixels) Kind.KIND_OPAQUE else Kind.KIND_IMAGE) to 0
        "AXList" -> Kind.KIND_LIST to 0
        "AXTable" -> Kind.KIND_TABLE to 0
        "AXOutline" -> Kind.KIND_OUTLINE to 0
        "AXRow" -> Kind.KIND_ROW to 0
        "AXCell" -> Kind.KIND_CELL to 0
        "AXColumn" -> Kind.KIND_GROUP to 0
        "AXTabGroup" -> Kind.KIND_TABS to 0
        "AXSlider" -> Kind.KIND_SLIDER to 0
        "AXIncrementor" -> Kind.KIND_STEPPER to 0
        "AXProgressIndicator", "AXBusyIndicator" -> Kind.KIND_PROGRESS to 0
        "AXScrollArea" -> Kind.KIND_SCROLL to 0
        "AXSplitGroup" -> Kind.KIND_SPLIT to 0
        "AXGroup", "AXLayoutArea", "AXLayoutItem", "AXSplitter", "AXScrollBar", "AXValueIndicator" -> Kind.KIND_GROUP to 0
        "AXWebArea" -> Kind.KIND_WEB_AREA to 0
        "AXMenuBar" -> Kind.KIND_MENU_BAR to 0
        "AXMenu" -> Kind.KIND_MENU to 0
        "AXMenuItem", "AXMenuBarItem" -> Kind.KIND_MENU_ITEM to 0
        "AXDisclosureTriangle" -> Kind.KIND_DISCLOSURE to 0
        else -> (if (hasChildren) Kind.KIND_GROUP else Kind.KIND_OPAQUE) to 0
    }
}
