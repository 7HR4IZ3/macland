package dev.macland.core.input

// Gaze and dwell (D56–D62). The dwell state machine is shared by every client and the simulator;
// the kitchen sink (design/kitchensink) is the behavioural reference.

/** Dwell timings (D60): content 0.8 s by default, dock 0.5 s, keys 0.45 s, destructive 1.2 s. */
data class DwellTiming(
    val contentMs: Long = 800,
    val graceMs: Long = 150,
)

sealed interface DwellEvent {
    /** The ring filled: act on [target]. */
    data class Fire<T>(val target: T) : DwellEvent
}

/**
 * One gaze target at a time. Call [update] every frame with what the reticle is on (or null) and how long
 * that target needs. Leaving for less than the grace period doesn't reset the ring; after firing, the same
 * target can't fire again until the gaze leaves it (no repeats while you keep looking).
 */
class DwellMachine<T : Any>(private val timing: DwellTiming = DwellTiming()) {
    var target: T? = null
        private set
    private var elapsed = 0L
    private var away = 0L
    private var fired = false
    private var needMs = timing.contentMs

    /** Fraction of the ring to draw, 0–1. */
    val progress: Float get() = if (target == null || fired) 0f else (elapsed.toFloat() / needMs).coerceIn(0f, 1f)

    fun update(on: T?, dtMs: Long, durationMs: Long = timing.contentMs): DwellEvent? {
        if (on != target) {
            if (on == null && target != null && away + dtMs < timing.graceMs) { away += dtMs; return null }
            target = on; elapsed = 0; away = 0; fired = false; needMs = durationMs
            return null
        }
        away = 0
        if (target == null || fired) return null
        needMs = durationMs
        elapsed += dtMs
        if (elapsed >= needMs) { fired = true; return DwellEvent.Fire(target!!) }
        return null
    }

    /** A physical click (D63) or a cancelled gesture: start over on the current target. */
    fun reset(markFired: Boolean) { elapsed = 0; away = 0; fired = markFired }
}
