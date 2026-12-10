package dev.macland.core

import dev.macland.core.platform.Services
import dev.macland.core.scene.Pose
import dev.macland.core.scene.SceneList

/**
 * Entry point for native apps (D99, D100).
 *
 * Native code creates one instance with its [Services], then calls [frame] from its display
 * callback and renders the returned [SceneList] on its own thread.
 */
class MacLandCore(private val services: Services) {

    /** Called once per display frame. Returns a read-only scene list for the renderer. */
    fun frame(timeNanos: Long, pose: Pose): SceneList =
        SceneList(panels = emptyList(), reticle = null, environmentId = 0)
}
