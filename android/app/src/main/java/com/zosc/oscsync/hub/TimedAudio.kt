package com.zosc.oscsync.hub

import kotlin.math.abs
import kotlin.math.roundToInt

/** All wire times are monotonic microseconds, in two independent clock domains. */
internal class SpeakerClock {
    private var outstanding: Long? = null
    private var last = 0L
    private var best = Long.MAX_VALUE
    private var estimate = 0.0
    private var samples = 0
    val offset: Double? get() = estimate.takeIf { samples >= 2 }

    fun probe(now: Long): String {
        outstanding = now
        return "clock $now"
    }

    fun reset() {
        outstanding = null
        samples = 0
        best = Long.MAX_VALUE
        last = 0
    }

    fun expire(now: Long): Boolean {
        if (samples == 0 || now - last < LIFETIME) return false
        reset()
        return true
    }

    fun reply(t1: Long, t2: Long, t3: Long, now: Long): Boolean {
        if (t1 != outstanding) return false
        outstanding = null
        if (t1 < 0 || now < t1 || now - t1 > 200_000 || t2 < 0 || t3 < t2 || t3 - t2 > now - t1) return false
        val rtt = now - t1 - (t3 - t2)
        if (rtt > 100_000) return false
        val delta = ((t2 - t1).toDouble() + (t3 - now).toDouble()) / 2
        if (samples > 0) {
            // A slow first probe has a wide uncertainty interval. Until the
            // first confirmation there is no playing timeline to invalidate.
            // Accept the tighter estimate only if the two intervals overlap.
            if (samples == 1 && rtt + 1_000 < best &&
                abs(delta - estimate) <= (best + rtt) / 2.0) {
                estimate = delta
                best = rtt
                last = now
                samples++
                return true
            }
            // A delayed reply can shift the midpoint without invalidating any scheduled frames.
            if (rtt > best + 1_000 && abs(delta - estimate) <= rtt / 2.0 + 1_000) {
                last = now
                if (samples == 1) samples++
                return true
            }
            if (abs(delta - estimate) > 12_000) {
                reset()
                return false
            }
        }
        estimate = if (samples == 0 || rtt + 1_000 < best) delta else estimate + (delta - estimate) * 0.25
        best = minOf(best, rtt)
        last = now
        samples++
        return true
    }

    companion object { const val LIFETIME = 3_000_000L }
}

/** Stereo signed 16-bit little-endian PCM. The host already applied gain and speaker alignment. */
internal class TimedAudio {
    private class Block(val stream: Long, val frame: Long, val at: Long, val start: Double, val bytes: ByteArray) {
        fun sample(index: Int): Int {
            val i = index * 2
            return (bytes[i].toInt() and 255) or (bytes[i + 1].toInt() shl 8)
        }
    }
    private val blocks = ArrayDeque<Block>(CAPACITY)
    private var last: Block? = null
    private var offset = 0.0
    private var lastSync: Long? = null
    private var next: Double? = null
    private var nextDeviceUs: Double? = null
    val queued get() = synchronized(this) { blocks.size }
    @Synchronized fun sync(delta: Double, now: Long) { offset = delta; lastSync = now }

    @Synchronized fun clear(resetClock: Boolean = false) {
        blocks.clear()
        last = null
        next = null
        nextDeviceUs = null
        if (resetClock) lastSync = null
    }

    @Synchronized fun offer(stream: Long, frame: Long, at: Long, data: ByteArray, now: Long): Boolean {
        val sync = lastSync ?: return false
        if (now - sync >= SpeakerClock.LIFETIME) { clear(true); return false }
        if (stream <= 0 || frame < 0 || at <= 0 || data.size != BYTES) return false
        if (last?.stream != stream) clear()
        val lead = at - (now + offset)
        if (lead > 4_000_000) { clear(); return false }
        val old = last
        var start = at.toDouble()
        if (old != null) {
            if (frame <= old.frame) return false
            val frames = frame - old.frame
            val expected = frames * US
            if (frames < FRAMES || at <= old.at || abs((at - old.at) - expected) > 2_000 + expected * 0.001) {
                clear()
                return false
            }
            // Wire timestamps are whole microseconds. Adjacent packets must
            // meet at the fractional sample boundary, even at 48 kHz output.
            val end = old.start + DURATION
            if (frames == FRAMES.toLong() && abs(start - end) <= 1.0) start = end
        }
        if (lead + DURATION <= 0) return false
        val block = Block(stream, frame, at, start, data)
        last = block
        if (blocks.size == CAPACITY) blocks.removeFirst()
        blocks.addLast(block)
        return true
    }

    /** The first output frame will be heard at [heard] in the local time base. Missing time stays silent. */
    @Synchronized fun render(heard: Long, samples: ShortArray, rate: Int) {
        samples.fill(0)
        val sync = lastSync ?: return
        if (heard - sync >= SpeakerClock.LIFETIME) { clear(true); return }
        val count = samples.size / 2
        if (count == 0 || rate <= 0 || blocks.isEmpty()) return
        val target = heard + offset
        val step = 1_000_000.0 / rate
        // Seek after a device stall, but slew a host clock correction
        // while the audio device is advancing one buffer at a time.
        val continuous = nextDeviceUs?.let { abs(heard - it) < 1_000 } == true
        nextDeviceUs = heard + count * step
        var time = next?.takeIf { continuous && abs(target - it) <= 12_000 } ?: target
        val stride = step + ((target - time) / count / 8).coerceIn(-step * 0.01, step * 0.01)
        next = time + count * stride
        for (i in 0 until count) {
            while (blocks.isNotEmpty() && time >= blocks.first().start + DURATION) blocks.removeFirst()
            val block = blocks.firstOrNull() ?: break
            val x = (time - block.start) / US
            time += stride
            if (x < 0 || x >= FRAMES) continue
            val k = x.toInt()
            val fraction = x - k
            val following = if (k == FRAMES - 1 && blocks.size > 1 &&
                blocks[1].frame - block.frame == FRAMES.toLong()) blocks[1] else block
            val nextFrame = if (following !== block) 0 else minOf(k + 1, FRAMES - 1)
            for (c in 0..1) {
                val a = block.sample(2 * k + c)
                val b = following.sample(2 * nextFrame + c)
                samples[2 * i + c] = (a + (b - a) * fraction).roundToInt().toShort()
            }
        }
    }

    companion object {
        const val FRAMES = 352
        const val BYTES = 4 * FRAMES
        private const val CAPACITY = 512
        private const val US = 1_000_000.0 / 44_100
        private const val DURATION = FRAMES * US
    }
}
