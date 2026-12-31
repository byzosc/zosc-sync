package com.zosc.oscsync.airplay

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Random
import kotlin.math.ln

class PacerTest {
    private val rate = 44100
    private val packet = 352
    private val chunk = 512

    /** An everyday phone: chunks come 2 ms late on average, and now and then up to 40 ms. */
    private inner class Phone(
        val seconds: Int = 1200, val ppm: Int = 0, val jitter: Double = 0.002, val spikes: Double = 0.0007, val spike: Double = 0.04, val seed: Long = 1,
        /** When capturing stops for 1.5 seconds. */
        val gapAt: Double = -1.0,
        /** When the whole app stands still, and for how long. The recorder keeps 160 ms of what comes in, the rest is lost. */
        val stalls: List<Pair<Double, Double>> = emptyList(),
        /** When the music pauses for a second, with nothing but silence. */
        val pauses: List<Int> = emptyList(),
        val spare: Int = rate * 3 / 8
    ) {
        var holes = 0
        var maxFill = 0

        /** Packets of silence that took the place of lost sound, and how many times that happened. */
        var padded = 0
        var padRuns = 0
        var skipped = 0

        /** How far the stream was behind its timeline, in milliseconds. */
        var mostBehind = 0
        var mostAhead = 0
        var behindAtTheEnd = 0

        init {
            run()
        }

        private fun run() {
            val random = Random(seed)
            val pacer = Pacer(rate, packet, spare)
            var next = 0
            var lastArrival = 0.0
            var arrival = 0.0
            fun schedule() {
                var at = (next + 1) * chunk / (rate * (1 + ppm * 1e-6)) - jitter * ln(1 - random.nextDouble())
                if (random.nextDouble() < spikes) at += spike * (0.4 + 0.6 * random.nextDouble())
                if (gapAt >= 0 && at > gapAt) at += 1.5
                arrival = maxOf(lastArrival, at)
            }
            schedule()
            var fill = 0
            var kept = 0 // in the recorder, read 3 ms after a stall
            var readAt = 0.0
            var time = 0.0
            var nextSend = 0.0
            var begin = -1.0
            var sent = 0L
            var stall = 0
            var padding = false
            fun behind() = if (begin < 0) 0 else ((time - begin) * rate - sent).toInt()
            while (time < seconds) {
                if (stall < stalls.size && time >= stalls[stall].first) {
                    time += stalls[stall++].second
                    var due = 0
                    while (arrival <= time) {
                        due++
                        lastArrival = arrival
                        next++
                        schedule()
                    }
                    kept = minOf(due, rate * 160 / 1000 / chunk) * chunk
                    readAt = time + 0.003
                }
                if (kept > 0 && time >= readAt) {
                    fill += kept
                    kept = 0
                }
                while (arrival <= time) {
                    fill += chunk
                    lastArrival = arrival
                    next++
                    schedule()
                }
                // The same steps as RaopSender.startPacer.
                val late = time - nextSend
                if (begin >= 0 && late > 0.03) {
                    nextSend = time + 0.01
                    time = nextSend
                    continue
                }
                val got = pacer.take(fill, behind())
                if (got == 0 && sent == 0L) {
                    time += 0.001
                    nextSend = time
                    continue
                }
                if (begin < 0) begin = time
                if (late > 0.005) nextSend = time
                fill -= got
                val quiet = got == packet && pauses.any { time >= it && time < it + 1 }
                if (got == packet && pacer.skips(behind(), quiet)) {
                    skipped++
                    nextSend += packet / rate.toDouble()
                    time = maxOf(time, nextSend)
                    continue
                }
                if (pacer.padding) {
                    padded++
                    if (!padding) padRuns++
                } else if (got < packet && !(gapAt >= 0 && time > gapAt && time < gapAt + 2.5)) holes++
                padding = pacer.padding
                sent += packet
                val ms = behind() * 1000 / rate
                mostBehind = maxOf(mostBehind, ms)
                mostAhead = maxOf(mostAhead, -ms)
                behindAtTheEnd = ms
                if (time > 10) maxFill = maxOf(maxFill, fill)
                nextSend += pacer.interval(fill, behind(), quiet) / 1e9
                time = maxOf(time, nextSend)
            }
        }
    }

    @Test
    fun anOrdinaryPhoneHasNoHoles() {
        for (ppm in intArrayOf(0, -80, 80)) for (seed in 1L..5L) {
            val p = Phone(ppm = ppm, seed = seed)
            assertEquals("$ppm ppm", 0, p.holes + p.padded + p.skipped)
        }
    }

    @Test
    fun itLearnsHowUnevenABadPhoneIs() {
        for (seed in 1L..5L) {
            val r = Phone(jitter = 0.004, spikes = 0.003, spike = 0.08, seed = seed)
            assertTrue("${r.holes} holes in 20 minutes", r.holes + r.padRuns <= 12)
            assertTrue("${r.maxFill * 1000 / rate} ms of delay", r.maxFill < rate / 5)
            assertTrue("the speaker's buffer is ${r.behindAtTheEnd} ms short", r.behindAtTheEnd <= 40)
        }
    }

    @Test
    fun aGapDoesNotLeaveMoreDelayBehind() {
        val before = Phone(spikes = 0.0, seed = 3).maxFill
        val after = Phone(spikes = 0.0, seed = 3, gapAt = 600.0)
        assertEquals("holes other than the gap itself", 0, after.holes)
        assertTrue("$before before, ${after.maxFill} after", after.maxFill <= before + rate / 50)
    }

    @Test
    fun aShortStallIsMadeUpFor() {
        val p = Phone(60, stalls = listOf(20.0 to 0.1), spare = rate / 16)
        assertTrue("${p.mostBehind} ms", p.mostBehind >= 90)
        assertTrue("still ${p.behindAtTheEnd} ms behind", p.behindAtTheEnd <= 10)
        assertEquals("nothing was lost, so nothing may be missing", 0, p.holes + p.padded)
    }

    @Test
    fun soundThatIsLostLeavesOneHole() {
        // 0.4 s, of which 0.24 are lost. This speaker has a quarter of a second.
        val p = Phone(60, stalls = listOf(20.0 to 0.4), spare = rate / 16)
        assertEquals("in one piece", 1, p.padRuns)
        assertTrue("${p.padded} packets", p.padded * packet * 1000 / rate in 220..300)
        assertTrue("still ${p.behindAtTheEnd} ms behind", p.behindAtTheEnd <= 10)
        assertEquals(0, p.holes)
    }

    @Test
    fun aSpeakerWithALongBufferHearsNothingOfIt() {
        // The same, for one with 1.5 seconds: it waits for the next pause between two songs.
        val playing = Phone(60, stalls = listOf(20.0 to 0.4))
        assertEquals(0, playing.holes + playing.padded)
        assertTrue("${playing.behindAtTheEnd} ms behind", playing.behindAtTheEnd in 200..300)
        val paused = Phone(60, stalls = listOf(20.0 to 0.4), pauses = listOf(40))
        assertEquals(1, paused.padRuns)
        assertTrue("still ${paused.behindAtTheEnd} ms behind", paused.behindAtTheEnd <= 10)
    }

    @Test
    fun manyStallsDoNotAddUp() {
        val p = Phone(200, stalls = List(20) { 5.0 + 5 * it to 0.3 })
        assertTrue("${p.mostBehind} ms behind", p.mostBehind < 375 + 310)
        assertTrue("${p.behindAtTheEnd} ms behind", p.behindAtTheEnd <= 375)
    }

    @Test
    fun aClockThatRunsWrongDoesNotAddUp() {
        for (ppm in intArrayOf(-200, 200)) {
            val hours = Phone(4 * 3600, ppm = ppm)
            assertTrue("$ppm ppm: ${hours.mostBehind} ms behind, ${hours.mostAhead} ahead", maxOf(hours.mostBehind, hours.mostAhead) <= 385)
            val songs = Phone(4 * 3600, ppm = ppm, pauses = List(59) { 240 * (it + 1) })
            assertTrue("$ppm ppm with pauses: ${songs.mostBehind} ms behind, ${songs.mostAhead} ahead", maxOf(songs.mostBehind, songs.mostAhead) <= 70)
        }
    }

    /** Multiplying first would overflow after 58 hours, and from then on the speaker would stay silent. */
    @Test
    fun theTimelineGoesOnForWeeks() {
        val second = 1_000_000_000L
        assertEquals(3 * 44100L + 22050, Pacer.framesIn(3 * second + second / 2, rate))
        for (hours in longArrayOf(1, 59, 24 * 365)) {
            assertEquals("$hours h", hours * 3600 * rate, Pacer.framesIn(hours * 3600 * second, rate))
            assertEquals("$hours h less a moment", hours * 3600 * rate - 1, Pacer.framesIn(hours * 3600 * second - 1, rate))
        }
    }

    @Test
    fun nothingIsTakenBeforeTheReserveIsFull() {
        val p = Pacer(rate, packet)
        assertEquals(0, p.take(rate * 59 / 1000))
        assertTrue(p.filling)
        assertEquals(packet, p.take(rate * 61 / 1000))
    }
}
