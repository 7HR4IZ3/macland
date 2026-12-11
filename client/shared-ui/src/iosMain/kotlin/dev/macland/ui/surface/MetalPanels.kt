package dev.macland.ui.surface

import androidx.compose.runtime.Composable
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.graphics.asComposeCanvas
import androidx.compose.ui.platform.FrameRecomposer
import androidx.compose.ui.platform.registerSkikoComposeImplementation
import androidx.compose.ui.scene.CanvasLayersComposeScene
import androidx.compose.ui.scene.ComposeScene
import androidx.compose.ui.scene.SingleComposeSceneRenderingScope
import androidx.compose.ui.scene.hasInvalidations
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntSize
import kotlinx.cinterop.ExperimentalForeignApi
import kotlinx.cinterop.objcPtr
import kotlinx.coroutines.Dispatchers
import org.jetbrains.skia.BackendRenderTarget
import org.jetbrains.skia.ColorSpace
import org.jetbrains.skia.DirectContext
import org.jetbrains.skia.Surface
import org.jetbrains.skia.SurfaceColorFormat
import org.jetbrains.skia.SurfaceOrigin
import platform.Metal.MTLCommandQueueProtocol
import platform.Metal.MTLDeviceProtocol
import platform.Metal.MTLTextureProtocol
import kotlin.time.TimeSource

// Panel surfaces on iOS (D47, spike S2): Compose draws each panel straight into a Metal texture the
// renderer owns. Skia wraps the MTLTexture as its render target, so there is no offscreen copy.
// One Skia DirectContext shares the app's MTLDevice and command queue with the scene renderer.

/** Shared by every panel: one Skia GPU context on the renderer's device and queue. */
@OptIn(ExperimentalForeignApi::class, InternalComposeUiApi::class)
class MetalPanelContext(device: MTLDeviceProtocol, queue: MTLCommandQueueProtocol) {
    internal val skia: DirectContext = DirectContext.makeMetal(device.objcPtr(), queue.objcPtr())

    init {
        // Compose's own UIViewController does this at startup; offscreen scenes must do it themselves.
        registerSkikoComposeImplementation()
    }

    /** Blocks until the GPU has finished everything submitted so far (for measurements). */
    fun finishGpuWork() = skia.submit(syncCpu = true)

    fun close() = skia.close()
}

/**
 * One panel: a Compose scene that renders into whichever of its textures the renderer passes in.
 * [render] only draws when the content changed since the last draw into that texture.
 */
@OptIn(InternalComposeUiApi::class, ExperimentalForeignApi::class)
class MetalPanel(
    private val context: MetalPanelContext,
    val widthPx: Int,
    val heightPx: Int,
    density: Float,
    content: @Composable () -> Unit,
) {
    private var dirty = true
    private val frameRecomposer = FrameRecomposer(Dispatchers.Main, invalidate = { dirty = true })
    private val scene: ComposeScene = CanvasLayersComposeScene(
        frameRecomposer = frameRecomposer,
        density = Density(density),
        size = IntSize(widthPx, heightPx),
        invalidateLayout = { dirty = true },
        invalidateDraw = { dirty = true },
    ).also { it.setContent(content = content) }
    private val rendering = SingleComposeSceneRenderingScope(scheduleFrame = { dirty = true })

    // One Skia surface per texture we have drawn into (two per panel, D47), keyed by the texture.
    private val surfaces = HashMap<Long, Surface>()

    /** Time spent in the last [render] that drew (recompose + layout + record + flush), in ms. */
    var lastDrawMs = 0.0
        private set

    /** True when the panel needs drawing (content changed). */
    val needsDraw: Boolean get() {
        Snapshot.sendApplyNotifications()
        return dirty || frameRecomposer.hasPendingWork() || scene.hasInvalidations()
    }

    /**
     * Draws the panel into [texture] (the renderer's back texture for this panel) if its content
     * changed since the last draw. Returns true when it drew; the renderer then shows that texture.
     */
    fun render(texture: MTLTextureProtocol, nanoTime: Long): Boolean {
        if (!needsDraw) return false
        val key = texture.objcPtr().toLong()
        val start = TimeSource.Monotonic.markNow()
        val surface = surfaces.getOrPut(key) {
            val target = BackendRenderTarget.makeMetal(widthPx, heightPx, texture.objcPtr())
            Surface.makeFromBackendRenderTarget(
                context.skia, target, SurfaceOrigin.TOP_LEFT, SurfaceColorFormat.BGRA_8888, ColorSpace.sRGB,
            ) ?: error("Skia could not wrap the panel texture")
        }
        dirty = false
        surface.canvas.clear(0)
        with(rendering) { scene.render(frameRecomposer, surface.canvas.asComposeCanvas(), nanoTime) }
        surface.flushAndSubmit()
        lastDrawMs = start.elapsedNow().inWholeMicroseconds / 1000.0
        return true
    }

    fun close() {
        scene.close()
        frameRecomposer.close()
        surfaces.values.forEach { it.close() }
        surfaces.clear()
    }
}
