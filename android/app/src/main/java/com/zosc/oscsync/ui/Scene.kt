package com.zosc.oscsync.ui

import androidx.annotation.StringRes
import com.zosc.oscsync.Cast
import com.zosc.oscsync.HostTrouble
import com.zosc.oscsync.Notice
import com.zosc.oscsync.R
import com.zosc.oscsync.Remote
import com.zosc.oscsync.Target
import com.zosc.oscsync.Volumes
import com.zosc.oscsync.Words
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.SyncDisc
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.hub.HubState
import com.zosc.oscsync.session.Failure
import java.util.Locale
import kotlin.math.abs

/** What a button does. */
enum class Do {
    /** Play this phone's sound to the chosen target. */
    PLAY,

    /** Stop playing this phone's sound, or give up trying. */
    STOP,

    /** Do what the notice asks for. */
    FIX,

    /** Never mind: back to what the page shows without the notice. */
    DISMISS,

    /** Try to reconnect now instead of waiting. */
    TRY_NOW,

    /** Ask the host again. */
    ASK_HOST,

    /** Control a host that was never used before. */
    CONTROL,

    /** The host plays its own sound on both of its speakers, or stops that. */
    BOTH_ON,
    BOTH_OFF,

    /** The host starts over with whatever it is playing. */
    AGAIN,

    /** Choose another speaker on the host, or another HomePod. */
    PICK_SPEAKER,
    PICK_HOMEPOD,
    RECEIVERS,
    CHOOSE,
    SEARCH,
    ADDRESS,
    WIFI,
    NOTIFICATIONS
}

data class Choice(@StringRes val label: Int, val does: Do)

/** What the app waits for. The longer it takes, the more the screen says about it. */
enum class Wait { SEARCHING, HOST, LOST, TROUBLE, ALIGNING }

/** One speaker: its volume bar and its slice of the disc. Whether it is in step shows in both, and only the disc knows when. */
data class Bar(
    /** The command that sets its volume. */
    val verb: String,
    /** Its slice of the disc, counted from the top. */
    val slice: Int,
    val name: Words,
    val volume: Int,
    val look: Look = Look.REST,
    /** A second line under the name. */
    val note: Words? = null,
    /** The volume stops here until it is pulled a second time. */
    val limit: Int? = null,
    /** Whether there is more to set than the volume. */
    val details: Boolean = false,
    /** What a tap tells the host, for a bar that is [Look.BAD] or [Look.OUT]. */
    val tap: String? = null
) {
    enum class Look {
        REST,
        MUTED,

        /** Out of reach at the moment. */
        DISABLED,

        /** Its speaker is still falling into step. */
        WAIT,

        /** Its speaker is gone. */
        BAD,

        /** Its speaker does not take part. */
        OUT
    }

    /** Whether one can pull it. Between two that can be pulled there is a key to link them. */
    val slides get() = look == Look.REST || look == Look.MUTED

    /** Whether it goes along when it is linked to one that is pulled. */
    val moves get() = look == Look.REST

    /** The bars controlled by one drag or accessibility action. */
    fun group(bars: List<Bar>, linked: Boolean): List<Volumes.One> {
        if (!slides) return emptyList()
        val together = if (linked && moves) bars.filter { it.moves } else listOf(this)
        return together.map { Volumes.One(it.verb, it.volume, it.limit) }
    }
}

/** Everything the main screen shows. Worked out in one place, without a screen, so that it can be tested. */
data class Scene(
    val disc: SyncDisc.Is,
    /** One per speaker, the computer's first. */
    val slices: Int,
    val title: Words,
    val note: Words? = null,
    /** Four digits that the host shows too. */
    val code: String = "",
    /** Only the disc, the words and the buttons. */
    val alone: Boolean = false,
    val bars: List<Bar> = emptyList(),
    /** The music player on the host. */
    val player: HubState? = null,
    /** A line above the buttons. */
    val hint: Words? = null,
    val main: Choice? = null,
    val quiet: Choice? = null,
    val plain: Choice? = null,
    /** Offers this phone's sound in a row of its own, because the main button is about something else. */
    val source: Boolean = false,
    /** Which slice slides out when the disc shows a fault, or -1 for all. */
    val failed: Int = slices - 1,
    /** The main button has been pressed and nothing has come of it yet. */
    val busy: Boolean = false,
    /** Whether the main button can be pressed. */
    val ready: Boolean = true,
    /** Host-confirmed outputs, including the primary pair before playback. */
    val receivers: ReceiverPanel? = null
) {
    /** Nothing is known yet, and it is too early to say even that. */
    val blank: Boolean get() = title == BLANK

    /** The main button is at work: that shows at once, also when the answer takes a while or is the same as before. */
    fun trying() = copy(disc = SyncDisc.Is.DRIFT, busy = true)

    /** What the bars are about, besides the volume. */
    private enum class Now { REST, JOINING, AWAY }

    companion object {
        /** Seconds of silence after which it is probably not just a pause between two songs. */
        const val SILENT_S = 6

        /** At home a computer answers sooner than this, and then there is no need to say that it is being asked. */
        const val AT_ONCE_MS = 500L
        val BLANK = Words(R.string.verbatim, "")

        private fun choose(t: Target?) = Choice(if (t?.kind == Target.Kind.HOST) R.string.choose_computer else R.string.choose_other, Do.CHOOSE)
        private val stop = Choice(R.string.stop, Do.STOP)
        private val cancel = Choice(R.string.cancel, Do.STOP)
        private val play = Choice(R.string.play_phone, Do.PLAY)

        /** What the screen waits for right now, or null. */
        fun waitingFor(ui: Cast.Ui, remote: Remote.Ui): Wait? {
            val idle = ui.phase == Cast.Phase.IDLE
            val hub = if (idle) remote.state.takeIf { ui.target?.kind == Target.Kind.HOST } else ui.hub
            return when {
                ui.phase == Cast.Phase.LOST -> Wait.LOST
                idle && ui.trouble != null -> null
                idle && ui.target == null -> Wait.SEARCHING
                hub == null && idle && ui.target?.kind == Target.Kind.HOST && !remote.offerControl && remote.end == null -> Wait.HOST
                hub == null || hub.phase == HubState.Phase.WAITING || hub.phase == HubState.Phase.OFF || hub.inStep || !hub.pair -> null
                hub.trouble.isNotEmpty() -> Wait.TROUBLE
                else -> Wait.ALIGNING
            }
        }

        /**
         * Null when several devices are around and none has been chosen: then the list of devices is shown. [waited] is
         * how long [waitingFor] has been the same, in milliseconds, and [lang] the language of the screen.
         */
        fun of(ui: Cast.Ui, remote: Remote.Ui, waited: Long, lang: String): Scene? {
            val t = ui.target
            val scene = when {
                ui.phase != Cast.Phase.IDLE && t != null -> casting(ui, t, waited, lang)
                ui.trouble != null -> trouble(
                    ui.trouble.title, ui.trouble.body, Choice(ui.trouble.action.label, Do.FIX),
                    // The computer can still be controlled, whatever became of this phone's sound.
                    if (t?.kind == Target.Kind.HOST && !remote.offerControl && remote.end == null) Choice(R.string.ok, Do.DISMISS) else choose(t)
                )
                t == null -> searching(ui, waited)
                t.kind == Target.Kind.SPEAKER -> speaker(ui, t)
                else -> host(ui, t, remote, waited, lang)
            } ?: return null
            val panel = ReceiverPanel.of(ui, remote) ?: return scene
            if (!panel.state.changingTargets) return scene.copy(receivers = panel)
            return scene.copy(receivers = panel, source = false, bars = scene.bars.map { it.copy(look = Bar.Look.DISABLED, tap = null) },
                ready = scene.ready && scene.main?.does !in setOf(Do.PLAY, Do.BOTH_ON, Do.AGAIN, Do.FIX))
        }

        private fun slices(t: Target?) = if (t?.kind == Target.Kind.SPEAKER) 1 else 2

        /** Always two slices: this phone on top, and below it the other side, which slides out. */
        private fun trouble(title: Words, body: Words, main: Choice, plain: Choice) = Scene(SyncDisc.Is.FAULT, 2, title, body, alone = true, main = main, plain = plain, failed = 1)

        private fun searching(ui: Cast.Ui, waited: Long): Scene? = when {
            ui.devices.isNotEmpty() && ui.settled -> null
            !ui.onWifi && ui.devices.isEmpty() -> trouble(Words(R.string.no_wifi), Words(R.string.no_wifi_do), Choice(R.string.turn_on_wifi, Do.WIFI), Choice(R.string.enter_address, Do.ADDRESS))
            waited >= Osc.Wait.giveUp -> Scene(
                SyncDisc.Is.OFF, 2, Words(R.string.not_found), Words(R.string.not_found_do), alone = true,
                main = Choice(R.string.look_again, Do.SEARCH), plain = Choice(R.string.enter_address, Do.ADDRESS)
            )
            else -> Scene(SyncDisc.Is.SEEK, 2, Words(R.string.finding), Words(R.string.finding_do), alone = true, quiet = Choice(R.string.enter_address, Do.ADDRESS))
        }

        // ---- This phone plays ----

        private fun casting(ui: Cast.Ui, t: Target, waited: Long, lang: String): Scene {
            val partial = ui.hub?.takeIf { !it.pair && t.kind == Target.Kind.HOST }
            if (partial != null && ui.phase in setOf(Cast.Phase.PLAYING, Cast.Phase.CONNECTING) &&
                partial.phase != HubState.Phase.WAITING) return selected(ui, t, partial, lang, true)
            val n = if (partial != null) 1 else slices(t)
            return when (ui.phase) {
                Cast.Phase.WAITING -> waiting(ui.hub, cancel)
                Cast.Phase.PLAYING -> if (ui.hub != null && !ui.hub.inStep) aligning(ui, t, ui.hub, waited, lang, stop) else Scene(
                    SyncDisc.Is.LOCK, n,
                    if (n > 1) together(ui.hub) else Words(R.string.playing_on, t.name),
                    Words(if (ui.silentSeconds >= SILENT_S) R.string.silent_note else if (ui.hub?.mute == true) R.string.both_muted_note else R.string.source_phone),
                    bars = bars(ui, t, ui.hub), main = stop,
                    plain = if (ui.offerNotifications) Choice(R.string.stop_from_notifications, Do.NOTIFICATIONS) else null
                )
                Cast.Phase.LOST ->
                    if (waited >= Osc.Wait.lost) trouble(Words(R.string.lost_long, t.name), Words(R.string.lost_long_do), Choice(R.string.try_now, Do.TRY_NOW), stop)
                    else Scene(SyncDisc.Is.DRIFT, n, Words(R.string.lost_short), bars = bars(ui, t, ui.hub, Now.AWAY), main = stop)
                else ->
                    // Before the host answers there is nothing to say about its speakers.
                    if (ui.hub?.phase == HubState.Phase.CONNECTING) {
                        // The service reports CONNECTING again when a speaker drops out during playback.
                        val end = if (ui.hub.played && ui.hub.source.isNotEmpty()) stop else cancel
                        aligning(ui, t, ui.hub, waited, lang, end)
                    } else Scene(SyncDisc.Is.DRIFT, n, Words(R.string.connecting_to, t.name), quiet = cancel)
            }
        }

        /** Only a pair can be aligning or in sync. With no outputs the source can still be live. */
        private fun selected(ui: Cast.Ui, t: Target, hub: HubState, lang: String, phone: Boolean): Scene {
            val targets = requireNotNull(hub.targets)
            val off = hub.phase == HubState.Phase.OFF
            val joining = hub.phase == HubState.Phase.CONNECTING
            val remoteOnly = !targets.speaker && !targets.pod
            val none = remoteOnly && hub.receivers.orEmpty().none { it.on }
            val problem = wrong(hub, lang)?.takeUnless { it.slice == 0 && !targets.speaker || it.slice == 1 && !targets.pod }
            val title = when {
                problem != null -> problem.title
                none -> Words(R.string.outputs_none)
                joining -> Words(R.string.connecting)
                off -> Words(R.string.off)
                targets.speaker -> Words(R.string.outputs_computer)
                targets.pod -> Words(R.string.outputs_pod)
                else -> Words(R.string.receivers)
            }
            val note = when {
                problem != null -> problem.over
                none -> Words(R.string.outputs_silent)
                hub.mute == true -> Words(R.string.outputs_muted)
                off -> null
                phone -> Words(if (ui.silentSeconds >= SILENT_S) R.string.silent_note else R.string.source_phone)
                hub.source.isNotEmpty() -> Words(R.string.source_other, hub.source)
                else -> null
            }
            val disc = when {
                problem != null -> SyncDisc.Is.FAULT
                off || none -> SyncDisc.Is.OFF
                joining -> SyncDisc.Is.DRIFT
                else -> SyncDisc.Is.LOCK
            }
            val main = when {
                phone -> stop
                !off -> Choice(R.string.stop, Do.BOTH_OFF)
                else -> Choice(if (none) R.string.outputs_stream else R.string.outputs_play, Do.BOTH_ON)
            }
            return Scene(disc, 1, title, note, bars = bars(ui, t, hub, if (joining) Now.JOINING else Now.REST, problem?.slice ?: -1),
                player = if (phone) null else player(hub), main = main, source = !phone,
                plain = if (phone && ui.offerNotifications) Choice(R.string.stop_from_notifications, Do.NOTIFICATIONS) else null)
        }

        private fun waiting(hub: HubState?, quiet: Choice): Scene {
            val code = hub?.code.orEmpty()
            val (title, note) = when {
                hub == null || code.isNotEmpty() -> R.string.allow_on_host to R.string.allow_note
                hub.holdUp == HubState.HoldUp.LOCKED -> R.string.allow_locked to R.string.allow_locked_note
                hub.holdUp == HubState.HoldUp.FULL_SCREEN -> R.string.allow_full_screen to R.string.allow_full_screen_note
                else -> R.string.allow_queue to R.string.allow_queue_note
            }
            return Scene(SyncDisc.Is.KNOCK, 2, Words(title), Words(note), code, alone = true, quiet = quiet)
        }

        /** Not in step yet, or not any more. The host keeps trying by itself. [end]: the way out. */
        private fun aligning(ui: Cast.Ui, t: Target, hub: HubState, waited: Long, lang: String, end: Choice): Scene {
            val wrong = wrong(hub, lang)
            // To stop a sound matters more than to give up before there is one.
            val (main, quiet) = if (end.label == R.string.stop) end to null else null to end
            val scene = when {
                wrong == null -> Scene(
                    SyncDisc.Is.DRIFT, 2, Words(R.string.aligning), Words(if (waited < Osc.Wait.slow) R.string.aligning_note else R.string.aligning_slow), bars = bars(ui, t, hub, Now.JOINING), main = main, quiet = quiet
                )
                waited < Osc.Wait.lost && hub.trouble != "signed_out" -> when {
                    hub.played -> Scene(SyncDisc.Is.FAULT, 2, Words(R.string.lost_short), wrong.title, bars = bars(ui, t, hub, bad = wrong.slice), main = main, quiet = quiet, failed = wrong.slice)
                    // It has only just begun, so nothing was lost.
                    hub.trouble == "homepod_missing" -> Scene(
                        SyncDisc.Is.SEEK, 2, if (hub.pod.isEmpty()) Words(R.string.seek_speakers) else Words(R.string.seek_speaker, hub.pod), Words(R.string.seek_speaker_note), bars = bars(ui, t, hub, Now.JOINING), main = main, quiet = quiet
                    )
                    else -> Scene(
                        SyncDisc.Is.DRIFT, 2, if (hub.trouble == "homepod_lost") Words(R.string.no_answer, HostTrouble.pod(hub)) else Words(R.string.trying_again), Words(R.string.aligning_slow),
                        bars = bars(ui, t, hub, Now.JOINING), main = main, quiet = quiet
                    )
                }
                // A source stays when the host tries again. Without one, its own speakers are good enough for now, if it has any.
                else -> trouble(wrong.title, wrong.trying, again(hub, R.string.try_now), if (end.does == Do.STOP) stop else giveUp(hub))
            }
            // What the host plays by itself stays on the page, so that nothing jumps when it falls into step.
            return if (scene.alone || end.does != Do.BOTH_OFF) scene else scene.copy(player = player(hub), source = true)
        }

        private fun giveUp(hub: HubState) = Choice(when {
            hub.targets != null && hub.phase == HubState.Phase.OFF -> R.string.ok
            hub.targets != null || hub.trouble.startsWith("speaker") -> R.string.stop
            else -> R.string.only_computer
        }, Do.BOTH_OFF)

        /** To try again, or to take another speaker when there is one. */
        private fun again(hub: HubState, @StringRes label: Int): Choice = when {
            hub.trouble.startsWith("homepod") && hub.pods.isNotEmpty() && hub.pods.none { it.on } -> Choice(R.string.choose_speaker, Do.PICK_HOMEPOD)
            hub.trouble.startsWith("speaker") && hub.outputs.isNotEmpty() -> Choice(R.string.choose_speaker, Do.PICK_SPEAKER)
            else -> Choice(label, Do.AGAIN)
        }

        private fun wrong(hub: HubState, lang: String): HostTrouble? = when {
            hub.trouble.isEmpty() -> null
            else -> HostTrouble.of(hub) ?: (message(hub, lang) ?: Words(R.string.did_not_play_do)).let { HostTrouble(Words(R.string.did_not_play), it, it) }
        }

        /** What the host says about itself, if it speaks our language. Old hosts do not say which one it is. */
        private fun message(hub: HubState, lang: String) = hub.message.takeIf { it.isNotBlank() && (hub.lang.isEmpty() || hub.lang == lang) }?.let { Words(R.string.verbatim, it) }

        // ---- It does not ----

        private fun speaker(ui: Cast.Ui, t: Target) = Scene(
            SyncDisc.Is.OFF, 1,
            if (ui.hasPlayed) Words(R.string.idle_speaker) else Words(R.string.found, t.name), Words(R.string.found_speaker_note, t.name),
            bars = if (ui.hasPlayed) bars(ui, t, null) else emptyList(), hint = hint(ui), main = play
        )

        private fun hint(ui: Cast.Ui) = if (ui.hasPlayed) null else Words(R.string.first_time_note)

        private fun host(ui: Cast.Ui, t: Target, remote: Remote.Ui, waited: Long, lang: String): Scene {
            val hub = remote.state
            val end = remote.end
            return when {
                remote.offerControl -> Scene(
                    SyncDisc.Is.OFF, 2, Words(R.string.found, t.name), Words(R.string.found_host_note), hint = hint(ui), main = play, plain = Choice(R.string.control_only, Do.CONTROL)
                )
                end is HubClient.End.Bye -> Notice.of(t, end.reason, end.message).let { trouble(it.title, it.body, Choice(R.string.try_again, Do.ASK_HOST), choose(t)) }
                end is HubClient.End.Lost -> Notice.of(t, failure(end.cause)).let { trouble(it.title, it.body, Choice(R.string.try_now, Do.ASK_HOST), choose(t)) }
                hub == null -> if (waited < AT_ONCE_MS) Scene(SyncDisc.Is.OFF, 2, BLANK) else Scene(SyncDisc.Is.DRIFT, 2, Words(R.string.connecting_to, t.name), source = true, plain = choose(t))
                hub.phase == HubState.Phase.WAITING -> waiting(hub, choose(t))
                // The page stays as it was, only that nothing can be done on it for the moment.
                remote.away -> host(ui, t, remote.copy(away = false), waited, lang).let {
                    if (it.alone) it.copy(ready = false, plain = choose(t))
                    else it.copy(disc = SyncDisc.Is.DRIFT, title = Words(R.string.lost_short), note = null, bars = bars(ui, t, hub, Now.AWAY), player = null, source = false, hint = null, plain = null, ready = false)
                }
                !hub.pair -> selected(ui, t, hub, lang, false)
                hub.phase == HubState.Phase.CONNECTING || hub.phase == HubState.Phase.ON && !hub.inStep -> aligning(ui, t, hub, waited, lang, Choice(R.string.stop, Do.BOTH_OFF))
                hub.phase == HubState.Phase.ON -> Scene(
                    SyncDisc.Is.LOCK, 2, together(hub), sound(hub, lang), bars = bars(ui, t, hub), player = player(hub),
                    main = Choice(R.string.stop, Do.BOTH_OFF), source = true
                )
                else -> {
                    // When it gave up, the computer's own speakers still work, so everything about them stays.
                    val wrong = wrong(hub, lang)
                    // Trying again starts the computer's own sound. A phone that played has to begin again itself.
                    val ended = hub.ended.isNotEmpty()
                    Scene(
                        if (wrong == null) SyncDisc.Is.OFF else SyncDisc.Is.FAULT, 2, wrong?.title ?: Words(R.string.off),
                        if (ended) Words(R.string.ended_too, hub.ended) else wrong?.over ?: if (hub.targets != null) null else message(hub, lang) ?: Words(R.string.off_note),
                        // Both volumes can be set before it starts, so that it does not begin too loud.
                        bars = bars(ui, t, hub, bad = wrong?.slice ?: -1), player = player(hub), hint = hint(ui), source = true,
                        main = if (wrong == null || ended) Choice(R.string.play_both, Do.BOTH_ON) else if (hub.trouble.startsWith("homepod")) Choice(R.string.try_again, Do.AGAIN) else again(hub, R.string.try_again),
                        plain = if (wrong == null) null else if (ended) Choice(R.string.ok, Do.BOTH_OFF) else giveUp(hub), failed = wrong?.slice ?: 1
                    )
                }
            }
        }

        fun failure(cause: HubClient.Cause) = when (cause) {
            HubClient.Cause.REFUSED -> Failure.NOT_RUNNING
            HubClient.Cause.UNREACHABLE -> Failure.UNREACHABLE
            HubClient.Cause.REJECTED -> Failure.REJECTED
            HubClient.Cause.DROPPED -> Failure.UNREACHABLE
        }

        private fun together(hub: HubState?) = Words(if (hub?.mute == true) R.string.both_muted else R.string.in_sync)

        /** What one hears from the host. */
        private fun sound(hub: HubState, lang: String): Words? = when {
            hub.mute == true -> Words(R.string.both_muted_note)
            hub.source.isNotEmpty() -> Words(R.string.source_other, hub.source)
            hub.media?.playing == false && hub.level < SILENCE -> Words(R.string.nothing_yet)
            hub.errorMs != null -> Words(R.string.apart_note, String.format(Locale.ROOT, "%.1f", abs(hub.errorMs)))
            else -> message(hub, lang)
        }

        private const val SILENCE = 0.001

        /** The player is only of interest while its music is what one hears. */
        private fun player(hub: HubState) = hub.takeIf { it.hasPlayer && it.source.isEmpty() }

        /** [bad]: which slice has lost its speaker, -1 for none. */
        private fun bars(ui: Cast.Ui, t: Target, hub: HubState?, now: Now = Now.REST, bad: Int = -1): List<Bar> {
            if (t.kind == Target.Kind.SPEAKER) return listOf(Bar("podvol", 0, Words(R.string.verbatim, t.name), ui.volume.toInt(), if (now == Now.AWAY) Bar.Look.DISABLED else Bar.Look.REST))
            if (hub == null) return emptyList()
            val computer = Bar("speaker", 0, Words(R.string.computer_speakers), hub.speakerVolume.coerceAtLeast(0), limit = Volumes.SAFE, details = hub.mute != null || hub.outputs.size > 1).let {
                when {
                    now == Now.AWAY -> it.copy(look = Bar.Look.DISABLED)
                    bad == 0 -> gone(it)
                    hub.mute == true -> it.copy(look = Bar.Look.MUTED)
                    else -> it
                }
            }
            // The device list is optional even when the primary selection is supported.
            val on = hub.pods.any { it.on } || hub.acks == null ||
                hub.targets?.pod == true && hub.pods.isEmpty() && !hub.trouble.startsWith("homepod")
            val spare = hub.pods.firstOrNull()?.takeIf { !on }
            val pod = Bar("podvol", 1, Words(R.string.verbatim, if (on) HostTrouble.pod(hub) else spare?.name ?: hub.pod), hub.podVolume, details = true).let {
                when {
                    now == Now.AWAY -> it.copy(look = Bar.Look.DISABLED)
                    spare != null -> it.copy(look = Bar.Look.OUT, tap = "pod ${spare.id}")
                    bad == 1 && hub.trouble == "homepod_refused" -> gone(it, R.string.bar_refused)
                    bad == 1 -> gone(if (on || hub.pod.isNotEmpty()) it else it.copy(name = Words(R.string.other_speaker)), if (hub.trouble == "homepod_missing") R.string.bar_missing else R.string.bar_retry)
                    !on && (hub.searching || now == Now.JOINING) -> it.copy(name = if (hub.pod.isEmpty()) Words(R.string.other_speaker) else it.name, look = Bar.Look.WAIT, note = Words(R.string.bar_searching))
                    !on -> it.copy(name = if (hub.pod.isEmpty()) Words(R.string.no_other_speaker) else it.name, look = Bar.Look.OUT, note = Words(R.string.bar_search), tap = "scan")
                    hub.mute == true && hub.phase != HubState.Phase.OFF -> it.copy(look = Bar.Look.MUTED) // it mutes both while they play together
                    now == Now.JOINING -> it.copy(look = Bar.Look.WAIT, note = Words(R.string.bar_joining))
                    else -> it
                }
            }
            return buildList {
                if (hub.includesVolume("speaker") && (hub.speakerVolume >= 0 || bad == 0)) add(computer)
                if (hub.includesVolume("podvol")) add(if (hub.pair) pod else pod.copy(slice = 0))
            }
        }

        private fun gone(bar: Bar, @StringRes note: Int = R.string.bar_retry) = bar.copy(look = Bar.Look.BAD, note = Words(note), tap = "again")
    }
}
