// Runs the stories in vectors.txt with SyncDisc.kt, and those in test/together.txt with Together.kt. A plain unit test: put this file on the test source path next to JUnit 4 and set the
// system property osc.vectors to the path of design/kit/vectors.txt, or leave it out when the tests run somewhere below the repository.
package com.zosc.oscsync.design

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs

class SyncDiscTest {
    private fun vectors() = System.getProperty("osc.vectors")?.let(::File) ?: generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "design/kit/vectors.txt") }.first { it.exists() }

    @Test fun sameNumbersAsTheOthers() {
        var d = SyncDisc(2); var n = 0; var worst = 0.0; var where = ""; var frames = 0; val told = mutableListOf<String>(); val got = ArrayDeque<List<Double>>()
        for (line in vectors().readLines()) {
            if (line.isEmpty() || line[0] == '#') continue
            val w = line.split(' '); val v = w.drop(1).mapNotNull { it.toIntOrNull() }
            when (w[0]) {
                "run" -> { d = SyncDisc(v[0], still = v[1] == 1); n = 0; told.clear(); d.onLock = { told += "$n" }; d.onJoin = { told += "$n:$it" } }
                "set" -> d.set(SyncDisc.Is.valueOf(w[1].uppercase()), *v.toIntArray())
                "place" -> d.place(SyncDisc.Is.valueOf(w[1].uppercase()), *v.toIntArray())
                "level" -> d.level = w[1].toDouble()
                "mute" -> d.mute(v[0], v[1] == 1)
                "nudge" -> d.nudge(v[0])
                "add" -> d.add(v[0])
                "remove" -> d.remove(v[0])
                "resize" -> d.resize(v[0])
                "told" -> assertEquals(line, w.drop(1).joinToString(" "), told.joinToString(" "))
                "=" -> {
                    val g = got.removeFirst(); frames++; assertEquals("frame ${w[1]}", w.size - 1, g.size)
                    g.forEachIndexed { i, x -> val off = abs(x - w[i + 1].toDouble()); if (off > worst) { worst = off; where = "frame ${w[1]} number $i" } }
                }
                else -> repeat(w[0].toInt()) {
                    d.step(1000.0 / 60); n++
                    if (n % 5 == 0) got += listOf(n.toDouble(), d.scale, d.gap, d.pan, if (d.asleep) 1.0 else 0.0) + d.slices.flatMap { listOf(it.x, it.share, it.alpha, it.solid, it.alarm, it.tone) } + (0 until d.count).map { d.row(it).toDouble() }
                }
            }
        }
        assertTrue("$frames frames, worst $worst at $where", frames > 500 && got.isEmpty() && worst < 2e-5)
    }

    /** Volumes that move together */
    @Test fun movesTogether() {
        var t = Together(emptyList()); var n = 0
        for (line in File(vectors().parentFile, "test/together.txt").readLines()) {
            if (line.isEmpty() || line[0] == '#') continue
            val half = line.split(" = "); val w = half[0].split(' ')
            when (w[0]) {
                "new" -> { val p = w.drop(1).map { it.split('/').map(String::toDouble) }; t = Together(p.map { it[0] }, p.map { it[1] }) }
                "set" -> t.set(w[1].toInt(), w[2].toDouble())
                "grab" -> t.grab(w[1].toInt())
                else -> t.move(w[1].toInt(), w[2].toDouble())
            }
            if (half.size > 1) { n++; assertEquals(line, half[1], t.shown.joinToString(" ")) }
        }
        assertTrue("$n lines", n > 10)
    }

    /** Less motion: whatever is said shows at once, even though nothing moves */
    @Test fun stillIsDrawnAgain() { val d = SyncDisc(2, still = true); val f = d.frame; d.set(SyncDisc.Is.FAULT, 1); assertTrue(d.frame > f); assertEquals(1.0, d.slices[1].alarm, 0.0); assertTrue(d.slices[1].x > d.slices[0].x) }
}
