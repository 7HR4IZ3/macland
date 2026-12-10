package dev.macland.core.scene

/** Head pose: position in metres, orientation as a unit quaternion. */
data class Pose(
    val x: Float = 0f, val y: Float = 0f, val z: Float = 0f,
    val qx: Float = 0f, val qy: Float = 0f, val qz: Float = 0f, val qw: Float = 1f,
)

/** Where a drawable lives (D40). */
enum class Layer { WORLD, USER, HEAD }

/** One panel to draw: a textured quad or curved strip. */
data class PanelDraw(
    val panelId: Int,
    val layer: Layer,
    val pose: Pose,              // panel centre in world space
    val widthM: Float,
    val heightM: Float,
    val curvatureRadiusM: Float, // 0 = flat
    val textureHandle: Long,
    val opacity: Float = 1f,
    val cornerRadiusM: Float = 0f,
)

data class Reticle(val pose: Pose, val dwellProgress: Float, val tool: Int)

/**
 * Everything the native renderer draws in one frame (D47, D100).
 * Read-only: produced on the logic thread, handed to the render thread.
 */
data class SceneList(
    val panels: List<PanelDraw>,
    val reticle: Reticle?,
    val environmentId: Int,
)
