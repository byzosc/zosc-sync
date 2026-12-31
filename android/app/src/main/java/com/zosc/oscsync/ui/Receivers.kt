package com.zosc.oscsync.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import com.zosc.oscsync.Cast
import com.zosc.oscsync.R
import com.zosc.oscsync.Remote
import com.zosc.oscsync.Target
import com.zosc.oscsync.Words
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.OscIcons
import com.zosc.oscsync.hub.HubState
import com.zosc.oscsync.hub.Listening
import com.zosc.oscsync.hub.PlaybackGroup
import com.zosc.oscsync.hub.HubState.Receiver

/** Live routing belongs to the host. An idle phone can edit its own next Play locally. */
data class ReceiverPanel(
    val state: HubState, val phoneOutput: Boolean? = null,
    val canListen: Boolean = false, val listening: Listening? = null,
    val preview: Map<String, Int> = emptyMap()
) {
    val canRoute get() = state.canRoute
    // Keep the same slots while the host acknowledges primary-output changes.
    val showChoices: Boolean = canListen && (listening == null || listening == Listening.FAILED) &&
        PlaybackGroup.canPrepare(if (state.changingTargets) state.copy(changingTargets = false) else state)
    val canPrepare: Boolean get() = showChoices && !state.changingTargets
    val items: List<Receiver> = state.receivers.orEmpty().map { item ->
        preview[item.id]?.takeIf { showChoices && !item.on }?.let { item.copy(on = true, volume = it) } ?: item
    }
    val suspended get() = state.mute == true || state.calibration == "running"
    val title get() = if (state.targets != null) R.string.select_outputs else R.string.receivers
    val selected get() = items.count { it.on }

    /** Keep inactive outputs in their normal places without adding them to the playing disc or link. */
    fun mixerBars(active: List<Bar>): List<Bar> {
        val main = state.targets ?: return active
        if (active.isEmpty() && (main.pod || main.speaker)) return active
        return buildList {
            if (!main.speaker) add(Bar("speaker", 0, Words(R.string.computer_speakers), 0, Bar.Look.DISABLED, Words(R.string.off)))
            addAll(active)
            if (!main.pod) add(Bar("podvol", 0, Words(R.string.outputs_pod), 0, Bar.Look.DISABLED, Words(R.string.off)))
        }
    }

    fun toggleTarget(verb: String): HubState.Targets? {
        val before = state.targets ?: return null
        if (!state.canSelectTargets || state.changingTargets) return null
        return when (verb) {
            "speaker" -> before.copy(speaker = !before.speaker)
            "podvol" -> before.copy(pod = !before.pod)
            else -> null
        }
    }

    fun extra(verb: String): Receiver? = if ((canRoute || showChoices) && verb.startsWith("rvol "))
        items.firstOrNull { it.id == verb.substringAfter(' ') } else null

    fun toggle(item: Receiver, include: Boolean, actions: Actions) {
        if (canPrepare) actions.prepareSpeaker(state, item.id, item.volume.takeIf { include })
        else if (canRoute) actions.command(item.select(include))
    }

    fun adjust(verb: String, level: Int, actions: Actions) {
        if (showChoices && verb.startsWith("rvol ")) {
            extra(verb)?.takeIf { canPrepare && it.on }?.let { actions.prepareSpeaker(state, it.id, level) }
        } else actions.setVolume(verb, level)
    }

    /** The same ordered list drives the disc and mixer. */
    fun mixer(scene: Scene, fallback: String): Scene {
        if (scene.alone || state.targets == null) return scene
        val main = mixerBars(scene.bars)
        val extras = if (!canRoute && !showChoices) emptyList() else items.map { item ->
            val enabled = item.on && !state.changingTargets && (canPrepare || !suspended)
            Bar("rvol " + item.id, 0, Words(R.string.verbatim, label(item, fallback)), item.volume,
                if (enabled) Bar.Look.REST else Bar.Look.DISABLED,
                if (!item.on) Words(R.string.off) else null)
        }
        if (extras.isEmpty() && main == scene.bars) return scene
        val rows = (main + extras).mapIndexed { index, bar -> bar.copy(slice = index) }
        val bad = scene.bars.firstOrNull { it.slice == scene.failed }?.verb
        val mixed = scene.copy(bars = rows, slices = rows.size, failed = rows.indexOfFirst { it.verb == bad })
        if (!canPrepare || preview.isEmpty() || !scene.source || scene.main?.does != Do.BOTH_ON ||
            scene.plain != null || !scene.ready) return mixed
        // The desktop's own Start cannot apply a phone's local choices.
        return mixed.copy(main = Choice(R.string.play_phone, Do.PLAY), source = false,
            plain = Choice(R.string.group_computer, Do.BOTH_ON),
            title = if (!state.targets.speaker && !state.targets.pod) Words(R.string.group_ready) else mixed.title,
            note = mixed.note?.takeUnless { it.id == R.string.outputs_silent })
    }

    /** Use a distinguishing part of the public registration id, independent of the order of the list. */
    fun label(item: Receiver, fallback: String): String {
        val name = item.name.ifBlank { fallback }
        val others = items.filter { it.id != item.id && it.name.ifBlank { fallback } == name }
        if (others.isEmpty()) return name
        val length = (4..item.id.length).firstOrNull { n -> others.none { it.id.takeLast(n) == item.id.takeLast(n) } }
        return "$name · ${item.id.takeLast(length ?: item.id.length)}"
    }

    companion object {
        fun of(ui: Cast.Ui, remote: Remote.Ui = Remote.Ui()): ReceiverPanel? {
            if (ui.target?.kind != Target.Kind.HOST) return null
            val state = when (ui.phase) {
                Cast.Phase.IDLE -> remote.takeIf { it.host?.id == ui.target.id && !it.away && !it.isNew && it.end == null }
                    ?.state?.takeIf { it.targets != null }
                Cast.Phase.PLAYING, Cast.Phase.CONNECTING -> ui.hub
                else -> null
            } ?: return null
            if (state.bye || state.listener || state.phase == HubState.Phase.WAITING) return null
            if (state.targets == null && (state.receivers == null || state.phase == HubState.Phase.OFF)) return null
            // Android 的原声保留在音源所在的手机，不能替其他设备切换。
            val own = ui.phase == Cast.Phase.PLAYING || ui.phase == Cast.Phase.CONNECTING ||
                (ui.phase == Cast.Phase.IDLE && state.phase == HubState.Phase.OFF)
            val canJoin = ui.phase == Cast.Phase.IDLE && !remote.offerControl && state.receivers != null && state.hostId.isNotBlank()
            val panel = ReceiverPanel(state, if (own) !ui.mutePhone else null, canJoin, remote.listening.takeIf { canJoin })
            if (!panel.showChoices || state.layoutEpoch != remote.previewEpoch || remote.preview.isEmpty()) return panel
            return panel.copy(preview = remote.preview.filterKeys { id -> panel.items.any { it.id == id && !it.on } })
        }
    }
}

@Composable
internal fun ThisPhone(panel: ReceiverPanel, actions: Actions) {
    val note = when (panel.listening) {
        null -> R.string.listen_note
        Listening.JOINING -> R.string.listen_joining
        Listening.WAITING -> R.string.listen_waiting
        Listening.READY -> R.string.listen_ready
        Listening.SYNCING -> R.string.listen_syncing
        Listening.RECEIVING -> R.string.listen_receiving
        Listening.PAUSED -> R.string.receivers_paused
        Listening.FAILED -> R.string.listen_failed
    }
    SwitchRow(stringResource(R.string.listen_here), stringResource(note), OscIcons.phone,
        panel.listening != null && panel.listening != Listening.FAILED, actions::listenHere)
}

@Composable
internal fun ReceiverPanel.summary(): String {
    val targets = state.targets ?: return additionalSummary()
    if (state.changingTargets) return stringResource(R.string.confirm_outputs)
    val primary = when {
        state.pair -> R.string.outputs_both
        targets.speaker -> R.string.outputs_computer
        targets.pod -> R.string.outputs_pod
        selected > 0 -> return stringResource(R.string.outputs_others, selected)
        else -> R.string.outputs_none
    }
    return if (selected > 0) stringResource(R.string.outputs_plus, stringResource(primary), selected) else stringResource(primary)
}

@Composable
private fun ReceiverPanel.additionalSummary(): String = when {
    showChoices && items.isNotEmpty() -> stringResource(R.string.group_preview)
    !canRoute && state.phase == HubState.Phase.OFF -> stringResource(R.string.outputs_receivers)
    !canRoute -> stringResource(R.string.receivers_read_only)
    items.isEmpty() -> stringResource(R.string.receivers_empty)
    suspended && selected > 0 -> stringResource(R.string.receivers_paused)
    else -> stringResource(R.string.receivers_count, selected, items.size)
}

@Composable
internal fun ReceiverSheet(panel: ReceiverPanel, tip: String?, actions: Actions, close: () -> Unit) =
    OscSheet(stringResource(panel.title), close, tip) {
        val hub = panel.state
        hub.targets?.let { choices ->
            val adjustable = hub.canSelectTargets && !hub.changingTargets
            Text(if (hub.calibration == "running") stringResource(R.string.calibrating) else panel.summary(),
                color = colors.inkSoft, style = Osc.Type.body)
            val unavailable = stringResource(R.string.outputs_unavailable)
            Rows(2) { i ->
                if (i == 0) OutputRow(stringResource(R.string.computer_speakers),
                    if (hub.speakerVolume < 0 || hub.trouble.startsWith("speaker")) unavailable else hub.outputs.firstOrNull { it.on }?.name,
                    choices.speaker, adjustable) { actions.selectOutputs(choices, choices.copy(speaker = it)) }
                else OutputRow(stringResource(R.string.outputs_pod),
                    if (hub.trouble.startsWith("homepod") || hub.pods.isNotEmpty() && hub.pod.isNotEmpty() && hub.pods.none { it.on }) unavailable
                    else hub.pods.firstOrNull { it.on }?.name ?: hub.pod.takeIf { it.isNotBlank() },
                    choices.pod, adjustable) { actions.selectOutputs(choices, choices.copy(pod = it)) }
            }
            hub.mute?.let { muted ->
                Rows(1) {
                    SwitchRow(stringResource(R.string.mute), null, OscIcons.mute, muted) { actions.setVolume("mute", if (it) 1 else 0) }
                }
            }
        }
        panel.phoneOutput?.let { enabled ->
            Rows(1) {
                OutputRow(stringResource(R.string.phone_original), stringResource(R.string.phone_original_note), enabled, true) {
                    Cast.setMutePhone(!it)
                }
            }
        }
        if (hub.receivers != null) Text(panel.additionalSummary(), color = colors.inkSoft, style = Osc.Type.body)
        val fallback = stringResource(R.string.receiver_computer)
        for (item in panel.items) key(item.id, panel.canPrepare) {
            val name = panel.label(item, fallback)
            Column(Modifier.fillMaxWidth()) {
                Rows(1) {
                    OutputRow(name, if (panel.canRoute || panel.canPrepare) null else stringResource(R.string.volume_spoken, item.volume),
                        item.on, panel.canRoute || panel.canPrepare) {
                        panel.toggle(item, it, actions)
                    }
                }
                // Let someone set a quiet starting volume before adding this speaker.
                if (panel.canRoute) ReceiverVolume(name, item.volume) { actions.command(item.setVolume(it)) }
                else if (panel.canPrepare && item.on) ReceiverVolume(name, item.volume) {
                    actions.prepareSpeaker(hub, item.id, it)
                }
            }
        }
    }

@Composable
private fun OutputRow(name: String, note: String?, checked: Boolean, enabled: Boolean, change: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = Osc.Size.row)
            .toggleable(checked, enabled = enabled, role = Role.Checkbox, onValueChange = change)
            .padding(horizontal = Osc.Size.cardPad, vertical = Osc.Space.s8),
        horizontalArrangement = Arrangement.spacedBy(Osc.Space.s12), verticalAlignment = Alignment.CenterVertically
    ) {
        RowText(name, note, Modifier.weight(1f))
        Checkbox(
            checked = checked, onCheckedChange = null, enabled = enabled,
            colors = CheckboxDefaults.colors(checkedColor = colors.ink, uncheckedColor = colors.inkSoft, checkmarkColor = colors.onInk)
        )
    }
}
