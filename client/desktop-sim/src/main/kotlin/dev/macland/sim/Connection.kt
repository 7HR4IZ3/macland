package dev.macland.sim

import dev.macland.core.protocol.ProtocolException
import dev.macland.core.session.ClientAuth
import dev.macland.core.session.ClientConfig
import dev.macland.core.session.ClientSession
import dev.macland.core.session.SessionListener
import dev.macland.core.session.SessionState
import dev.macland.core.session.ViewNode
import dev.macland.core.session.view
import dev.macland.proto.v1.ActionType
import dev.macland.proto.v1.AuthResult
import dev.macland.proto.v1.VideoCodec
import dev.macland.proto.v1.VideoFrame
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import java.util.concurrent.Executors
import org.jetbrains.skia.Image as SkiaImage
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorSpace
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.ImageInfo
import java.net.InetSocketAddress
import java.net.Socket
import kotlin.concurrent.thread

/** What the UI draws: an immutable copy made on the logic side after every change. */
data class SimState(
    val status: String = "Connecting…",
    val connected: Boolean = false,
    val hostName: String? = null,
    val windows: List<Pair<String, ViewNode>> = emptyList(),
    val windowIds: List<Int> = emptyList(),
    val rollbackAt: Map<Int, Long> = emptyMap(),
    /** Pixel mode (D138): each window's latest decoded frame. */
    val pixels: Map<Int, WindowPixels> = emptyMap(),
    /** Windows whose app isn't responding (D21): frozen and dimmed (D123). */
    val notResponding: Set<Int> = emptySet(),
)

/** A decoded video frame: the window's real pixels and its size and corner radius in points. */
class WindowPixels(val image: ImageBitmap, val pointsW: Float, val pointsH: Float, val cornerRadius: Float, val seq: Int)

/**
 * JVM transport for the shared ClientSession: a socket, a reader thread, a 20 Hz tick, and a reconnect loop.
 * All session access is under one lock (the shared logic itself is single-threaded, D100).
 */
class Connection(private val host: String, private val port: Int, private val creds: Credentials?, pixels: Boolean = true,
                 budget: dev.macland.proto.v1.PanelBudget? = null, onlyWindow: Int? = null, private val publish: (SimState) -> Unit) {
    private val lock = Object()
    /** One session for the whole run: a reconnect resumes it (D33). */
    private val session = ClientSession(ClientConfig(deviceId = creds?.deviceId ?: "desktop-sim", wallClockMs = { System.currentTimeMillis() },
        videoCodecs = if (pixels) listOf(VideoCodec.VIDEO_CODEC_PNG_TILES, VideoCodec.VIDEO_CODEC_JPEG) else emptyList(), panelBudget = budget,
        subscribeFilter = { onlyWindow == null || it == onlyWindow }))
    /**
     * Decoding off the network thread. Tile frames build on each other, so each window's frames are applied in
     * order (a keyframe makes the ones before it moot); a JPEG frame replaces any older one still waiting.
     */
    private val decoder = Executors.newSingleThreadExecutor { Thread(it, "sim-video").apply { isDaemon = true } }
    private val waiting = HashMap<Int, ArrayDeque<VideoFrame>>()
    /** Per window: the canvas tiles are drawn into, the last sequence number, and whether we wait for a keyframe. */
    private class Canvas(val bitmap: Bitmap, var seq: Int)
    private val canvases = HashMap<Int, Canvas>()
    private val needKey = HashSet<Int>()
    private var pairing = false
    /** Test hook: drop the connection once at this time (ms since start), to check resume. */
    @Volatile var dropAtMs: Long? = null
    /** …and stay offline this long before reconnecting. */
    @Volatile var dropForMs = 0L
    @Volatile private var offlineUntil = 0L
    private val started = System.currentTimeMillis()

    init {
        session.listener = object : SessionListener {
            override fun onWindows() = refresh()
            override fun onWindowChanged(windowId: Int) = refresh()
            override fun onStateChanged(state: SessionState) {
                if (state == SessionState.CONNECTED && session.welcome != null && pendingWelcome) {
                    pendingWelcome = false
                    println(if (session.resumed) "resumed the session" else "new session")
                    if (pairing && session.welcome?.auth == AuthResult.AUTH_RESULT_PAIRED) { pairing = false; creds?.pairingDone() }
                }
                refresh()
            }
            override fun onHostState(state: dev.macland.proto.v1.HostState) {
                val id = state.window_id.takeIf { it != 0 } ?: return
                when (state.condition) {
                    dev.macland.proto.v1.HostCondition.HOST_CONDITION_APP_NOT_RESPONDING -> update { copy(notResponding = notResponding + id) }
                    dev.macland.proto.v1.HostCondition.HOST_CONDITION_OK -> update { copy(notResponding = notResponding - id) }
                    else -> {}
                }
            }
            override fun onRollback(seq: Int, windowId: Int, nodeId: Int) { state = state.copy(rollbackAt = state.rollbackAt + (windowId to now())) }
            override fun onVideoFrame(frame: VideoFrame) {
                val q = synchronized(waiting) {
                    val q = waiting.getOrPut(frame.window_id) { ArrayDeque() }
                    if (frame.keyframe || frame.codec == VideoCodec.VIDEO_CODEC_JPEG) q.clear()
                    q.addLast(frame); q
                }
                decoder.execute { decodeNext(frame.window_id) }
            }
        }
    }
    private var pendingWelcome = false
    private var sock: Socket? = null
    private var state = SimState()
    @Volatile private var running = true

    fun start() {
        thread(name = "sim-net", isDaemon = true) {
            // Reconnect quickly first, so short drops stay invisible (D121), then back off to 2 s.
            var delay = 100L
            while (running) {
                while (now() < offlineUntil) Thread.sleep(20)
                val t0 = now()
                try { runOnce() } catch (e: Exception) {
                    val spent = synchronized(lock) { session.welcome?.auth == AuthResult.AUTH_RESULT_BAD_SECRET && creds?.pairingRefused() == true }
                    if (spent) println("pairing link refused, but this Mac is already paired: using the saved pairing")
                    update { copy(status = "Disconnected: ${e.message ?: e::class.simpleName} · retrying", connected = false) }
                }
                if (now() - t0 > 5000) delay = 100L
                Thread.sleep(delay)
                delay = (delay * 2).coerceAtMost(2000)
            }
        }
        thread(name = "sim-tick", isDaemon = true) {
            while (running) {
                Thread.sleep(50)
                synchronized(lock) {
                    session.tick(now()); flush()
                    // No pong for 3 s (D34): the link is likely dead; reconnect instead of waiting for TCP.
                    val drop = dropAtMs?.let { now() - started >= it } == true
                    if (session.state == SessionState.STALLED || drop) { if (drop) { dropAtMs = null; offlineUntil = now() + dropForMs; println("dropping the connection for $dropForMs ms (test)") }; sock?.close() }
                }
            }
        }
    }

    private fun runOnce() {
        // With credentials: TLS pinned to the paired Mac (D33, D79). Without: plain TCP to the mock host.
        val target = creds?.target
        val address = if (target != null) InetSocketAddress(target.address, target.port) else InetSocketAddress(host, port)
        val s = if (target != null) creds.tlsSocket(address, target.fingerprint, 3000) else Socket().apply { tcpNoDelay = true; connect(address, 3000) }
        synchronized(lock) {
            sock = s
            session.auth = creds?.auth()
            pairing = session.auth is ClientAuth.Pair
            pendingWelcome = true
            session.start(now()); flush()
        }
        val buf = ByteArray(64 * 1024)
        val input = s.getInputStream()
        try {
            while (running) {
                val n = input.read(buf); if (n < 0) break
                synchronized(lock) { session.receive(buf, now(), 0, n); flush() }
            }
        } catch (e: ProtocolException) { throw Exception("protocol error: ${e.message}") } finally { s.close(); synchronized(lock) { sock = null } }
        throw Exception(synchronized(lock) { session.closeReason } ?: "host closed the connection")   // e.g. "not accepted by the Mac: …"
    }

    /** Sends an action (predicted locally at once, D32). */
    fun act(windowId: Int, nodeId: Int, type: ActionType, text: String? = null,
            pointer: dev.macland.proto.v1.PointerArg? = null, scroll: dev.macland.proto.v1.ScrollArg? = null) = synchronized(lock) {
        session.act(windowId, nodeId, type, text = text, pointer = pointer, scroll = scroll, nowMs = now()); flush(); refresh()
    }

    private fun flush() {
        val bytes = session.outgoing.drain()
        if (bytes.isNotEmpty()) sock?.getOutputStream()?.write(bytes)
    }

    private fun refresh() {
        val ids = session.windows.keys.filter { session.models[it]?.rev?.let { r -> r >= 0 } == true }
        update {
            copy(
                status = when (session.state) { SessionState.CONNECTED -> "Connected"; SessionState.STALLED -> "Reconnecting…"; SessionState.HANDSHAKING -> "Connecting…"; else -> session.closeReason ?: "Closed" },
                connected = session.state == SessionState.CONNECTED,
                hostName = session.welcome?.host_name?.takeIf { it.isNotEmpty() },
                windows = ids.mapNotNull { id -> session.view(id)?.let { v -> session.windows[id]!!.let { "${it.app_name} · ${it.title}" } to v } },
                windowIds = ids,
                pixels = pixels.filterKeys { session.windows.containsKey(it) },
            )
        }
    }

    private fun decodeNext(windowId: Int) {
        val f = synchronized(waiting) { waiting[windowId]?.removeFirstOrNull() } ?: return
        val image: ImageBitmap? = when (f.codec) {
            VideoCodec.VIDEO_CODEC_PNG_TILES -> applyTiles(f)
            else -> runCatching { SkiaImage.makeFromEncoded(f.data_.toByteArray()).toComposeImageBitmap() }.getOrNull()
        }
        synchronized(lock) {
            if (image == null) {
                if (f.codec != VideoCodec.VIDEO_CODEC_PNG_TILES || needKey.add(windowId)) { session.requestKeyframe(windowId); flush() }
                return
            }
            // Lossless tiles carry the real alpha (rounded corners included), so nothing needs clipping.
            val corner = if (f.codec == VideoCodec.VIDEO_CODEC_PNG_TILES) 0f else f.corner_radius
            update { copy(pixels = pixels + (windowId to WindowPixels(image, f.points_w, f.points_h, corner, f.seq))) }
        }
    }

    /** Draws a tile frame onto the window's canvas; null if it can't (a gap: wait for a keyframe). */
    private fun applyTiles(f: VideoFrame): ImageBitmap? {
        val id = f.window_id
        var c = canvases[id]
        val images = f.tiles.map { t -> runCatching { SkiaImage.makeFromEncoded(t.png.toByteArray()) }.getOrNull() ?: return null }
        if (f.keyframe) {
            // Tiles carry the display's profile; drawing converts them once, into the simulator's sRGB.
            c = Canvas(Bitmap().apply { allocPixels(ImageInfo(f.width, f.height, ColorType.BGRA_8888, ColorAlphaType.PREMUL, ColorSpace.sRGB)) }, f.seq)
            canvases[id] = c; needKey.remove(id)
        } else if (c == null || id in needKey || f.seq != c.seq + 1 || c.bitmap.width != f.width || c.bitmap.height != f.height) {
            return null
        }
        val canvas = org.jetbrains.skia.Canvas(c.bitmap)
        val copy = org.jetbrains.skia.Paint().apply { blendMode = org.jetbrains.skia.BlendMode.SRC }   // tiles replace, alpha included
        f.tiles.forEachIndexed { i, t -> canvas.drawImage(images[i], t.x.toFloat(), t.y.toFloat(), copy) }
        c.seq = f.seq
        return SkiaImage.makeFromBitmap(c.bitmap).toComposeImageBitmap()
    }

    private fun update(f: SimState.() -> SimState) { state = state.f(); publish(state) }
    private fun now() = System.currentTimeMillis()
    fun stop() { running = false; sock?.close() }
}
