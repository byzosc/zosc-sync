package com.zosc.oscsync.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import com.zosc.oscsync.Cast
import com.zosc.oscsync.Notice
import com.zosc.oscsync.R
import com.zosc.oscsync.Remote
import com.zosc.oscsync.Target
import com.zosc.oscsync.airplay.RaopSender.LatencyMode
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.hub.HubState
import kotlinx.coroutines.delay

/** What the screen can ask the activity to do. */
interface Actions {
    fun play()
    fun stop()
    fun tryNow()

    /** Plays there from now on, or only selects it when nothing plays. */
    fun choose(target: Target)
    fun fix(trouble: Notice)

    /** `speaker`, `podvol`, `offset`, `rear` or `mute`, shown at once. */
    fun setVolume(verb: String, value: Int)

    /** Whether the volumes of the two speakers move together. */
    fun link(on: Boolean)

    /** Any other command to the host. */
    fun command(text: String)
    fun listenHere(on: Boolean) = Unit
    fun prepareSpeaker(shown: HubState, id: String, level: Int?) = Unit
    fun selectOutputs(before: HubState.Targets, after: HubState.Targets)
    fun setMode(mode: LatencyMode)
    fun openWifi()
    fun askForNotifications()
    fun offerTile()

    /** Android's own page for the language of this app. Only from version 13 on. */
    fun openLanguage()
    fun shareLog()
}

internal enum class Page { MAIN, SETTINGS, LOG, LICENSES }

@Composable
internal fun App(actions: Actions) = Look {
    val ui by Cast.ui.collectAsState()
    val remote by Remote.ui.collectAsState()
    Screen(ui, remote, actions)
}

/** Everything on the screen for a given state. The gallery in src/debug shows it with made-up ones. */
@Composable
internal fun Screen(ui: Cast.Ui, remote: Remote.Ui, actions: Actions, first: Page = Page.MAIN, chooseFirst: Boolean = false, typeFirst: Boolean = false, detailsFirst: String? = null) {
    var page by rememberSaveable { mutableStateOf(first) }
    var choosing by rememberSaveable { mutableStateOf(chooseFirst) }
    var typing by rememberSaveable { mutableStateOf(typeFirst) }
    var details by rememberSaveable { mutableStateOf(detailsFirst) }
    val up = { page = if (page == Page.SETTINGS) Page.MAIN else Page.SETTINGS }
    BackHandler(page != Page.MAIN, up)
    val panel = ReceiverPanel.of(ui, remote)
    var receiversOpen by remember(ui.target?.id, panel != null) { mutableStateOf(false) }
    val tip = refusal(if (ui.phase == Cast.Phase.IDLE) remote.state else ui.hub.takeUnless { ui.phase == Cast.Phase.LOST })
    val controls = if (ui.phase == Cast.Phase.IDLE) remote.state.takeUnless { remote.away }
        else ui.hub.takeUnless { ui.phase == Cast.Phase.LOST || ui.phase == Cast.Phase.WAITING }
    LaunchedEffect(controls == null) { if (controls == null && detailsFirst == null) details = null } // it would come back by itself later

    Box(Modifier.fillMaxSize().background(colors.ground).safeDrawingPadding(), Alignment.TopCenter) {
        AnimatedContent(
            page, Modifier.fillMaxSize(), label = "page",
            transitionSpec = { fadeIn(tween(Osc.Motion.moveMs, Osc.Motion.leaveMs, Osc.Motion.enter)) togetherWith fadeOut(Osc.Motion.leave()) }
        ) { p ->
            Box(Modifier.fillMaxSize(), Alignment.TopCenter) {
                when (p) {
                    Page.MAIN -> MainPage(ui, remote, tip.takeIf { details == null && !receiversOpen }, actions, onDo = {
                        when (it) {
                            Do.PLAY -> actions.play()
                            Do.STOP -> actions.stop()
                            Do.FIX -> ui.trouble?.let(actions::fix)
                            Do.DISMISS -> Cast.idle(null)
                            Do.TRY_NOW -> actions.tryNow()
                            Do.ASK_HOST -> Remote.retry()
                            Do.CONTROL -> Remote.control()
                            Do.BOTH_ON -> actions.command("on")
                            Do.BOTH_OFF -> actions.command("off")
                            Do.AGAIN -> actions.command("again")
                            Do.PICK_SPEAKER -> details = "speaker"
                            Do.PICK_HOMEPOD -> details = "podvol"
                            Do.RECEIVERS -> if (panel != null) receiversOpen = true
                            Do.CHOOSE -> choosing = true
                            Do.ADDRESS -> typing = true
                            Do.WIFI -> actions.openWifi()
                            Do.NOTIFICATIONS -> actions.askForNotifications()
                            Do.SEARCH -> Unit // the page looks after this one
                        }
                    }, onDetails = { details = it }, onSettings = { page = Page.SETTINGS })
                    Page.SETTINGS -> SettingsPage(ui, remote.state, actions, up, { page = Page.LOG }, { page = Page.LICENSES })
                    Page.LOG -> LogPage(ui.logs, actions, up)
                    Page.LICENSES -> LicensesPage(up)
                }
            }
        }
        if (page != Page.MAIN) Tip(tip, Modifier.align(Alignment.BottomCenter).padding(Osc.Size.margin))
    }
    details?.let { verb -> controls?.let { SpeakerSheet(verb, it, tip, actions) { details = null } } }
    if (receiversOpen && panel != null) ReceiverSheet(panel, tip, actions) { receiversOpen = false }
    if (choosing) DeviceSheet(ui, actions::choose, { typing = true }, { choosing = false })
    if (typing) AddressDialog({
        typing = false
        Cast.save(it)
        actions.choose(it)
    }, { typing = false })
}

/** Why the host did not do what it was asked, for four seconds. */
@Composable
private fun refusal(state: HubState?): String? {
    var shown by remember { mutableStateOf(false) }
    val message = state?.let(::refusalMessage)
    // The next command clears the error, a failed one counts up.
    LaunchedEffect(message, state?.acks) {
        shown = message != null
        delay(Osc.Wait.toast)
        shown = false
    }
    return if (shown && message != null) stringResource(message) else null
}

internal fun refusalMessage(state: HubState): Int? = when (state.errorCode) {
    "not_found" -> R.string.refused_not_found
    "not_allowed" -> R.string.refused_permission
    "bad_value" -> R.string.refused_value
    "unknown_command" -> R.string.refused_too_old
    "" -> if (state.error.isEmpty()) null else R.string.refused
    else -> R.string.refused
}
