package com.zosc.oscsync.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.Crossfade
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.zosc.oscsync.Words
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.OscIcons
import com.zosc.oscsync.design.SyncDisc
import com.zosc.oscsync.design.SyncDiscView
import com.zosc.oscsync.design.rememberSyncDisc

// The parts of design/parts.md, in the order of that page. Speaker bars are in Bars.kt.

internal val barShape = RoundedCornerShape(Osc.Radius.bar)
internal val cardShape = RoundedCornerShape(Osc.Radius.card)

// ---- 3. Buttons ----

internal enum class Kind { MAIN, QUIET, PLAIN }

/** Lays the color of the text over whatever is pressed, and draws the focus ring for keyboards. */
@Composable
internal fun Modifier.press(source: MutableInteractionSource, ink: Color, shape: RoundedCornerShape): Modifier {
    val pressed by source.collectIsPressedAsState()
    val focused by source.collectIsFocusedAsState()
    val over by animateFloatAsState(if (pressed) Osc.Alpha.press else 0f, if (pressed) Osc.Motion.press() else Osc.Motion.color(), label = "press")
    return this.then(if (focused) Modifier.border(Osc.Stroke.focus, colors.ink, shape) else Modifier).clip(shape).drawBehind { drawRect(ink.copy(alpha = over)) }
}

/** When it turns into another button, its color and its words fade over. */
@Composable
internal fun OscButton(label: String, kind: Kind, modifier: Modifier = Modifier, icon: ImageVector? = null, busy: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) {
    val c = colors
    val source = remember { MutableInteractionSource() }
    val ink by animateColorAsState(if (kind == Kind.MAIN) c.onInk else c.ink, Osc.Motion.color(), label = "ink")
    val ground by animateColorAsState(
        when (kind) {
            Kind.MAIN -> c.ink
            Kind.QUIET -> c.well
            Kind.PLAIN -> Color.Transparent
        }, Osc.Motion.color(), label = "ground"
    )
    Crossfade(
        Triple(label, icon, busy),
        modifier.fillMaxWidth().heightIn(min = Osc.Size.button).alpha(if (enabled) 1f else Osc.Alpha.disabled).clip(barShape).background(ground).press(source, ink, barShape)
            .clickable(source, null, enabled && !busy, role = Role.Button, onClick = onClick), Osc.Motion.color(), "label"
    ) { (text, icon, busy) ->
        Row(
            Modifier.fillMaxWidth().heightIn(min = Osc.Size.button).padding(horizontal = Osc.Size.cardPad, vertical = Osc.Space.s12), Arrangement.spacedBy(Osc.Space.s8, Alignment.CenterHorizontally), Alignment.CenterVertically
        ) {
            if (icon != null) Icon(icon, null, Modifier.size(Osc.Size.icon), ink)
            if (busy) {
                val disc = rememberSyncDisc()
                LaunchedEffect(disc) { disc.set(SyncDisc.Is.DRIFT) }
                SyncDiscView(disc, size = Osc.Size.discSmall, rest = ink)
            }
            Text(text, Modifier.weight(1f, fill = false), color = ink, style = Osc.Type.name, textAlign = TextAlign.Center)
        }
    }
}

/** At the end of a row: lower than other buttons, but as easy to hit as everything else. [spoken]: the label for someone who does not see the row. */
@Composable
internal fun SmallButton(label: String, spoken: String, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    Box(Modifier.semantics { contentDescription = spoken }.heightIn(min = Osc.Size.hit).clickable(source, null, role = Role.Button, onClick = onClick), Alignment.Center) {
        Box(Modifier.heightIn(min = Osc.Size.buttonSmall).clip(barShape).background(colors.well).press(source, colors.ink, barShape).padding(horizontal = Osc.Space.s16, vertical = Osc.Space.s4), Alignment.Center) {
            Text(label, color = colors.ink, style = Osc.Type.note.copy(fontWeight = Osc.Type.name.fontWeight))
        }
    }
}

/** An icon to press. */
@Composable
internal fun IconKey(icon: ImageVector, label: String, modifier: Modifier = Modifier, hit: Dp = Osc.Size.hit, size: Dp = Osc.Size.icon, enabled: Boolean = true, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    Box(
        modifier.size(hit).alpha(if (enabled) 1f else Osc.Alpha.disabled).press(source, colors.ink, barShape).clickable(source, null, enabled, role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center
    ) { Icon(icon, label, Modifier.size(size), colors.ink) }
}

// ---- 7. Rows, choices, switches ----

/** Rows on one card, with hairlines between them. */
@Composable
internal fun Rows(count: Int, row: @Composable (Int) -> Unit) = Column(Modifier.fillMaxWidth().clip(barShape).background(colors.card)) {
    for (i in 0 until count) {
        if (i > 0) Box(Modifier.padding(start = Osc.Size.cardPad).fillMaxWidth().height(Osc.Stroke.hair).background(colors.line))
        row(i)
    }
}

@Composable
internal fun RowText(title: String, note: String?, modifier: Modifier = Modifier) = Column(modifier) {
    Text(title, color = colors.ink, style = Osc.Type.name)
    if (note != null) Text(note, color = colors.inkSoft, style = Osc.Type.note)
}

@Composable
private fun Modifier.row(source: MutableInteractionSource) =
    press(source, colors.ink, RoundedCornerShape(0.dp)).fillMaxWidth().heightIn(min = Osc.Size.row).padding(horizontal = Osc.Size.cardPad, vertical = Osc.Space.s8)

/** A row that opens or does something. */
@Composable
internal fun ActionRow(title: String, note: String? = null, icon: ImageVector? = null, end: ImageVector? = OscIcons.forward, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    Row(Modifier.clickable(source, null, role = Role.Button, onClick = onClick).row(source), Arrangement.spacedBy(Osc.Space.s12), Alignment.CenterVertically) {
        if (icon != null) Icon(icon, null, Modifier.size(Osc.Size.icon), colors.ink)
        RowText(title, note, Modifier.weight(1f))
        if (end != null) Icon(end, null, Modifier.size(Osc.Size.iconVolume), colors.inkFaint)
    }
}

/** A row out of several of which one is chosen. */
@Composable
internal fun ChoiceRow(title: String, note: String?, icon: ImageVector, chosen: Boolean, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    Row(Modifier.selectable(chosen, source, null, role = Role.RadioButton, onClick = onClick).row(source), Arrangement.spacedBy(Osc.Space.s12), Alignment.CenterVertically) {
        Icon(icon, null, Modifier.size(Osc.Size.icon), colors.ink)
        RowText(title, note, Modifier.weight(1f))
        if (chosen) Icon(OscIcons.check, null, Modifier.size(Osc.Size.icon), colors.ink)
    }
}

/** Off is a rim with a small knob, on is filled. */
@Composable
internal fun SwitchRow(title: String, note: String? = null, icon: ImageVector? = null, on: Boolean, onChange: (Boolean) -> Unit) {
    val c = colors
    val source = remember { MutableInteractionSource() }
    val color by animateFloatAsState(if (on) 1f else 0f, Osc.Motion.color(), label = "color")
    val at by animateFloatAsState(if (on) 1f else 0f, if (LocalStill.current) snap() else tween(Osc.Motion.moveMs, easing = Osc.Motion.both), label = "at")
    Row(Modifier.toggleable(on, source, null, role = Role.Switch, onValueChange = onChange).row(source), Arrangement.spacedBy(Osc.Space.s12), Alignment.CenterVertically) {
        if (icon != null) Icon(icon, null, Modifier.size(Osc.Size.icon), c.ink)
        RowText(title, note, Modifier.weight(1f))
        Canvas(Modifier.size(Osc.Size.switchWidth, Osc.Size.switchHeight)) {
            val r = size.height / 2
            val rim = Osc.Stroke.rim.toPx()
            drawRoundRect(c.ink, cornerRadius = CornerRadius(r), alpha = color)
            drawRoundRect(lerp(c.inkFaint, c.ink, color), Offset(rim / 2, rim / 2), Size(size.width - rim, size.height - rim), CornerRadius(r - rim / 2), Stroke(rim))
            drawCircle(lerp(c.inkSoft, c.onInk, color), (r - KNOB_INSET.toPx()) * (KNOB_OFF + (1 - KNOB_OFF) * at), Offset(r + at * (size.width - size.height), r))
        }
    }
}

private val KNOB_INSET = 3.dp // design: as in kit/web, .osc-switch
private const val KNOB_OFF = 0.8f

/** One out of two or three. The marker slides. */
@Composable
internal fun <T> Segments(options: List<Pair<T, String>>, chosen: T?, onChoose: (T) -> Unit) {
    val c = colors
    val index = options.indexOfFirst { it.first == chosen }
    val at by animateFloatAsState(index.coerceAtLeast(0).toFloat(), if (LocalStill.current) snap() else tween(Osc.Motion.moveMs, easing = Osc.Motion.both), label = "marker")
    val inner = RoundedCornerShape(Osc.Radius.bar - Osc.Space.s4)
    Row(
        Modifier.fillMaxWidth().clip(barShape).background(c.well).padding(Osc.Space.s4).drawBehind {
            if (index < 0) return@drawBehind
            val w = size.width / options.size
            drawRoundRect(c.chosen, Offset(at * w, 0f), Size(w, size.height), CornerRadius((Osc.Radius.bar - Osc.Space.s4).toPx()))
        }
    ) {
        for ((value, label) in options) {
            val source = remember { MutableInteractionSource() }
            Box(
                Modifier.weight(1f).heightIn(min = Osc.Size.hit).press(source, c.ink, inner).selectable(value == chosen, source, null, role = Role.RadioButton) { onChoose(value) }.padding(Osc.Space.s4),
                Alignment.Center
            ) { Text(label, color = if (value == chosen) c.ink else c.inkSoft, style = Osc.Type.name, textAlign = TextAlign.Center) }
        }
    }
}

// ---- Words ----

/** Old words leave upwards. When they are gone, new ones come from below. A number that ticks just changes. */
@Composable
internal fun Changing(words: Words, style: TextStyle, color: Color, modifier: Modifier = Modifier, maxWidth: Dp = Dp.Unspecified) {
    val still = LocalStill.current
    val shift = with(LocalDensity.current) { Osc.Feel.wordShift.roundToPx() }
    AnimatedContent(
        words to style, modifier, contentAlignment = Alignment.Center, label = "words", contentKey = { (words, style) -> words.sentence to style.fontSize },
        transitionSpec = {
            val into = tween<Float>(Osc.Motion.moveMs, Osc.Motion.leaveMs, Osc.Motion.enter)
            val enter = fadeIn(into)
            val exit = fadeOut(Osc.Motion.leave())
            (if (still) enter togetherWith exit
            else enter + slideInVertically(tween(Osc.Motion.moveMs, Osc.Motion.leaveMs, Osc.Motion.enter)) { shift } togetherWith
                exit + slideOutVertically(Osc.Motion.leave()) { -shift }).using(SizeTransform(clip = false))
        }
    ) { (words, style) -> Text(withNumerals(words.text()), Modifier.widthIn(max = maxWidth), color = color, style = style.copy(lineBreak = LineBreak.Heading), textAlign = TextAlign.Center) }
}

/** A sentence over the page that goes away by itself: a command that was not carried out. */
@Composable
internal fun Tip(text: String?, modifier: Modifier) {
    val shown = remember { Animatable(0f) }
    var last by remember { mutableStateOf("") }
    LaunchedEffect(text) {
        if (text != null) {
            last = text
            shown.animateTo(1f, Osc.Motion.move())
        } else {
            shown.animateTo(0f, Osc.Motion.leave())
        }
    }
    if (shown.value > 0f) Box(
        modifier.graphicsLayer {
            alpha = shown.value
            translationY = (1 - shown.value) * Osc.Feel.wordShift.toPx()
        }.clip(barShape).background(colors.card).border(Osc.Stroke.hair, colors.line, barShape).padding(horizontal = Osc.Size.cardPad, vertical = Osc.Space.s16)
            .semantics { liveRegion = LiveRegionMode.Polite }
    ) { Text(last, color = colors.ink, style = Osc.Type.body) }
}

@Composable
internal fun Section(title: String, content: @Composable ColumnScope.() -> Unit) = Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(Osc.Space.s12)) {
    Text(title, Modifier.padding(horizontal = Osc.Size.cardPad).semantics { heading() }, color = colors.inkSoft, style = Osc.Type.note)
    content()
}
