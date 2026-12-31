package com.zosc.oscsync.audio

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.os.Process

/**
 * Captures what other apps play, as 16-bit stereo PCM. Apps can opt out of this; then there is only silence.
 *
 * No screen is captured: without a virtual display, Android keeps the projection alive when the phone locks.
 *
 * Derived from AirBridge (Apache-2.0, see NOTICE) and modified.
 */
@SuppressLint("MissingPermission")
class AudioCapture(
    private val projection: MediaProjection,
    /** Called on the capture thread about 86 times per second. */
    private val onPcm: (ShortArray, Int) -> Unit,
    /** Capturing broke and could not be started again. */
    private val onLost: () -> Unit,
    private val log: (String) -> Unit
) {
    private var thread: Thread? = null

    @Volatile
    private var running = false

    /** The rate the system agreed to. Valid after [start] returned true, and constant from then on. */
    var sampleRate = 44100
        private set

    fun start(): Boolean {
        val record = open(44100) ?: open(48000) ?: return false
        sampleRate = record.sampleRate
        running = true
        thread = Thread({ loop(record) }, "audio-capture").also { it.start() }
        return true
    }

    /** Returns at once. The capture thread cleans up after its last read. */
    fun stop() {
        running = false
        thread?.interrupt()
        thread = null
    }

    private fun open(rate: Int): AudioRecord? {
        var record: AudioRecord? = null
        try {
            val min = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT)
            if (min <= 0) return null
            val config = AudioPlaybackCaptureConfiguration.Builder(projection)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()
            val format = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(rate)
                .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                .build()
            record = AudioRecord.Builder()
                .setAudioPlaybackCaptureConfig(config)
                .setAudioFormat(format)
                .setBufferSizeInBytes(maxOf(min * 4, 8192))
                .build()
            record.startRecording()
            if (record.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                log("Capturing at $rate Hz")
                return record
            }
        } catch (e: RuntimeException) {
            // Without the microphone permission, or when the projection has ended.
            log("Cannot capture at $rate Hz: ${e.message}")
        }
        record?.release()
        return null
    }

    private fun loop(first: AudioRecord) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        var record = first
        val buffer = ShortArray(1024)
        while (running) {
            val n = record.read(buffer, 0, buffer.size)
            if (n > 0) {
                onPcm(buffer.copyOf(n), sampleRate)
            } else if (n < 0 && running) {
                // Usually ERROR_DEAD_OBJECT: Android's audio service was restarted.
                log("Capture failed with $n, starting again")
                record.release()
                record = reopen() ?: run {
                    if (running) onLost()
                    return
                }
            }
        }
        runCatching { record.stop() }
        record.release()
    }

    private fun reopen(): AudioRecord? {
        repeat(REOPEN_TRIES) {
            try {
                Thread.sleep(REOPEN_WAIT_MS)
            } catch (e: InterruptedException) {
                return null
            }
            if (!running) return null
            open(sampleRate)?.let { return it }
        }
        return null
    }

    private companion object {
        const val REOPEN_TRIES = 20
        const val REOPEN_WAIT_MS = 500L
    }
}
