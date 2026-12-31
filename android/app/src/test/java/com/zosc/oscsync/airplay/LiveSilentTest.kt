package com.zosc.oscsync.airplay

import com.zosc.oscsync.session.Failure
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** Goes through a whole session with a real HomePod and sends 25 seconds of silence. Skipped when HOMEPOD_HOST is not set. */
class LiveSilentTest {
    @Test
    fun silentSession() {
        val host = System.getenv("HOMEPOD_HOST") ?: ""
        assumeTrue(host.isNotEmpty())
        var started = false
        var stopped: String? = null
        val lines = ArrayList<String>()
        val s = RaopSender(AirplayDevice("HomePod", host, 7000), object : RaopSender.Listener {
            override fun onState(state: RaopSender.State) { println("[state] $state") }
            override fun onLog(message: String) { synchronized(lines) { lines.add(message) }; println(message) }
            override fun onStarted() { started = true }
            override fun onStopped(failure: Failure?) { stopped = failure?.name ?: "" }
        })
        s.initialVolume = System.getenv("HOMEPOD_VOL")?.toDoubleOrNull() ?: 25.0
        s.start()
        val pcm = ShortArray(1024)
        val t0 = System.nanoTime()
        var frames = 0L
        while (System.nanoTime() - t0 < 25_000_000_000L && stopped == null) {
            s.pushPcm(pcm, 44100)
            frames += 512
            val due = t0 + frames * 1_000_000_000L / 44100
            val wait = (due - System.nanoTime()) / 1_000_000
            if (wait > 0) Thread.sleep(wait)
        }
        s.stop()
        assertTrue("did not connect: $stopped", started)
        assertTrue("broke off: $stopped", stopped == null)
        assertTrue("fell back to AirPlay 1", synchronized(lines) { lines.none { it.contains("Falling back") } })
    }
}
