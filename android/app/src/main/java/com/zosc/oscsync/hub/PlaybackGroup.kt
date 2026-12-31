package com.zosc.oscsync.hub

/** A foreground choice, never a saved permission. A first explicit choice may
 * precede the source epoch. A group captured on Stop always requires its original epoch. */
internal class PlaybackGroup private constructor(private val source: HubState) {
    val levels = source.receivers.orEmpty().associate { it.id to it.volume }
    val host get() = source.hostId
    val epoch get() = source.layoutEpoch

    fun without(id: String): PlaybackGroup? = retain(levels.keys - id)

    private fun retain(keys: Set<String>): PlaybackGroup? {
        val rows = source.receivers.orEmpty().filter { it.id in keys }
        return if (rows.isEmpty()) null else PlaybackGroup(source.copy(receivers = rows))
    }

    fun preview(idle: HubState): PlaybackGroup? {
        if (!canPrepare(idle) || idle.hostId != host || idle.layoutEpoch != epoch) return null
        val visible = idle.receivers.orEmpty().filterNot { it.on }.map { it.id }.toSet()
        return retain(if (source.phase == HubState.Phase.OFF) visible else visible.intersect(idle.previewLevels(source).keys))
    }

    companion object {
        fun canPrepare(s: HubState): Boolean = s.phase == HubState.Phase.OFF && s.hostId.isNotBlank() &&
            s.canSelectTargets && !s.changingTargets && !s.canRoute && s.acks != null && s.receivers != null

        /** Local edits only. Retain the exact registrations still visible in this room. */
        fun choose(idle: HubState, previous: PlaybackGroup?, id: String, volume: Int?): PlaybackGroup? {
            val current = previous?.preview(idle)
            if (!canPrepare(idle)) return null
            if (volume == null) return current?.without(id)
            val item = idle.receivers.orEmpty().singleOrNull { it.id == id && !it.on } ?: return current
            if (volume !in 0..100) return current
            val rows = current?.source?.receivers.orEmpty().filterNot { it.id == id } + item.copy(volume = volume)
            return PlaybackGroup(HubState(HubState.Phase.OFF, hostId = idle.hostId,
                layoutEpoch = idle.layoutEpoch, receivers = rows))
        }

        fun capture(s: HubState): PlaybackGroup? {
            if (s.hostId.isBlank() || s.layoutEpoch == null || s.phase != HubState.Phase.ON ||
                !s.canRoute || s.listener || s.bye || s.changingTargets || s.acks == null ||
                s.targets == null || s.calibration == "running") return null
            val rows = s.receivers.orEmpty().filter { it.on }
            if (rows.isEmpty()) return null
            return PlaybackGroup(HubState(HubState.Phase.ON, hostId = s.hostId,
                layoutEpoch = s.layoutEpoch, canRoute = true, receivers = rows))
        }
    }
}

/** One new source connection only. A volume acknowledgement must precede
 * enabling the speaker. A disappearing or rejected row never stalls the rest. */
internal class RestoreGroup(private val group: PlaybackGroup) {
    private val remaining = group.levels.toMutableMap()
    private var epoch = group.epoch
    private var started = false
    private var waiting: String? = null
    private var volume = false
    private var deadline = 0L
    private var expectedAck = 0
    var done = false
        private set

    fun sent(text: String, ack: Int, now: Long) {
        waiting = text.split(' ')[1]
        volume = text.startsWith("rvol ")
        expectedAck = ack
        deadline = now + 3_000_000_000L
    }

    fun next(state: HubState, now: Long): String? {
        if (done) return null
        val live = state.receivers
        val ack = state.acks
        val starting = !started && (state.phase == HubState.Phase.OFF || state.phase == HubState.Phase.CONNECTING)
        // The host can report its idle room before it admits this new source.
        // Only an admitted source can see the epoch. No command may use that first report.
        val missingBeforeStart = starting && state.layoutEpoch == null && !state.canRoute
        // A first explicit choice has no previous epoch. The source socket can
        // report its new epoch while still OFF. Pin it now but wait for ON and canRoute.
        if (epoch == null) epoch = state.layoutEpoch
        if (state.hostId != group.host || (!missingBeforeStart && (epoch == null || state.layoutEpoch != epoch)) || live == null ||
            state.listener || state.bye || state.changingTargets || state.targets == null ||
            state.phase == HubState.Phase.WAITING || state.calibration == "running" || ack == null) {
            done = true
            return null
        }
        remaining.keys.retainAll(live.map { it.id }.toSet())
        if (starting) return null
        if (!state.canRoute || state.phase != HubState.Phase.ON) { done = true; return null }
        started = true
        waiting?.let { id ->
            if (ack < expectedAck) {
                if (now >= deadline) done = true
                return null
            }
            val row = live.firstOrNull { it.id == id }
            if (ack != expectedAck || state.errorCode.isNotEmpty() || state.error.isNotEmpty() ||
                !volume || row == null || row.volume != remaining[id]) remaining.remove(id)
            waiting = null
        }
        for (row in live) {
            val level = remaining[row.id] ?: continue
            if (row.on) { remaining.remove(row.id); continue }
            return if (row.volume != level) row.setVolume(level) else row.select(true)
        }
        done = true
        return null
    }
}
