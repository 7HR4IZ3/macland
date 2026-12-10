package dev.macland.core.protocol

/** Frame lanes, highest priority first (D29, lanes.proto). */
enum class Lane(val id: Int) {
    ACTION(0),
    FAST(1),
    CONTROL(2),
    PATCH(3),
    SNAPSHOT(4),
    BLOB(5);

    /** Snapshots and blobs may be split into ≤ 16 KB chunks (D29). */
    val chunked: Boolean get() = this == SNAPSHOT || this == BLOB

    companion object {
        fun of(id: Int): Lane? = entries.firstOrNull { it.id == id }
    }
}

/** Protocol version spoken by this build (D96). */
object ProtocolInfo {
    const val MAJOR = 1
    const val MINOR = 0
    const val MAX_CHUNK_BYTES = 16 * 1024
}
