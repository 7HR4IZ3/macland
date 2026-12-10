package dev.macland.mockhost

import dev.macland.core.model.Value
import dev.macland.core.protocol.Lane
import dev.macland.core.protocol.LaneScheduler
import dev.macland.core.protocol.Message
import dev.macland.core.protocol.MessageReader
import dev.macland.core.protocol.ProtocolException
import dev.macland.core.protocol.ProtocolInfo
import dev.macland.core.protocol.sendControl
import dev.macland.core.protocol.sendFast
import dev.macland.core.protocol.sendPatch
import dev.macland.core.protocol.sendSnapshot
import dev.macland.proto.v1.Ack
import dev.macland.proto.v1.Capability
import dev.macland.proto.v1.ControlLane
import dev.macland.proto.v1.Detail
import dev.macland.proto.v1.FastLane
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.Patch
import dev.macland.proto.v1.Pong
import dev.macland.proto.v1.ProtocolVersion
import dev.macland.proto.v1.Rect
import dev.macland.proto.v1.SessionStart
import dev.macland.proto.v1.UpdateNeeded
import dev.macland.proto.v1.Welcome
import dev.macland.proto.v1.WindowInfo
import dev.macland.proto.v1.WindowList
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.time.LocalTime
import java.time.format.DateTimeFormatter
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.thread
import kotlin.concurrent.withLock

/**
 * A fake Mac host (D82): serves windows loaded from ax-explorer dumps over the real framing and lanes,
 * applies actions to them like the app would, and sends ~30 Hz patches (D11). Plain TCP for now;
 * TLS and pairing arrive with the real host (Phase 2).
 */
class MockHost(windows: List<HostWindow>, val hostName: String = "Mock Mac", withClock: Boolean = true) {
    private val lock = ReentrantLock()
    private val windows = LinkedHashMap<Int, HostWindow>()
    private val sessions = ArrayList<HostSession>()
    private val clock: HostWindow?
    private val clockLabel: HostNode?
    private var server: ServerSocket? = null
    @Volatile private var running = false
    val port: Int get() = server?.localPort ?: 0

    init {
        windows.forEach { this.windows[it.info.window_id] = it }
        if (withClock) {
            val id = (this.windows.keys.maxOrNull() ?: 100) + 1
            val root = HostNode(1, Kind.KIND_WINDOW).apply { w = 240; h = 96; label = "Clock" }
            clockLabel = HostNode(2, Kind.KIND_TEXT).apply { x = 20; y = 30; w = 200; h = 36; value = Value.Text(now()) }
            root.children += clockLabel
            clock = HostWindow(WindowInfo(window_id = id, bundle_id = "dev.macland.mock.clock", app_name = "Clock", title = "Clock", bounds = Rect(40, 40, 240, 96)), root)
            this.windows[id] = clock
        } else { clock = null; clockLabel = null }
    }

    private fun now() = LocalTime.now().format(DateTimeFormatter.ofPattern("HH:mm:ss"))

    fun start(port: Int = 7420, bind: InetAddress? = null): MockHost {
        val s = ServerSocket(port, 8, bind); server = s; running = true
        thread(name = "mock-host-accept", isDaemon = true) {
            while (running) {
                val sock = try { s.accept() } catch (_: Exception) { break }
                val hs = HostSession(sock)
                lock.withLock { sessions += hs }
                hs.start()
            }
        }
        thread(name = "mock-host-tick", isDaemon = true) {
            var lastSecond = ""
            while (running) {
                Thread.sleep(33)
                lock.withLock {
                    val t = now()
                    if (clock != null && clockLabel != null && t != lastSecond) { lastSecond = t; clock.setText(clockLabel, t) }
                    for (w in windows.values) w.takePatch()?.let { p -> sessions.forEach { it.patch(p) } }
                }
            }
        }
        return this
    }

    fun stop() { running = false; server?.close(); lock.withLock { sessions.toList() }.forEach { it.close() } }

    /** One connected phone. Reads on its own thread; writes on another, in lane priority order. */
    private inner class HostSession(private val sock: Socket) {
        private val out = LaneScheduler()
        private val cond = lock.newCondition()
        private val reader = MessageReader()
        private val subscribed = HashSet<Int>()
        /** Snapshot message ids in flight per window; patches are held and merged until it's out (D30). */
        private val inFlight = HashMap<Int, Long>()
        private val held = HashMap<Int, Patch>()
        @Volatile private var open = true

        fun start() {
            sock.tcpNoDelay = true
            thread(name = "mock-host-read", isDaemon = true) {
                val buf = ByteArray(64 * 1024)
                try {
                    val input = sock.getInputStream()
                    while (open) {
                        val n = input.read(buf); if (n < 0) break
                        val msgs = reader.feed(buf, 0, n)
                        lock.withLock { msgs.forEach(::handle); cond.signalAll() }
                    }
                } catch (e: ProtocolException) { System.err.println("mock-host: closing session: ${e.message}") } catch (_: Exception) {}
                close()
            }
            thread(name = "mock-host-write", isDaemon = true) {
                try {
                    val output = sock.getOutputStream()
                    while (open) {
                        val bytes = lock.withLock {
                            while (open && out.isEmpty) cond.await()
                            val f = out.poll() ?: return@withLock null
                            if (f.lane == Lane.SNAPSHOT && f.last) {
                                inFlight.entries.firstOrNull { it.value == f.messageId }?.let { e ->
                                    inFlight.remove(e.key); held.remove(e.key)?.let { out.sendPatch(it) }
                                }
                            }
                            f.encode()
                        } ?: continue
                        output.write(bytes)
                        if (out.isEmpty) output.flush()
                    }
                } catch (_: Exception) {}
                close()
            }
        }

        fun close() {
            if (!open) return
            open = false
            runCatching { sock.close() }
            lock.withLock { sessions.remove(this); cond.signalAll() }
        }

        fun patch(p: Patch) {
            if (p.window_id !in subscribed) return
            if (p.window_id in inFlight) {
                val h = held[p.window_id]
                held[p.window_id] = if (h == null) p else h.copy(rev = p.rev, ops = h.ops + p.ops, acked_seqs = h.acked_seqs + p.acked_seqs)
            } else out.sendPatch(p)
            cond.signalAll()
        }

        private fun sendSnapshot(w: HostWindow) {
            held.remove(w.info.window_id)
            inFlight[w.info.window_id] = out.sendSnapshot(w.snapshot())
        }

        private fun handle(m: Message) {
            when (m) {
                is Message.OfControl -> control(m.control)
                is Message.OfAction -> {
                    val a = m.action
                    val status = windows[a.window_id]?.handle(a) ?: dev.macland.proto.v1.AckStatus.ACK_STATUS_TARGET_GONE
                    out.sendFast(FastLane(ack = Ack(seq = a.seq, status = status)))   // immediate ack (D74)
                }
                else -> {}
            }
        }

        private fun control(c: ControlLane) {
            c.hello?.let { h ->
                val major = h.protocol?.major ?: 0
                if (major != ProtocolInfo.MAJOR) {
                    out.sendControl(ControlLane(welcome = Welcome(protocol = ProtocolVersion(ProtocolInfo.MAJOR, ProtocolInfo.MINOR),
                        update_needed = if (major < ProtocolInfo.MAJOR) UpdateNeeded.UPDATE_NEEDED_CLIENT else UpdateNeeded.UPDATE_NEEDED_HOST)))
                    return
                }
                out.sendControl(ControlLane(welcome = Welcome(
                    protocol = ProtocolVersion(ProtocolInfo.MAJOR, ProtocolInfo.MINOR), host_version = "mock-0.1",
                    start = SessionStart.SESSION_START_NEW, host_time_us = System.currentTimeMillis() * 1000,
                    capabilities = h.capabilities.filter { it == Capability.CAPABILITY_TEXT_EDITS || it == Capability.CAPABILITY_STYLES },
                    host_name = hostName,
                )))
                out.sendControl(ControlLane(window_list = WindowList(windows.values.map { it.info })))
            }
            c.subscribe?.let { s ->
                val w = windows[s.window_id] ?: return@let
                if (s.detail == Detail.DETAIL_OFF) { subscribed -= s.window_id; return@let }
                if (subscribed.add(s.window_id)) sendSnapshot(w)
            }
            c.resync?.let { r -> windows[r.window_id]?.takeIf { r.window_id in subscribed }?.let { sendSnapshot(it) } }
            c.ping?.let { p ->
                val t = System.currentTimeMillis() * 1000
                out.sendControl(ControlLane(pong = Pong(t0_client_us = p.t0_client_us, t1_host_recv_us = t, t2_host_send_us = t)))
            }
        }
    }
}
