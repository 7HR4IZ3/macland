package dev.macland.core.protocol

/** Splits a message for a chunked lane into ≤ [maxChunk]-byte frames (D29). */
fun chunk(lane: Lane, messageId: Long, message: ByteArray, maxChunk: Int = ProtocolInfo.MAX_CHUNK_BYTES): List<Frame> {
    require(lane.chunked)
    if (message.isEmpty()) return listOf(Frame(lane, message, messageId, 0, true))
    val count = (message.size + maxChunk - 1) / maxChunk
    return List(count) { i ->
        val from = i * maxChunk
        Frame(lane, message.copyOfRange(from, minOf(message.size, from + maxChunk)), messageId, i, i == count - 1)
    }
}

/**
 * Puts chunked messages back together. Chunks of one message arrive in order (TCP) but may be
 * interleaved with other messages and lanes. Whole messages on unchunked lanes pass straight through.
 */
class Reassembler(private val maxMessageBytes: Int = ProtocolInfo.MAX_MESSAGE_BYTES) {
    private class Partial(var next: Int) { val out = ByteWriter(ProtocolInfo.MAX_CHUNK_BYTES) }
    private val partials = HashMap<Long, Partial>()

    private fun key(lane: Lane, id: Long) = (lane.id.toLong() shl 56) or id

    /** Returns the complete message, or null while more chunks are expected. */
    fun accept(frame: Frame): ByteArray? {
        if (!frame.lane.chunked) return frame.payload
        if (frame.messageId >= (1L shl 56)) throw ProtocolException("message id too large")
        val k = key(frame.lane, frame.messageId)
        val p = partials[k] ?: run {
            if (frame.chunkIndex != 0) throw ProtocolException("chunk ${frame.chunkIndex} without chunk 0")
            Partial(0).also { if (!frame.last) partials[k] = it }
        }
        if (frame.chunkIndex != p.next) throw ProtocolException("chunk ${frame.chunkIndex}, expected ${p.next}")
        p.next++
        if (p.out.size + frame.payload.size > maxMessageBytes) throw ProtocolException("message too large")
        p.out.bytes(frame.payload)
        if (!frame.last) return null
        partials.remove(k)
        return p.out.toByteArray()
    }

    /** Drops a partly received message (e.g. a cancelled blob). */
    fun cancel(lane: Lane, messageId: Long) { partials.remove(key(lane, messageId)) }

    val pendingMessages: Int get() = partials.size
}
