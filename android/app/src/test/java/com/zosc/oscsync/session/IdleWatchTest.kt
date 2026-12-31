package com.zosc.oscsync.session

import org.junit.Assert.assertEquals
import org.junit.Test

class IdleWatchTest {
    private val minute = 60_000L

    @Test
    fun countsSilence() {
        val w = IdleWatch(0)
        assertEquals(0, w.update(5 * minute, true))
        assertEquals(3 * minute, w.update(8 * minute, false))
        assertEquals(0, w.update(9 * minute, true))
    }

    @Test
    fun aLongCallIsNotSilence() {
        val w = IdleWatch(0)
        w.update(minute, true)
        w.inCall = true
        for (m in 2..45) assertEquals(0, w.update(m * minute, false))
        w.inCall = false
        assertEquals("counting starts when the call is over", 2 * minute, w.update(47 * minute, false))
    }
}
