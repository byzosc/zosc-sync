package com.zosc.oscsync.session

/** Measures how long it has been quiet, to end a session that nobody listens to. */
class IdleWatch(private var lastSound: Long) {
    /** During a phone call other apps pause, and the music goes on afterwards. Calls do not count as silence. */
    @Volatile
    var inCall = false

    /** Returns for how many milliseconds nothing was heard. */
    fun update(now: Long, sound: Boolean): Long {
        if (sound || inCall) lastSound = now
        return now - lastSound
    }
}
