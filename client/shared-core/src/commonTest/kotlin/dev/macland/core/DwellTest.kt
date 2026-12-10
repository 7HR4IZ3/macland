package dev.macland.core

import dev.macland.core.input.DwellEvent
import dev.macland.core.input.DwellMachine
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class DwellTest {
    private fun run(m: DwellMachine<String>, on: String?, ms: Int, step: Long = 16, dur: Long = 800): List<DwellEvent> =
        (0 until ms / step.toInt()).mapNotNull { m.update(on, step, dur) }

    @Test fun firesOnceAfterDuration() {
        val m = DwellMachine<String>()
        assertEquals(0, run(m, "a", 700).size)
        assertEquals(listOf<DwellEvent>(DwellEvent.Fire("a")), run(m, "a", 200))
        assertEquals(0, run(m, "a", 2000).size)        // no repeat while you keep looking
        run(m, null, 300); assertEquals(1, run(m, "a", 900).size)
    }

    @Test fun graceKeepsProgress() {
        val m = DwellMachine<String>()
        run(m, "a", 400); run(m, null, 96)              // a glance away shorter than 150 ms
        assertEquals(1, run(m, "a", 450).size)
        val m2 = DwellMachine<String>()
        run(m2, "a", 400); run(m2, null, 300)
        assertEquals(0, run(m2, "a", 450).size)         // a real look away resets
    }

    @Test fun progressAndPerTargetDuration() {
        val m = DwellMachine<String>()
        m.update("key", 0, 450); m.update("key", 225, 450)
        assertEquals(0.5f, m.progress)
        assertNull(m.update("key", 200, 450)); assertEquals(DwellEvent.Fire("key"), m.update("key", 30, 450))
    }
}
