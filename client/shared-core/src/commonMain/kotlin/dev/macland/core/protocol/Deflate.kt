package dev.macland.core.protocol

/** Raw DEFLATE (RFC 1951), as used for snapshots. Host: Compression framework (COMPRESSION_ZLIB). */
internal expect object Deflate {
    fun compress(data: ByteArray): ByteArray
    /** [size] is the exact uncompressed size (sent ahead of the data); anything else is an error. */
    fun decompress(data: ByteArray, size: Int): ByteArray
}
