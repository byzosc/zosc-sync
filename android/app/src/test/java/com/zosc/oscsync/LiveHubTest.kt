package com.zosc.oscsync

import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.hub.HubState
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** Streams 6 seconds of a 440 Hz tone to a real host: HUB=<address>:<port>. Skipped when HUB is not set. */
class LiveHubTest {
    @Test
    fun tone() {
        val hub = System.getenv("HUB") ?: ""
        assumeTrue(hub.isNotEmpty())
        var phase: HubState.Phase? = null
        var end: HubClient.End? = null
        val c = HubClient(hub.substringBefore(':'), hub.substringAfter(':').toInt(), 44100, "0123456789abcdef", "Test phone", object : HubClient.Listener {
            override fun onState(state: HubState) { phase = state.phase }
            override fun onEnd(e: HubClient.End) { end = e }
        })
        c.start()
        val t0 = System.nanoTime()
        var n = 0L
        while (n < 44100 * 6 && end == null) {
            c.pushPcm(ShortArray(1024) { i -> (8000 * Math.sin(2 * Math.PI * 440 * (n + i / 2) / 44100)).toInt().toShort() }, 44100)
            n += 512
            val wait = (t0 + n * 1_000_000_000L / 44100 - System.nanoTime()) / 1_000_000
            if (wait > 0) Thread.sleep(wait)
        }
        c.stop()
        assertNull(end)
        assertTrue("phase $phase", phase == HubState.Phase.ON)
    }
}
