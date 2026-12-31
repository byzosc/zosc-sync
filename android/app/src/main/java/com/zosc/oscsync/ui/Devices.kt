package com.zosc.oscsync.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import com.zosc.oscsync.Cast
import com.zosc.oscsync.R
import com.zosc.oscsync.Target
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.OscIcons
import com.zosc.oscsync.discovery.Probe
import kotlinx.coroutines.launch

@Composable
internal fun DeviceRows(ui: Cast.Ui, onChoose: (Target) -> Unit) {
    // The chosen one may be out of sight at the moment.
    val all = ui.target?.takeIf { t -> ui.devices.none { it.id == t.id } }?.let { listOf(it) + ui.devices } ?: ui.devices
    Rows(all.size) { i ->
        val t = all[i]
        val host = t.kind == Target.Kind.HOST
        ChoiceRow(
            t.name, if (host) stringResource(R.string.host_subtitle) else if (t.isHomePod) "HomePod" else stringResource(R.string.speaker_subtitle),
            if (host) OscIcons.computer else OscIcons.speaker, t.id == ui.target?.id
        ) { onChoose(t) }
    }
}

/** Slides up from the bottom. [content] gets a function that closes it and then does something. [tip]: what the computer did not do. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun OscSheet(title: String, onClose: () -> Unit, tip: String? = null, content: @Composable ColumnScope.(close: (then: () -> Unit) -> Unit) -> Unit) {
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val scope = rememberCoroutineScope()
    val close: (() -> Unit) -> Unit = { then ->
        scope.launch { state.hide() }.invokeOnCompletion {
            onClose()
            then()
        }
    }
    ModalBottomSheet(
        onClose, sheetState = state, sheetMaxWidth = Osc.Size.panel, shape = RoundedCornerShape(topStart = Osc.Radius.card, topEnd = Osc.Radius.card), containerColor = colors.ground,
        scrimColor = colors.scrim, dragHandle = null
    ) {
        Box {
            Column(
                Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = Osc.Size.margin, vertical = Osc.Space.s24).navigationBarsPadding(), Arrangement.spacedBy(Osc.Space.s20)
            ) {
                Text(title, color = colors.ink, style = Osc.Type.title)
                content(close)
            }
            Tip(tip, Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(Osc.Size.margin))
        }
    }
}

/** Where to play. */
@Composable
internal fun DeviceSheet(ui: Cast.Ui, onChoose: (Target) -> Unit, onAddress: () -> Unit, onClose: () -> Unit) = OscSheet(stringResource(R.string.where_to), onClose) { close ->
    DeviceRows(ui) { t -> close { onChoose(t) } }
    Rows(1 + ui.saved.size) { i ->
        if (i == 0) ActionRow(stringResource(R.string.enter_address), icon = OscIcons.keyboard) { close(onAddress) }
        else ActionRow(stringResource(R.string.remove, ui.saved[i - 1].name), icon = OscIcons.close, end = null) { Cast.forget(ui.saved[i - 1]) }
    }
}

/** Grows a little and fades in. */
@Composable
internal fun OscDialog(onClose: () -> Unit, content: @Composable ColumnScope.() -> Unit) = Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false)) {
    val shown = remember { Animatable(0f) }
    val still = LocalStill.current
    LaunchedEffect(Unit) { shown.animateTo(1f, Osc.Motion.move()) }
    // As dark behind it as behind a sheet.
    val window = (LocalView.current.parent as? DialogWindowProvider)?.window
    val dim = colors.scrim.alpha
    SideEffect { window?.setDimAmount(dim) }
    Column(
        Modifier.padding(Osc.Size.margin).widthIn(max = Osc.Size.panel).fillMaxWidth().graphicsLayer {
            alpha = shown.value
            scaleX = if (still) 1f else Osc.Feel.dialogFrom + (1 - Osc.Feel.dialogFrom) * shown.value
            scaleY = scaleX
        }.clip(cardShape).background(colors.card).padding(Osc.Space.s24), Arrangement.spacedBy(Osc.Space.s16), content = content
    )
}

@Composable
internal fun TwoButtons(quiet: String, onQuiet: () -> Unit, main: String, busy: Boolean = false, onMain: () -> Unit) =
    Row(Modifier.fillMaxWidth().padding(top = Osc.Space.s8), Arrangement.spacedBy(Osc.Space.s8)) {
        OscButton(quiet, Kind.QUIET, Modifier.weight(1f), onClick = onQuiet)
        OscButton(main, Kind.MAIN, Modifier.weight(1f), busy = busy, onClick = onMain)
    }

/** For devices that discovery cannot see, for example behind a VPN or a router that keeps Wi-Fi devices apart. */
@Composable
internal fun AddressDialog(onFound: (Target) -> Unit, onClose: () -> Unit) {
    var text by rememberSaveable { mutableStateOf("") }
    var checking by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<Int?>(null) }
    val focus = remember { FocusRequester() }
    val label = stringResource(R.string.enter_address)
    fun add() {
        if (Probe.isAddress(text.trim())) checking = true else problem = R.string.address_wrong
    }
    LaunchedEffect(Unit) { focus.requestFocus() }
    LaunchedEffect(checking) {
        if (!checking) return@LaunchedEffect
        val found = Probe.identify(text.trim())
        checking = false
        if (found == null) problem = R.string.address_nothing else onFound(found)
    }
    OscDialog(onClose) {
        Text(label, color = colors.ink, style = Osc.Type.title)
        Text(stringResource(R.string.address_do), color = colors.inkSoft, style = Osc.Type.body)
        val source = remember { MutableInteractionSource() }
        val focused by source.collectIsFocusedAsState()
        val shape = RoundedCornerShape(Osc.Radius.bar)
        BasicTextField(
            text, {
                text = it
                problem = null
            }, Modifier.fillMaxWidth().focusRequester(focus).semantics { contentDescription = label }, enabled = !checking, singleLine = true,
            textStyle = Osc.Type.body.copy(color = colors.ink), cursorBrush = SolidColor(colors.ink), interactionSource = source,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Done), keyboardActions = KeyboardActions { add() },
            decorationBox = { field ->
                Box(
                    Modifier.fillMaxWidth().heightIn(min = Osc.Size.button).clip(shape).background(colors.well)
                        .then(if (focused) Modifier.border(Osc.Stroke.focus, colors.ink, shape) else Modifier).padding(horizontal = Osc.Size.cardPad),
                    Alignment.CenterStart
                ) {
                    if (text.isEmpty()) Text("192.168.1.20", color = colors.inkSoft, style = Osc.Type.body)
                    field()
                }
            }
        )
        problem?.let { Text(stringResource(it), color = colors.alert, style = Osc.Type.note) }
        TwoButtons(stringResource(R.string.cancel), onClose, stringResource(if (checking) R.string.checking else R.string.add), checking, ::add)
    }
}
