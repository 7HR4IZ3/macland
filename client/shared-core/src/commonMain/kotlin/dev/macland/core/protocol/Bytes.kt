package dev.macland.core.protocol

/** Thrown for malformed input from the other side. The session drops the connection (never crashes). */
class ProtocolException(message: String, cause: Throwable? = null) : Exception(message, cause)

/** Growable byte buffer with protobuf-style unsigned varints. */
class ByteWriter(initialCapacity: Int = 64) {
    private var buf = ByteArray(initialCapacity.coerceAtLeast(16))
    var size = 0
        private set

    private fun ensure(extra: Int) {
        if (size + extra <= buf.size) return
        var cap = buf.size * 2
        while (cap < size + extra) cap *= 2
        buf = buf.copyOf(cap)
    }

    fun byte(b: Int): ByteWriter { ensure(1); buf[size++] = b.toByte(); return this }

    fun bytes(b: ByteArray, offset: Int = 0, length: Int = b.size - offset): ByteWriter {
        ensure(length); b.copyInto(buf, size, offset, offset + length); size += length; return this
    }

    fun varint(value: Long): ByteWriter {
        require(value >= 0) { "varints here are unsigned" }
        var v = value
        while (v >= 0x80) { byte(((v and 0x7F) or 0x80).toInt()); v = v ushr 7 }
        return byte(v.toInt())
    }

    fun toByteArray(): ByteArray = buf.copyOf(size)
}

object Varint {
    fun size(value: Long): Int { var v = value; var n = 1; while (v >= 0x80) { v = v ushr 7; n++ }; return n }

    /**
     * Reads a varint from [buf] at [pos] (exclusive [limit]).
     * Returns the value and the position after it, or null if more bytes are needed.
     * Throws on varints longer than 9 bytes (values ≥ 2^63 are never valid here).
     */
    fun read(buf: ByteArray, pos: Int, limit: Int): Pair<Long, Int>? {
        var result = 0L
        var shift = 0
        var p = pos
        while (p < limit) {
            val b = buf[p++].toInt() and 0xFF
            result = result or ((b and 0x7F).toLong() shl shift)
            if (b and 0x80 == 0) return result to p
            shift += 7
            if (shift >= 63) throw ProtocolException("varint too long")
        }
        return null
    }
}
