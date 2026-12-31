package com.zosc.oscsync.session

import java.util.PriorityQueue

/** Time that moves only when a test says so. Everything runs on the test's thread. */
class FakeClock : CastSession.Clock {
    private class Job(val at: Long, val order: Int, val action: () -> Unit) {
        var cancelled = false
    }

    private val jobs = PriorityQueue<Job>(compareBy<Job> { it.at }.thenBy { it.order })
    private var time = 0L
    private var count = 0

    override fun now() = time

    override fun after(ms: Long, action: () -> Unit): () -> Unit {
        val j = Job(time + ms, count++, action)
        jobs.add(j)
        return { j.cancelled = true }
    }

    fun advance(ms: Long) {
        val until = time + ms
        while (true) {
            val j = jobs.peek() ?: break
            if (j.at > until) break
            jobs.poll()
            if (j.cancelled) continue
            time = maxOf(time, j.at)
            j.action()
        }
        time = until
    }
}
