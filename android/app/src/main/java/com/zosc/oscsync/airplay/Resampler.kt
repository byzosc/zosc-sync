package com.zosc.oscsync.airplay

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Converts 16-bit stereo sound from [from] to [to] samples per second, for phones that do not capture at the
 * speaker's rate. A windowed sinc filter (Blackman-Harris), interpolated between [PHASES] positions.
 */
internal class Resampler(from: Int, to: Int) {
    private val step = from.toDouble() / to
    private val filter = filter(minOf(1.0, to.toDouble() / from) / 2 * 0.95)

    /** Input that later output still needs, and in it the position of the next output frame. */
    private var kept = ShortArray((HALF - 1) * 2)
    private var position = (HALF - 1).toDouble()

    fun convert(samples: ShortArray): ShortArray {
        val input = kept + samples
        val frames = input.size / 2
        val out = ShortArray((((frames - HALF - position) / step).toInt().coerceAtLeast(-1) + 2) * 2)
        var n = 0
        while (position.toInt() + HALF < frames) {
            val at = position.toInt()
            val phase = (position - at) * PHASES
            val row = phase.toInt() * TAPS
            val between = (phase - phase.toInt()).toFloat()
            var left = 0f
            var right = 0f
            var i = (at - HALF + 1) * 2
            for (t in row until row + TAPS) {
                val g = filter[t] + (filter[t + TAPS] - filter[t]) * between
                left += input[i++] * g
                right += input[i++] * g
            }
            out[n++] = left.roundToInt().coerceIn(-32768, 32767).toShort()
            out[n++] = right.roundToInt().coerceIn(-32768, 32767).toShort()
            position += step
        }
        val drop = (position.toInt() - HALF + 1).coerceIn(0, frames)
        kept = input.copyOfRange(drop * 2, input.size)
        position -= drop
        return out.copyOf(n)
    }

    private companion object {
        const val TAPS = 64
        const val HALF = TAPS / 2
        const val PHASES = 256

        /** One row per position between two input frames, the last row for the next frame. [cutoff] is relative to the input rate. */
        fun filter(cutoff: Double): FloatArray {
            val table = FloatArray((PHASES + 1) * TAPS)
            for (p in 0..PHASES) {
                val row = DoubleArray(TAPS) { t ->
                    val distance = t - HALF + 1 - p / PHASES.toDouble()
                    val x = 2 * PI * cutoff * distance
                    val u = PI * distance / HALF
                    val window = if (abs(distance) >= HALF) 0.0 else 0.35875 + 0.48829 * cos(u) + 0.14128 * cos(2 * u) + 0.01168 * cos(3 * u)
                    (if (abs(x) < 1e-9) 1.0 else sin(x) / x) * window
                }
                val sum = row.sum()
                for (t in 0 until TAPS) table[p * TAPS + t] = (row[t] / sum).toFloat()
            }
            return table
        }
    }
}
