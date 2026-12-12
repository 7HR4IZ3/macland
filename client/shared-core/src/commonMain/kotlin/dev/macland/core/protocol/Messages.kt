package dev.macland.core.protocol

import dev.macland.proto.v1.Action
import dev.macland.proto.v1.ActionLane
import dev.macland.proto.v1.Blob
import dev.macland.proto.v1.BlobLane
import dev.macland.proto.v1.ControlLane
import dev.macland.proto.v1.FastLane
import dev.macland.proto.v1.Patch
import dev.macland.proto.v1.PatchLane
import dev.macland.proto.v1.Snapshot
import dev.macland.proto.v1.SnapshotLane
import dev.macland.proto.v1.VideoFrame
import dev.macland.proto.v1.VideoLane

/** A decoded message, by lane. */
sealed class Message {
    class OfAction(val action: Action) : Message()
    class OfFast(val fast: FastLane) : Message()
    class OfControl(val control: ControlLane) : Message()
    class OfPatch(val patch: Patch) : Message()
    class OfSnapshot(val snapshot: Snapshot) : Message()
    class OfBlob(val blob: Blob) : Message()
    class OfVideo(val frame: VideoFrame) : Message()
}

/**
 * Lane envelopes (lanes.proto). Snapshots are deflate-compressed on the wire (D29):
 * `varint raw_length` followed by raw DEFLATE (RFC 1951) of the encoded `SnapshotLane`.
 */
object Messages {
    fun decode(lane: Lane, bytes: ByteArray): Message = try {
        when (lane) {
            Lane.ACTION -> Message.OfAction(ActionLane.ADAPTER.decode(bytes).action ?: throw ProtocolException("empty action"))
            Lane.FAST -> Message.OfFast(FastLane.ADAPTER.decode(bytes))
            Lane.CONTROL -> Message.OfControl(ControlLane.ADAPTER.decode(bytes))
            Lane.PATCH -> Message.OfPatch(PatchLane.ADAPTER.decode(bytes).patch ?: throw ProtocolException("empty patch"))
            Lane.SNAPSHOT -> Message.OfSnapshot(SnapshotLane.ADAPTER.decode(inflate(bytes)).snapshot ?: throw ProtocolException("empty snapshot"))
            Lane.BLOB -> Message.OfBlob(BlobLane.ADAPTER.decode(bytes).blob ?: throw ProtocolException("empty blob"))
            Lane.VIDEO -> Message.OfVideo(VideoLane.ADAPTER.decode(bytes).frame ?: throw ProtocolException("empty video frame"))
        }
    } catch (e: ProtocolException) { throw e } catch (e: Exception) { throw ProtocolException("undecodable lane ${lane.id} message", e) }

    fun encodeSnapshot(s: Snapshot): ByteArray {
        val raw = SnapshotLane.ADAPTER.encode(SnapshotLane(snapshot = s))
        val packed = Deflate.compress(raw)
        return ByteWriter(packed.size + 5).varint(raw.size.toLong()).bytes(packed).toByteArray()
    }

    private fun inflate(bytes: ByteArray): ByteArray {
        val (len, at) = Varint.read(bytes, 0, bytes.size) ?: throw ProtocolException("truncated snapshot")
        if (len > ProtocolInfo.MAX_MESSAGE_BYTES) throw ProtocolException("snapshot too large")
        return Deflate.decompress(bytes.copyOfRange(at, bytes.size), len.toInt())
    }
}

fun LaneScheduler.sendAction(a: Action) = send(Lane.ACTION, ActionLane.ADAPTER.encode(ActionLane(action = a)))
fun LaneScheduler.sendFast(m: FastLane) = send(Lane.FAST, FastLane.ADAPTER.encode(m))
fun LaneScheduler.sendControl(m: ControlLane) = send(Lane.CONTROL, ControlLane.ADAPTER.encode(m))
fun LaneScheduler.sendPatch(p: Patch) = send(Lane.PATCH, PatchLane.ADAPTER.encode(PatchLane(patch = p)))
fun LaneScheduler.sendSnapshot(s: Snapshot) = send(Lane.SNAPSHOT, Messages.encodeSnapshot(s))
fun LaneScheduler.sendBlob(b: Blob) = send(Lane.BLOB, BlobLane.ADAPTER.encode(BlobLane(blob = b)))
fun LaneScheduler.sendVideo(f: VideoFrame) = send(Lane.VIDEO, VideoLane.ADAPTER.encode(VideoLane(frame = f)))

/** Frames → whole messages for one connection: decoder + reassembler + lane decode. */
class MessageReader {
    private val frames = FrameDecoder()
    private val chunks = Reassembler()

    fun feed(data: ByteArray, offset: Int = 0, length: Int = data.size - offset): List<Message> =
        frames.feed(data, offset, length).mapNotNull { f -> chunks.accept(f)?.let { Messages.decode(f.lane, it) } }
}
