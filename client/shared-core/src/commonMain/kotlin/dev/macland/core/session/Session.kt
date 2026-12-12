package dev.macland.core.session

import dev.macland.core.model.NodeState
import dev.macland.core.model.PatchResult
import dev.macland.core.model.StyleTables
import dev.macland.core.model.Value
import dev.macland.core.model.WindowModel
import dev.macland.core.protocol.LaneScheduler
import dev.macland.core.protocol.Message
import dev.macland.core.protocol.MessageReader
import dev.macland.core.protocol.ProtocolInfo
import dev.macland.core.protocol.sendAction
import dev.macland.core.protocol.sendControl
import dev.macland.proto.v1.AckStatus
import dev.macland.proto.v1.ScrollArg
import dev.macland.proto.v1.PointerArg
import dev.macland.proto.v1.AuthResult
import dev.macland.proto.v1.KeyframeRequest
import dev.macland.proto.v1.PanelBudget
import dev.macland.proto.v1.VideoCodec
import dev.macland.proto.v1.VideoFrame
import dev.macland.proto.v1.SessionStart
import dev.macland.proto.v1.Pairing
import okio.ByteString
import okio.ByteString.Companion.toByteString
import dev.macland.proto.v1.Action
import dev.macland.proto.v1.ActionType
import dev.macland.proto.v1.Capability
import dev.macland.proto.v1.ControlLane
import dev.macland.proto.v1.Detail
import dev.macland.proto.v1.Hello
import dev.macland.proto.v1.HostState
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.NodeFlag
import dev.macland.proto.v1.Ping
import dev.macland.proto.v1.ProtocolVersion
import dev.macland.proto.v1.Resync
import dev.macland.proto.v1.Subscribe
import dev.macland.proto.v1.UpdateNeeded
import dev.macland.proto.v1.Welcome
import dev.macland.proto.v1.WindowInfo
import dev.macland.proto.v1.WindowRev

// The phone side of one connection (D28–D34): handshake, window list and subscriptions, snapshots and
// patches, heartbeat, and actions with instant prediction and rollback. Transport-agnostic and
// single-threaded: the caller feeds received bytes in and writes `outgoing` frames out.

class ClientConfig(
    val appVersion: String = "0.1.0",
    val deviceId: String = "sim",
    val pixelsPerDegree: Float = 10f,
    val locale: String = "en",
    /** Subscribe every visible window at full detail as soon as it's listed (the window manager will refine this). */
    val autoSubscribe: Boolean = true,
    /** Which listed windows [autoSubscribe] takes (tools look at one window). */
    val subscribeFilter: (Int) -> Boolean = { true },
    /** Pairing or signed device auth (D79); null only for the mock host, which doesn't check. */
    val auth: ClientAuth? = null,
    /** Wall clock (Unix ms) for the signed auth time; the session's own clock may be monotonic. */
    val wallClockMs: () -> Long = { 0L },
    /**
     * Window pixels (D138): codecs this client decodes, preferred first. Non-empty = every subscribed window
     * also streams its real pixels, which is what makes a window look 1-1 like the Mac's.
     */
    val videoCodecs: List<VideoCodec> = emptyList(),
    /** Video frame rate cap; 0 = host default (30). */
    val videoFps: Int = 0,
    /**
     * Panel budget in Mac points (D38, D134): the host resizes full-detail windows to it so apps reflow.
     * Width 0 = leave windows at their own size; height 0 = keep each window's height.
     */
    val panelBudget: PanelBudget? = null,
)

interface SessionListener {
    /** A window's encoded pixels (D138), for the platform decoder; call [ClientSession.requestKeyframe] if it can't decode. */
    fun onVideoFrame(frame: VideoFrame) {}
    fun onWindows() {}
    fun onWindowChanged(windowId: Int) {}
    fun onAck(seq: Int, status: AckStatus) {}
    /** A prediction was undone: the UI gives the reticle a small shake (D34, D123). */
    fun onRollback(seq: Int, windowId: Int, nodeId: Int) {}
    fun onHostState(state: HostState) {}
    fun onStateChanged(state: SessionState) {}
}

enum class SessionState { IDLE, HANDSHAKING, CONNECTED, STALLED, CLOSED }

/** A local guess at an action's effect, shown until the host confirms or rejects it (D32). */
class Prediction(val seq: Int, val windowId: Int, val nodeId: Int, val on: Boolean? = null, val text: String? = null) {
    var deadlineMs = Long.MAX_VALUE
}

class ClientSession(
    private val config: ClientConfig = ClientConfig(),
    val outgoing: LaneScheduler = LaneScheduler(),
) {
    var listener: SessionListener? = null
    var state = SessionState.IDLE
        private set(v) { if (field != v) { field = v; listener?.onStateChanged(v) } }
    var welcome: Welcome? = null
        private set
    var closeReason: String? = null
        private set
    var rttMs = 0L
        private set

    val windows = LinkedHashMap<Int, WindowInfo>()
    val models = HashMap<Int, WindowModel>()
    val tables = StyleTables()
    private val predictions = LinkedHashMap<Int, Prediction>()
    private var reader = MessageReader()
    /** Pairing or signed auth for the next Hello (D79); starts as [ClientConfig.auth]. */
    var auth: ClientAuth? = config.auth
    /** The last Welcome's resume token (D33): a reconnect offers it with the revisions it has. */
    private var resumeToken: ByteString = ByteString.EMPTY
    /** Whether the current connection carried on the previous session (D33) instead of starting fresh. */
    var resumed = false
        private set
    private var nextSeq = 1
    private var lastPingMs = 0L
    private var lastPongMs = 0L

    /**
     * Sends the Hello on a new connection. Call it again on each reconnect: windows and models stay, the
     * Hello offers the resume token and their revisions, and the host replays what was missed (D33). If
     * the host starts a new session instead, everything is cleared when its Welcome arrives.
     */
    fun start(nowMs: Long) {
        reader = MessageReader()
        outgoing.clear()
        closeReason = null
        resumed = false
        state = SessionState.HANDSHAKING
        lastPongMs = nowMs
        outgoing.sendControl(ControlLane(hello = Hello(
            protocol = ProtocolVersion(ProtocolInfo.MAJOR, ProtocolInfo.MINOR),
            app_version = config.appVersion,
            device_id = config.deviceId,
            capabilities = listOf(Capability.CAPABILITY_STYLES, Capability.CAPABILITY_TEXT_EDITS) +
                if (config.videoCodecs.isNotEmpty()) listOf(Capability.CAPABILITY_VIDEO) else emptyList(),
            video_codecs = config.videoCodecs,
            panel_budget = panelBudget,
            max_texture_size = 4096,
            pixels_per_degree = config.pixelsPerDegree,
            locale = config.locale,
            resume_token = resumeToken,
            revs = if (resumeToken.size > 0) models.values.filter { it.rev >= 0 }.map { WindowRev(it.windowId, it.rev) } else emptyList(),
        ).withAuth()))
    }

    /** Adds pairing or a signature to the Hello (D79). */
    private fun Hello.withAuth(): Hello = when (val a = auth) {
        null -> this
        is ClientAuth.Pair -> copy(pair = Pairing(secret = a.secret.toByteString(), public_key = a.publicKey.toByteString(), device_name = a.deviceName))
        is ClientAuth.Signed -> {
            val t = config.wallClockMs()
            copy(auth_time_ms = t, auth_signature = a.sign(DeviceAuth.message(a.hostFingerprint, config.deviceId, t)).toByteString())
        }
    }

    /** Feed bytes from the socket. A [dev.macland.core.protocol.ProtocolException] means: close the connection. */
    fun receive(bytes: ByteArray, nowMs: Long, offset: Int = 0, length: Int = bytes.size - offset) {
        for (m in reader.feed(bytes, offset, length)) handle(m, nowMs)
    }

    /** Call every frame (or at least every ~100 ms): heartbeat and prediction timeouts. */
    fun tick(nowMs: Long) {
        if (state == SessionState.CONNECTED || state == SessionState.STALLED) {
            if (nowMs - lastPingMs >= 1000) {
                lastPingMs = nowMs
                outgoing.sendControl(ControlLane(ping = Ping(t0_client_us = nowMs * 1000, revs = models.values.filter { it.rev >= 0 }.map { WindowRev(it.windowId, it.rev) })))
            }
            state = if (nowMs - lastPongMs > 3000) SessionState.STALLED else SessionState.CONNECTED   // D34
        }
        val expired = predictions.values.filter { nowMs > it.deadlineMs }
        expired.forEach { rollback(it) }
    }

    /** Closes the session; the first reason stays (a refused Hello is followed by a Goodbye that says less). */
    fun close(reason: String) { if (state == SessionState.CLOSED) return; closeReason = reason; state = SessionState.CLOSED }

    // ---------- Actions ----------

    /**
     * Sends an action and predicts its effect immediately (D32). Returns the sequence number,
     * or null if the target isn't known (nothing is sent: the host would answer target_gone anyway).
     */
    fun act(windowId: Int, nodeId: Int, type: ActionType, text: String? = null, number: Double? = null, on: Boolean? = null,
            pointer: PointerArg? = null, scroll: ScrollArg? = null, nowMs: Long): Int? {
        val model = models[windowId] ?: return null
        val node = model[nodeId] ?: return null
        val seq = nextSeq++
        outgoing.sendAction(Action(seq = seq, window_id = windowId, node = nodeId, rev = model.rev, type = type, text = text, number = number, on = on,
            pointer = pointer, scroll = scroll))
        // Typing at the window itself (pixel mode) goes to whatever has focus on the Mac: nothing to predict.
        if (node.kind == Kind.KIND_WINDOW) return seq
        predict(seq, windowId, node, type, text, on)?.let { p ->
            p.deadlineMs = nowMs + PREDICTION_TIMEOUT_MS + rttMs
            predictions[seq] = p
            listener?.onWindowChanged(windowId)
        }
        return seq
    }

    private fun predict(seq: Int, windowId: Int, node: NodeState, type: ActionType, text: String?, on: Boolean?): Prediction? = when {
        type == ActionType.ACTION_TYPE_PRESS && node.kind == Kind.KIND_TOGGLE ->
            Prediction(seq, windowId, node.id, on = !(displayedOn(windowId, node) ?: false))
        type == ActionType.ACTION_TYPE_SET_VALUE && on != null -> Prediction(seq, windowId, node.id, on = on)
        type == ActionType.ACTION_TYPE_SET_VALUE && text != null -> Prediction(seq, windowId, node.id, text = text)
        type == ActionType.ACTION_TYPE_TYPE_TEXT && text != null -> Prediction(seq, windowId, node.id, text = (displayedText(windowId, node) ?: "") + text)
        else -> null
    }

    /** The node's on/off state as the user should see it: the latest prediction, else the model. */
    fun displayedOn(windowId: Int, node: NodeState): Boolean? =
        predictions.values.lastOrNull { it.windowId == windowId && it.nodeId == node.id && it.on != null }?.on
            ?: (node.value as? Value.On)?.on ?: if (node.kind == Kind.KIND_TOGGLE || node.kind == Kind.KIND_RADIO) node.has(NodeFlag.NODE_FLAG_CHECKED) else null

    fun displayedText(windowId: Int, node: NodeState): String? =
        predictions.values.lastOrNull { it.windowId == windowId && it.nodeId == node.id && it.text != null }?.text
            ?: (node.value as? Value.Text)?.text

    val pendingPredictions: Int get() = predictions.size

    private fun rollback(p: Prediction) {
        predictions.remove(p.seq)
        listener?.onRollback(p.seq, p.windowId, p.nodeId)
        listener?.onWindowChanged(p.windowId)
    }

    // ---------- Incoming ----------

    private fun handle(m: Message, nowMs: Long) {
        when (m) {
            is Message.OfControl -> control(m.control, nowMs)
            is Message.OfSnapshot -> {
                val s = m.snapshot
                if (!windows.containsKey(s.window_id)) return
                tables.add(s.fonts, s.styles)
                val model = models.getOrPut(s.window_id) { WindowModel(s.window_id) }
                try { model.applySnapshot(s) } catch (e: IllegalArgumentException) {
                    throw dev.macland.core.protocol.ProtocolException("bad snapshot for window ${s.window_id}", e)
                }
                listener?.onWindowChanged(s.window_id)
            }
            is Message.OfPatch -> {
                val p = m.patch
                val model = models[p.window_id] ?: return
                tables.add(p.fonts, p.styles)
                when (model.applyPatch(p)) {
                    PatchResult.APPLIED -> {
                        p.acked_seqs.forEach { predictions.remove(it) }   // the real result replaces the guess
                        listener?.onWindowChanged(p.window_id)
                    }
                    PatchResult.STALE -> {}
                    PatchResult.NEEDS_RESYNC -> outgoing.sendControl(ControlLane(resync = Resync(p.window_id)))
                }
            }
            is Message.OfFast -> m.fast.ack?.let { ack ->
                listener?.onAck(ack.seq, ack.status)
                val p = predictions[ack.seq] ?: return@let
                if (ack.status == AckStatus.ACK_STATUS_OK) p.deadlineMs = nowMs + PREDICTION_TIMEOUT_MS + rttMs
                else rollback(p)
            }
            is Message.OfVideo -> if (windows.containsKey(m.frame.window_id)) listener?.onVideoFrame(m.frame)
            is Message.OfAction, is Message.OfBlob -> {}   // actions only flow phone → Mac; blobs: native rebuild mode
        }
    }

    private fun control(c: ControlLane, nowMs: Long) {
        c.welcome?.let { w ->
            welcome = w
            if (w.update_needed != UpdateNeeded.UPDATE_NEEDED_NONE) { close("update needed: ${w.update_needed}"); return }
            // The mock host leaves auth unset; the real host says OK or PAIRED, or why not (D79).
            if (w.auth != AuthResult.AUTH_RESULT_UNSPECIFIED && w.auth != AuthResult.AUTH_RESULT_OK && w.auth != AuthResult.AUTH_RESULT_PAIRED) {
                close("not accepted by the Mac: ${w.auth}"); return
            }
            resumed = w.start == SessionStart.SESSION_START_RESUMED && resumeToken.size > 0
            if (!resumed) reset()
            resumeToken = w.resume_token
            lastPongMs = nowMs
            state = SessionState.CONNECTED
        }
        c.window_list?.let { list ->
            val ids = list.windows.map { it.window_id }.toSet()
            windows.keys.retainAll(ids); models.keys.retainAll(ids)
            list.windows.forEach { addWindow(it) }
            listener?.onWindows()
        }
        c.window_delta?.let { d ->
            d.removed.forEach { windows.remove(it); models.remove(it) }
            d.added_or_changed.forEach { addWindow(it) }
            listener?.onWindows()
        }
        c.pong?.let { p ->
            lastPongMs = nowMs
            rttMs = (nowMs - p.t0_client_us / 1000).coerceAtLeast(0)
            if (state == SessionState.STALLED) state = SessionState.CONNECTED
        }
        c.host_state?.let { listener?.onHostState(it) }
        c.goodbye?.let { close("host said goodbye: ${it.reason}") }
    }

    /** A new session: nothing from the previous one carries over (tables included, D33). */
    private fun reset() {
        predictions.values.toList().forEach { rollback(it) }
        windows.clear(); models.clear(); tables.clear()
        listener?.onWindows()
    }

    private fun addWindow(w: WindowInfo) {
        val isNew = !windows.containsKey(w.window_id)
        windows[w.window_id] = w
        if (isNew && config.autoSubscribe && config.subscribeFilter(w.window_id) && !w.minimized && !w.excluded) subscribe(w.window_id, Detail.DETAIL_FULL)
    }

    fun subscribe(windowId: Int, detail: Detail) {
        outgoing.sendControl(ControlLane(subscribe = Subscribe(window_id = windowId, detail = detail, pixels_per_point = 2f,
            video = config.videoCodecs.isNotEmpty() && detail != Detail.DETAIL_OFF, max_fps = config.videoFps)))
    }

    /** The decoder lost its place (or started late): the next frame for the window will be a keyframe. */
    private var panelBudget: PanelBudget? = config.panelBudget

    /** The panel budget changed (Settings → Text size, D134): windows resize and reflow without reconnecting. */
    fun setPanelBudget(budget: PanelBudget?) {
        panelBudget = budget   // a reconnect's Hello carries it too
        outgoing.sendControl(ControlLane(panel_budget = budget ?: PanelBudget()))
    }

    fun requestKeyframe(windowId: Int) {
        outgoing.sendControl(ControlLane(keyframe_request = KeyframeRequest(window_id = windowId)))
    }

    companion object { const val PREDICTION_TIMEOUT_MS = 500L }
}
