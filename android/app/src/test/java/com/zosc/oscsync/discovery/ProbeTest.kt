package com.zosc.oscsync.discovery

import com.zosc.oscsync.Target
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.session.Failure
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProbeTest {
    @Test
    fun isolationChecksOnlyTheHostEvenWhenItIsDown() = runBlocking {
        for (failure in listOf(null, Failure.NOT_RUNNING)) {
            val ports = mutableListOf<Int>()
            val result = Probe.identify("fixture", alone = true) { _, port ->
                ports.add(port)
                failure
            }
            assertEquals(listOf(HubClient.DEFAULT_PORT), ports)
            assertEquals(if (failure == null) Target.Kind.HOST else null, result?.kind)
        }
    }

    @Test
    fun normalDiscoveryCanStillIdentifyASpeaker() = runBlocking {
        val speaker = Probe.identify("fixture", alone = false) { _, port ->
            if (port == HubClient.DEFAULT_PORT) Failure.NOT_RUNNING else null
        }
        assertEquals(Target.Kind.SPEAKER, speaker?.kind)
    }

    @Test
    fun addressesAndNames() {
        for (good in listOf("192.168.1.20", "10.0.0.1", "studio", "my-pc.local", "studio.tail1234.ts.net")) assertTrue(good, Probe.isAddress(good))
        for (bad in listOf("", ".", "192.168.1", "192.168.1.300", "1.2.3.4.5", "http://192.168.1.20", "192.168.1.20:8791", "my pc", "-a", "a..b")) assertFalse(bad, Probe.isAddress(bad))
    }
}
