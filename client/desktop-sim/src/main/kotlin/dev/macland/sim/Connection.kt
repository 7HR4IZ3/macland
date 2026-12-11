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
)

/**
 * JVM transport for the shared ClientSession: a socket, a reader thread, a 20 Hz tick, and a reconnect loop.
 * All session access is under one lock (the shared logic itself is single-threaded, D100).
 */
class Connection(private val host: String, private val port: Int, private val creds: Credentials?, private val publish: (SimState) -> Unit) {
    private val lock = Object()
    private var session = ClientSession(ClientConfig(deviceId = "desktop-sim"))
    private var pairing = false
    private var sock: Socket? = null
    private var state = SimState()
    @Volatile private var running = true

    fun start() {
        thread(name = "sim-net", isDaemon = true) {
            while (running) {
                try { runOnce() } catch (e: Exception) { update { copy(status = "Disconnected: ${e.message ?: e::class.simpleName} · retrying", connected = false) } }
                Thread.sleep(2000)
            }
        }
        thread(name = "sim-tick", isDaemon = true) {
            while (running) { Thread.sleep(50); synchronized(lock) { session.tick(now()); flush() } }
        }
    }

    private fun runOnce() {
        // With credentials: TLS pinned to the paired Mac (D33, D79). Without: plain TCP to the mock host.
        val target = creds?.target
        val address = if (target != null) InetSocketAddress(target.address, target.port) else InetSocketAddress(host, port)
        val s = if (target != null) creds.tlsSocket(address, target.fingerprint, 3000) else Socket().apply { tcpNoDelay = true; connect(address, 3000) }
        synchronized(lock) {
            sock = s
            val auth = creds?.auth()
            pairing = auth is ClientAuth.Pair
            session = ClientSession(ClientConfig(deviceId = creds?.deviceId ?: "desktop-sim", auth = auth, wallClockMs = { System.currentTimeMillis() }))
            session.listener = object : SessionListener {
                override fun onWindows() = refresh()
                override fun onWindowChanged(windowId: Int) = refresh()
                override fun onStateChanged(state: SessionState) {
                    if (pairing && session.welcome?.auth == AuthResult.AUTH_RESULT_PAIRED) { pairing = false; creds?.pairingDone() }
                    refresh()
                }
                override fun onRollback(seq: Int, windowId: Int, nodeId: Int) { state = state.copy(rollbackAt = state.rollbackAt + (windowId to now())) }
            }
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
    fun act(windowId: Int, nodeId: Int, type: ActionType, text: String? = null) = synchronized(lock) {
        session.act(windowId, nodeId, type, text = text, nowMs = now()); flush(); refresh()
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
            )
        }
    }

    private fun update(f: SimState.() -> SimState) { state = state.f(); publish(state) }
    private fun now() = System.currentTimeMillis()
    fun stop() { running = false; sock?.close() }
}
