package dev.macland.mockhost

import dev.macland.core.model.Value
import dev.macland.core.session.ClientSession
import dev.macland.core.session.SessionState
import dev.macland.proto.v1.ActionType
import dev.macland.proto.v1.Kind
import java.io.File
import java.net.InetAddress
import java.net.Socket
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/** A real ClientSession talking to the mock host over a socket, with the sample Notes dump. */
class EndToEndTest {
    private val fixture = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "fixtures/ax/sample-notes.json") }.first { it.exists() || it.path == "/fixtures/ax/sample-notes.json" }
    private val host = MockHost(AxDump.load(fixture, 101)).start(0, InetAddress.getLoopbackAddress())
    private val sock = Socket(InetAddress.getLoopbackAddress(), host.port)
    private val session = ClientSession()
    private val lock = Object()

    init {
        thread(isDaemon = true) {
            val buf = ByteArray(65536); val input = sock.getInputStream()
            try { while (true) { val n = input.read(buf); if (n < 0) break; synchronized(lock) { session.receive(buf, now(), 0, n); flush() } } } catch (_: Exception) {}
        }
        synchronized(lock) { session.start(now()); flush() }
    }

    private fun now() = System.currentTimeMillis()
    private fun flush() { val b = session.outgoing.drain(); if (b.isNotEmpty()) sock.getOutputStream().write(b) }
    private fun <T> waitFor(what: String, f: () -> T?): T {
        val end = now() + 5000
        while (now() < end) { synchronized(lock) { session.tick(now()); flush(); f() }?.let { return it }; Thread.sleep(10) }
        error("timed out waiting for $what")
    }

    @AfterTest fun tearDown() { sock.close(); host.stop() }

    @Test fun replaysDumpAndRoundTripsActions() {
        waitFor("connected") { session.state.takeIf { it == SessionState.CONNECTED } }
        val notes = waitFor("notes snapshot") { session.models[101]?.takeIf { it.rev >= 1 } }
        assertEquals(2, session.windows.size)                       // Notes + the clock
        assertEquals("Trip to Lagos", session.welcome!!.let { session.windows[101]!!.title })
        val toggles = synchronized(lock) { notes.nodes.values.filter { it.kind == Kind.KIND_TOGGLE }.sortedBy { it.y } }
        assertEquals(3, toggles.size)
        assertEquals(Value.On(true), toggles[0].value)
        assertTrue(notes.nodes.values.any { it.kind == Kind.KIND_OPAQUE })   // the map image needs pixels

        // Toggle "Charge power bank": predicted at once, then confirmed by a real patch.
        val target = toggles[1]
        synchronized(lock) { session.act(101, target.id, ActionType.ACTION_TYPE_PRESS, nowMs = now()); flush() }
        waitFor("toggle confirmed") { if (session.pendingPredictions == 0 && target.value == Value.On(true)) true else null }

        // "New Item" inserts a row through an insert op.
        val add = synchronized(lock) { notes.nodes.values.first { it.label == "New Item" } }
        synchronized(lock) { session.act(101, add.id, ActionType.ACTION_TYPE_PRESS, nowMs = now()); flush() }
        waitFor("row inserted") { notes.nodes.values.count { it.kind == Kind.KIND_TOGGLE }.takeIf { it == 4 } }

        // Typing into the field arrives as text edits.
        val field = synchronized(lock) { notes.nodes.values.first { it.kind == Kind.KIND_TEXT_FIELD && it.placeholder == "Add a note" } }
        synchronized(lock) { session.act(101, field.id, ActionType.ACTION_TYPE_TYPE_TEXT, text = "Pack", nowMs = now()); flush() }
        waitFor("text applied") { (field.value as? Value.Text)?.text?.takeIf { it == "Pack" && session.pendingPredictions == 0 } }

        // The clock window keeps patching.
        val clock = assertNotNull(session.models[102])
        val rev = clock.rev
        waitFor("clock tick") { clock.rev.takeIf { it > rev } }
    }
}
