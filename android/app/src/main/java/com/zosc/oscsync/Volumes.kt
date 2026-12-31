package com.zosc.oscsync

import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.Together
import com.zosc.oscsync.hub.HubState

/**
 * Changes the volume of one speaker, or of several that move together, for a finger on a bar and for the volume keys.
 * Those that move together keep the difference between them, even when the quieter one has been down to nothing on the
 * way: this remembers how far below that it would be, until somebody else changes a volume. See design/parts.md.
 *
 * Main thread only.
 */
class Volumes {
    /** A speaker: the command that sets its volume, where that is, and where it has to stop until it is pulled a second time. */
    data class One(val verb: String, val volume: Int, val limit: Int? = null)

    private var all = emptyList<One>()
    private var sum = Together(emptyList())
    private var lastPress = -Osc.Wait.rest

    /** From the moment a finger takes hold of a bar until it lets go. */
    class Pull(private val all: List<One>, private val sum: Together, private val which: Int, room: Double) {
        /** It can go no further than this, for itself or for one that moves with it. */
        val stop = sum.want[which] + room

        /** The finger wants it at [to]. Returns where all of them are now, by their commands. */
        fun move(to: Double): Map<String, Double> {
            sum.move(which, to)
            return all.indices.associate { all[it].verb to sum.want[it].coerceAtLeast(0.0) }
        }
    }

    /** A finger takes hold of [verb], and [all] move with it. */
    fun grab(verb: String, all: List<One>): Pull {
        take(all, false)
        sum.grab(place(verb))
        return Pull(all, sum, place(verb), all.indices.minOf { top(all[it], false) - sum.want[it] })
    }

    /** One press on a volume key, 1 for louder or -1 for quieter. */
    fun step(direction: Int, speakers: List<One>, now: Long): List<Pair<String, Int>> {
        if (speakers.isEmpty()) return emptyList()
        take(speakers, pressedAgain(now))
        // The loudest one leads, so that it goes on until nothing is left to hear.
        val lead = all.indices.maxBy { sum.want[it] }
        sum.move(lead, sum.want[lead] + direction * if (all.size == 1 && all[0].limit != null) 1 else STEP)
        return changed()
    }

    /** Sets [verb] at once, without a finger that could be stopped on the way, and [all] move with it. Returns what has changed. */
    fun set(verb: String, to: Int, all: List<One>, now: Long): List<Pair<String, Int>> {
        take(all, pressedAgain(now))
        sum.grab(place(verb))
        sum.move(place(verb), to.toDouble())
        return changed()
    }

    private fun place(verb: String) = all.indexOfFirst { it.verb == verb }

    private fun changed() = all.indices.filter { sum.shown[it] != all[it].volume }.map { all[it].verb to sum.shown[it] }

    /** Pressed again right away, or held down, it is still the same pull, and that ends at the limit. */
    private fun pressedAgain(now: Long) = (now - lastPress < Osc.Wait.rest).also { lastPress = now }

    private fun take(new: List<One>, again: Boolean) {
        val same = new.map { it.verb } == all.map { it.verb }
        val want = new.indices.map { if (same && sum.shown[it] == new[it].volume) sum.want[it] else new[it].volume.toDouble() }
        all = new
        sum = Together(want, new.map { top(it, again) })
    }

    /** Resting at the limit from an earlier pull means that this one may go on. */
    private fun top(one: One, again: Boolean) = if (one.limit != null && (one.volume < one.limit || again && one.volume == one.limit)) one.limit.toDouble() else 100.0

    companion object {
        private const val STEP = 4

        /** The bar's fill spans its entire width. The speaker switch is outside this coordinate space. */
        internal fun position(x: Float, width: Int): Double? {
            if (width <= 0 || !x.isFinite()) return null
            return (100.0 * x / width).coerceIn(0.0, 100.0)
        }

        /** The computer's speakers can be very loud, so they stop here until they are pulled a second time. */
        const val SAFE = Osc.Feel.limit

        /** The volume keys and Android's slider control the same group. Never use the page kept during a dropout. */
        fun heard(ui: Cast.Ui, remote: Remote.Ui? = null): List<One> {
            val target = ui.target ?: return emptyList()
            if (target.kind == Target.Kind.SPEAKER) {
                return if (ui.phase == Cast.Phase.PLAYING) listOf(One("podvol", ui.volume.toInt())) else emptyList()
            }
            val hub = when (ui.phase) {
                Cast.Phase.PLAYING -> ui.hub
                Cast.Phase.IDLE -> remote?.takeIf { !it.away && it.host?.id == target.id }?.state
                else -> null
            } ?: return emptyList()
            if (hub.phase == HubState.Phase.WAITING || hub.changingTargets) return emptyList()
            val pod = One("podvol", hub.podVolume)
            val computer = One("speaker", hub.speakerVolume, SAFE)
            if (hub.targets?.speaker == false) return if (hub.targets.pod) listOf(pod) else emptyList()
            if (hub.targets?.pod == false) return if (hub.speakerVolume >= 0) listOf(computer) else emptyList()
            if (hub.speakerVolume < 0) return listOf(pod)
            if (hub.phase != HubState.Phase.ON) return listOf(computer)
            return if (ui.together(hub) && hub.mute != true) listOf(computer, pod) else listOf(pod)
        }
    }
}
