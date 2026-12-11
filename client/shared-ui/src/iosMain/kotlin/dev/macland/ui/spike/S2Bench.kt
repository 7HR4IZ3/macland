package dev.macland.ui.spike

import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableIntStateOf
import dev.macland.core.model.Value
import dev.macland.core.session.ViewNode
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.NodeFlag
import dev.macland.ui.panel.WindowPanel
import dev.macland.ui.surface.MetalPanel
import dev.macland.ui.surface.MetalPanelContext

// Spike S2 content: N panels, each the real faithful-mode WindowPanel showing a Notes-like window
// (~90 nodes: toolbar, sidebar, note list, editor). [change] makes one panel's content change the
// way a streamed patch would: selection and hover move, the note text grows, a progress bar moves.

class S2Bench(context: MetalPanelContext, val count: Int, widthPx: Int, heightPx: Int, density: Float) {
    private val ticks = List(count) { mutableIntStateOf(0) }

    val panels: List<MetalPanel> = List(count) { i ->
        MetalPanel(context, widthPx, heightPx, density) { BenchWindow(i, ticks[i].intValue) }
    }

    fun panel(index: Int): MetalPanel = panels[index]

    /** Simulates one incoming patch for panel [index]. */
    fun change(index: Int) { ticks[index].intValue++ }

    fun close() = panels.forEach { it.close() }
}

private val folders = listOf("All iCloud", "Notes", "Recipes", "Travel", "Work", "Ideas", "Journal", "Shared", "Archive", "Recently Deleted")
private val titles = listOf(
    "Groceries", "Flight to Lisbon", "Standup notes", "Book list", "Gift ideas", "Apartment checklist",
    "Q3 planning", "Bread starter", "Running log", "Podcast ideas", "Packing list", "Meeting with Sam",
)

@Composable
internal fun BenchWindow(index: Int, tick: Int) {
    val ids = IdGen()
    val selectedFolder = (tick / 30) % folders.size
    val selectedNote = (tick / 6) % titles.size
    val hoverRow = tick % titles.size
    val body = "Note ${index + 1}: " + "the quick brown fox jumps over the lazy dog ".repeat(1 + tick % 3) + "($tick)"

    val toolbar = node(ids, Kind.KIND_TOOLBAR, 0, 0, 860, 52, children = listOf("◀", "▶", "✎", "Aa", "☑", "⌗").mapIndexed { i, l ->
        node(ids, Kind.KIND_BUTTON, 220 + i * 46, 10, 36, 32, label = l)
    } + node(ids, Kind.KIND_TEXT_FIELD, 620, 10, 220, 32, placeholder = "Search"))

    val sidebar = node(ids, Kind.KIND_GROUP, 0, 52, 200, 568, children = folders.mapIndexed { i, f ->
        node(ids, Kind.KIND_ROW, 8, 8 + i * 34, 184, 30, flags = if (i == selectedFolder) NodeFlag.NODE_FLAG_SELECTED.value else 0,
            children = listOf(node(ids, Kind.KIND_TEXT, 12, 6, 160, 18, text = f)))
    })

    var hoverId = 0
    val list = node(ids, Kind.KIND_GROUP, 200, 52, 240, 568, children = titles.mapIndexed { i, t ->
        node(ids, Kind.KIND_ROW, 6, 6 + i * 46, 228, 42, flags = if (i == selectedNote) NodeFlag.NODE_FLAG_SELECTED.value else 0,
            children = listOf(
                node(ids, Kind.KIND_TEXT, 12, 4, 200, 18, text = t),
                node(ids, Kind.KIND_TEXT, 12, 22, 200, 14, text = "${(i * 7 + tick / 60) % 28 + 1}/12/2026  Today's notes"),
            )).also { if (i == hoverRow) hoverId = it.id }
    })

    val editorId: Int
    val editor = node(ids, Kind.KIND_GROUP, 450, 52, 410, 568, children = listOf(
        node(ids, Kind.KIND_TEXT, 16, 12, 380, 30, text = titles[selectedNote]),
        node(ids, Kind.KIND_TEXT_AREA, 16, 52, 380, 36, text = body).also { editorId = it.id },
        node(ids, Kind.KIND_TOGGLE, 16, 100, 200, 28, label = "Pinned", on = tick % 40 < 20),
        node(ids, Kind.KIND_TOGGLE, 16, 132, 200, 28, label = "Locked", on = false),
        node(ids, Kind.KIND_PROGRESS, 16, 176, 380, 16, num = Value.Num((tick % 100).toDouble(), 0.0, 100.0)),
        node(ids, Kind.KIND_IMAGE, 16, 208, 380, 200),
        node(ids, Kind.KIND_LINK, 16, 420, 380, 20, text = "https://example.com/notes/${index + 1}"),
    ))

    val root = node(ids, Kind.KIND_WINDOW, 0, 0, 860, 620, children = listOf(toolbar, sidebar, list, editor))
    WindowPanel(title = "Notes — panel ${index + 1}", root = root, scale = 1.1f, gazeId = hoverId, focusedId = editorId, lit = index == 0)
}

private class IdGen { var next = 1 }

private fun node(
    ids: IdGen, kind: Kind, x: Int, y: Int, w: Int, h: Int,
    label: String? = null, text: String? = null, placeholder: String? = null,
    on: Boolean? = null, num: Value.Num? = null, flags: Int = 0, children: List<ViewNode> = emptyList(),
) = ViewNode(
    id = ids.next++, kind = kind, flags = flags, actions = 0, label = label, text = text, on = on, num = num,
    placeholder = placeholder, x = x, y = y, w = w, h = h, children = children,
)
