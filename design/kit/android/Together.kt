package com.zosc.oscsync.design

import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * Several volumes that move together, all by the same amount, so the difference one has set stays. One that is quieter goes down to nothing and waits there; when the others come back up it follows at its old distance.
 * They all stop where the first of them has to: at 100, or at the limit of the computer's speakers. Leave out what is muted or lost. The same in every language, checked with design/kit/test/together.txt
 *
 * [volumes], and in [tops] how far each may go right now: its limit while it is below it, otherwise 100
 */
class Together(volumes: List<Double>, private val tops: List<Double> = volumes.map { 100.0 }) {
    /** Where each one would be if nothing stopped it at the bottom */
    val want = volumes.toDoubleArray()

    /** Someone changed only this one */
    fun set(i: Int, v: Double) { want[i] = v }

    /** A finger takes hold of this one: it starts from what it shows */
    fun grab(i: Int) { want[i] = max(0.0, want[i]) }

    /** That finger wants it here. Gives back what each of them shows now */
    fun move(i: Int, to: Double): List<Int> {
        val room = want.indices.minOf { tops[it] - want[it] }; val d = max(-want[i], min(room, to - want[i]))
        for (j in want.indices) want[j] += d
        return shown
    }

    val shown: List<Int> get() = want.map { floor(max(0.0, it) + 0.5).toInt() }
}
