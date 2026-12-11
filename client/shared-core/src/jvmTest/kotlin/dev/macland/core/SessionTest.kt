package dev.macland.core

import dev.macland.core.protocol.LaneScheduler
import dev.macland.core.protocol.Message
import dev.macland.core.protocol.MessageReader
import dev.macland.core.protocol.sendControl
import dev.macland.core.protocol.sendFast
import dev.macland.core.protocol.sendPatch
import dev.macland.core.protocol.sendSnapshot
import dev.macland.core.session.ClientSession
import dev.macland.core.session.SessionListener
import dev.macland.core.session.SessionState
import dev.macland.proto.v1.Ack
import dev.macland.proto.v1.AckStatus
import dev.macland.proto.v1.ActionType
import dev.macland.proto.v1.ControlLane
import dev.macland.proto.v1.FastLane
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.Node
import dev.macland.proto.v1.Op
import dev.macland.proto.v1.Patch
import dev.macland.proto.v1.Pong
import dev.macland.proto.v1.ProtocolVersion
import dev.macland.proto.v1.SessionStart
import okio.ByteString.Companion.encodeUtf8
import dev.macland.proto.v1.Snapshot
import dev.macland.proto.v1.Welcome
import dev.macland.proto.v1.WindowInfo
import dev.macland.proto.v1.WindowList
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/** Drives a ClientSession against a scripted host in memory (JVM: snapshots need deflate). */
class SessionTest {
    private val host = LaneScheduler()
    private val fromClient = MessageReader()
    private val client = ClientSession()
    private val rollbacks = ArrayList<Int>()

    private fun pump(now: Long): List<Message> {
        client.receive(host.drain(), now)
        return fromClient.feed(client.outgoing.drain())
    }

    private fun connect(token: String = ""): List<Message> {
        client.listener = object : SessionListener { override fun onRollback(seq: Int, windowId: Int, nodeId: Int) { rollbacks += seq } }
        client.start(0)
        val hello = fromClient.feed(client.outgoing.drain()).single() as Message.OfControl
        assertEquals(1, hello.control.hello!!.protocol!!.major)
        host.sendControl(ControlLane(welcome = Welcome(protocol = ProtocolVersion(1, 0), host_name = "Test Mac", resume_token = token.encodeUtf8())))
        host.sendControl(ControlLane(window_list = WindowList(listOf(WindowInfo(window_id = 7, app_name = "Notes")))))
        val out = pump(10)
        host.sendSnapshot(Snapshot(window_id = 7, rev = 1, nodes = listOf(
            Node(id = 1, kind = Kind.KIND_WINDOW, child_count = 1),
            Node(id = 2, kind = Kind.KIND_TOGGLE, label = "Done", on = false),
        )))
        pump(20)
        return out
    }

    @Test fun handshakeSubscribeSnapshot() {
        val out = connect()
        assertEquals(SessionState.CONNECTED, client.state)
        assertEquals(7, (out.single() as Message.OfControl).control.subscribe!!.window_id)
        assertEquals(1, client.models[7]!!.rev)
    }

    @Test fun predictionConfirmedByPatch() {
        connect()
        val seq = client.act(7, 2, ActionType.ACTION_TYPE_PRESS, nowMs = 30)!!
        val node = client.models[7]!![2]!!
        assertEquals(true, client.displayedOn(7, node))                // flipped instantly
        val sent = fromClient.feed(client.outgoing.drain()).single() as Message.OfAction
        assertEquals(seq, sent.action.seq); assertEquals(1, sent.action.rev)
        host.sendFast(FastLane(ack = Ack(seq = seq, status = AckStatus.ACK_STATUS_OK)))
        host.sendPatch(Patch(window_id = 7, base_rev = 1, rev = 2, ops = listOf(Op(update = Node(id = 2, on = true))), acked_seqs = listOf(seq)))
        pump(60)
        assertEquals(0, client.pendingPredictions); assertEquals(true, client.displayedOn(7, node))
        client.tick(5000); assertTrue(rollbacks.isEmpty())
    }

    @Test fun rejectedActionRollsBack() {
        connect()
        val seq = client.act(7, 2, ActionType.ACTION_TYPE_PRESS, nowMs = 30)!!
        host.sendFast(FastLane(ack = Ack(seq = seq, status = AckStatus.ACK_STATUS_TARGET_GONE)))
        pump(40)
        assertEquals(listOf(seq), rollbacks); assertEquals(false, client.displayedOn(7, client.models[7]!![2]!!))
    }

    @Test fun unconfirmedPredictionTimesOut() {
        connect()
        val seq = client.act(7, 2, ActionType.ACTION_TYPE_PRESS, nowMs = 30)!!
        client.tick(400); assertTrue(rollbacks.isEmpty())
        client.tick(600); assertEquals(listOf(seq), rollbacks)
    }

    @Test fun gapAsksForResyncAndHeartbeatStalls() {
        connect()
        host.sendPatch(Patch(window_id = 7, base_rev = 5, rev = 6))
        val out = pump(40)
        assertEquals(7, (out.single() as Message.OfControl).control.resync!!.window_id)
        client.tick(1000)
        val ping = (fromClient.feed(client.outgoing.drain()).single() as Message.OfControl).control.ping
        assertNotNull(ping)
        client.tick(3500); assertEquals(SessionState.STALLED, client.state)
        host.sendControl(ControlLane(pong = Pong(t0_client_us = ping.t0_client_us)))
        pump(3600); assertEquals(SessionState.CONNECTED, client.state); assertEquals(2600, client.rttMs)
    }

    // ---------- Resume (D33) ----------

    /** Connects with a resume token in the Welcome, then drops: the next Hello offers it. */
    private fun connectThenDrop(): Message.OfControl {
        connect(token = "token-1")
        host.sendPatch(Patch(window_id = 7, base_rev = 1, rev = 2, ops = listOf(Op(update = Node(id = 2, label = "Later")))))
        pump(40)
        client.start(1000)   // reconnect
        return fromClient.feed(client.outgoing.drain()).single() as Message.OfControl
    }

    @Test fun reconnectOffersTokenAndRevisions() {
        val hello = connectThenDrop().control.hello!!
        assertEquals("token-1", hello.resume_token.utf8())
        assertEquals(listOf(7 to 2), hello.revs.map { it.window_id to it.rev })
        assertEquals(SessionState.HANDSHAKING, client.state)
    }

    @Test fun resumedSessionKeepsWindowsAndTakesReplayedPatches() {
        connectThenDrop()
        host.sendControl(ControlLane(welcome = Welcome(protocol = ProtocolVersion(1, 0), start = SessionStart.SESSION_START_RESUMED, resume_token = "token-2".encodeUtf8())))
        host.sendControl(ControlLane(window_list = WindowList(listOf(WindowInfo(window_id = 7, app_name = "Notes")))))
        host.sendPatch(Patch(window_id = 7, base_rev = 2, rev = 3, ops = listOf(Op(update = Node(id = 2, on = true)))))
        val out = pump(1100)
        assertTrue(client.resumed)
        assertTrue(out.none { it is Message.OfControl && it.control.subscribe != null })   // the host kept the subscription
        assertEquals(3, client.models[7]!!.rev)
        assertEquals("Later", client.models[7]!![2]!!.label)
        client.start(2000)
        assertEquals("token-2", (fromClient.feed(client.outgoing.drain()).single() as Message.OfControl).control.hello!!.resume_token.utf8())
    }

    @Test fun newSessionAfterReconnectStartsOver() {
        connectThenDrop()
        host.sendControl(ControlLane(welcome = Welcome(protocol = ProtocolVersion(1, 0), start = SessionStart.SESSION_START_NEW)))
        host.sendControl(ControlLane(window_list = WindowList(listOf(WindowInfo(window_id = 7, app_name = "Notes")))))
        val out = pump(1100)
        assertTrue(!client.resumed)
        assertEquals(null, client.models[7])                                                 // old model gone
        assertEquals(7, out.filterIsInstance<Message.OfControl>().single { it.control.subscribe != null }.control.subscribe!!.window_id)
    }
}
