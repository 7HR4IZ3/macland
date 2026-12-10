package dev.macland.core.protocol

/**
 * One frame on the wire (D28–D29, docs/channels.md):
 *
 * ```
 * varint  length        of everything after this field
 * uint8   lane
 * varint  message_id    chunked lanes (4, 5) only
 * varint  chunk         chunked lanes only: index << 1 | last
 * bytes   payload       a whole message, or one chunk of one
 * ```
 */
class Frame(
    val lane: Lane,
    val payload: ByteArray,
    val messageId: Long = 0,
    val chunkIndex: Int = 0,
    val last: Boolean = true,
) {
    init {
        require(messageId >= 0 && chunkIndex >= 0)
        require(lane.chunked || (messageId == 0L && chunkIndex == 0 && last)) { "lane ${lane.id} is not chunked" }
    }

    fun encode(out: ByteWriter = ByteWriter(payload.size + 16)): ByteWriter {
        val chunkField = (chunkIndex.toLong() shl 1) or (if (last) 1L else 0L)
        val bodySize = 1 + payload.size + if (lane.chunked) Varint.size(messageId) + Varint.size(chunkField) else 0
        out.varint(bodySize.toLong()).byte(lane.id)
        if (lane.chunked) out.varint(messageId).varint(chunkField)
        return out.bytes(payload)
    }

    fun encode(): ByteArray = encode(ByteWriter(payload.size + 16)).toByteArray()

    override fun toString() = "Frame(lane=${lane.id}, msg=$messageId, chunk=$chunkIndex, last=$last, ${payload.size} B)"
}

/**
 * Incremental frame parser. Feed it bytes as they arrive (any split); it returns complete frames.
 * Malformed input throws [ProtocolException]; the caller closes the connection.
 */
class FrameDecoder(private val maxFrameBytes: Int = ProtocolInfo.MAX_FRAME_BYTES) {
    private var buf = ByteArray(8 * 1024)
    private var start = 0
    private var end = 0

    fun feed(data: ByteArray, offset: Int = 0, length: Int = data.size - offset): List<Frame> {
        append(data, offset, length)
        val frames = ArrayList<Frame>()
        while (true) {
            val (len, bodyStart) = Varint.read(buf, start, end) ?: break
            if (len < 1 || len > maxFrameBytes) throw ProtocolException("bad frame length $len")
            val bodyEnd = bodyStart + len.toInt()
            if (bodyEnd > end) break
            frames += parseBody(bodyStart, bodyEnd)
            start = bodyEnd
        }
        if (start == end) { start = 0; end = 0 }
        return frames
    }

    /** Bytes received but not yet part of a complete frame. */
    val buffered: Int get() = end - start

    private fun parseBody(from: Int, to: Int): Frame {
        val laneId = buf[from].toInt() and 0xFF
        val lane = Lane.of(laneId) ?: throw ProtocolException("unknown lane $laneId")
        var p = from + 1
        var messageId = 0L
        var chunkIndex = 0
        var last = true
        if (lane.chunked) {
            val id = Varint.read(buf, p, to) ?: throw ProtocolException("truncated message id")
            messageId = id.first; p = id.second
            val chunk = Varint.read(buf, p, to) ?: throw ProtocolException("truncated chunk field")
            if (chunk.first ushr 1 > Int.MAX_VALUE) throw ProtocolException("chunk index too large")
            chunkIndex = (chunk.first ushr 1).toInt(); last = chunk.first and 1L == 1L; p = chunk.second
        }
        return Frame(lane, buf.copyOfRange(p, to), messageId, chunkIndex, last)
    }

    private fun append(data: ByteArray, offset: Int, length: Int) {
        if (end + length > buf.size) {
            val live = end - start
            if (live + length <= buf.size) { buf.copyInto(buf, 0, start, end) }
            else {
                var cap = buf.size
                while (cap < live + length) cap *= 2
                buf = buf.copyOfRange(start, end).copyOf(cap)
            }
            start = 0; end = live
        }
        data.copyInto(buf, end, offset, offset + length)
        end += length
    }
}
