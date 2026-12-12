package dev.macland.sim

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.utf16CodePoint
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import dev.macland.core.session.PairingLink
import dev.macland.ui.panel.PixelWindowPanel
import androidx.compose.ui.Alignment
import androidx.compose.ui.text.font.FontWeight
import kotlin.system.exitProcess
import androidx.compose.ui.window.rememberWindowState
import dev.macland.core.input.DwellEvent
import dev.macland.core.input.DwellMachine
import dev.macland.core.session.ViewNode
import dev.macland.proto.v1.ActionType
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.Delta
import dev.macland.proto.v1.PointerArg
import dev.macland.proto.v1.PointerPhase
import dev.macland.proto.v1.ScrollArg
import androidx.compose.ui.input.pointer.isSecondaryPressed
import dev.macland.ui.panel.Glass
import dev.macland.ui.panel.Reticle
import dev.macland.ui.panel.TitleRow
import dev.macland.ui.panel.WindowPanel
import java.io.File
import kotlin.math.min
import kotlin.math.sin

/**
 * MACLand desktop simulator (D82): connects to a host (the mock host by default), shows each streamed
 * window as a glass panel, and uses the mouse as the head: hovering is gaze, resting fills the dwell ring
 * and acts (shared DwellMachine), clicking acts at once like a clicker (D63), typing goes to the focused field.
 *
 * Usage: desktop-sim [--pair LINK | --mock] [--host 127.0.0.1] [--port 7420] [--screenshot out.png [--dwell-at x,y]]
 * `--pair` pairs with the Mac in the link (`macland-host serve --pair` prints it); later runs connect to that Mac
 * over pinned TLS. `--mock` (or no paired Mac) connects over plain TCP to the mock host.
 * Windows stream their real pixels (D138) unless `--rebuild` asks for the native rebuild from the AX tree.
 * `--compare REAL.png [--screenshot diff.png]` checks pixel mode against a capture of the real window.
 * `--drop-at ms[:offline ms]` drops the connection once at that time, to check that the reconnect resumes the session (D33).
 * `--dwell-at` rests the simulated gaze at a point for 1.2 s before the screenshot (end-to-end dwell check).
 */
fun main(args: Array<String>) {
    var host: String? = null; var port = 7420; var shot: String? = null; var dwellAt: Offset? = null
    var pair: String? = null; var mock = false; var dropAt: Long? = null; var dropFor = 0L; var dumpTree = false; var rebuild = false; var compare: String? = null; var onlyWindow: Int? = null; var budget: dev.macland.proto.v1.PanelBudget? = null
    var i = 0
    while (i < args.size) { when (args[i]) { "--pair" -> pair = args[++i]; "--mock" -> mock = true; "--drop-at" -> args[++i].split(":").let { dropAt = it[0].toLong(); dropFor = it.getOrNull(1)?.toLong() ?: 0 }; "--host" -> host = args[++i]; "--port" -> port = args[++i].toInt(); "--screenshot" -> shot = args[++i]; "--dump-tree" -> dumpTree = true; "--rebuild" -> rebuild = true; "--compare" -> compare = args[++i]; "--window" -> onlyWindow = args[++i].toInt(); "--budget" -> args[++i].split("x").let { budget = dev.macland.proto.v1.PanelBudget(width_pt = it[0].toInt(), height_pt = it.getOrNull(1)?.toInt() ?: 0) }; "--dwell-at" -> dwellAt = args[++i].split(",").let { Offset(it[0].toFloat(), it[1].toFloat()) } }; i++ }
    var latest by mutableStateOf(SimState())
    val creds = if (mock) null else Credentials()
    if (pair != null) {
        val link = PairingLink.parse(pair) ?: run { System.err.println("not a MACLand pairing link"); exitProcess(2) }
        creds!!.startPairing(link, host)
    }
    val conn = Connection(host ?: "127.0.0.1", port, creds?.takeIf { it.target != null }, pixels = !rebuild, budget = budget, onlyWindow = onlyWindow) { latest = it }
    conn.dropAtMs = dropAt; conn.dropForMs = dropFor
    conn.start()
    if (compare != null) { comparePixels(conn, { latest }, File(compare), File(shot ?: "compare-diff.png"), onlyWindow); return }
    if (shot != null) {
        dropAt?.let { Thread.sleep(it + dropFor + 3000) }   // `--drop-at ms`: drop once, then screenshot after the reconnect
        screenshot(conn, { latest }, File(shot), dwellAt)
        // `--dump-tree`: kinds and frames of what was drawn (no labels or text: they can be personal).
        if (dumpTree) latest.windows.forEach { (_, root) ->
            fun walk(n: dev.macland.core.session.ViewNode, d: Int) {
                println("  ".repeat(d) + "${n.kind.name.removePrefix("KIND_")} #${n.id} ${n.x},${n.y} ${n.w}x${n.h}" + (if (n.text != null || n.label != null) " [text]" else "") + " (${n.children.size})")
                if (d < 12) n.children.take(6).forEach { walk(it, d + 1) }
            }
            walk(root, 0)
        }
        return
    }
    application {
        Window(onCloseRequest = { conn.stop(); exitApplication() }, title = "MACLand Simulator", state = rememberWindowState(width = 1440.dp, height = 860.dp),
            onKeyEvent = { e -> handleKey(e.type, e.key, e.utf16CodePoint, latest, conn) }) {
            SimApp(latest, conn)
        }
    }
}

/** Gaze and focus shared between the UI and key handling. */
private object Ui {
    var focused: Pair<Int, Int>? = null
    /** The last press on a control (window, node, ms): a second one soon after opens it (double click). */
    var lastPress: Triple<Int, Int, Long>? = null
    /** Wheel movement not sent yet, per window: (node, dx, dy) in points. */
    val scroll = mutableMapOf<Int, Triple<Int, Float, Float>>()
}

/** Keys with no character, as the host's `Synth.keys` takes them (AppKit's arrow characters U+F700–F703). */
private val windowKeys = mapOf(Key.Enter to "\n", Key.Backspace to "\u0008", Key.Tab to "\t", Key.Escape to "\u001b", Key.Delete to "\u007f",
    Key.DirectionUp to "\uF700", Key.DirectionDown to "\uF701", Key.DirectionLeft to "\uF702", Key.DirectionRight to "\uF703")

private fun handleKey(type: KeyEventType, key: Key, cp: Int, s: SimState, conn: Connection): Boolean {
    val (wid, nid) = Ui.focused ?: return false
    if (type != KeyEventType.KeyDown) return false
    // Focus on the window itself (after a pointer click, pixel mode): keystrokes go to whatever has focus on the Mac.
    if (s.windows.getOrNull(s.windowIds.indexOf(wid))?.second?.id == nid) {
        val text = windowKeys[key] ?: if (cp >= 32) String(Character.toChars(cp)) else return false
        conn.act(wid, nid, ActionType.ACTION_TYPE_TYPE_TEXT, text = text)
        return true
    }
    when (key) {
        Key.Escape -> { Ui.focused = null; return true }
        Key.Enter -> { conn.act(wid, nid, ActionType.ACTION_TYPE_CONFIRM); Ui.focused = null; return true }
        Key.Backspace -> {
            val idx = s.windowIds.indexOf(wid); val node = s.windows.getOrNull(idx)?.second?.let { find(it, nid) } ?: return true
            node.text?.takeIf { it.isNotEmpty() }?.let { conn.act(wid, nid, ActionType.ACTION_TYPE_SET_VALUE, text = it.dropLast(1)) }
            return true
        }
        else -> if (cp >= 32) { conn.act(wid, nid, ActionType.ACTION_TYPE_TYPE_TEXT, text = String(Character.toChars(cp))); return true }
    }
    return false
}

private fun find(n: ViewNode, id: Int): ViewNode? = if (n.id == id) n else n.children.firstNotNullOfOrNull { find(it, id) }

/** What dwelling or clicking on a node does (D58–D61). */
private fun actOn(conn: Connection, windowId: Int, n: ViewNode, localX: Float) {
    when (n.kind) {
        Kind.KIND_TEXT_FIELD, Kind.KIND_TEXT_AREA, Kind.KIND_COMBO_BOX, Kind.KIND_SECURE_FIELD -> { Ui.focused = windowId to n.id; conn.act(windowId, n.id, ActionType.ACTION_TYPE_FOCUS) }
        Kind.KIND_ROW, Kind.KIND_TAB -> conn.act(windowId, n.id, ActionType.ACTION_TYPE_SELECT)
        Kind.KIND_SLIDER, Kind.KIND_STEPPER -> conn.act(windowId, n.id, if (localX < n.w / 2f) ActionType.ACTION_TYPE_DECREMENT else ActionType.ACTION_TYPE_INCREMENT)
        Kind.KIND_POPUP -> conn.act(windowId, n.id, ActionType.ACTION_TYPE_SHOW_MENU)
        else -> conn.act(windowId, n.id, ActionType.ACTION_TYPE_PRESS)
    }
}

private class Gaze(val windowId: Int, val node: ViewNode, val localX: Float)

@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun SimApp(s: SimState, conn: Connection?) {
    val dwell = remember { DwellMachine<Pair<Int, Int>>() }
    var gaze by remember { mutableStateOf<Gaze?>(null) }
    var pointer by remember { mutableStateOf<Pair<Int, Offset>?>(null) }
    var progress by remember { mutableFloatStateOf(0f) }
    var now by remember { mutableStateOf(0L) }
    LaunchedEffect(Unit) {
        var last = 0L
        var lastScroll = 0L
        while (true) withFrameMillis { t ->
            val dt = if (last == 0L) 16 else t - last; last = t; now = System.currentTimeMillis()
            val g = gaze
            val ev = dwell.update(g?.let { it.windowId to it.node.id }, dt)
            progress = dwell.progress
            if (ev is DwellEvent.Fire<*> && g != null && conn != null) actOn(conn, g.windowId, g.node, g.localX)
            // Wheel movement goes out ~15 times a second (the host allows 20 actions/s per app, D77).
            if (conn != null && t - lastScroll >= 66 && Ui.scroll.isNotEmpty()) {
                lastScroll = t
                Ui.scroll.forEach { (wid, v) -> conn.act(wid, v.first, ActionType.ACTION_TYPE_SCROLL, scroll = ScrollArg(points = Delta(v.second, v.third))) }
                Ui.scroll.clear()
            }
        }
    }
    Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color(0xFF060B1C), Color(0xFF16244D), Color(0xFF0A1230))))) {
        Column(Modifier.padding(28.dp)) {
            Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                Box(Modifier.padding(end = 10.dp).clip(CircleShape).background(if (s.connected) Color(0xFF5EE08A) else Color(0xFFF4C77A)).padding(5.dp))
                BasicText(listOfNotNull(s.hostName, s.status).joinToString(" · "), style = TextStyle(color = Color.White, fontSize = 15.sp))
            }
            BasicText("Hover = gaze · rest to select · click = clicker · type into the focused field", style = TextStyle(color = Glass.Dim, fontSize = 12.sp), modifier = Modifier.padding(top = 4.dp, bottom = 22.dp))
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                s.windows.forEachIndexed { idx, (title, root) ->
                    val wid = s.windowIds[idx]
                    val scale = min(1f, 640f / (s.pixels[wid]?.pointsW ?: root.w.toFloat()).coerceAtLeast(1f))
                    val shake = s.rollbackAt[wid]?.let { now - it }?.takeIf { it in 0..400 }?.let { sin(it / 25.0).toFloat() * 6f * (1 - it / 400f) } ?: 0f
                    val px = s.pixels[wid]
                    val panelModifier = Modifier.offset(x = shake.dp)
                            .onPointerEvent(PointerEventType.Move) { e ->
                                val p = e.changes.first().position; val pt = Offset(p.x / density, p.y / density - TitleRow.value)   // below the title row
                                pointer = wid to pt
                                val hit = root.children.firstNotNullOfOrNull { c -> c.hitTest(pt.x / scale, pt.y / scale) }
                                gaze = hit?.let { Gaze(wid, it, pt.x / scale - absX(root, it.id)) }
                            }
                            .onPointerEvent(PointerEventType.Exit) { gaze = null; pointer = null }
                            .onPointerEvent(PointerEventType.Press) { e ->
                                val c = conn ?: return@onPointerEvent
                                val pt = pointer?.takeIf { it.first == wid }?.second ?: return@onPointerEvent
                                val g = gaze
                                val right = e.buttons.isSecondaryPressed
                                dwell.reset(markFired = true)
                                when {
                                    // Pixel mode (D138): where the tree has no control, or for a right click, click
                                    // at that point; keystrokes then go to whatever the click focused.
                                    px != null && (g == null || right) -> {
                                        val phase = if (right) PointerPhase.POINTER_PHASE_RIGHT_CLICK else PointerPhase.POINTER_PHASE_CLICK
                                        c.act(wid, root.id, ActionType.ACTION_TYPE_POINTER, pointer = PointerArg(pt.x / scale, pt.y / scale, phase))
                                        Ui.focused = wid to root.id
                                    }
                                    g == null -> {}
                                    right -> c.act(g.windowId, g.node.id, ActionType.ACTION_TYPE_SHOW_MENU)
                                    else -> {
                                        val now = System.currentTimeMillis()
                                        val again = Ui.lastPress?.let { it.first == g.windowId && it.second == g.node.id && now - it.third < 450 } == true
                                        Ui.lastPress = Triple(g.windowId, g.node.id, now)
                                        if (again) c.act(g.windowId, g.node.id, ActionType.ACTION_TYPE_OPEN) else actOn(c, g.windowId, g.node, g.localX)
                                    }
                                }
                            }
                            .onPointerEvent(PointerEventType.Scroll) { e ->
                                val pt = pointer?.takeIf { it.first == wid }?.second ?: return@onPointerEvent
                                val d = e.changes.first().scrollDelta
                                val target = root.children.firstNotNullOfOrNull { it.scrollAt(pt.x / scale, pt.y / scale) } ?: root
                                val prev = Ui.scroll[wid]?.takeIf { it.first == target.id }
                                Ui.scroll[wid] = Triple(target.id, (prev?.second ?: 0f) + d.x * 30f, (prev?.third ?: 0f) + d.y * 30f)
                            }
                    val overlay: @Composable () -> Unit = {
                            // D21/D123: the app isn't answering; its last picture stays, dimmed, with a short note.
                            if (wid in s.notResponding) Box(Modifier.fillMaxSize().background(Color(0x8C000000)), contentAlignment = Alignment.Center) {
                                BasicText("Not responding", style = TextStyle(color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.Medium))
                            }
                            pointer?.takeIf { it.first == wid }?.let { (_, pt) -> Reticle(progress, Modifier.offset((pt.x - 14).dp, (pt.y - 14).dp)) }
                    }
                    val gazeId = gaze?.takeIf { it.windowId == wid }?.node?.id
                    if (px != null) PixelWindowPanel(title, root, px.image, px.pointsW, px.pointsH, px.cornerRadius, scale, gazeId, lit = gaze?.windowId == wid, modifier = panelModifier, overlay = overlay)
                    else WindowPanel(title, root, scale, gazeId = gazeId, focusedId = Ui.focused?.takeIf { it.first == wid }?.second,
                        lit = gaze?.windowId == wid, modifier = panelModifier, overlay = overlay)
                }
            }
        }
    }
}

/** The innermost scroll area at a point (relative to the parent), like `hitTest`. */
private fun ViewNode.scrollAt(px: Float, py: Float): ViewNode? {
    if (px < x || py < y || px > x + w || py > y + h) return null
    for (c in children.asReversed()) c.scrollAt(px - x, py - y)?.let { return it }
    return if (kind == Kind.KIND_SCROLL) this else null
}

private fun absX(root: ViewNode, id: Int): Float {
    fun go(n: ViewNode, ox: Float): Float? { val x = ox + n.x; if (n.id == id) return x; return n.children.firstNotNullOfOrNull { go(it, x) } }
    return root.children.firstNotNullOfOrNull { go(it, 0f) } ?: 0f
}

/** Renders one frame offscreen once windows have arrived (CI and docs; no display needed). */
@OptIn(ExperimentalComposeUiApi::class)
private fun screenshot(conn: Connection, state: () -> SimState, out: File, dwellAt: Offset?) {
    val end = System.currentTimeMillis() + 10_000
    while (System.currentTimeMillis() < end && state().windows.size < 2) Thread.sleep(100)
    Thread.sleep(300)
    val scene = ImageComposeScene(1440, 860, Density(1f)) { SimApp(state(), conn) }
    var t = 0L
    scene.render(t)
    if (dwellAt != null) {
        // The first event over a panel arrives as Enter, which the panel ignores; then the real Move.
        scene.sendPointerEvent(PointerEventType.Move, dwellAt - Offset(1f, 1f)); t += 16_000_000; scene.render(t)
        scene.sendPointerEvent(PointerEventType.Move, dwellAt)
        repeat(75) { t += 16_000_000; scene.render(t) }      // 1.2 s of gaze: the ring fills and fires
        Thread.sleep(400)                                     // host acks and patches
        repeat(3) { t += 16_000_000; scene.render(t) }
    }
    val img = scene.render(t + 16_000_000)
    out.writeBytes(img.encodeToData()!!.bytes)
    scene.close(); conn.stop()
    println("wrote ${out.path} (${state().windows.size} windows, ${state().status})")
}
