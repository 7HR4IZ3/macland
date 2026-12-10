package dev.macland.core.platform

import dev.macland.core.scene.Pose
import dev.macland.core.scene.SceneList

/*
 * Native services, implemented in Swift (iOS) or Android Kotlin and passed in at startup (D99).
 * Signatures are a first cut: they'll firm up as each phase implements them.
 */

/** Raw TLS byte stream to the host (D28). */
interface BytePipe {
    fun connect(host: String, port: Int, pinnedCertSha256: ByteArray, events: BytePipeEvents)
    fun send(bytes: ByteArray)
    fun close()
}

interface BytePipeEvents {
    fun onConnected()
    fun onBytes(bytes: ByteArray)
    fun onClosed(reason: String?)
}

/** Device key and pinned host certificates (D79). */
interface KeyStore {
    fun devicePublicKey(): ByteArray
    fun sign(data: ByteArray): ByteArray
    fun pinnedHostCert(hostId: String): ByteArray?
    fun pinHostCert(hostId: String, certSha256: ByteArray)
    fun forgetHost(hostId: String)
}

/** Head pose for a given time, and recentering. */
interface HeadTracker {
    fun pose(atTimeNanos: Long): Pose
    fun recenter()
}

/** A texture per panel for Compose to draw into (spike S2). */
interface PanelSurfaces {
    fun create(panelId: Int, widthPx: Int, heightPx: Int): Long  // native texture handle
    fun resize(panelId: Int, widthPx: Int, heightPx: Int)
    fun release(panelId: Int)
}

/** Draws a scene list (Metal on iOS, GLES on Android). */
interface Renderer {
    fun render(scene: SceneList)
}

/** Clickers, volume keys and the recenter chord (D63, D69). */
interface ButtonInput {
    fun setListener(listener: ButtonListener?)
}

interface ButtonListener {
    fun onClick()
    fun onRecenterChord()
}

/** On-device speech to text (D66). */
interface Dictation {
    fun start(listener: DictationListener)
    fun stop()
}

interface DictationListener {
    fun onPartial(text: String)
    fun onFinal(text: String)
    fun onError(message: String)
}

/** Thermal state (D52): 0 nominal … 3 critical. */
interface Thermal {
    fun level(): Int
}

/** Cinema: device photos and videos (D86). */
interface MediaLibrary {
    fun items(offset: Int, limit: Int): List<MediaItem>
}

data class MediaItem(val id: String, val isVideo: Boolean, val durationMs: Long, val projection: String)

interface VideoPlayer {
    fun open(itemId: String): Long  // native texture handle the player renders into
    fun play()
    fun pause()
    fun seek(positionMs: Long)
    fun close()
}

/** Interruptions such as calls (D89). */
interface Lifecycle {
    fun setListener(listener: LifecycleListener?)
}

interface LifecycleListener {
    fun onInterrupted()
    fun onResumed()
}

/** Everything native code provides, passed to [dev.macland.core.MacLandCore] at startup. */
class Services(
    val bytePipe: BytePipe,
    val keyStore: KeyStore,
    val headTracker: HeadTracker,
    val panelSurfaces: PanelSurfaces,
    val buttonInput: ButtonInput,
    val dictation: Dictation,
    val thermal: Thermal,
    val mediaLibrary: MediaLibrary,
    val videoPlayer: VideoPlayer,
    val lifecycle: Lifecycle,
)
