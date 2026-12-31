package com.zosc.oscsync.ui

import android.os.SystemClock
import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathNode
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.graphics.vector.VectorPath
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.zosc.oscsync.Cast
import com.zosc.oscsync.R
import com.zosc.oscsync.Volumes
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.OscIcons
import com.zosc.oscsync.design.SyncDisc
import kotlin.math.abs
import kotlin.math.min
import kotlin.math.roundToInt

// Speaker bars, see design/parts.md, 1.

/** What a finger does to the bars. It holds one, and with it all that move together. */
@Stable
private class Grip {
    /** Where they are, by their commands. Empty while no finger is down. */
    var at by mutableStateOf(emptyMap<String, Double>())

    /** The ones that were held last: they spring back together. */
    var last by mutableStateOf(emptySet<String>())

    /** How far they give way beyond the point where they have to stop. */
    var over by mutableStateOf(0.dp)
}

/** How far a bar has grown together with the one above it and the one below, from 0 to 1. To be read while measuring or drawing. */
private class Joined(val above: () -> Float, val below: () -> Float) {
    /** How many pixels it reaches into the seam above it and into the one below. */
    fun Density.up() = (REACH * above()).roundToPx()
    fun Density.down() = (REACH * below()).roundToPx()

    companion object {
        /** Of the gap between two bars one line is left. Each of them takes half of the rest. */
        private val REACH = (Osc.Size.barGap - Osc.Stroke.hair) / 2
        val NOT = Joined({ 0f }, { 0f })
    }
}

/** What is inside reaches into the seams, but does not take up more room for that. */
private fun Modifier.reaching(joined: Joined) = layout { inside, constraints ->
    val (up, down) = with(joined) { up() to down() }
    val p = inside.measure(constraints)
    layout(p.width, p.height - up - down) { p.place(0, -up) }
}

/** What is inside stays where it is while the bar around it reaches into the seams. */
private fun Modifier.staying(joined: Joined) = layout { inside, constraints ->
    val (up, down) = with(joined) { up() to down() }
    val p = inside.measure(constraints)
    layout(p.width, p.height + up + down) { p.place(0, up) }
}

/**
 * One bar per speaker, and on every seam between two of them a key that [onLink] opens and closes. While they are
 * [linked] the bars lie against each other and move together. A bar that is muted or that has no volume right now
 * stays apart. [met] is false until the disc has closed: the bars become one in the same frame as its slices do.
 */
@Composable
internal fun SpeakerBars(bars: List<Bar>, disc: SyncDisc, linked: Boolean, met: Boolean, modifier: Modifier, actions: Actions, onDetails: (String) -> Unit, onLink: (Boolean) -> Unit, panel: ReceiverPanel? = null) {
    val still = LocalStill.current
    val grip = remember { Grip() }
    val give by animateDpAsState(grip.over, if (grip.at.isNotEmpty()) snap() else Osc.Motion.touch(), label = "give")
    val seams = bars.zipWithNext { a, b ->
        key(a.verb, b.verb) { animateFloatAsState(if (linked && met && a.moves && b.moves) 1f else 0f, if (still) snap() else tween(Osc.Motion.moveMs, easing = Osc.Motion.both), label = "seam") }
    }
    Layout({
        bars.forEachIndexed { i, bar ->
            key(bar.verb, panel?.canPrepare) {
                val targets = panel?.state?.targets
                val extra = panel?.extra(bar.verb)
                val selected = extra?.on ?: (panel?.state?.includesVolume(bar.verb) != false)
                Row(Modifier.graphicsLayer { translationX = if (selected) disc.row(bar.slice).dp.toPx() else 0f },
                    verticalAlignment = Alignment.CenterVertically) {
                    if (targets != null) {
                        val next = panel.toggleTarget(bar.verb)
                        val available = next != null || (extra != null && !panel.state.changingTargets && (panel.canPrepare || !panel.suspended))
                        Box(Modifier.size(Osc.Size.hit).toggleable(selected, enabled = available, role = Role.Switch) {
                            if (extra != null) panel.toggle(extra, it, actions)
                            else if (next != null) actions.selectOutputs(targets, next)
                        }, contentAlignment = Alignment.Center) {
                            Icon(if (selected) OscIcons.sound else OscIcons.mute, bar.name.text(), Modifier.size(Osc.Size.icon),
                                if (selected && available) colors.ink else colors.inkSoft)
                        }
                    }
                    SpeakerBar(
                        bar, bar.group(bars, linked), grip, { if (bar.verb in grip.last) give else 0.dp },
                        { if (selected) disc.lit(bar.slice) else 0f },
                        Joined({ seams.getOrNull(i - 1)?.value ?: 0f }, { seams.getOrNull(i)?.value ?: 0f }),
                        Modifier.weight(1f), targets == null,
                        { onDetails(bar.verb) }, bar.tap?.let { command -> { actions.command(command) } }
                    ) { verb, level ->
                        if (panel == null) actions.setVolume(verb, level) else panel.adjust(verb, level, actions)
                    }
                }
            }
        }
        for (i in seams.indices) key(bars[i].verb, "key") {
            val a = bars[i]
            val canLink = a.moves && bars.subList(i + 1, bars.size).any { it.moves }
            Clasp(linked, met && canLink, Modifier.offset { IntOffset(if (linked && a.verb in grip.last) give.roundToPx() else 0, 0) }, onLink)
        }
    }, modifier) { parts, c ->
        val rows = parts.take(bars.size).map { it.measure(Constraints(c.maxWidth, c.maxWidth)) }
        val keys = parts.drop(bars.size).map { it.measure(Constraints()) }
        val gap = Osc.Size.barGap.roundToPx()
        val tops = rows.runningFold(0) { y, row -> y + row.height + gap }
        layout(c.maxWidth, (tops.last() - gap).coerceAtLeast(0)) {
            rows.forEachIndexed { i, row -> row.place(0, tops[i]) }
            // Right below the number of the bar above.
            keys.forEachIndexed { i, key -> key.place(c.maxWidth - CLASP_INSET.roundToPx() - key.width, tops[i + 1] - gap / 2 - key.height / 2) }
        }
    }
}

/**
 * Taps, drags and accessibility adjustments share the same scale, links and safety stops.
 * The chevron opens details. Long-pressing the bar also opens them.
 *
 * A speaker that is gone or does not take part has nothing to pull. Then the whole bar is a button for [onTap].
 *
 * [all]: this one and those that move with it. [lit] is how far it has taken on the color of sync. It is read while
 * drawing, so that the bar lights up in the same frame as its slice of the disc.
 */
@Composable
private fun SpeakerBar(
    bar: Bar, all: List<Volumes.One>, grip: Grip, give: () -> Dp, lit: () -> Float, joined: Joined, modifier: Modifier, showIcon: Boolean, onDetails: () -> Unit, onTap: (() -> Unit)?, onChange: (String, Int) -> Unit
) {
    val view = LocalView.current
    val name = bar.name.text()
    val note = bar.note?.text()
    val spoken = when (bar.look) {
        Bar.Look.MUTED -> stringResource(R.string.muted)
        Bar.Look.REST, Bar.Look.DISABLED -> stringResource(R.string.volume_spoken, bar.volume)
        else -> note.orEmpty()
    }
    val words = remember { mutableStateOf(Rect.Zero) }
    val now by rememberUpdatedState(all)
    val change by rememberUpdatedState(onChange)
    val details by rememberUpdatedState(onDetails.takeIf { bar.details })
    val held = grip.at[bar.verb]
    val shown by animateFloatAsState(held?.toFloat() ?: bar.volume.toFloat(), if (held != null) snap() else Osc.Motion.quick(), label = "volume")

    // Cancel the old pull if a second speaker disappears, is muted or is unlinked under the finger.
    val drag = if (!bar.slides) Modifier else Modifier.pointerInput(bar.verb, all.map { it.verb }) {
        var pull: Volumes.Pull? = null
        var at = emptyMap<String, Double>()
        var told = false
        fun end() {
            if (pull == null) return
            pull = null
            grip.at -= at.keys
            grip.over = 0.dp
        }
        try {
            detectHorizontalDragGestures(
                onDragStart = {
                    pull = Cast.volumes.grab(bar.verb, now)
                    at = now.associate { it.verb to it.volume.toDouble() }
                    told = false
                    grip.at += at
                    grip.last = at.keys
                },
                onDragEnd = ::end, onDragCancel = ::end
            ) { event, _ ->
                event.consume()
                val p = pull ?: return@detectHorizontalDragGestures
                val value = Volumes.position(event.position.x, size.width) ?: return@detectHorizontalDragGestures
                val beyond = if (p.stop < 100) value - p.stop else 0.0
                if (beyond > 0 && !told) {
                    told = true
                    view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
                }
                grip.over = Osc.Feel.overPull * (beyond / BEYOND).coerceIn(0.0, 1.0).toFloat()
                val to = p.move(min(value, p.stop))
                for ((verb, v) in to) if (v.roundToInt() != at.getValue(verb).roundToInt()) change(verb, v.roundToInt())
                at = to
                grip.at += to
            }
        } finally {
            end() // the speaker may be gone in the middle of a pull
        }
    }
    val source = remember { MutableInteractionSource() }
    val tap = when {
        bar.slides -> Modifier.pointerInput(bar.verb, bar.details, all.map { it.verb }) {
            detectTapGestures(onLongPress = if (bar.details) { _ -> details?.invoke() } else null) { at ->
                val value = Volumes.position(at.x, size.width) ?: return@detectTapGestures
                for ((verb, v) in Cast.volumes.set(bar.verb, value.roundToInt(), now, SystemClock.elapsedRealtime())) change(verb, v)
            }
        }
        onTap != null -> Modifier.clickable(source, null, onClick = onTap)
        else -> Modifier
    }
    BarBody(
        bar.look, name, note, details.takeIf { bar.slides }, bar.limit, { 0f to shown / 100 }, lit, wide(held != null, 0), give, joined, words, source.takeIf { !bar.slides },
        modifier.systemGestureExclusion().then(tap).then(drag).clearAndSetSemantics {
            contentDescription = name
            stateDescription = spoken
            val open = if (bar.slides) details else onTap
            if (open != null) onClick {
                open()
                true
            }
            if (bar.slides) {
                progressBarRangeInfo = ProgressBarRangeInfo(bar.volume.toFloat(), 0f..100f, 0)
                setProgress {
                    for ((verb, v) in Cast.volumes.set(bar.verb, it.roundToInt().coerceIn(0, 100), now, SystemClock.elapsedRealtime())) change(verb, v)
                    true
                }
            } else if (onTap != null) role = Role.Button else disabled()
        }
    ) {
        when (bar.look) {
            Bar.Look.WAIT -> Unit
            Bar.Look.BAD -> Icon(OscIcons.retry, null, Modifier.size(Osc.Size.icon), colors.ink)
            Bar.Look.OUT -> if (onTap != null) Icon(if (note == null) OscIcons.plus else OscIcons.retry, null, Modifier.size(Osc.Size.icon), colors.ink)
            else -> Loudness(shown.roundToInt(), bar.look == Bar.Look.MUTED, showIcon)
        }
    }
}

private const val BEYOND = 20

/** Only confirmed volume changes update the receiver's number and fill. */
@Composable
internal fun ReceiverVolume(name: String, volume: Int, onChange: (Int) -> Unit) {
    val current by rememberUpdatedState(volume)
    val send by rememberUpdatedState(onChange)
    var held by remember { mutableStateOf(false) }
    val label = stringResource(R.string.receiver_volume)
    val spoken = stringResource(R.string.volume_spoken, volume)
    val bounds = remember { mutableStateOf(Rect.Zero) }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        IconKey(OscIcons.minus, stringResource(R.string.receiver_quieter, name), enabled = volume > 0) { send(volume - 1) }
        BarBody(
            Bar.Look.REST, label, null, null, null, { 0f to volume / 100f }, { 0f }, wide(held, 0), { 0.dp }, Joined.NOT, bounds, null,
            Modifier.weight(1f).pointerInput(Unit) {
                detectTapGestures { at ->
                    Volumes.position(at.x, size.width)?.roundToInt()?.takeIf { it != current }?.let(send)
                }
            }.pointerInput(Unit) {
                var wanted = 0
                detectHorizontalDragGestures(
                    onDragStart = { wanted = current; held = true },
                    onDragEnd = { held = false }, onDragCancel = { held = false }
                ) { event, _ ->
                    event.consume()
                    val value = Volumes.position(event.position.x, size.width)?.roundToInt() ?: return@detectHorizontalDragGestures
                    if (wanted != value) { wanted = value; send(value) }
                }
            }.clearAndSetSemantics {
                contentDescription = "$name, $label"
                stateDescription = spoken
                progressBarRangeInfo = ProgressBarRangeInfo(volume.toFloat(), 0f..100f, 99)
                setProgress { send(it.roundToInt().coerceIn(0, 100)); true }
            }
        ) { Loudness(volume, false, false) }
        IconKey(OscIcons.plus, stringResource(R.string.receiver_louder, name), enabled = volume < 100) { send(volume + 1) }
    }
}

/** A loudspeaker and the number. The number has room for two digits, so that the loudspeaker does not move about. */
@Composable
private fun Loudness(volume: Int, muted: Boolean, showIcon: Boolean) = Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
    if (showIcon) Icon(if (muted) OscIcons.mute else OscIcons.sound, null, Modifier.size(Osc.Size.iconVolume), if (muted) colors.ink else colors.inkSoft)
    Box(contentAlignment = Alignment.CenterEnd) {
        Text("00", Modifier.alpha(0f), style = Osc.Type.readout)
        Text(volume.toString(), style = Osc.Type.readout, color = if (muted) colors.inkSoft else colors.ink)
    }
}

/** The same bar for a value that goes both ways from the middle. */
@Composable
internal fun BalanceBar(name: String, value: Int, range: Int, number: String, unit: String, onChange: (Int) -> Unit) {
    var held by remember { mutableStateOf<Float?>(null) }
    var hints by remember { mutableIntStateOf(0) }
    val words = remember { mutableStateOf(Rect.Zero) }
    val now by rememberUpdatedState(value)
    val change by rememberUpdatedState(onChange)
    val shown by animateFloatAsState(held ?: value.toFloat(), if (held != null) snap() else Osc.Motion.quick(), label = "balance")
    BarBody(
        Bar.Look.REST, name, null, null, 50, {
            val at = 0.5f + shown / range / 2
            minOf(0.5f, at) to maxOf(0.5f, at)
        }, { 0f }, wide(held != null, hints), { 0.dp }, Joined.NOT, words, null,
        Modifier.systemGestureExclusion().pointerInput(Unit) { detectTapGestures { hints++ } }.pointerInput(range) {
            detectHorizontalDragGestures(onDragStart = { held = now.toFloat() }, onDragEnd = { held = null }, onDragCancel = { held = null }) { event, dx ->
                event.consume()
                val old = held ?: now.toFloat()
                val new = (old + dx / size.width * 2 * range).coerceIn(-range.toFloat(), range.toFloat())
                if (new.roundToInt() != old.roundToInt()) change(new.roundToInt())
                held = new
            }
        }.clearAndSetSemantics {
            contentDescription = name
            stateDescription = "$number $unit"
            progressBarRangeInfo = ProgressBarRangeInfo(value.toFloat(), -range.toFloat()..range.toFloat(), 0)
            setProgress {
                onChange(it.roundToInt().coerceIn(-range, range))
                true
            }
        }, edgeAtStart = shown < 0
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(Osc.Space.s4)) {
            Text(number, Modifier.alignByBaseline(), style = Osc.Type.readout, color = colors.ink)
            Text(unit, Modifier.alignByBaseline(), style = Osc.Type.note, color = colors.inkSoft)
        }
    }
}

/** How wide the edge is: twice as wide under a finger, and for a moment after a tap that did nothing. */
@Composable
private fun wide(held: Boolean, hints: Int): () -> Float {
    val wide = remember { Animatable(1f) }
    LaunchedEffect(held) { wide.animateTo(if (held) 2f else 1f, if (held) Osc.Motion.press() else Osc.Motion.color()) }
    LaunchedEffect(hints) {
        if (hints == 0) return@LaunchedEffect
        wide.snapTo(2f)
        wide.animateTo(1f, Osc.Motion.color())
    }
    return { wide.value }
}

/**
 * [more]: an arrow after the name says that there is something behind it. [mark]: where two small marks are, in percent.
 * [fill]: from where to where it is filled. [words]: is told where the name is. [source]: whether it is pressed, for a
 * bar that is a button. [end]: what is on the right.
 */
@Composable
private fun BarBody(
    look: Bar.Look, name: String, note: String?, more: (() -> Unit)?, mark: Int?, fill: () -> Pair<Float, Float>, lit: () -> Float, wide: () -> Float, give: () -> Dp, joined: Joined, words: MutableState<Rect>,
    source: MutableInteractionSource?, modifier: Modifier, edgeAtStart: Boolean = false, end: @Composable () -> Unit
) {
    val row = remember { arrayOfNulls<LayoutCoordinates>(1) }
    val c = colors
    @Composable
    fun part(on: Boolean, label: String) = animateFloatAsState(if (on) 1f else 0f, Osc.Motion.color(), label = label)
    val bad by part(look == Bar.Look.BAD, "bad")
    val quiet by part(look == Bar.Look.MUTED, "quiet")
    val there by part(look != Bar.Look.WAIT && look != Bar.Look.OUT, "there")
    val edged by part(look != Bar.Look.DISABLED, "edge")
    val strength by animateFloatAsState(if (look == Bar.Look.DISABLED) Osc.Alpha.disabled else 1f, Osc.Motion.color(), label = "strength")
    val out = look == Bar.Look.OUT
    Row(
        modifier.offset { IntOffset(give().roundToPx(), 0) }.fillMaxWidth()
            .reaching(joined).graphicsLayer {
                fun corner(share: Float) = Osc.Radius.bar + (Osc.Space.s4 - Osc.Radius.bar) * share
                val (above, below) = corner(joined.above()) to corner(joined.below())
                alpha = strength
                shape = RoundedCornerShape(above, above, below, below)
                clip = true
            }.then(if (out) Modifier.border(Osc.Stroke.rim, c.inkFaint, barShape) else Modifier.background(c.card)).drawBehind {
                if (there == 0f) return@drawBehind
                val tone = lit()
                val (from, to) = fill()
                val x0 = from * size.width
                val x1 = to * size.width
                drawRect(lerp(lerp(c.fill, c.syncFill, tone), c.alertFill, bad), Offset(x0, 0f), Size(x1 - x0, size.height), alpha = there)
                val edge = lerp(lerp(lerp(c.ink, c.sync, tone), c.inkFaint, quiet), c.alert, bad)
                val w = Osc.Size.edge.toPx() * wide()
                val x = (if (edgeAtStart) x0 else x1 - w).coerceIn(0f, size.width - w)
                val apart = Osc.Stroke.hair.toPx()
                val near = Osc.Space.s4.toPx()
                val at = words.value.translate(0f, with(joined) { up() }.toFloat())
                // The edge passes behind the words: only its two ends show.
                if (x + w > at.left - near && x < at.right + near) {
                    drawRect(edge, Offset(x, 0f), Size(w, at.top - apart), alpha = there * edged)
                    drawRect(edge, Offset(x, at.bottom + apart), Size(w, size.height - at.bottom - apart), alpha = there * edged)
                } else {
                    drawRect(edge, Offset(x, 0f), Size(w, size.height), alpha = there * edged)
                }
                val m = size.width * (mark ?: 0) / 100
                if (mark != null && abs(m - (if (edgeAtStart) x0 else x1)) > near) {
                    val high = Osc.Size.tick.toPx()
                    drawRect(c.inkFaint, Offset(m, 0f), Size(apart, high), alpha = there)
                    drawRect(c.inkFaint, Offset(m, size.height - high), Size(apart, high), alpha = there)
                }
            }.then(if (source != null) Modifier.press(source, c.ink, barShape) else Modifier)
            .staying(joined).onPlaced { row[0] = it }.heightIn(min = Osc.Size.bar).padding(horizontal = Osc.Size.cardPad, vertical = Osc.Space.s8),
        Arrangement.spacedBy(Osc.Space.s12), Alignment.CenterVertically
    ) {
        Box(Modifier.weight(1f)) {
            Column(Modifier.onPlaced { w -> row[0]?.let { words.value = it.localBoundingBoxOf(w) } }) {
                Row(horizontalArrangement = Arrangement.spacedBy(Osc.Space.s4), verticalAlignment = Alignment.CenterVertically) {
                    Text(name, Modifier.weight(1f, fill = false), color = if (out) c.inkSoft else c.ink, style = Osc.Type.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (more != null) Icon(OscIcons.down, null, Modifier.size(Osc.Size.iconSmall).clickable(onClick = more), c.inkSoft)
                }
                if (note != null) Text(note, color = if (look == Bar.Look.BAD) c.alert else c.inkSoft, style = Osc.Type.note, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        end()
    }
}

// ---- The key between two bars ----

/** From the right end of the bars to where one can press the key. */
private val CLASP_INSET = Osc.Size.cardPad - 6.dp - (Osc.Size.hit - Osc.Size.clasp) / 2 // design: as in kit/web, .osc-clasp

/** Closes and opens the link between two bars. The two halves of its icon come together and a pin grows between them. */
@Composable
private fun Clasp(closed: Boolean, there: Boolean, modifier: Modifier, onChange: (Boolean) -> Unit) = Box(modifier) { // always one node, even when it is empty
    val c = colors
    val label = stringResource(R.string.link)
    val source = remember { MutableInteractionSource() }
    val seen by animateFloatAsState(if (there) 1f else 0f, Osc.Motion.color(), label = "seen")
    val tone by animateFloatAsState(if (closed) 1f else 0f, Osc.Motion.color(), label = "tone")
    val shut by animateFloatAsState(if (closed) 1f else 0f, if (LocalStill.current) snap() else tween(Osc.Motion.moveMs, easing = Osc.Motion.both), label = "shut")
    if (there || seen > 0f) Box(
        Modifier.size(Osc.Size.hit).graphicsLayer { alpha = seen }.toggleable(closed, source, null, there, Role.Switch, onChange).semantics { contentDescription = label }.drawBehind {
            val r = Osc.Size.clasp.toPx() / 2
            drawCircle(c.card, r + Osc.Stroke.icon.toPx())
            drawCircle(lerp(c.well, c.ink, tone), r)
        }, Alignment.Center
    ) {
        Box(Modifier.size(Osc.Size.clasp).press(source, lerp(c.ink, c.onInk, tone), CircleShape), Alignment.Center) {
            Canvas(Modifier.size(Osc.Size.icon)) {
                val color = lerp(c.ink, c.onInk, tone)
                val line = Stroke(Osc.Stroke.icon.value)
                scale(size.width / 24, Offset.Zero) { // design: icons are drawn on a grid of 24
                    translate(top = CLOSER * shut) { drawPath(halves[0], color, style = line) }
                    translate(top = -CLOSER * shut) { drawPath(halves[1], color, style = line) }
                    if (shut > 0) scale(1f, shut, Offset(12f, 12f)) { drawPath(pin, color, style = line) }
                }
            }
        }
    }
}

/** How far each half of the open icon is from where it is in the closed one. */
private const val CLOSER = 1.2f
private val halves by lazy { lines(OscIcons.unlink) }
private val pin by lazy { lines(OscIcons.link).last() }

/** The separate lines of an icon. */
private fun lines(icon: ImageVector): List<Path> {
    val nodes = icon.root.filterIsInstance<VectorPath>().single().pathData
    val starts = nodes.indices.filter { nodes[it] is PathNode.MoveTo } + nodes.size
    return starts.zipWithNext { from, to -> PathParser().addPathNodes(nodes.subList(from, to)).toPath() }
}
