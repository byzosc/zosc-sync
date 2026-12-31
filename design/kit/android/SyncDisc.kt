// The disc: one slice per speaker. Out of time the slices slip sideways, in sync they are one disc.
// Same sums as kit/web/sync-disc.js, checked against kit/vectors.txt by kit/test/SyncDiscTest.kt. Needs OscTokens.kt.
package com.zosc.oscsync.design

import android.animation.ValueAnimator
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.unit.Dp
import kotlinx.coroutines.flow.first
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sign
import kotlin.math.sin
import kotlin.math.sqrt

/** [n]: how many speakers. [still]: the reader asked for less motion */
@Stable
class SyncDisc(n: Int = 2, private val still: Boolean = false) {
    /** x: sideways, share: of the height, alpha: 0 while it is not there yet, solid: 0 = only an outline, alarm: 1 = the color of failure, tone: 1 = the color of sync, bar: how far its bar is pushed, in dp */
    class Slice(var x: Double, var share: Double) {
        var v = 0.0; var shareV = 0.0; var alpha = share; var solid = 1.0; var alarm = 0.0; var tone = 0.0; var bar = 0.0; var off = 0.0; var offV = 0.0
        var gone = false; var bad = false; var quiet = false; var held = false; var met = false
    }

    /** OFF: only the first one plays. SEEK: looking for the other side. KNOCK: waiting for Allow. DRIFT: connecting. LOCK: in sync. FAULT: some are lost */
    enum class Is { OFF, SEEK, KNOCK, DRIFT, LOCK, FAULT }

    val slices = MutableList(n) { i -> Slice(rest(i, n), 1.0).apply { if (i > 0) solid = 0.0 } }
    var state = Is.OFF; private set
    var time = 0.0; private set
    var scale = 1.0; private set
    var gap = Osc.Slip.gapApart.d; private set
    var pan = 0.0; private set
    /** In sync: at least two are together, from the frame they met. Compose sees it change */
    var inSync by mutableStateOf(false); private set
    /** How loud it is right now, 0 to 1. Leave it at 0 when unknown */
    var level = 0.0
        set(v) { if (field != v) { field = v; wake() } }
    /** Called once, on the very frame the last slice meets the first one */
    var onLock: (() -> Unit)? = null
    /** Called with i when a single slice has caught up with a disc that was in sync already */
    var onJoin: ((Int) -> Unit)? = null
    /** How many speakers there are */
    val count: Int get() = slices.count { !it.gone }
    /** The color of the brightest slice, for a place that has room for one color only */
    val tone: Double get() = slices.maxOfOrNull { it.tone } ?: 0.0

    /** Counts frames. Read it (in a draw or layer block) to be called again when the disc has moved */
    var frame by mutableIntStateOf(0); private set
    private var awake by mutableStateOf(false)
    private var lead: Slice? = null; private var side = -1.0; private var since = 0.0; private var pull = -1.0; private var gapV = 0.0; private var rows = 0.0; private var rowsV = 0.0
    private var panV = 0.0; private var hit = 0.0; private var hitFrom = 0.0; private var hitTo = 0.0; private var hitAt = -1e9; private var breath = 0.0; private var v = 0.0

    private fun rest(i: Int, n: Int): Double { val r = Osc.Slip.rest[max(0, min(n, Osc.Slip.rest.size) - 1)]; return r[i % r.size].d }
    private fun live() = slices.filter { !it.gone }
    private fun good() = slices.count { !it.gone && !it.bad }
    /** Something was said: draw the new state even if nothing is going to move */
    private fun wake() { frame++; awake = true }

    /**
     * [lost]: only for FAULT, which ones, by their place in the list (none given: all of them). The others stay as they are: in sync if they were.
     * Say what is, as often as you like. After FAULT 1 2, FAULT 2 means that 1 is back, and LOCK that both are
     */
    fun set(to: Is, vararg lost: Int) {
        val live = live(); val old = state
        if (to == Is.FAULT) {
            val all = lost.isEmpty() || -1 in lost; var news = to != old
            live.forEachIndexed { i, s -> val bad = all || i in lost; if (bad != s.bad) { s.bad = bad; s.held = false; s.met = false; news = true } }
            if (!news) return
            if (old == Is.LOCK && pull < 0) pull = time // it was about to happen: the ones that are there do it now
            if (to != old) { apart(); since = time; state = to }
            inSync = inSync && good() > 1
        } else if (to == old) return
        else if (to == Is.LOCK && old == Is.FAULT && pull >= 0) { state = to; if (!inSync) pull = time; live.forEach { if (it.bad) { it.bad = false; it.held = false; it.met = false } } }
        else {
            if (to != Is.DRIFT && to != Is.LOCK) apart()
            live.firstOrNull()?.let { side = if (it.x + it.v * 0.12 > 0) 1.0 else -1.0 } // the way it is going anyhow
            state = to; since = time; pull = -1.0; inSync = false; lead = null; live.forEach { it.bad = false; it.held = false; it.met = false }
        }
        if (still) settle(); wake()
    }
    /** The same, but it stands there at once: for a screen that opens while everything has been in sync for long. Nothing moves, nobody is told */
    fun place(to: Is, vararg lost: Int) { val a = onLock; val b = onJoin; onLock = null; onJoin = null; set(to, *lost); settle(); slices.forEach { it.tone = colorOf(it) }; onLock = a; onJoin = b; wake() }
    /**
     * A speaker joins at place [i] among those that are there: it comes in from the right, late, and falls into step.
     * In sync, call it when the host says that the new one is in step; until then only its bar is there, and says so
     */
    fun add(i: Int = Int.MAX_VALUE) { val l = live(); slices.add(if (i < l.size) slices.indexOf(l[max(0, i)]) else slices.size, Slice(Osc.Slip.enterFrom.d, 0.0)); if (still) settle(); wake() }
    /** Speaker [i] leaves: its slice slides out to the right, the others close up. With nobody left to be in sync with, the disc is off */
    fun remove(i: Int) {
        (live().getOrNull(i) ?: return).gone = true; val good = good(); val bad = count > good
        if (good < 2) inSync = false
        if (!bad && good < 2 && (state == Is.FAULT || state == Is.LOCK || state == Is.DRIFT)) set(Is.OFF) else if (!bad && state == Is.FAULT) set(if (pull >= 0) Is.LOCK else Is.DRIFT)
        if (still) settle(); wake()
    }
    /** As many speakers as this: more come in at the end, the last ones leave */
    fun resize(n: Int) { while (count < n) add(); while (count > n) remove(count - 1) }
    /** Speaker [i] is muted: its slice stays in its place, but without color, like its bar */
    fun mute(i: Int, on: Boolean = true) { val s = live().getOrNull(i) ?: return; if (s.quiet != on) { s.quiet = on; wake() } }
    /** Next song (1) gives way to the left, previous (-1) to the right, with the words. In sync everything moves at once */
    fun nudge(dir: Int) { if (still) return; panV -= dir * Osc.Slip.nudge.d; wake() }

    /** Leaving the swing: every bar goes on from where it is, as fast as it was */
    private fun apart() { for (s in slices) { s.offV += (s.v * rows + s.x * rowsV) * Osc.Slip.row.d; s.off = s.bar }; rows = 0.0; rowsV = 0.0 }
    private fun target(s: Slice, i: Int, n: Int): Double {
        val t = time - since; val rest = rest(i, n); val last = n > 1 && i == n - 1
        return when (state) {
            Is.SEEK -> if (last) Osc.Slip.seekSwing.d * cos(2 * PI * t / Osc.Slip.seekPeriod) else rest
            Is.KNOCK -> { val p = t % Osc.Slip.knockPeriod; if (last && Osc.Slip.knockAt.any { p >= it && p < it + Osc.Slip.knockFor }) Osc.Slip.knockTo.d else rest }
            Is.DRIFT -> Osc.Slip.driftSwing.d * sign(rest) * cos(2 * PI * t / Osc.Slip.period[i % Osc.Slip.period.size])
            Is.LOCK -> if (n < 2) 0.0 else Osc.Slip.driftSwing.d * side * (if (i > 0) -Osc.Slip.wind[(i - 1) % Osc.Slip.wind.size].d else 1.0) // before they fall into step: the first on one side, the others on the other
            Is.FAULT -> Osc.Slip.fault.d * ((if (s.bad) 1.0 else 0.0) - (n - good()) / n.toDouble()) // the picture as a whole stays in the middle
            Is.OFF -> rest
        }
    }
    /** Not playing along, not found yet, or lost: only its outline */
    private fun solidOf(s: Slice, i: Int, n: Int) = if (s.bad || state == Is.OFF && i > 0 || state == Is.SEEK && n > 1 && i == n - 1) 0.0 else 1.0
    private fun colorOf(s: Slice) = if (inSync && !s.bad && !s.gone && !s.quiet && (s.met || s === lead)) 1.0 else 0.0
    private fun loud() = if (slices.any { colorOf(it) > 0 }) level else 0.0
    private fun swell(to: Double) { hitFrom = hit; hitTo = to; hitAt = time }

    /** No swinging, no springs: everything goes where it would come to rest */
    private fun settle() {
        slices.removeAll { it.gone }; val n = slices.size; val was = inSync; val lock = state == Is.LOCK; if (lock && pull < 0) pull = time
        val pulled = pull >= 0; if (!pulled || lead == null || lead!!.gone || lead!!.bad) lead = if (pulled) slices.firstOrNull { !it.bad } else null
        val now = pulled && good() > 1; val came = mutableListOf<Int>()
        slices.forEachIndexed { i, s ->
            if (was && now && !s.bad && !s.met && s !== lead) came += i
            s.met = pulled && !s.bad; s.held = s.met; s.x = if (lock) 0.0 else if (state == Is.FAULT) target(s, i, n) else rest(i, n)
            s.v = 0.0; s.shareV = 0.0; s.off = 0.0; s.offV = 0.0; s.bar = 0.0; s.share = 1.0; s.alpha = 1.0; s.solid = solidOf(s, i, n); s.alarm = if (s.bad) 1.0 else 0.0
        }
        inSync = now; gap = (if (now) Osc.Slip.gapLocked else Osc.Slip.gapApart).d; gapV = 0.0; rows = 0.0; rowsV = 0.0; pan = 0.0; panV = 0.0; hit = 0.0; breath = 0.0; hitAt = -1e9; scale = 1.0
        if (now && !was) onLock?.invoke() else came.forEach { onJoin?.invoke(it) }
    }

    /** One step of a damped spring, exact for any [dt] (seconds), so a slow screen ends up in the same place as a fast one. Returns the place and leaves the speed in [v] */
    private fun spring(x: Double, v0: Double, to: Double, dt: Double, response: Float, damping: Float): Double {
        val w = 2 * PI / response.d; val z = damping.d; val d = x - to
        if (z < 1) {
            val q = w * sqrt(1 - z * z); val e = exp(-z * w * dt); val c = cos(q * dt); val s = sin(q * dt); val b = (v0 + z * w * d) / q
            v = e * ((b * q - z * w * d) * c - (d * q + z * w * b) * s); return to + e * (d * c + b * s)
        }
        val b = v0 + w * d; val e = exp(-w * dt); v = (b - w * (d + b * dt)) * e; return to + (d + b * dt) * e
    }
    private fun follow(x: Double, v0: Double, to: Double, dt: Double) = spring(x, v0, to, dt, Osc.Slip.followResponse, Osc.Slip.followDamping)
    private fun go(a: Double, b: Double, ms: Double, over: Int) = a + max(-ms / over, min(ms / over, b - a))
    private fun light(ms: Double) { for (s in slices) { val c = colorOf(s); s.tone = go(s.tone, c, ms, if (c > 0 && !still) Osc.Slip.lightUp else Osc.Motion.quickMs) } }

    /** Move on by [passed] milliseconds. SyncDiscView does this; call it yourself only in tests */
    fun step(passed: Double) {
        val ms = min(passed, 64.0); time += ms; frame++; if (still) return light(ms)
        val dt = ms / 1000; val quick = Osc.Motion.quickMs; val live = live(); val n = live.size; val t = time - since; val lock = state == Is.LOCK; var waiting = 0

        // The first slice leads. It swings out to one side, the others to the other, then they fall into step with it one by one
        if (lead?.gone == true || lead?.bad == true) lead = null
        if (lock && pull < 0 && (n < 2 || t >= Osc.Slip.windUp)) pull = time
        val pulled = pull >= 0; if (pulled && lead == null) lead = live.firstOrNull { it.met && !it.bad } ?: live.firstOrNull { !it.bad }
        val first = if (pulled) lead else null; val x0 = first?.x ?: 0.0; val v0 = first?.v ?: 0.0
        if (first != null) { first.x = if (lock) spring(first.x, first.v, 0.0, dt, Osc.Slip.settleResponse, Osc.Slip.settleDamping) else follow(first.x, first.v, target(first, live.indexOf(first), n), dt); first.v = v }
        for (s in slices) {
            val i = live.indexOf(s)
            if (s.gone) { s.x = follow(s.x, s.v, Osc.Slip.enterFrom.d, dt); s.v = v; s.alpha = go(s.alpha, 0.0, ms, quick) }
            else {
                if (s !== first) {
                    if (first != null && !s.held && !s.bad && time - pull >= (if (inSync) 0 else i - 1) * Osc.Slip.stagger) s.held = true
                    if (s.held && first != null) {
                        val r0 = s.x - x0; val r = spring(r0, s.v - v0, 0.0, dt, Osc.Slip.lockResponse, Osc.Slip.lockDamping); s.x = first.x + r; s.v = first.v + v
                        if (!s.met) { if (r0 * r > 0 && abs(r) > Osc.Slip.met.d) waiting++ else { s.met = true; if (inSync) { swell(Osc.Slip.hitJoin.d); onJoin?.invoke(i) } } }
                    } else {
                        if (!s.bad) waiting++; val to = if (state == Is.OFF && t < i * Osc.Slip.stagger) s.x else target(s, i, n)
                        s.x = if (state == Is.KNOCK) spring(s.x, s.v, to, dt, Osc.Slip.touchResponse, Osc.Slip.touchDamping) else follow(s.x, s.v, to, dt); s.v = v
                    }
                }
                s.alpha = go(s.alpha, 1.0, ms, quick); s.solid = go(s.solid, solidOf(s, i, n), ms, quick)
            }
            s.share = follow(s.share, s.shareV, if (s.gone) 0.0 else 1.0, dt); s.shareV = v; s.alarm = go(s.alarm, if (s.bad) 1.0 else 0.0, ms, quick)
        }
        if (pulled && !inSync && waiting == 0 && good() > 1) { inSync = true; swell(1.0); onLock?.invoke() }
        slices.removeAll { it.gone && it.share < 0.01 }; light(ms)
        gap = spring(gap, gapV, (if (inSync) Osc.Slip.gapLocked else Osc.Slip.gapApart).d, dt, Osc.Slip.lockResponse, Osc.Slip.lockDamping); gapV = v
        // Bars and slices move as one while they swing
        if (lock || state == Is.DRIFT) { rows = follow(rows, rowsV, 1.0, dt); rowsV = v }
        for (s in slices) { s.off = follow(s.off, s.offV, 0.0, dt); s.offV = v; s.bar = s.x * rows * Osc.Slip.row.d + s.off }
        pan = spring(pan, panV, 0.0, dt, Osc.Slip.touchResponse, Osc.Slip.touchDamping); panV = v
        val loud = loud(); breath = go(breath, loud, ms, if (loud > breath) Osc.Slip.breathUp else Osc.Slip.breathDown)
        val h = time - hitAt; val up = Osc.Slip.hitUp; val down = Osc.Slip.hitDown; fun out(u: Double) = 1 - (1 - u).pow(3)
        hit = if (h < up) hitFrom + (hitTo - hitFrom) * out(h / up) else if (h < up + down) hitTo * (1 - out((h - up) / down)) else 0.0
        scale = 1 + (Osc.Slip.hitScale.d - 1) * hit + Osc.Slip.breath.d * breath
    }

    /** How far bar [i] in the list is pushed sideways, in dp. Read it inside graphicsLayer { } */
    fun row(i: Int): Float { frame; return (live().getOrNull(i)?.bar ?: 0.0).toFloat() }
    /** How far bar [i] has taken on the color of sync, 0 to 1. Mix the bar's colors with it while drawing and it lights up in the same frame as its slice */
    fun lit(i: Int): Float { frame; return (live().getOrNull(i)?.tone ?: 0.0).toFloat() }

    /** The cut between two slices for a disc of [d] pixels, [px] pixels to the dp. Never thinner than a visible line while they are apart; in sync it is a hair, and in a tiny disc gone */
    fun cut(d: Double, px: Float): Double { val apart = ((gap - Osc.Slip.gapLocked.d) / (Osc.Slip.gapApart.d - Osc.Slip.gapLocked.d)).coerceIn(0.0, 1.0); return max(Osc.Slip.gapMin.d * px * apart, max(gap * d, 0.0)) }

    /** Nothing moves and nothing will until someone calls set, add, remove, mute, nudge or changes level */
    val asleep: Boolean get() {
        fun near(a: Double, b: Double) = abs(a - b) < 5e-4
        if (!slices.all { near(it.tone, colorOf(it)) }) return false; if (still) return true
        val l = live(); val n = l.size; val lock = state == Is.LOCK
        if (n > 1 && (state == Is.SEEK || state == Is.KNOCK || state == Is.DRIFT) || (lock || pull >= 0) && !inSync && good() > 1) return false
        return slices.size == n && near(breath, loud()) && hit == 0.0 && time - hitAt > Osc.Slip.hitUp + Osc.Slip.hitDown && near(pan, 0.0) && near(panV, 0.0) && near(gap, (if (inSync) Osc.Slip.gapLocked else Osc.Slip.gapApart).d) && near(gapV, 0.0) && near(rowsV, 0.0) &&
            l.withIndex().all { (i, s) -> near(s.v, 0.0) && near(s.x, if (lock) 0.0 else target(s, i, n)) && near(s.share, 1.0) && near(s.shareV, 0.0) && near(s.alpha, 1.0) && near(s.solid, solidOf(s, i, n)) && near(s.alarm, if (s.bad) 1.0 else 0.0) && near(s.off, 0.0) && near(s.offV, 0.0) }
    }

    /** Runs the clock while something moves and sleeps the rest of the time */
    suspend fun run() {
        while (true) {
            snapshotFlow { awake }.first { it }
            var last = withFrameNanos { it }
            do withFrameNanos { now -> step((now - last) / 1e6); last = now } while (!asleep)
            awake = false
        }
    }

    private companion object { val Float.d get() = toString().toDouble() } // 0.15f as 0.15, so all platforms count with the same numbers
}

/** A disc that lives as long as the screen does and keeps still for people who turned animations off. When [n] changes, slices come or go at the end */
@Composable
fun rememberSyncDisc(n: Int = 2): SyncDisc { val d = remember { SyncDisc(n, still = !ValueAnimator.areAnimatorsEnabled()) }; LaunchedEffect(d) { d.run() }; LaunchedEffect(d, n) { d.resize(n) }; return d }

/** Draws [disc]. Slices may slide out over the edge of [size]: leave room around it and do not clip */
@Composable
fun SyncDiscView(disc: SyncDisc, modifier: Modifier = Modifier, size: Dp = Osc.Size.disc, rest: Color = LocalOscColors.current.rest, sync: Color = LocalOscColors.current.sync, alert: Color = LocalOscColors.current.alert) {
    val path = remember { Path() }
    Canvas(modifier.size(size)) {
        disc.frame // drawn again whenever this changes
        val d = this.size.minDimension.toDouble(); val k = disc.scale; val r = d * k / 2; val sum = disc.slices.sumOf { it.share }.let { if (it == 0.0) 1.0 else it }
        val gap = disc.cut(d, density) * k / 2; val line = max(Osc.Slip.outlineMin.toDouble() * density, Osc.Slip.outline * d) * k; var y = -r
        /** The part of a circle between two heights */
        fun shape(x: Double, r: Double, y0: Double, y1: Double) {
            val a = Math.toDegrees(asin((y0 / r).coerceIn(-1.0, 1.0))).toFloat(); val b = Math.toDegrees(asin((y1 / r).coerceIn(-1.0, 1.0))).toFloat()
            val box = Rect((x - r).toFloat(), (center.y - r).toFloat(), (x + r).toFloat(), (center.y + r).toFloat())
            path.rewind(); path.arcTo(box, a, b - a, true); path.arcTo(box, 180 - b, b - a, false); path.close()
        }
        disc.slices.forEachIndexed { i, s ->
            val y0 = if (i > 0) y + gap else y; y += 2 * r * s.share / sum; val y1 = if (i < disc.slices.size - 1) y - gap else y; if (y1 <= y0) return@forEachIndexed
            val x = center.x + (s.x + disc.pan) * d * k; val color = lerp(lerp(rest, sync, s.tone.toFloat()), alert, s.alarm.toFloat())
            if (s.solid > 0) { shape(x, r, y0, y1); drawPath(path, color, alpha = (s.alpha * s.solid).coerceIn(0.0, 1.0).toFloat()) }
            if (s.solid < 1 && y1 - y0 > line) { shape(x, r - line / 2, y0 + line / 2, y1 - line / 2); drawPath(path, color, alpha = s.alpha.coerceIn(0.0, 1.0).toFloat(), style = Stroke(line.toFloat(), miter = 10f)) }
        }
    }
}
