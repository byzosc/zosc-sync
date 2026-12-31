package com.zosc.oscsync.tone

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.IBinder
import android.os.PowerManager
import kotlin.concurrent.thread
import kotlin.math.PI
import kotlin.math.sin

/** Plays 440 Hz until it is stopped, and behaves like a music app: it pauses while someone else has the audio focus. */
class ToneService : Service() {
    @Volatile
    private var playing = false

    @Volatile
    private var alive = true
    private var wake: PowerManager.WakeLock? = null
    private var session: MediaSession? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel("tone", "Tone", NotificationManager.IMPORTANCE_LOW))
        startForeground(1, Notification.Builder(this, "tone").setSmallIcon(android.R.drawable.ic_media_play).build(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        if (wake != null) return START_NOT_STICKY
        wake = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Tone:play").apply { acquire(3_600_000) }
        val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build()
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN).setAudioAttributes(attributes)
            .setOnAudioFocusChangeListener { play(it == AudioManager.AUDIOFOCUS_GAIN) }.build()
        session = MediaSession(this, "Tone").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = play(true)
                override fun onPause() = play(false)
            })
            isActive = true
        }
        play(getSystemService(AudioManager::class.java).requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
        thread { render(attributes) }
        return START_NOT_STICKY
    }

    private fun play(on: Boolean) {
        playing = on
        val state = if (on) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
        session?.setPlaybackState(PlaybackState.Builder().setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE).setState(state, 0, 1f).build())
    }

    private fun render(attributes: AudioAttributes) {
        val format = AudioFormat.Builder().setSampleRate(44100).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build()
        val track = AudioTrack.Builder().setAudioAttributes(attributes).setAudioFormat(format).setBufferSizeInBytes(1 shl 15).build()
        val chunk = ShortArray(4410 * 2) { (6000 * sin(2 * PI * 440 * (it / 2) / 44100)).toInt().toShort() } // 44 whole waves
        while (alive) {
            if (!playing) {
                if (track.playState == AudioTrack.PLAYSTATE_PLAYING) track.pause()
                Thread.sleep(50)
                continue
            }
            if (track.playState != AudioTrack.PLAYSTATE_PLAYING) track.play()
            track.write(chunk, 0, chunk.size)
        }
        track.release()
    }

    override fun onDestroy() {
        alive = false
        session?.release()
        wake?.release()
        super.onDestroy()
    }
}
