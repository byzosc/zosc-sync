package com.zosc.oscsync.session

import com.zosc.oscsync.Sink
import com.zosc.oscsync.Target
import com.zosc.oscsync.hub.HubState

/** Why a connection could not be made or broke. */
enum class Failure {
    /** The computer is on, but ZoscSync does not run there. */
    NOT_RUNNING,

    /** Nothing answers at that address: switched off, asleep, or on another network. */
    UNREACHABLE,

    /** The other side answered and turned us away. Trying again rarely helps. */
    REJECTED,

    /** It worked and then broke. */
    DROPPED,

    /** It worked, and then the speaker ended it. That is what happens when someone plays something else there. */
    HUNG_UP
}

/**
 * Keeps one playback going: connects, notices when the connection breaks, and reconnects without asking the
 * person again. Android's permission to capture sound is lost when a session ends, so giving up is expensive.
 *
 * - The first connection gets [FIRST_TRIES] tries, because someone is looking at the screen and wants an answer.
 * - A connection that has worked before is retried for [KEEP_TRYING_MS]. That is enough for a computer to restart.
 * - [networkChanged] retries at once instead of waiting for the next turn.
 * - A speaker that hangs up is left alone. Coming back would cut off whoever is playing there now.
 *
 * No Android classes in here. Every method, and every callback from [Clock], runs on one thread.
 */
class CastSession(
    private val target: Target,
    private val clock: Clock,
    /**
     * Creates a connection. It reports to the given [Link], on any thread. The last argument: how many milliseconds ago
     * the one before it broke, if this session has played already.
     */
    private val connect: (Target, Link, Long?) -> Sink,
    /** Returns the target with its latest address. */
    private val locate: (Target) -> Target,
    private val onState: (State) -> Unit
) {
    interface Clock {
        fun now(): Long

        /** Runs [action] on the session's thread. Returns a function that cancels it. */
        fun after(ms: Long, action: () -> Unit): () -> Unit
    }

    sealed interface State {
        data class Connecting(val target: Target) : State

        /** Someone has to click Allow on the host. */
        data class WaitingForAllow(val target: Target) : State
        data class Playing(val target: Target) : State
        data class Reconnecting(val target: Target, val failure: Failure) : State
        data class Ended(val end: End) : State
    }

    sealed interface End {
        data object Stopped : End
        data object PermissionInterrupted : End

        /** The host ended it on purpose and says why. */
        data class Bye(val reason: HubState.Reason, val message: String) : End

        /** Something else plays there by now. [by] names the device, and is empty when that is not known. */
        data class Taken(val by: String) : End
        data class Failed(val failure: Failure, val hadPlayed: Boolean) : End
    }

    /** One connection's way to report back. Reports from a connection that was replaced are ignored. */
    inner class Link internal constructor() {
        fun connecting() = report { onConnecting() }
        fun waitingForAllow() = report { onWaiting() }
        fun playing() = report { onPlaying() }
        fun bye(reason: HubState.Reason, message: String) = report { end(End.Bye(reason, message)) }
        fun taken(by: String) = report { end(End.Taken(by)) }
        fun failed(failure: Failure) = report { onFailed(failure) }

        private fun report(action: () -> Unit) {
            clock.after(0) { if (link === this) action() }
        }
    }

    /** Where captured sound goes. Read by the capture thread. */
    @Volatile
    var sink: Sink? = null
        private set

    private var link: Link? = null
    private var located = target
    private var state: State? = null
    private var playing = false
    private var hadPlayed = false
    private var failures = 0
    private var rejections = 0
    private var troubleSince: Long? = null
    private var openedAt = 0L

    /** Whether the other side has answered on the current connection, and when the last such connection ended. */
    private var alive = false
    private var aliveUntil = 0L
    private var cancelRetry: (() -> Unit)? = null
    private var cancelStable: (() -> Unit)? = null
    private var ended = false

    fun start() {
        open()
    }

    /** Ends the session because the person asked for it. */
    fun stop() = end(End.Stopped)

    /** Closes the connection and opens a new one, for a setting that only applies to new connections. */
    fun restart() {
        if (ended) return
        failures = 0
        open()
    }

    /** The phone joined a network, or the target showed up at a new address: a waiting retry runs now. */
    fun networkChanged() {
        if (ended) return
        if (hadPlayed) failures = 0 // whatever comes next starts with short waits again
        if (cancelRetry == null) return
        // Networks tend to announce themselves several times in a row.
        if (clock.now() - openedAt >= FIRST_DELAY_MS) open() else retryIn(FIRST_DELAY_MS)
    }

    private fun open() {
        cancelRetry?.invoke()
        cancelRetry = null
        cancelStable?.invoke()
        playing = false
        closeSink()
        lost()
        openedAt = clock.now()
        located = locate(target)
        if (state !is State.Reconnecting) show(State.Connecting(located))
        val l = Link()
        link = l
        val s = connect(located, l, if (hadPlayed) clock.now() - aliveUntil else null)
        sink = s
        s.start()
    }

    private fun lost() {
        if (alive) aliveUntil = clock.now()
        alive = false
    }

    private fun onWaiting() {
        alive = true
        show(State.WaitingForAllow(located))
    }

    private fun onConnecting() {
        alive = true
        playing = false
        cancelStable?.invoke()
        show(State.Connecting(located))
    }

    private fun onPlaying() {
        if (playing) return
        alive = true
        playing = true
        hadPlayed = true
        show(State.Playing(located))
        // Only a connection that lasts counts as a recovery. Otherwise one that breaks at once would be retried forever.
        cancelStable?.invoke()
        cancelStable = clock.after(STABLE_MS) {
            failures = 0
            rejections = 0
            troubleSince = null
        }
    }

    private fun onFailed(failure: Failure) {
        // Reopening here would raise another permission prompt on the computer.
        if (state is State.WaitingForAllow) return end(End.PermissionInterrupted)
        if (failure == Failure.HUNG_UP && hadPlayed) return end(End.Taken(""))
        cancelStable?.invoke()
        playing = false
        link = null
        closeSink()
        lost()
        val now = clock.now()
        val since = troubleSince ?: now.also { troubleSince = it }
        failures++
        rejections = if (failure == Failure.REJECTED) rejections + 1 else 0
        val giveUp = if (hadPlayed) {
            // A host that is just starting may turn us away for a moment.
            now - since >= KEEP_TRYING_MS || rejections >= MAX_REJECTIONS
        } else {
            failures >= FIRST_TRIES || failure == Failure.REJECTED
        }
        if (giveUp) return end(End.Failed(failure, hadPlayed))
        if (hadPlayed) show(State.Reconnecting(located, failure))
        retryIn(minOf(FIRST_DELAY_MS shl minOf(failures - 1, 10), MAX_DELAY_MS))
    }

    private fun retryIn(ms: Long) {
        cancelRetry?.invoke()
        cancelRetry = clock.after(ms) {
            cancelRetry = null
            open()
        }
    }

    private fun end(why: End) {
        if (ended) return
        ended = true
        cancelRetry?.invoke()
        cancelRetry = null
        cancelStable?.invoke()
        link = null
        closeSink()
        show(State.Ended(why))
    }

    private fun closeSink() {
        val old = sink ?: return
        sink = null
        old.stop()
    }

    private fun show(s: State) {
        if (s == state) return
        state = s
        onState(s)
    }

    companion object {
        const val FIRST_TRIES = 2
        const val KEEP_TRYING_MS = 10 * 60_000L
        const val MAX_REJECTIONS = 5
        const val STABLE_MS = 30_000L
        const val FIRST_DELAY_MS = 1000L
        const val MAX_DELAY_MS = 15_000L
    }
}
