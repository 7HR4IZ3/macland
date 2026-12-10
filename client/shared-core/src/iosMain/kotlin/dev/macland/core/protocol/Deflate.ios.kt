package dev.macland.core.protocol

// The iOS client arrives in Phase 3; it will use the Compression framework (COMPRESSION_ZLIB = raw DEFLATE),
// matching the host. Until then the iOS build compiles but can't open snapshots.
internal actual object Deflate {
    actual fun compress(data: ByteArray): ByteArray = throw UnsupportedOperationException("snapshot compression on iOS: Phase 3")
    actual fun decompress(data: ByteArray, size: Int): ByteArray = throw UnsupportedOperationException("snapshot decompression on iOS: Phase 3")
}
