package com.zosc.oscsync

import android.content.Context
import android.media.AudioManager
import android.media.AudioPlaybackConfiguration
import android.media.VolumeProvider
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper

/**
 * Lets the phone's volume keys change the volume of the speakers while another app is open or the phone is locked.
 *
 * Android hands the keys to the media session that began to play last. This is one that says it plays somewhere
 * else. Music apps get in front of it whenever they begin to play, so it steps in front again each time that
 * sound starts anywhere on the phone. It has no buttons and shows up nowhere but in the volume panel.
 */
class VolumeKeys(context: Context, volume: Int, private val onStep: (Int) -> Unit, private val onSet: (Int) -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(AudioManager::class.java)
    private val session = MediaSession(context, "OscSync")
    private val provider = object : VolumeProvider(VOLUME_CONTROL_ABSOLUTE, 100, volume) {
        override fun onAdjustVolume(direction: Int) {
            if (direction != 0) onStep(direction)
        }

        override fun onSetVolumeTo(volume: Int) = onSet(volume)
    }
    private val claim = Runnable {
        session.setPlaybackState(state(PlaybackState.STATE_PAUSED))
        session.setPlaybackState(state(PlaybackState.STATE_PLAYING))
    }
    private val playback = object : AudioManager.AudioPlaybackCallback() {
        override fun onPlaybackConfigChanged(configs: MutableList<AudioPlaybackConfiguration>?) {
            // Music apps update their session a little before or after the sound begins.
            main.removeCallbacks(claim)
            main.postDelayed(claim, SETTLE_MS)
        }
    }

    init {
        session.setCallback(object : MediaSession.Callback() {}, main) // without one, the provider hears nothing
        session.setPlaybackToRemote(provider)
        session.isActive = true
        claim.run()
        audio.registerAudioPlaybackCallback(playback, main)
    }

    /** What the volume panel shows. */
    fun show(volume: Int) {
        if (provider.currentVolume != volume) provider.currentVolume = volume
    }

    fun release() {
        audio.unregisterAudioPlaybackCallback(playback)
        main.removeCallbacks(claim)
        session.release()
    }

    private fun state(state: Int) = PlaybackState.Builder().setState(state, PlaybackState.PLAYBACK_POSITION_UNKNOWN, 1f).build()

    private companion object {
        const val SETTLE_MS = 700L
    }
}
