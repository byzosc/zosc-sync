package com.zosc.oscsync.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import com.zosc.oscsync.R
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.OscIcons
import com.zosc.oscsync.hub.HubState

/** What a tap on a speaker's name opens: another speaker, muting, and for the HomePod its timing. */
@Composable
internal fun SpeakerSheet(verb: String, hub: HubState, tip: String?, actions: Actions, onClose: () -> Unit) {
    val pod = hub.pods.firstOrNull { it.on }?.name ?: hub.pod.ifEmpty { stringResource(R.string.other_speaker) }
    if (verb == "speaker") OscSheet(stringResource(R.string.computer_speakers), onClose, tip) {
        if (hub.mute != null) Rows(1) {
            val note = if (hub.pair) stringResource(R.string.mute_note) else null
            SwitchRow(stringResource(R.string.mute), note, OscIcons.mute, hub.mute) { actions.setVolume("mute", if (it) 1 else 0) }
        }
        if (hub.outputs.isNotEmpty()) Section(stringResource(R.string.which_speaker)) {
            Rows(hub.outputs.size) { i -> hub.outputs[i].let { ChoiceRow(it.name, null, OscIcons.speaker, it.on) { actions.command("output ${it.id}") } } }
        }
    } else OscSheet(pod, onClose, tip) {
        // Hosts without a list look for one by themselves.
        if (hub.acks != null) Section(stringResource(R.string.which_speaker)) {
            Rows(hub.pods.size + 1) { i ->
                if (i < hub.pods.size) hub.pods[i].let { ChoiceRow(it.name, null, OscIcons.speaker, it.on) { actions.command("pod ${it.id}") } }
                else ActionRow(stringResource(if (hub.searching) R.string.bar_searching else R.string.look_again), icon = OscIcons.retry, end = null) { if (!hub.searching) actions.command("scan") }
            }
        }
        Section(stringResource(R.string.role)) {
            Segments(listOf(false to stringResource(R.string.role_same), true to stringResource(R.string.role_rear)), hub.rear) { actions.setVolume("rear", if (it) 1 else 0) }
            // Both notes take up their room, so that nothing below them moves.
            Box(Modifier.padding(horizontal = Osc.Size.cardPad)) {
                for ((note, on) in listOf(R.string.role_same_note to !hub.rear, R.string.role_rear_note to hub.rear)) {
                    val seen by animateFloatAsState(if (on) 1f else 0f, Osc.Motion.color(), label = "note")
                    Text(stringResource(note), (if (on) Modifier else Modifier.clearAndSetSemantics {}).graphicsLayer { alpha = seen }, color = colors.inkSoft, style = Osc.Type.note)
                }
            }
        }
        if (hub.phase == HubState.Phase.ON && hub.pair && !hub.changingTargets) Echo(hub, actions)
    }
}

private const val ECHO_RANGE = 100

/** Moves the HomePod earlier or later. The middle of the bar is where measuring put it. */
@Composable
private fun Echo(hub: HubState, actions: Actions) {
    val measured = hub.offsetAuto
    val moved = hub.offsetMs - measured
    var asking by remember { mutableStateOf(false) }
    fun move(to: Int) = actions.setVolume("offset", (measured + to).coerceIn(-200, 1500))
    Section(stringResource(R.string.echo)) {
        BalanceBar(stringResource(R.string.homepod_timing), moved.coerceIn(-ECHO_RANGE, ECHO_RANGE), ECHO_RANGE, if (moved > 0) "+$moved" else "$moved", stringResource(R.string.milliseconds), ::move)
        Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(Osc.Space.s12), Alignment.CenterVertically) {
            IconKey(OscIcons.minus, stringResource(R.string.earlier)) { move(moved - 1) }
            Text(stringResource(R.string.echo_note), Modifier.weight(1f), color = colors.inkSoft, style = Osc.Type.note)
            IconKey(OscIcons.plus, stringResource(R.string.later)) { move(moved + 1) }
        }
        val running = hub.calibration == "running"
        OscButton(stringResource(if (running) R.string.calibrating else R.string.calibrate), Kind.QUIET, busy = running) { asking = true }
        when {
            hub.calibration == "failed" -> Text(stringResource(R.string.not_calibrated), Modifier.padding(horizontal = Osc.Size.cardPad), color = colors.alert, style = Osc.Type.note)
            moved != 0 -> OscButton(stringResource(R.string.back_to_measured), Kind.PLAIN) { move(0) }
            hub.calibration == "done" -> Text(stringResource(R.string.calibrated), Modifier.padding(horizontal = Osc.Size.cardPad), color = colors.inkSoft, style = Osc.Type.note)
        }
    }
    if (asking) OscDialog({ asking = false }) {
        Text(stringResource(R.string.calibrate_ask), color = colors.ink, style = Osc.Type.title)
        Text(stringResource(R.string.calibrate_ask_note), color = colors.inkSoft, style = Osc.Type.body)
        TwoButtons(stringResource(R.string.cancel), { asking = false }, stringResource(R.string.start)) {
            asking = false
            actions.command("calibrate")
        }
    }
}
