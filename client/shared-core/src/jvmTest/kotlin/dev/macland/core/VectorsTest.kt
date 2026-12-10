package dev.macland.core

import dev.macland.core.protocol.Frame
import dev.macland.core.protocol.FrameDecoder
import dev.macland.core.protocol.Lane
import dev.macland.core.protocol.Message
import dev.macland.core.protocol.Messages
import dev.macland.proto.v1.SnapshotLane
import java.io.File
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals

/** fixtures/frames/v1.txt: the same vectors the Swift host tests use, so both framings agree byte for byte. */
class VectorsTest {
    private val repo = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "fixtures/frames/v1.txt").exists() }
    private fun hex(s: String) = if (s == "-") ByteArray(0) else s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private val lines = File(repo, "fixtures/frames/v1.txt").readLines().filter { it.isNotBlank() && !it.startsWith("#") }.map { it.split(" ") }

    @Test fun framesMatch() {
        val frames = lines.filter { it[0] == "frame" }
        assertEquals(7, frames.size)
        for (v in frames) {
            val f = Frame(Lane.of(v[1].toInt())!!, hex(v[5]), v[2].toLong(), v[3].toInt(), v[4] == "1")
            assertContentEquals(hex(v[6]), f.encode(), "encode ${v.joinToString(" ")}")
            val back = FrameDecoder().feed(hex(v[6])).single()
            assertEquals(f.messageId, back.messageId); assertEquals(f.chunkIndex, back.chunkIndex); assertEquals(f.last, back.last)
            assertContentEquals(f.payload, back.payload)
        }
    }

    @Test fun compressedSnapshotDecodes() {
        val bytes = hex(lines.single { it[0] == "snapshot" }[1])
        val golden = SnapshotLane.ADAPTER.decode(File(repo, "fixtures/golden/v1.0/snapshot_small.bin").readBytes()).snapshot!!
        assertEquals(golden, (Messages.decode(Lane.SNAPSHOT, bytes) as Message.OfSnapshot).snapshot)
        // And our own encoding round-trips.
        assertEquals(golden, (Messages.decode(Lane.SNAPSHOT, Messages.encodeSnapshot(golden)) as Message.OfSnapshot).snapshot)
    }
}
