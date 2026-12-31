package com.zosc.oscsync.ui

import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import com.zosc.oscsync.Cast
import com.zosc.oscsync.R
import com.zosc.oscsync.Remote
import com.zosc.oscsync.Words
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.OscIcons
import com.zosc.oscsync.design.OscName
import com.zosc.oscsync.design.SyncDisc
import com.zosc.oscsync.design.SyncDiscView
import com.zosc.oscsync.design.rememberSyncDisc
import com.zosc.oscsync.hub.HubState
import kotlinx.coroutines.delay
import kotlin.math.max
import kotlin.math.min

/** After so many milliseconds of the same wait the screen says something new. */
private val STEPS = longArrayOf(Scene.AT_ONCE_MS, Osc.Wait.lost, Osc.Wait.slow, Osc.Wait.giveUp)

/** So long a button is at work at least, so that one sees that it was pressed. */
private const val TRYING_MS = 1000L // the same in the web remote
private val NAME = 23.dp // design: the height of the drawn name in the bar at the top, the same as in kit/web

/** Less than this is too low for one thing below the other, for example on a phone that lies on its side. */
private val LOW = 480.dp // design: a layout limit, nothing one can see

/** What plays where, how loud, and the one button that matters most right now. */
@Composable
internal fun MainPage(ui: Cast.Ui, remote: Remote.Ui, tip: String?, actions: Actions, onDo: (Do) -> Unit, onDetails: (String) -> Unit, onSettings: () -> Unit) {
    var round by remember { mutableIntStateOf(0) }
    val wait = Scene.waitingFor(ui, remote)
    var waited by remember(wait, round) { mutableLongStateOf(0) }
    LaunchedEffect(wait, round) {
        if (wait == null) return@LaunchedEffect
        for (ms in STEPS) {
            delay(ms - waited)
            waited = ms
        }
    }
    var tries by remember { mutableIntStateOf(0) }
    var trying by remember { mutableStateOf(false) }
    LaunchedEffect(tries) {
        delay(TRYING_MS)
        trying = false
    }
    val fallback = stringResource(R.string.receiver_computer)
    val scene = Scene.of(ui, remote, waited, stringResource(R.string.language_code))?.let {
        if (trying && it.main?.does == Do.TRY_NOW) it.trying() else it.receivers?.mixer(it, fallback) ?: it
    }
    val act: (Do) -> Unit = {
        when (it) {
            Do.SEARCH -> round++
            Do.TRY_NOW -> {
                trying = true
                tries++
                onDo(it)
            }
            else -> onDo(it)
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize(), Alignment.TopCenter) {
        val beside = maxHeight < LOW && maxWidth > maxHeight
        Column(Modifier.widthIn(max = if (beside && scene != null) Osc.Size.panel * 2 else Osc.Size.panel).fillMaxSize()) {
            TopBar(ui.target?.name, { onDo(Do.CHOOSE) }, onSettings)
            if (scene == null) Devices(ui, act, actions) else Stage(scene, ui.phase == Cast.Phase.PLAYING, remote.state?.level ?: 0.0, ui.together(ui.hub ?: remote.state), tip, beside, act, onDetails, actions)
        }
    }
}

@Composable
private fun TopBar(name: String?, onName: () -> Unit, onSettings: () -> Unit) = Row(
    Modifier.fillMaxWidth().heightIn(min = Osc.Size.head).padding(horizontal = Osc.Space.s8), Arrangement.SpaceBetween, Alignment.CenterVertically
) {
    if (name == null) OscName(NAME, Modifier.padding(start = Osc.Space.s12)) else {
        val source = remember { MutableInteractionSource() }
        Row(
            Modifier.weight(1f, fill = false).press(source, colors.ink, RoundedCornerShape(Osc.Radius.bar)).clickable(source, null, onClickLabel = stringResource(R.string.choose_other), role = Role.Button, onClick = onName)
                .heightIn(min = Osc.Size.hit).padding(horizontal = Osc.Space.s12),
            Arrangement.spacedBy(Osc.Space.s4), Alignment.CenterVertically
        ) {
            Text(name, Modifier.weight(1f, fill = false), color = colors.ink, style = Osc.Type.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Icon(OscIcons.down, null, Modifier.size(Osc.Size.iconSmall), colors.inkFaint)
        }
    }
    IconKey(OscIcons.settings, stringResource(R.string.settings), onClick = onSettings)
}

/**
 * The disc, the words that go with it, and below them everything one can touch. [casting]: this phone plays, so its own
 * sound moves the disc. Otherwise [level] does, from the computer. [linked]: the volumes move together. [tip]: what the
 * computer did not do.
 */
@Composable
private fun Stage(scene: Scene, casting: Boolean, level: Double, linked: Boolean, tip: String?, beside: Boolean, onDo: (Do) -> Unit, onDetails: (String) -> Unit, actions: Actions) {
    val view = LocalView.current
    val new = rememberSyncDisc(scene.slices)
    // Coming back from another page, everything has been in sync for a while. That is not worth a scene.
    val disc = remember(new) { new.also { if (scene.disc == SyncDisc.Is.LOCK) Snapshot.withoutReadObservation { it.place(SyncDisc.Is.LOCK) } } }
    LaunchedEffect(disc) { disc.onLock = { view.performHapticFeedback(HapticFeedbackConstants.CONFIRM) } }
    LaunchedEffect(disc, scene.disc, scene.failed) { disc.set(scene.disc, scene.failed) }
    val muted = scene.bars.filter { it.look == Bar.Look.MUTED || it.look == Bar.Look.DISABLED }.map { it.slice }
    LaunchedEffect(disc, muted, scene.slices) { for (i in 0 until disc.count) disc.mute(i, i in muted) }
    val there by rememberUpdatedState(level)
    LaunchedEffect(disc, casting) {
        if (casting) Cast.level.collect { disc.level = it.toDouble() } else snapshotFlow { there }.collect { disc.level = it }
    }

    // "In step" is said in the very frame in which the slices meet, not when the news arrives.
    val met = scene.disc != SyncDisc.Is.LOCK || disc.inSync || scene.slices < 2
    var said by remember { mutableStateOf(scene) }
    if (met) said = scene

    // Whoever presses the key between the bars is told for a moment what it does.
    var pressed by remember { mutableStateOf<Boolean?>(null) }
    var times by remember { mutableIntStateOf(0) }
    LaunchedEffect(times) {
        delay(Osc.Wait.hint)
        pressed = null
    }
    val words = pressed?.takeUnless { said.alone || said.bars.size < 2 }?.let { said.copy(note = Words(if (it) R.string.linked_now else R.string.unlinked_now)) } ?: said
    val controls = @Composable {
        // Nothing comes in piece by piece when the page opens.
        AnimatedVisibility(!scene.blank, enter = fadeIn(Osc.Motion.color()), exit = fadeOut(Osc.Motion.leave())) {
            Controls(scene, disc, linked, met, tip, onDo, onDetails, actions) {
                pressed = it
                times++
                actions.link(it)
            }
        }
    }

    if (beside) Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f).fillMaxHeight().verticalScroll(rememberScrollState()), Alignment.Center) { Hero(words, scene.alone, disc) }
        Box(Modifier.weight(1f).fillMaxHeight().verticalScroll(rememberScrollState()), Alignment.Center) { controls() }
    } else BoxWithConstraints(Modifier.fillMaxSize()) {
        val (viewport, top) = with(LocalDensity.current) { maxHeight.roundToPx() to discTop(maxHeight).roundToPx() }
        TwoGroups(viewport, top, Modifier.verticalScroll(rememberScrollState()), { Hero(words, scene.alone, disc) }, controls)
    }
}

/**
 * How far down the disc is: as far as the fullest page allows. It is the same on every page, so that the disc stays
 * where it is while words and buttons change.
 */
@Composable
private fun discTop(viewport: Dp): Dp {
    val (title, note) = with(LocalDensity.current) { Osc.Type.title.lineHeight.toDp() to Osc.Type.note.lineHeight.toDp() }
    val hero = Osc.Size.disc + Osc.Space.s32 + title + Osc.Space.s8 + note + Osc.Space.s24
    val controls = Osc.Size.bar * 2 + Osc.Size.barGap + Osc.Space.s24 + Osc.Size.hit + Osc.Space.s16 + Osc.Size.hit + Osc.Space.s24 + Osc.Size.button + Osc.Space.s20
    return ((viewport - hero - controls) / 2).coerceIn(Osc.Space.s8, Osc.Space.s48 + Osc.Space.s32)
}

/** [second] at the bottom, and [first] at [top], or higher when there is not enough room. When both are taller than [viewport], the page scrolls. */
@Composable
private fun TwoGroups(viewport: Int, top: Int, modifier: Modifier, first: @Composable () -> Unit, second: @Composable () -> Unit) =
    Layout({ Box { first() }; Box { second() } }, modifier) { (a, b), c ->
        val wide = Constraints(minWidth = c.maxWidth, maxWidth = c.maxWidth)
        val upper = a.measure(wide)
        val lower = b.measure(wide)
        val height = max(viewport, upper.height + lower.height)
        layout(c.maxWidth, height) {
            upper.place(0, min(top, (height - upper.height - lower.height) / 2))
            lower.place(0, height - lower.height)
        }
    }

@Composable
private fun Hero(said: Scene, alone: Boolean, disc: SyncDisc) = Column(Modifier.fillMaxWidth().padding(horizontal = Osc.Size.margin).padding(bottom = Osc.Space.s24), horizontalAlignment = Alignment.CenterHorizontally) {
    SyncDiscView(disc)
    Column(Modifier.padding(top = Osc.Space.s32), Arrangement.spacedBy(Osc.Space.s8), Alignment.CenterHorizontally) {
        // What happens is read out by itself, but not every new measurement.
        val aloud = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
        Changing(said.title, Osc.Type.title, colors.ink, aloud.semantics { heading() })
        if (said.code.isNotEmpty()) Text(said.code, Modifier.padding(vertical = Osc.Space.s12), color = colors.ink, style = Osc.Type.code)
        // It has its line even when there is nothing to say. About seventeen characters to a line are easy to read.
        val note = said.note ?: Scene.BLANK
        Changing(note, if (alone) Osc.Type.body else Osc.Type.note, colors.inkSoft, if (note.id == R.string.apart_note) Modifier else aloud, with(LocalDensity.current) { (Osc.Type.body.fontSize * 18).toDp() })
    }
}

/** A part of the page that comes and goes. What is around it moves over instead of jumping. */
@Composable
private fun <T : Any> Coming(value: T?, modifier: Modifier = Modifier, content: @Composable (T) -> Unit) {
    var last by remember { mutableStateOf(value) }
    if (value != null) last = value
    val still = LocalStill.current
    AnimatedVisibility(
        value != null, modifier, label = "coming",
        enter = (if (still) expandVertically(snap()) else expandVertically(tween(Osc.Motion.moveMs, easing = Osc.Motion.both))) + fadeIn(Osc.Motion.color()),
        exit = (if (still) shrinkVertically(snap()) else shrinkVertically(tween(Osc.Motion.moveMs, easing = Osc.Motion.both))) + fadeOut(Osc.Motion.color())
    ) { last?.let { content(it) } }
}

@Composable
private fun Controls(scene: Scene, disc: SyncDisc, linked: Boolean, met: Boolean, tip: String?, onDo: (Do) -> Unit, onDetails: (String) -> Unit, actions: Actions, onLink: (Boolean) -> Unit) = Column(Modifier.fillMaxWidth().padding(bottom = Osc.Space.s20)) {
    val inset = Modifier.padding(horizontal = Osc.Size.margin)
    // The room at the sides belongs to the part that changes its size, because that one clips, and bars swing.
    SpeakerBars(
        scene.bars, disc, linked, met,
        (if (LocalStill.current) Modifier else Modifier.animateContentSize(tween(Osc.Motion.moveMs, easing = Osc.Motion.both))).then(inset),
        actions, onDetails, onLink, scene.receivers
    )
    scene.receivers?.let { panel ->
        Column(inset.padding(top = Osc.Space.s16)) {
            if (panel.showChoices && panel.items.isNotEmpty()) Text(stringResource(R.string.group_preview),
                Modifier.padding(bottom = Osc.Space.s8), color = colors.inkSoft, style = Osc.Type.note)
            Rows(if (panel.canListen) 2 else 1) {
                if (panel.canListen) ThisPhone(panel, actions)
                ActionRow(stringResource(panel.title), panel.summary(), OscIcons.computer) { onDo(Do.RECEIVERS) }
            }
        }
    }
    Coming(Unit.takeIf { scene.player != null || scene.source }) {
        Column(inset.padding(top = Osc.Space.s8)) {
            Coming(scene.player) { Player(it, disc, Modifier.padding(top = Osc.Space.s16), actions) }
            Coming(Unit.takeIf { scene.source }) { Source(Modifier.padding(top = Osc.Space.s16)) { onDo(Do.PLAY) } }
        }
    }
    Coming(scene.hint) { Text(it.text(), inset.fillMaxWidth().padding(top = Osc.Space.s24), color = colors.inkSoft, style = Osc.Type.note.copy(lineBreak = LineBreak.Heading), textAlign = TextAlign.Center) }
    // It floats over what is above the button, so that one can still press that.
    Box(inset.fillMaxWidth().layout { inside, constraints ->
        val p = inside.measure(constraints)
        layout(constraints.maxWidth, 0) { p.place((constraints.maxWidth - p.width) / 2, Osc.Space.s16.roundToPx() - p.height) }
    }.zIndex(1f), Alignment.Center) { Tip(tip, Modifier) }
    // The button that matters most stays where it is when it turns into another one.
    Coming(scene.main ?: scene.quiet) {
        OscButton(
            stringResource(if (scene.busy) R.string.connecting else it.label), if (scene.main != null) Kind.MAIN else Kind.QUIET, inset.padding(top = Osc.Space.s24),
            if (it.label == R.string.stop) OscIcons.stop else null, scene.busy, scene.ready
        ) { onDo(it.does) }
    }
    Coming(scene.plain) { OscButton(stringResource(it.label), Kind.PLAIN, inset.padding(top = Osc.Space.s8)) { onDo(it.does) } }
}

/** The music player on the computer: one line, and the keys where the thumb is. */
@Composable
private fun Player(state: HubState, disc: SyncDisc, modifier: Modifier, actions: Actions) = Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
    val media = state.media
    val playing = media?.playing == true
    var way by remember { mutableIntStateOf(1) }
    fun skip(dir: Int) {
        way = dir
        disc.nudge(dir)
        actions.command(if (dir > 0) "next" else "prev")
    }
    val nothing = stringResource(R.string.nothing_playing)
    val song = (media?.title?.ifEmpty { if (playing) media.app else "" }?.ifEmpty { nothing } ?: nothing) to media?.artist.orEmpty()
    val still = LocalStill.current
    LaunchedEffect(song) { way = 1 } // the one after that comes by itself
    // The next song pushes the old one to the left.
    val shift = with(LocalDensity.current) { Osc.Feel.songShift.roundToPx() } * way
    AnimatedContent(
        song, Modifier.weight(1f), label = "song",
        transitionSpec = {
            val enter = fadeIn(tween(Osc.Motion.moveMs, Osc.Motion.leaveMs, Osc.Motion.enter))
            val exit = fadeOut(Osc.Motion.leave())
            (if (still) enter togetherWith exit
            else enter + slideInHorizontally(tween(Osc.Motion.moveMs, Osc.Motion.leaveMs, Osc.Motion.enter)) { shift } togetherWith exit + slideOutHorizontally(Osc.Motion.leave()) { -shift })
                .using(SizeTransform(clip = false))
        }
    ) { (title, artist) ->
        Column(Modifier.fillMaxWidth()) {
            Text(title, color = colors.ink, style = Osc.Type.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (artist.isNotEmpty()) Text(artist, color = colors.inkSoft, style = Osc.Type.note, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
    // The last icon, not the room around it, ends where the bars end.
    Row(Modifier.offset(x = (Osc.Size.hit - Osc.Size.iconSong) / 2)) {
        IconKey(OscIcons.previous, stringResource(R.string.previous_song), size = Osc.Size.iconSong) { skip(-1) }
        Crossfade(playing, animationSpec = Osc.Motion.color(), label = "play") {
            IconKey(if (it) OscIcons.pause else OscIcons.play, stringResource(if (it) R.string.pause else R.string.play), size = Osc.Size.iconSong) { actions.command(if (it) "pause" else "play") }
        }
        IconKey(OscIcons.next, stringResource(R.string.next_song), size = Osc.Size.iconSong) { skip(1) }
    }
}

/** This phone as another source, while the computer plays something. */
@Composable
private fun Source(modifier: Modifier, onPlay: () -> Unit) = Row(modifier.fillMaxWidth(), Arrangement.spacedBy(Osc.Space.s12), Alignment.CenterVertically) {
    Icon(OscIcons.phone, null, Modifier.size(Osc.Size.icon), colors.ink)
    RowText(stringResource(R.string.this_phone), stringResource(R.string.this_phone_note), Modifier.weight(1f))
    SmallButton(stringResource(R.string.play), stringResource(R.string.play_phone), onPlay)
}

/** For the first start with several devices around: tap one. */
@Composable
private fun Devices(ui: Cast.Ui, onDo: (Do) -> Unit, actions: Actions) = Column(
    Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Osc.Size.margin, vertical = Osc.Space.s24), Arrangement.spacedBy(Osc.Space.s24)
) {
    Text(stringResource(R.string.where_to), Modifier.semantics { heading() }, color = colors.ink, style = Osc.Type.title)
    DeviceRows(ui) { actions.choose(it) }
    OscButton(stringResource(R.string.enter_address), Kind.PLAIN) { onDo(Do.ADDRESS) }
}
