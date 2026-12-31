package com.zosc.oscsync

/** Where captured sound goes: a speaker ([com.zosc.oscsync.airplay.RaopSender]) or a host ([com.zosc.oscsync.hub.HubClient]). */
interface Sink {
    fun start()

    fun stop()

    /** Interleaved 16-bit stereo. Must not block. */
    fun pushPcm(samples: ShortArray, rate: Int)

    /** Speaker volume in percent. */
    fun setVolume(pct: Double)
}
