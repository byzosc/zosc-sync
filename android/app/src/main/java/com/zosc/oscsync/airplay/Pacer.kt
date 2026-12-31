package com.zosc.oscsync.airplay

/**
 * Decides when the next packet leaves and how much sound it takes.
 *
 * Captured sound arrives in chunks and never quite on time, while packets have to leave evenly. So a little sound is
 * held back: 60 ms at first, more after every time that was not enough. The fill level also shows whether packets
 * leave faster or slower than sound comes in, and the pace follows it. That needs no measured clock.
 *
 * The speaker plays by the clock: every packet has its moment. A phone that is busy may hold up the whole app for a
 * while, and then the stream is [behind][take] by that much. Sound that waited in the meantime makes up for it, by
 * leaving twice as fast. Sound that was lost cannot, and the speaker's own buffer would stay that much shorter for
 * good. So silence takes its place: at once when more than [spare] is missing, otherwise the next time nothing plays
 * anyway. In the same way, the stream drops a little silence when it has run ahead.
 *
 * All amounts are in frames.
 */
internal class Pacer(private val rate: Int, private val packet: Int, private val spare: Int = rate) {
    private val nominalNs = packet * 1_000_000_000.0 / rate

    /** What should be left after a packet was taken. */
    private var target = rate * START_MS / 1000.0 - packet / 2.0

    /** What is left, smoothed over about a second. */
    private var level = target
    private var empty = 0
    private var hurrying = false

    /** Set at the start and after a longer gap: wait until the reserve is full again. */
    var filling = true
        private set

    /** Silence is being sent in the place of sound that was lost. */
    var padding = false
        private set

    /**
     * How many frames the next packet takes out of [available]. The rest of the packet is silence. [behind] is how
     * much more should have been sent by now.
     */
    fun take(available: Int, behind: Int = 0): Int {
        if (filling) {
            if (available < target + packet / 2.0) return 0
            filling = false
            level = target
        }
        val lost = behind - (available - packet - target).coerceAtLeast(0.0)
        padding = lost > if (padding) packet / 2 else spare
        if (padding) return 0
        if (available >= packet) {
            empty = 0
            return packet
        }
        // Only the first packet of a gap says something about how uneven the sound comes in.
        if (empty++ == 0) target = minOf(target + packet - available + rate * MARGIN_MS / 1000, rate * MAX_MS / 1000.0)
        if (empty * packet >= rate * GAP_MS / 1000) filling = true
        return available
    }

    /**
     * Whether to throw away the packet that was just taken, because the stream has run ahead of its time. Nobody
     * misses a [quiet] one, which holds nothing but silence.
     */
    fun skips(behind: Int, quiet: Boolean): Boolean = behind < if (quiet) -packet else -rate * AHEAD_MS / 1000

    /**
     * The time until the next packet, given what is left after this one and how far behind the stream is now.
     * [quiet]: this one held nothing but silence, so that more of it goes unnoticed.
     */
    fun interval(left: Int, behind: Int = 0, quiet: Boolean = false): Long {
        if (quiet && !filling && behind - (left - target).coerceAtLeast(0.0) > packet) padding = true
        if (filling || padding) return (if (behind > packet) nominalNs / 4 else nominalNs).toLong()
        hurrying = if (hurrying) behind > packet && left > target else behind > rate * LATE_MS / 1000 && left > target + packet
        if (hurrying) return (nominalNs / 2).toLong()
        level += (left - level) * SMOOTHING
        val correction = ((level - target) / rate * GAIN).coerceIn(-MAX_CORRECTION, MAX_CORRECTION)
        return (nominalNs / (1 + correction)).toLong()
    }

    companion object {
        private const val SECOND = 1_000_000_000L

        /** How many frames fit into [nanos]. The rate must not be multiplied with all of them: that overflows after 58 hours. */
        fun framesIn(nanos: Long, rate: Int): Long = nanos / SECOND * rate + nanos % SECOND * rate / SECOND

        private const val START_MS = 60
        private const val MARGIN_MS = 10
        private const val MAX_MS = 200

        /** Nothing for this long means that the source stopped, not that a chunk was late. */
        private const val GAP_MS = 80
        private const val SMOOTHING = 0.01

        /** 10 ms too much is sent 0.1 % faster, so it is gone after 10 seconds. */
        private const val GAIN = 0.1
        private const val MAX_CORRECTION = 0.003

        /** Being behind by less than this is part of ordinary life. */
        private const val LATE_MS = 30

        /** Speakers have to keep what comes early, and their room for it is limited. */
        private const val AHEAD_MS = 375
    }
}
