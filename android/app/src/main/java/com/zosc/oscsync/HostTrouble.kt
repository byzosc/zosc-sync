package com.zosc.oscsync

import com.zosc.oscsync.hub.HubState

/** What is wrong with the speakers of a host. */
class HostTrouble(
    val title: Words,
    /** What happens next while the host tries again by itself. */
    val trying: Words,
    /** What to do once it has given up. */
    val over: Words,
    /** Which speaker it is about, the computer's first, or -1. */
    val slice: Int = -1
) {
    companion object {
        /** Null when all is well, and for something that only newer versions of this app know. */
        fun of(hub: HubState): HostTrouble? {
            // While it tries again, the computer's own sound goes on from its own speakers. A device's sound does not.
            val meanwhile = Words(if (hub.source.isEmpty()) R.string.still_on else R.string.on_hold)
            val pod = pod(hub)
            fun same(title: Int, body: Int, slice: Int = -1) = HostTrouble(Words(title), Words(body), Words(body), slice)
            return when (hub.trouble) {
                "homepod_missing" -> HostTrouble(
                    if (hub.pod.isEmpty()) Words(R.string.homepod_missing) else Words(R.string.homepod_missing_name, hub.pod), meanwhile + Words(R.string.homepod_missing_wait), Words(R.string.homepod_do), 1
                )
                "homepod_lost" -> when {
                    !hub.played -> HostTrouble(Words(R.string.speaker_unreachable, pod), meanwhile + Words(R.string.homepod_silent_wait), Words(R.string.homepod_do), 1)
                    hub.phase == HubState.Phase.OFF -> HostTrouble(Words(R.string.homepod_gone, pod), Words(R.string.homepod_do), Words(R.string.homepod_do), 1)
                    else -> HostTrouble(Words(R.string.homepod_lost, pod), meanwhile + Words(R.string.homepod_lost_wait), Words(R.string.homepod_do), 1)
                }
                "homepod_refused" -> HostTrouble(Words(R.string.homepod_refused, pod), Words(R.string.speaker_rejected_do), Words(R.string.speaker_rejected_do), 1)
                "speaker_missing" -> same(R.string.no_speakers, R.string.no_speakers_do, 0)
                "speaker_lost" -> same(R.string.speakers_lost, R.string.speakers_lost_do, 0)
                "no_capture" -> same(R.string.no_capture, R.string.no_capture_do)
                "signed_out" -> same(R.string.signed_out, R.string.signed_out_do)
                "late" -> same(R.string.host_busy, R.string.host_busy_do)
                else -> null
            }
        }

        /** The name of the HomePod in use, or of the one that was chosen. */
        fun pod(hub: HubState) = hub.pods.firstOrNull { it.on }?.name ?: hub.pod.ifEmpty { "HomePod" }
    }
}
