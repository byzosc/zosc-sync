package com.zosc.oscsync

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager

/**
 * When the phone restarts in the middle of a song, its own volume is still down. This puts it right, up to Android 16.
 * Later versions only listen to an app that is open, and then opening it is what helps.
 *
 * Switched off unless there is something to put right, so that the app does not start with the phone for nothing.
 */
class AfterRestart : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED) Cast.init(context) // which gives the volume back
    }

    companion object {
        fun wanted(context: Context, on: Boolean) {
            val state = if (on) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
            val me = ComponentName(context, AfterRestart::class.java)
            if (context.packageManager.getComponentEnabledSetting(me) != state) context.packageManager.setComponentEnabledSetting(me, state, PackageManager.DONT_KILL_APP)
        }
    }
}
