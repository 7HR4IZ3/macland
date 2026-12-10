package dev.macland.core

import dev.macland.core.protocol.ByteWriter
import dev.macland.core.protocol.Frame
import dev.macland.core.protocol.FrameDecoder
import dev.macland.core.protocol.Lane
import dev.macland.core.protocol.LaneScheduler
import dev.macland.core.protocol.ProtocolException
import dev.macland.core.protocol.Reassembler
import dev.macland.core.protocol.Varint
import dev.macland.core.protocol.chunk
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

class FramingTest {
    @Test fun varintsRoundTrip() {
        for (v in listOf(0L, 1L, 127L, 128L, 300L, 16_383L, 16_384L, Int.MAX_VALUE.toLong(), 1L shl 40)) {
            val b = ByteWriter().varint(v).toByteArray()
            assertEquals(Varint.size(v), b.size)
            assertEquals(v to b.size, Varint.read(b, 0, b.size))
        }
        assertNull(Varint.read(byteArrayOf(0x80.toByte()), 0, 1))
    }

    @Test fun knownEncodings() {
        // Shared with the Swift host: fixtures/frames/v1.json has the same vectors.
        assertContentEquals(byteArrayOf(4, 2, 1, 2, 3), Frame(Lane.CONTROL, byteArrayOf(1, 2, 3)).encode())
        assertContentEquals(byteArrayOf(5, 4, 7, 1, 9, 9), Frame(Lane.SNAPSHOT, byteArrayOf(9, 9), messageId = 7, chunkIndex = 0, last = true).encode())
        assertContentEquals(byteArrayOf(4, 5, 7, 4, 9), Frame(Lane.BLOB, byteArrayOf(9), messageId = 7, chunkIndex = 2, last = false).encode())
    }

    @Test fun decoderHandlesAnySplit() {
        val frames = listOf(
            Frame(Lane.ACTION, byteArrayOf(1)),
            Frame(Lane.SNAPSHOT, ByteArray(20_000) { it.toByte() }, 3, 0, false),
            Frame(Lane.PATCH, ByteArray(300) { 7 }),
            Frame(Lane.SNAPSHOT, ByteArray(5) { 1 }, 3, 1, true),
        )
        val stream = ByteWriter().also { w -> frames.forEach { it.encode(w) } }.toByteArray()
        val rnd = Random(42)
        repeat(50) {
            val d = FrameDecoder(); val got = ArrayList<Frame>(); var i = 0
            while (i < stream.size) { val n = rnd.nextInt(1, 2000).coerceAtMost(stream.size - i); got += d.feed(stream, i, n); i += n }
            assertEquals(frames.size, got.size)
            frames.zip(got).forEach { (a, b) ->
                assertEquals(a.lane, b.lane); assertEquals(a.messageId, b.messageId); assertEquals(a.chunkIndex, b.chunkIndex); assertEquals(a.last, b.last)
                assertContentEquals(a.payload, b.payload)
            }
            assertEquals(0, d.buffered)
        }
    }

    @Test fun malformedInputThrows() {
        assertFailsWith<ProtocolException> { FrameDecoder().feed(byteArrayOf(2, 9, 0)) }            // unknown lane
        assertFailsWith<ProtocolException> { FrameDecoder().feed(byteArrayOf(0)) }                   // empty frame
        assertFailsWith<ProtocolException> { FrameDecoder(maxFrameBytes = 10).feed(byteArrayOf(50)) } // too big
        assertFailsWith<ProtocolException> { FrameDecoder().feed(byteArrayOf(2, 4, 0x80.toByte())) } // truncated header
    }

    @Test fun fuzzNeverCrashes() {
        val rnd = Random(7)
        repeat(2000) {
            val junk = ByteArray(rnd.nextInt(0, 64)) { rnd.nextInt(256).toByte() }
            try { val r = Reassembler(); FrameDecoder(maxFrameBytes = 1 shl 16).feed(junk).forEach { r.accept(it) } } catch (_: ProtocolException) {}
        }
    }

    @Test fun chunkingAndReassembly() {
        val msg = ByteArray(40_000) { (it * 31).toByte() }
        val parts = chunk(Lane.BLOB, 5, msg, maxChunk = 16_384)
        assertEquals(3, parts.size); assertTrue(parts.last().last)
        val r = Reassembler()
        assertNull(r.accept(parts[0])); assertNull(r.accept(parts[1]))
        assertContentEquals(msg, r.accept(parts[2]))
        assertEquals(0, r.pendingMessages)
        assertFailsWith<ProtocolException> { Reassembler().accept(parts[1]) }   // missing chunk 0
        val r2 = Reassembler(); r2.accept(parts[0])
        assertFailsWith<ProtocolException> { r2.accept(parts[2]) }               // gap
    }

    @Test fun schedulerPutsActionsBetweenChunks() {
        val s = LaneScheduler(maxChunk = 1000)
        s.send(Lane.SNAPSHOT, ByteArray(3500))
        s.poll().let { assertEquals(Lane.SNAPSHOT, it!!.lane); assertEquals(0, it.chunkIndex) }
        s.send(Lane.ACTION, byteArrayOf(1))
        s.send(Lane.CONTROL, byteArrayOf(2))
        assertEquals(Lane.ACTION, s.poll()!!.lane)    // an action waits behind at most one chunk
        assertEquals(Lane.CONTROL, s.poll()!!.lane)
        assertEquals(1, s.poll()!!.chunkIndex)
    }

    @Test fun cancelOnlyUnstartedMessages() {
        val s = LaneScheduler(maxChunk = 10)
        val a = s.send(Lane.BLOB, ByteArray(30)); val b = s.send(Lane.BLOB, ByteArray(30))
        s.poll()                                      // first chunk of a is out
        assertTrue(!s.cancel(Lane.BLOB, a))
        assertTrue(s.cancel(Lane.BLOB, b))
        var n = 0; while (s.poll() != null) n++
        assertEquals(2, n)                            // the rest of a only
        assertEquals(0L, s.queuedBytes(Lane.BLOB))
    }
}
