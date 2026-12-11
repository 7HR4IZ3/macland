package dev.macland.core.protocol

/**
 * Outgoing queue with strict lane priority (D29): the next frame always comes from the highest-priority
 * non-empty lane. Big messages on lanes 4–5 are split into 16 KB chunks, so an action waits behind
 * at most one chunk.
 */
class LaneScheduler(private val maxChunk: Int = ProtocolInfo.MAX_CHUNK_BYTES) {
    private val queues = Array(Lane.entries.size) { ArrayDeque<Frame>() }
    private val queuedBytes = LongArray(Lane.entries.size)
    private var nextMessageId = 1L

    /** Queues a message; returns its message id on chunked lanes (0 otherwise). */
    fun send(lane: Lane, message: ByteArray): Long {
        val q = queues[lane.ordinal]
        return if (lane.chunked) {
            val id = nextMessageId++
            chunk(lane, id, message, maxChunk).forEach { q.addLast(it) }
            queuedBytes[lane.ordinal] += message.size.toLong()
            id
        } else {
            q.addLast(Frame(lane, message))
            queuedBytes[lane.ordinal] += message.size.toLong()
            0L
        }
    }

    /** Next frame to write, or null if nothing is queued. */
    fun poll(): Frame? {
        for (lane in Lane.entries) {
            val f = queues[lane.ordinal].removeFirstOrNull() ?: continue
            queuedBytes[lane.ordinal] -= f.payload.size.toLong()
            return f
        }
        return null
    }

    /**
     * Drops a queued message that hasn't started sending (blobs for panels that left view, D31).
     * A message already partly sent is left to finish, so the receiver never holds a dangling partial.
     */
    fun cancel(lane: Lane, messageId: Long): Boolean {
        val q = queues[lane.ordinal]
        val first = q.indexOfFirst { it.messageId == messageId }
        if (first < 0 || q[first].chunkIndex != 0) return false
        val removed = q.filter { it.messageId == messageId }
        q.removeAll { it.messageId == messageId }
        queuedBytes[lane.ordinal] -= removed.sumOf { it.payload.size.toLong() }
        return true
    }

    fun queuedBytes(lane: Lane): Long = queuedBytes[lane.ordinal]

    /** Drops everything queued (a new connection starts with a clean stream). */
    fun clear() { queues.forEach { it.clear() }; queuedBytes.fill(0) }
    val isEmpty: Boolean get() = queues.all { it.isEmpty() }

    /** Encodes and removes everything queued, in priority order (convenient for blocking writers). */
    fun drain(): ByteArray {
        val out = ByteWriter(4096)
        while (true) { (poll() ?: break).encode(out) }
        return out.toByteArray()
    }
}
