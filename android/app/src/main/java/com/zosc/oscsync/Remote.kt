package com.zosc.oscsync

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.hub.HubState
import com.zosc.oscsync.hub.Listening
import com.zosc.oscsync.hub.PlaybackGroup
import com.zosc.oscsync.hub.PhoneSpeaker
import com.zosc.oscsync.audio.PhoneOutput
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update

/**
 * Controls the chosen host. While this phone plays to it, commands go through that connection. Otherwise a
 * connection without sound is kept open as long as the app is on the screen.
 *
 * Main thread only.
 */
object Remote {
    data class Ui(
        val host: Target? = null,
        /** This host was never used from here. It gets to know this phone only after a tap. */
        val isNew: Boolean = false,
        val state: HubState? = null,
        /** The connection broke a moment ago and is being restored. [state] is what it was like before that. */
        val away: Boolean = false,
        /** Why there is no connection. Null as long as there is hope that it comes about by itself. */
        val end: HubClient.End? = null,
        val listening: Listening? = null,
        val preview: Map<String, Int> = emptyMap(),
        val previewEpoch: String? = state?.layoutEpoch,
        val needsRetryTap: Boolean = false
    ) {
        /** Idle after a cancelled source request. Offer Play or Control without opening another socket. */
        internal val offerControl get() = isNew || needsRetryTap && end == null

        /** A waiting device must never request permission again on a timer. */
        internal fun interrupted(cause: HubClient.End, brief: Boolean): Ui {
            val manual = cause !is HubClient.End.Lost || state?.phase == HubState.Phase.WAITING
            return if (!manual && brief && state != null) Ui(host, state = state, away = true)
            else Ui(host, end = cause, needsRetryTap = manual)
        }

        internal fun matches(target: Target): Boolean =
            host?.host == target.host && host.port == target.port &&
                (host.id == target.id || state?.hostId?.takeIf { it.isNotBlank() } == target.uid)
    }

    private const val TICK_MS = 250L
    private const val RETRY_MS = 3000L

    /** The same at the beginning, when it is most likely to help. */
    private const val SOON_MS = 500L

    /** A phone that has just been unlocked may still be on its way into the Wi-Fi. */
    private const val JOINING_MS = 4000L

    /** Longer than it takes a command to reach the host and show up in its status. */
    private const val SETTLE_MS = 1500L

    /** Hosts do not say when they have finished looking for speakers. This is long enough to believe that they did. */
    private const val SEARCH_MS = 3000L

    /** Whoever comes back after this long does not want to see what was true then. */
    private const val STALE_MS = 5000L

    private val _ui = MutableStateFlow(Ui())
    val ui: StateFlow<Ui> = _ui

    private val main = Handler(Looper.getMainLooper())
    private var client: HubClient? = null
    private var speaker: PhoneSpeaker? = null
    private var speakerHost: String? = null
    private var saved: PlaybackGroup? = null
    private var savedTarget: String? = null

    /** Called only for Stop, before the source socket is closed. */
    internal fun rememberGroup(target: Target?) {
        clearGroup()
        if (!active || target == null || target.kind != Target.Kind.HOST ||
            Cast.ui.value.phase != Cast.Phase.PLAYING || target.id != Cast.ui.value.target?.id) return
        saved = (Cast.sink as? HubClient)?.captureGroup() ?: return
        savedTarget = target.id
    }

    private fun clearGroup() {
        saved = null
        savedTarget = null
        if (_ui.value.preview.isNotEmpty()) _ui.update { it.copy(preview = emptyMap()) }
    }

    /** An idle mixer gesture never sends a command, even if playback began during a drag. */
    fun prepareSpeaker(shown: HubState, id: String, level: Int?) {
        val view = _ui.value
        val cast = Cast.ui.value
        val host = view.host ?: return
        val idle = view.state ?: return
        if (!active || cast.phase != Cast.Phase.IDLE || host.kind != Target.Kind.HOST ||
            cast.target?.id != host.id || client?.canControl != true || changingTargets ||
            view.away || view.offerControl || view.end != null || speaker != null ||
            idle.hostId != shown.hostId || idle.layoutEpoch != shown.layoutEpoch ||
            !PlaybackGroup.canPrepare(idle)) return
        saved = PlaybackGroup.choose(idle, saved?.takeIf { savedTarget == host.id }, id, level)
        savedTarget = saved?.let { host.id }
        _ui.update { it.copy(preview = saved?.levels.orEmpty(), previewEpoch = saved?.epoch) }
    }

    /** Freeze exactly the rows visible at the foreground Play tap. */
    internal fun confirmGroup(target: Target): PlaybackGroup? {
        val view = _ui.value
        val group = if (active && client?.canControl == true && target.id == savedTarget && target.id == view.host?.id &&
            !view.away && !view.offerControl && view.end == null && speaker == null &&
            view.preview.isNotEmpty() && view.previewEpoch == view.state?.layoutEpoch && !changingTargets)
            view.state?.let { saved?.preview(it) }?.takeIf { it.levels == view.preview } else null
        clearGroup()
        return group
    }
    private var active = false
    private var retryAt = 0L
    private var leftAt = 0L

    /** Since when nothing has been heard from the host, although we ask. 0 while it talks. */
    private var silentSince = 0L

    /** What was set here a moment ago and until when to believe it, so that a slider does not jump back to what the host still reports. */
    private val fresh = HashMap<String, Pair<Long, Int>>()

    /** What the host has said last, whichever connection it came through. */
    private val state: HubState? get() = Cast.ui.value.hub ?: _ui.value.state

    /** A reconnecting source can already have a socket while it is still checking who plays there. */
    private val connection: HubClient?
        get() = when (Cast.ui.value.phase) {
            Cast.Phase.IDLE -> client?.takeIf { it.canControl && !_ui.value.away }
            Cast.Phase.LOST, Cast.Phase.WAITING -> null
            else -> (Cast.sink as? HubClient)?.takeIf { it.canControl }
        }

    fun start() {
        if (active) return
        active = true
        retryAt = 0
        silentSince = 0
        if (!_ui.value.needsRetryTap && SystemClock.elapsedRealtime() - leftAt > STALE_MS) _ui.value = Ui()
        tick()
    }

    fun stop() {
        active = false
        clearGroup()
        leftAt = SystemClock.elapsedRealtime()
        main.removeCallbacksAndMessages(null)
        disconnect()
        fresh.clear()
    }

    /** Asks again at once. After a goodbye, for example because nobody clicked Allow, it takes a tap to do so. */
    fun retry() {
        retryAt = 0
        silentSince = 0
        _ui.update { it.copy(end = null, needsRetryTap = false) }
        look()
    }

    /** Do not let returning to the idle screen restart the source's interrupted permission request. */
    internal fun pauseAfterPermissionWait(host: Target) {
        disconnect()
        clearGroup()
        fresh.clear()
        _ui.value = Ui(host, needsRetryTap = true)
    }

    /** Agrees to control a host that was never used before. */
    fun control() {
        _ui.value.host?.let(Cast::rememberHost)
        retry()
    }

    /** Only a foreground tap can create a new, initially silent registration. */
    fun listenHere(on: Boolean) {
        if (!on) { leaveSpeaker(); return }
        val view = _ui.value
        val host = view.host ?: return
        val state = view.state ?: return
        val cast = Cast.ui.value
        if (!active || speaker != null || client?.canControl != true || view.away || view.isNew || view.end != null ||
            cast.phase != Cast.Phase.IDLE || cast.target?.id != host.id || host.kind != Target.Kind.HOST ||
            state.hostId.isBlank() || state.receivers == null || state.listener || state.bye ||
            state.phase == HubState.Phase.WAITING) return
        lateinit var joined: PhoneSpeaker
        joined = PhoneSpeaker(host.host, host.port, state.hostId, Cast.deviceId, Cast.deviceName,
            { Cast.lan.bind(it, host.host) }, PhoneOutput()) { status ->
            main.post {
                if (speaker !== joined) return@post
                if (status == Listening.FAILED) { speaker = null; speakerHost = null }
                _ui.update { it.copy(listening = status) }
            }
        }
        clearGroup()
        speaker = joined
        speakerHost = state.hostId
        _ui.update { it.copy(listening = Listening.JOINING) }
        joined.start()
    }

    private fun leaveSpeaker() {
        val previous = speaker
        speaker = null
        speakerHost = null
        previous?.stop()
        if (_ui.value.listening != null) _ui.update { it.copy(listening = null) }
    }

    fun command(text: String) {
        if (changingTargets && (text == "on" || text == "again")) return
        connection?.command(text) ?: return
        if (text == "scan") show("scan", 1, SEARCH_MS)
    }

    val changingTargets get() = connection?.changingTargets == true || state?.changingTargets == true

    fun selectOutputs(before: HubState.Targets, after: HubState.Targets) {
        val host = Cast.ui.value.target ?: return
        if (state?.targets != before || changingTargets || connection?.selectTargets(after) != true) return
        // If the connection breaks before the reply, a new source still has to confirm the requested choice.
        Cast.expectOutputs(host, after)
        _ui.update { it.copy(state = it.state?.copy(changingTargets = true)) }
        Cast.refresh()
    }

    /** For sliders and switches: shows the new value at once. */
    fun set(verb: String, value: Int) {
        val old = state
        if (verb.startsWith("rvol ")) {
            if (old?.canRoute != true || changingTargets) return
            val row = old.receivers?.firstOrNull { it.id == verb.substringAfter(' ') && it.on } ?: return
            connection?.command(row.setVolume(value))
            return
        }
        if (old?.includesVolume(verb) == false || changingTargets && verb in setOf("speaker", "podvol", "link")) return
        connection?.command("$verb $value") ?: return
        // Turning the computer's speakers up unmutes them, turning them down does not.
        if (verb == "speaker" && old?.mute == true && value > old.speakerVolume) show("mute", 0)
        show(verb, value)
    }

    private fun show(verb: String, value: Int, forMs: Long = SETTLE_MS) {
        fresh[verb] = SystemClock.elapsedRealtime() + forMs to value
        _ui.update { u -> u.copy(state = u.state?.let(::withFresh)) }
        Cast.refresh()
    }

    /** Whether the volumes move together. New hosts keep that, so that it is the same wherever one looks. */
    fun link(on: Boolean) = if (state?.linked == null) Cast.setLinked(on) else set("link", if (on) 1 else 0)

    /** [state] with what was set here a moment ago and the host may not know yet. */
    fun withFresh(state: HubState): HubState {
        val now = SystemClock.elapsedRealtime()
        fresh.values.removeAll { now > it.first }
        val shown = if (connection?.changingTargets == true) state.copy(changingTargets = true) else state
        return fresh.entries.fold(shown) { s, (verb, set) ->
            when (verb) {
                "podvol" -> s.copy(podVolume = set.second)
                "speaker" -> s.copy(speakerVolume = set.second)
                "offset" -> s.copy(offsetMs = set.second)
                "latency" -> s.copy(latency = set.second)
                "rear" -> s.copy(rear = set.second == 1)
                "mute" -> s.copy(mute = set.second == 1)
                "link" -> s.copy(linked = set.second == 1)
                "scan" -> s.copy(searching = true)
                else -> s
            }
        }
    }

    private fun tick() {
        if (!active) return
        main.postDelayed(::tick, TICK_MS)
        look()
    }

    /** Follows [Cast] to another host. It says so itself when that happens, so that the screen does not show the old one with the new name. */
    fun look() {
        if (!active) return
        val cast = Cast.ui.value
        val host = cast.target?.takeIf { it.kind == Target.Kind.HOST }?.let(Cast::locate)
        if (saved != null && (host?.id != savedTarget || cast.phase != Cast.Phase.IDLE)) clearGroup()
        if (host == null || cast.phase != Cast.Phase.IDLE) {
            disconnect()
            _ui.value = Ui(host, state = cast.hub?.let(::withFresh))
            return
        }
        if (!Cast.isKnown(host)) {
            clearGroup()
            disconnect()
            _ui.value = Ui(host, isNew = true)
            return
        }
        val old = _ui.value.host
        val now = SystemClock.elapsedRealtime()
        if (host != old && client != null && _ui.value.matches(host)) {
            _ui.update { it.copy(host = host) } // the same one, it has only told its name
        } else if (host != old || _ui.value.isNew) {
            disconnect()
            retryAt = 0
            val view = _ui.value
            _ui.value = when {
                host.id != old?.id || view.isNew -> Ui(host)
                view.needsRetryTap -> view.copy(host = host)
                else -> Ui(host, state = view.state, away = view.state != null)
            }
            if (silentSince == 0L || host.id != old?.id) silentSince = now
        }
        if (client != null || _ui.value.needsRetryTap || now < retryAt) return
        if (_ui.value.state != null) _ui.update { it.copy(away = true) }
        connect(host)
    }

    private fun connect(host: Target) {
        lateinit var c: HubClient
        c = HubClient(host.host, host.port, 0, Cast.deviceId, Cast.deviceName, object : HubClient.Listener {
            override fun onState(state: HubState) {
                main.post {
                    if (client !== c) return@post
                    if (speaker != null && (speakerHost != state.hostId || state.phase == HubState.Phase.WAITING ||
                        state.receivers == null || state.bye)) leaveSpeaker()
                    silentSince = 0
                    val shown = withFresh(state)
                    // Keep choices through a primary-output acknowledgement. The UI
                    // blocks both editing and Play until that acknowledgement arrives.
                    saved = saved?.takeIf { savedTarget == host.id }?.preview(state.copy(changingTargets = false))
                    _ui.update { it.copy(state = shown, away = false, end = null,
                        preview = saved?.levels.orEmpty(), previewEpoch = saved?.epoch) }
                    if (!shown.changingTargets && shown.phase != HubState.Phase.WAITING) {
                        Cast.learn(_ui.value.host ?: host, state)
                        Cast.expectOutputs(_ui.value.host ?: host, shown.targets)
                    }
                }
            }

            override fun onEnd(end: HubClient.End) {
                main.post {
                    if (client !== c) return@post
                    leaveSpeaker()
                    clearGroup()
                    client = null
                    fresh.clear()
                    val now = SystemClock.elapsedRealtime()
                    if (silentSince == 0L) silentSince = now
                    val known = _ui.value.state != null
                    val hope = when {
                        end !is HubClient.End.Lost -> 0L
                        known -> Osc.Wait.lost
                        // The computer has answered that nothing is running there.
                        end.cause == HubClient.Cause.REFUSED -> 0L
                        else -> JOINING_MS
                    }
                    val brief = now - silentSince < hope
                    retryAt = now + if (brief) SOON_MS else RETRY_MS
                    _ui.update { it.interrupted(end, brief) }
                }
            }
        }, prepare = { Cast.lan.bind(it, host.host) })
        c.watchHost(Cast.hostIdentity(host))
        client = c
        c.start()
    }

    private fun disconnect() {
        leaveSpeaker()
        if (client != null) fresh.clear()
        client?.stop()
        client = null
    }
}
