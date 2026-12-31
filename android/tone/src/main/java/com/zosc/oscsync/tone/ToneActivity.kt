package com.zosc.oscsync.tone

import android.app.Activity
import android.content.Intent
import android.media.AudioManager
import android.os.Bundle
import android.widget.TextView

/** The tone with a screen. Like most music apps, it asks for the volume keys while it is open. */
class ToneActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        volumeControlStream = AudioManager.STREAM_MUSIC
        setContentView(TextView(this).apply { text = "Tone" })
        startForegroundService(Intent(this, ToneService::class.java))
    }
}
