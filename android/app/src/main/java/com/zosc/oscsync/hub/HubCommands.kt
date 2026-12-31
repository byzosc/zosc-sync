package com.zosc.oscsync.hub

/** Pending commands on one connection. All access is under the client's lock. */
internal class HubCommands {
    private data class Pending(val text: String, val key: String?, val receiver: String?)

    private val queue = ArrayDeque<Pending>()
    private var allowed = emptySet<String>()
    private var last: HubState? = null
    private var sent = 0
    private var targetAck: Int? = null
    private var pending: String? = null
    val changingTargets get() = pending != null
    private var restore: RestoreGroup? = null
    private var nextRestore: String? = null
    val restoring get() = restore != null

    fun prepare(group: PlaybackGroup?) {
        nextRestore = null
        restore = group?.let(::RestoreGroup)
    }

    fun capture(): PlaybackGroup? = last?.takeIf {
        !restoring && !changingTargets && queue.isEmpty() && it.acks == sent
    }?.let(PlaybackGroup::capture)

    /** A new registration never inherits commands from a computer that had the same name. */
    fun update(state: HubState) {
        last = state
        sent = maxOf(sent, state.acks ?: 0)
        // An unrelated error or heartbeat may precede the reply to this particular command.
        val ack = targetAck
        if (changingTargets && (!state.canSelectTargets || ack != null && (
                state.acks?.let { it >= ack } ?: (state.targets?.command() == pending || state.errorCode.isNotEmpty() || state.error.isNotEmpty())
            ))) {
            pending = null
            targetAck = null
            queue.removeAll { it.key == "targets" }
        }
        if (!state.pair) queue.removeAll { it.text == "calibrate" || !state.includesVolume(it.key.orEmpty()) }
        val ids = if (state.canRoute) state.receivers.orEmpty().mapTo(HashSet()) { it.id } else emptySet()
        if (ids != allowed) {
            allowed = ids
            queue.removeAll { it.receiver != null && it.receiver !in allowed }
        }
        nextRestore = restore?.next(state, System.nanoTime())
        if (restore?.done == true) prepare(null)
    }

    fun add(text: String): Boolean {
        val verb = text.substringBefore(' ')
        val state = last
        if (verb == "targets" && (state?.canSelectTargets != true || changingTargets ||
                !TARGETS.matches(text) || state.targets?.command() == text)) return false
        if (changingTargets && verb in START_OR_CHANGE) return false
        if (verb == "calibrate" && state?.pair == false || state?.includesVolume(verb) == false) return false
        val id = if (verb == "receiver" || verb == "rvol") {
            val match = ROUTE.matchEntire(text) ?: return false
            if (verb == "receiver" && match.groupValues[2] !in SWITCH) return false
            match.groupValues[1].takeIf { it in allowed } ?: return false
        } else null
        val key = when {
            id != null -> "$verb $id"
            text == "on" || text == "off" -> "power"
            ' ' in text -> verb
            else -> null // e.g. two presses of Next must both reach the player
        }
        val replaced = key != null && queue.removeAll { it.key == key }
        // Replacing a value never grows the queue. Stop can always take one extra slot.
        if (!replaced && queue.size >= MAX_COMMANDS && text != "off") return false
        if (restoring) {
            // A slider on a playing row can move while the other rows are
            // still being acknowledged. Only a change of selection cancels them.
            val activeLevel = verb == "rvol" && state?.receivers?.any { it.id == id && it.on } == true
            if ((id != null && !activeLevel) || verb in setOf("targets", "on", "off", "again")) prepare(null)
        }
        queue.addLast(Pending(text, key, id))
        if (verb == "targets") pending = text
        return true
    }

    fun isEmpty() = queue.isEmpty() && nextRestore == null
    fun removeFirstOrNull(): String? {
        nextRestore?.let { text ->
            nextRestore = null
            restore?.sent(text, ++sent, System.nanoTime())
            return text
        }
        val next = queue.removeFirstOrNull() ?: return null
        sent++
        if (next.key == "targets") targetAck = sent
        return next.text
    }
    fun clear() {
        prepare(null)
        queue.clear()
        allowed = emptySet()
        last = null
        sent = 0
        targetAck = null
        pending = null
    }

    private companion object {
        const val MAX_COMMANDS = 100
        val SWITCH = setOf("0", "1")
        val TARGETS = Regex("targets [01] [01]")
        val START_OR_CHANGE = setOf("on", "again", "calibrate", "speaker", "podvol", "link")
        val ROUTE = Regex("(?:receiver|rvol) ([0-9a-f]{8,32}) (0|[1-9][0-9]?|100)")
    }
}
