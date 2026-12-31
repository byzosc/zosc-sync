package com.zosc.oscsync.airplay

import android.os.SystemClock
import com.zosc.oscsync.session.Failure
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.ServerSocket
import java.util.Random
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

class RaopSenderTest {
    private val speaker = FakeSpeaker()
    private val started = CountDownLatch(1)
    private val stopped = LinkedBlockingQueue<Any>()
    private val listener = object : RaopSender.Listener {
        override fun onState(state: RaopSender.State) = Unit
        override fun onLog(message: String) = Unit
        override fun onStarted() = started.countDown()
        override fun onStopped(failure: Failure?) {
            stopped.add(failure ?: "stopped") // not put(): stop() interrupts the thread that this runs on
        }
    }
    private val senders = ArrayList<RaopSender>()

    private fun sender(port: Int = speaker.port) = RaopSender(AirplayDevice("Test speaker", "127.0.0.1", port), listener)
        .also { it.feedbackMs = 200; senders.add(it) }

    private fun play(): RaopSender = sender().also {
        it.start()
        assertTrue("did not start", started.await(20, TimeUnit.SECONDS))
    }

    private fun end(seconds: Long = 20): Any = stopped.poll(seconds, TimeUnit.SECONDS) ?: throw AssertionError("did not notice")

    private fun eventually(what: String, check: () -> Boolean) {
        val until = System.nanoTime() + 5_000_000_000L
        while (!check()) {
            if (System.nanoTime() > until) throw AssertionError(what)
            Thread.sleep(5)
        }
    }

    @After
    fun tearDown() {
        senders.forEach { it.stop() }
        speaker.close()
    }

    @Test
    fun soundArrivesUnchangedAndInOrder() {
        val s = play()
        val sound = ShortArray(352 * 2 * 250) { (it * 31).toShort() } // two seconds
        s.pushPcm(sound, 44100)
        eventually("not everything arrived") { speaker.packets.size >= 250 }
        val p = speaker.packets.toList().take(250)
        assertArrayEquals(sound, p.flatMap { it.pcm.asList() }.toShortArray())
        assertTrue("only the first packet is marked", p[0].first && p.drop(1).none { it.first })
        for (i in 1 until p.size) {
            assertEquals((p[i - 1].sequence + 1) and 0xFFFF, p[i].sequence)
            assertEquals((p[i - 1].timestamp + 352) and 0xFFFFFFFFL, p[i].timestamp)
        }
        eventually("no clock packets") { speaker.syncs.size >= 2 }
        eventually("the event channel was not answered") { "event 200" in speaker.requests }
        assertTrue("clock: ${speaker.clockErrors}", speaker.clockErrors.single() in -0.05..0.05)
    }

    /** Four seconds in real time, with chunks that come up to 8 ms late, as they do on a phone. */
    @Test
    fun capturedSoundHasNoHoles() {
        val s = play()
        val random = Random(4)
        val chunks = 44100 * 4 / 512
        val sound = ShortArray(chunks * 1024) { (it % 65535 + 1).toShort() } // no zeros, those would be silence that was filled in
        val from = System.nanoTime()
        for (i in 0 until chunks) {
            val due = from + (i + 1) * 512 * 1_000_000_000L / 44100 + random.nextInt(8_000_000)
            while (System.nanoTime() < due) Thread.sleep(0, 200_000)
            s.pushPcm(sound.copyOfRange(i * 1024, (i + 1) * 1024), 44100)
        }
        val whole = sound.size / 704
        eventually("not everything arrived") { speaker.packets.size > whole }
        val got = speaker.packets.take(whole).flatMap { it.pcm.asList() }
        val hole = got.indices.firstOrNull { got[it] != sound[it] }
        assertNull("a hole after ${(hole ?: 0) / 88.2} ms", hole)

        // Holding sound back here must not eat into the speaker's own buffer: 1.5 seconds in this mode.
        assertTrue("the first clock packet is marked", speaker.syncs[0].first && speaker.syncs.drop(1).none { it.first })
        val early = speaker.packets.take(whole).map(speaker::early)
        assertTrue("${early.min()} to ${early.max()} s early", early.min() > 1.45 && early.max() < 1.55)
    }

    /**
     * The phone holds the app up for 0.4 seconds, and 0.24 of them are lost. The speaker has a quarter of a second in
     * this mode. Without silence in the place of what is missing, it would have next to nothing from then on.
     */
    @Test
    fun aStallDoesNotUseUpTheSpeakersBuffer() {
        val s = sender()
        s.latencyMode = RaopSender.LatencyMode.LOW
        s.start()
        assertTrue("did not start", started.await(20, TimeUnit.SECONDS))
        val chunk = ShortArray(1024) { 1000 }
        var due = System.nanoTime()
        fun play(seconds: Double) = repeat((seconds * 44100 / 512).toInt()) {
            due += 512 * 1_000_000_000L / 44100
            while (System.nanoTime() < due) Thread.sleep(0, 200_000)
            s.pushPcm(chunk, 44100)
        }
        play(1.0)
        SystemClock.skip(400)
        s.pushPcm(ShortArray(44100 * 160 / 1000 * 2) { 1000 }, 44100)
        play(1.5)
        val got = speaker.packets.toList()
        // The sender's clock went on during the stall, the speaker's did not.
        val spare = got.takeLast(20).map { speaker.early(it) - 0.4 }
        assertTrue("${spare.min()} to ${spare.max()} s", spare.min() > 0.2 && spare.max() < 0.3)
        val silent = got.map { p -> p.pcm.all { it.toInt() == 0 } }
        assertEquals("the silence is in one piece", 1, silent.zipWithNext().count { (a, b) -> !a && b })
        assertTrue("${silent.count { it } * 8} ms of silence", silent.count { it } * 8 in 180..330)
    }

    @Test
    fun soundAtAnotherRateArrivesToo() {
        val s = play()
        s.pushPcm(ShortArray(48000 * 2) { 1000 }, 48000)
        eventually("not everything arrived") { speaker.packets.size >= 120 }
        assertTrue(speaker.packets.toList().subList(5, 115).all { p -> p.pcm.all { it in 999..1001 } })
    }

    @Test
    fun lostPacketsAreSentAgain() {
        val s = play()
        s.pushPcm(ShortArray(352 * 2 * 100) { it.toShort() }, 44100)
        eventually("no sound") { speaker.packets.size >= 60 }
        val lost = speaker.packets[40]
        speaker.askAgain(lost.sequence, 2)
        eventually("not sent again") { speaker.resent.size >= 2 }
        assertArrayEquals(lost.raw, speaker.resent[0])
        assertArrayEquals(speaker.packets[41].raw, speaker.resent[1])
    }

    @Test
    fun startsAtTheChosenVolume() {
        val s = sender()
        s.initialVolume = 40.0
        s.start()
        eventually("no volume") { speaker.volumes.isNotEmpty() }
        assertEquals("volume: -18.000000", speaker.volumes[0])
    }

    @Test
    fun aSpeakerThatLosesPowerIsNoticed() {
        play()
        eventually("no feedback") { speaker.requests.count { it.endsWith("/feedback") } >= 3 }
        speaker.dead = true
        val from = System.nanoTime()
        assertEquals(Failure.DROPPED, end())
        assertTrue("took too long", System.nanoTime() - from < 5_000_000_000L)
    }

    @Test
    fun aSpeakerThatNeverAnswersFeedbackIsLeftAlone() {
        speaker.ignoresFeedback = true
        play()
        assertNull(stopped.poll(4, TimeUnit.SECONDS)) // four times the limit
    }

    /** Not the same as a speaker that vanishes: this one must not be taken back. */
    @Test
    fun aSpeakerThatHangsUpIsNoticed() {
        play()
        speaker.hangUp()
        assertEquals(Failure.HUNG_UP, end())
    }

    @Test
    fun nobodyThere() {
        val free = ServerSocket(0).use { it.localPort }
        sender(free).start()
        assertEquals(Failure.UNREACHABLE, end())
    }

    @Test
    fun beingTurnedAwayIsReportedAsSuch() {
        for (code in intArrayOf(403, 470)) {
            speaker.refuseWith = code
            sender().start()
            assertEquals("HTTP $code", Failure.REJECTED, end())
        }
    }

    /** At any moment, also while answers to earlier requests are on their way. A goodbye that gets lost keeps the speaker busy. */
    @Test
    fun stopSaysGoodbye() {
        fun count(method: String) = speaker.requests.count { it.startsWith(method) }
        for (i in 0 until 20) {
            val s = sender()
            s.feedbackMs = 3
            val before = count("SET_PARAMETER")
            s.start()
            eventually("did not start") { count("SET_PARAMETER") > before }
            Thread.sleep(0, i * 777_777 % 1_000_000)
            s.setVolume(i.toDouble())
            Thread.sleep(i * 7L)
            s.stop()
            assertEquals("stopped", end())
            eventually("no teardown, round $i") { count("TEARDOWN") == i + 1 }
        }
    }

    @Test
    fun aSpeakerThatIsGoneDoesNotHoldUpStop() {
        val s = play()
        speaker.dead = true
        val from = System.nanoTime()
        s.stop()
        assertTrue("${(System.nanoTime() - from) / 1_000_000} ms", System.nanoTime() - from < 1_500_000_000L)
        assertEquals("stopped", end())
    }

    /** Stopping closes the sockets under threads that are just starting. That must not bring the app down. */
    @Test
    fun stoppingAtAnyMomentIsSafe() {
        val crashes = LinkedBlockingQueue<Throwable>()
        val before = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { _, e -> crashes.add(e) }
        try {
            for (i in 0 until 40) {
                val seen = speaker.requests.size
                val s = sender()
                s.start()
                eventually("no request") { speaker.requests.size > seen + i % 8 || i % 8 == 7 }
                Thread.sleep(0, (i * 77_777) % 1_000_000)
                s.stop()
                assertEquals("stopped", end())
            }
        } finally {
            Thread.setDefaultUncaughtExceptionHandler(before)
        }
        assertNull(crashes.poll())
    }

    @Test
    fun stopWhileConnectingLeavesTheSpeakerAlone() {
        speaker.slowMs = 300
        val s = sender()
        s.start()
        eventually("no request") { speaker.requests.isNotEmpty() }
        s.stop()
        assertEquals("stopped", end())
        Thread.sleep(700)
        assertEquals("it must not try AirPlay 1 after stop", 1, speaker.connections.get())
        assertEquals("it must not have started", 1L, started.count)
    }
}
