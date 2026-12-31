package com.zosc.oscsync.audio

import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioTimestamp
import android.media.AudioTrack
import com.zosc.oscsync.hub.SpeakerOutput
import com.zosc.oscsync.hub.TimedAudio

/** Foreground listener only. Do not route to wireless outputs, override volume or open a recorder. */
internal class PhoneOutput : SpeakerOutput {
    private var generation = 0L
    private var track: AudioTrack? = null

    @Synchronized override fun start(audio: TimedAudio, failed: () -> Unit) {
        stop()
        val turn = generation
        Thread({
            try { runTrack(turn, audio) }
            catch (_: Exception) { if (current(turn)) failed() }
        }, "homesound-output").apply { isDaemon = true; start() }
    }

    @Synchronized override fun stop() {
        generation++
        val old = track
        track = null
        if (old != null) runCatching { old.pause(); old.flush() }
    }

    @Synchronized private fun current(turn: Long) = turn == generation

    private fun runTrack(turn: Long, audio: TimedAudio) {
        if (!current(turn)) return
        val channel = AudioFormat.CHANNEL_OUT_STEREO
        val encoding = AudioFormat.ENCODING_PCM_16BIT
        val minimum = AudioTrack.getMinBufferSize(RATE, channel, encoding)
        check(minimum > 0)
        val speaker = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .setAllowedCapturePolicy(AudioAttributes.ALLOW_CAPTURE_BY_NONE).build())
            .setAudioFormat(AudioFormat.Builder().setSampleRate(RATE).setEncoding(encoding).setChannelMask(channel).build())
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(maxOf(minimum, CHUNK * 4 * 4)).build()
        try {
            synchronized(this) {
                if (turn != generation) return
                track = speaker
                speaker.play()
            }
            val data = ShortArray(2 * CHUNK)
            val stamp = AudioTimestamp()
            var written = 0L
            var offset = data.size
            var lastTimestamp = System.nanoTime()
            while (current(turn)) {
                val route = speaker.routedDevice
                check(route == null || route.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
                if (offset == data.size) {
                    val hasTime = speaker.getTimestamp(stamp)
                    val now = System.nanoTime()
                    val due = if (route != null && hasTime)
                        presentationUs(stamp.nanoTime, stamp.framePosition, written, now) else null
                    if (due == null) {
                        // Only silent frames are used to start the clock and confirm the route.
                        check(now - lastTimestamp < 2_000_000_000L)
                        data.fill(0)
                    } else {
                        lastTimestamp = now
                        audio.render(due, data, RATE)
                    }
                    offset = 0
                }
                val n = synchronized(this) {
                    if (generation != turn) return
                    speaker.write(data, offset, data.size - offset, AudioTrack.WRITE_NON_BLOCKING)
                }
                check(n >= 0 && n % 2 == 0)
                if (n == 0) Thread.sleep(2)
                offset += n
                written += n / 2
            }
        } finally {
            synchronized(this) { if (track === speaker) track = null }
            speaker.release()
        }
    }

    companion object {
        private const val RATE = 48_000
        private const val CHUNK = 240

        /** AudioTimestamp is monotonic. Convert the *next written frame*, not the timestamped head. */
        internal fun presentationUs(stampNs: Long, position: Long, written: Long, nowNs: Long): Long? {
            if (position !in 0..written || written - position > RATE || stampNs <= 0L) return null
            val us = stampNs / 1000 + (written - position) * 1_000_000L / RATE
            return us.takeIf { it - nowNs / 1000 in -2_000L..500_000L }
        }
    }
}
