package com.zosc.oscsync.airplay

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.sin
import kotlin.math.sqrt

class ResamplerTest {
    /** Five seconds of a sine on the left and half of it on the right, in chunks as they come from the recorder. */
    private fun convert(hz: Double, from: Int = 48000, chunk: Int = 512): ShortArray {
        val r = Resampler(from, 44100)
        val out = ArrayList<Short>()
        for (c in 0 until from * 5 / chunk) {
            val input = ShortArray(chunk * 2) {
                val s = 20000 * sin(2 * PI * hz * (c * chunk + it / 2) / from)
                (if (it % 2 == 0) s else s / 2).toInt().toShort()
            }
            out.addAll(r.convert(input).asList())
        }
        return out.toShortArray()
    }

    /** Amplitude of the sine in one channel, and everything else in it relative to that, in dB. */
    private fun measure(pcm: ShortArray, channel: Int, hz: Double): Pair<Double, Double> {
        val x = DoubleArray(44100) { pcm[(it + 4410) * 2 + channel].toDouble() } // one second, whole waves
        val w = 2 * PI * hz / 44100
        val a = x.indices.sumOf { x[it] * cos(w * it) } * 2 / x.size
        val b = x.indices.sumOf { x[it] * sin(w * it) } * 2 / x.size
        val rest = sqrt(x.indices.sumOf { val d = x[it] - a * cos(w * it) - b * sin(w * it); d * d } / x.size)
        val level = sqrt(a * a + b * b)
        return level to 20 * log10(rest * sqrt(2.0) / level)
    }

    @Test
    fun everySecondHasTheRightLength() {
        for (chunk in intArrayOf(512, 480, 1, 37)) {
            val frames = convert(1000.0, chunk = chunk).size / 2
            assertTrue("$frames frames in five seconds, chunks of $chunk", abs(frames - 5 * 44100) < 44100 / 50)
        }
    }

    @Test
    fun theSoundStaysClean() {
        for (hz in doubleArrayOf(100.0, 1000.0, 10000.0)) {
            val pcm = convert(hz)
            for ((channel, level) in listOf(0 to 20000.0, 1 to 10000.0)) {
                val (amplitude, noise) = measure(pcm, channel, hz)
                assertTrue("$hz Hz comes out at $amplitude", amplitude / level in 0.99..1.01)
                assertTrue("$hz Hz has $noise dB of something else", noise < -75)
            }
        }
    }

    @Test
    fun chunksMakeNoDifference() {
        val a = convert(440.0, chunk = 480)
        val b = convert(440.0, chunk = 48)
        assertEquals(a.size, b.size)
        assertTrue(a.indices.all { abs(a[it] - b[it]) <= 1 })
    }
}
