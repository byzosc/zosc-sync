package com.zosc.oscsync.session

import com.zosc.oscsync.Sink
import com.zosc.oscsync.Target
import com.zosc.oscsync.hub.HubState
import com.zosc.oscsync.session.CastSession.End
import com.zosc.oscsync.session.CastSession.State
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class CastSessionTest {
    private class Connection(val target: Target, val link: CastSession.Link, val awayMs: Long?) : Sink {
        var started = false
        var stopped = false
        override fun start() { started = true }
        override fun stop() { stopped = true }
        override fun pushPcm(samples: ShortArray, rate: Int) = Unit
        override fun setVolume(pct: Double) = Unit
    }

    private val pc = Target(Target.Kind.HOST, "PC", "192.0.2.3", 8791)
    private var address = pc
    private val clock = FakeClock()
    private val connections = ArrayList<Connection>()
    private val states = ArrayList<State>()
    private val session = CastSession(pc, clock, { t, l, r -> Connection(t, l, r).also { connections.add(it) } }, { address }, { states.add(it) })

    private val last get() = connections.last()
    private fun report(action: CastSession.Link.() -> Unit) {
        last.link.action()
        clock.advance(0)
    }

    private fun play(ms: Long = CastSession.STABLE_MS) {
        session.start()
        report { playing() }
        clock.advance(ms)
    }

    @Test
    fun connectsAndPlays() {
        session.start()
        assertTrue(last.started)
        assertSame(last, session.sink)
        report { connecting() }
        report { playing() }
        assertEquals(listOf(State.Connecting(pc), State.Playing(pc)), states)
    }

    @Test
    fun aFirstConnectionThatFailsGivesAnAnswerSoon() {
        session.start()
        report { failed(Failure.NOT_RUNNING) }
        assertEquals("tries once more", State.Connecting(pc), states.last())
        clock.advance(CastSession.FIRST_DELAY_MS)
        assertEquals(2, connections.size)
        report { failed(Failure.NOT_RUNNING) }
        assertEquals(State.Ended(End.Failed(Failure.NOT_RUNNING, hadPlayed = false)), states.last())
        clock.advance(3_600_000)
        assertEquals(2, connections.size)
        assertNull(session.sink)
    }

    @Test
    fun beingTurnedAwayAtFirstIsFinal() {
        session.start()
        report { failed(Failure.REJECTED) }
        assertEquals(State.Ended(End.Failed(Failure.REJECTED, hadPlayed = false)), states.last())
    }

    @Test
    fun survivesAComputerThatRestarts() {
        play()
        report { failed(Failure.DROPPED) }
        assertEquals(State.Reconnecting(pc, Failure.DROPPED), states.last())
        // Three minutes without an answer.
        val back = clock.now() + 180_000
        while (clock.now() < back) {
            val n = connections.size
            clock.advance(1000)
            if (connections.size > n) report { failed(if (clock.now() < back - 20_000) Failure.UNREACHABLE else Failure.NOT_RUNNING) }
        }
        assertTrue("still trying", states.none { it is State.Ended })
        assertTrue("not hammering the network: ${connections.size}", connections.size in 10..20)
        clock.advance(CastSession.MAX_DELAY_MS)
        report { playing() }
        assertEquals(State.Playing(pc), states.last())
    }

    @Test
    fun aSpeakerThatHangsUpIsLeftAlone() {
        play()
        report { failed(Failure.HUNG_UP) }
        assertEquals(State.Ended(End.Taken("")), states.last())
        clock.advance(3_600_000)
        assertEquals("taking it back would cut someone off", 1, connections.size)
    }

    @Test
    fun givesUpAfterTenMinutes() {
        play()
        report { failed(Failure.DROPPED) }
        val from = clock.now()
        while (states.last() !is State.Ended) {
            val n = connections.size
            clock.advance(1000)
            if (connections.size > n) report { failed(Failure.UNREACHABLE) }
            assertTrue("never gives up", clock.now() - from < 2 * CastSession.KEEP_TRYING_MS)
        }
        assertTrue(clock.now() - from >= CastSession.KEEP_TRYING_MS)
        assertEquals(State.Ended(End.Failed(Failure.UNREACHABLE, hadPlayed = true)), states.last())
    }

    @Test
    fun aConnectionThatBreaksAtOnceIsNotRetriedForever() {
        play()
        val from = clock.now()
        while (states.last() !is State.Ended) {
            report { failed(Failure.DROPPED) }
            val n = connections.size
            while (connections.size == n && states.last() !is State.Ended) clock.advance(1000)
            if (states.last() is State.Ended) break
            report { playing() }
            clock.advance(2000)
            assertTrue("never gives up", clock.now() - from < 2 * CastSession.KEEP_TRYING_MS)
        }
    }

    @Test
    fun aDropAfterAGoodWhileStartsFresh() {
        play()
        repeat(200) {
            report { failed(Failure.DROPPED) }
            val n = connections.size
            clock.advance(CastSession.FIRST_DELAY_MS)
            assertEquals("the first retry comes quickly", n + 1, connections.size)
            report { playing() }
            clock.advance(CastSession.STABLE_MS)
        }
        assertEquals(State.Playing(pc), states.last())
    }

    @Test
    fun aHostThatStartsUpMayTurnUsAwayAFewTimes() {
        play()
        report { failed(Failure.DROPPED) }
        repeat(CastSession.MAX_REJECTIONS - 1) {
            clock.advance(CastSession.MAX_DELAY_MS)
            report { failed(Failure.REJECTED) }
        }
        assertEquals(State.Reconnecting(pc, Failure.REJECTED), states.last())
        clock.advance(CastSession.MAX_DELAY_MS)
        report { failed(Failure.REJECTED) }
        assertEquals(State.Ended(End.Failed(Failure.REJECTED, hadPlayed = true)), states.last())
    }

    @Test
    fun aNewNetworkRetriesAtOnceWithTheNewAddress() {
        play()
        report { failed(Failure.DROPPED) }
        repeat(6) {
            clock.advance(CastSession.MAX_DELAY_MS)
            report { failed(Failure.UNREACHABLE) }
        }
        val n = connections.size
        clock.advance(3000)
        address = pc.copy(host = "198.51.100.9")
        session.networkChanged()
        assertEquals(n + 1, connections.size)
        assertEquals("198.51.100.9", last.target.host)
        report { failed(Failure.UNREACHABLE) }
        clock.advance(CastSession.FIRST_DELAY_MS)
        assertEquals("and waits are short again", n + 2, connections.size)
    }

    @Test
    fun aNetworkThatAnnouncesItselfOftenDoesNotCauseAStorm() {
        play()
        report { failed(Failure.DROPPED) }
        val n = connections.size
        repeat(100) {
            session.networkChanged()
            if (connections.size > n && !last.stopped) report { failed(Failure.UNREACHABLE) }
            clock.advance(50)
        }
        assertTrue("${connections.size - n} attempts in 5 s", connections.size - n <= 6)
    }

    @Test
    fun aNewNetworkDoesNotDisturbAWorkingConnection() {
        play()
        session.networkChanged()
        clock.advance(60_000)
        assertEquals(1, connections.size)
        assertFalse(last.stopped)
    }

    @Test
    fun goodbyeIsFinal() {
        play()
        report { bye(HubState.Reason.REPLACED, "Other phone") }
        assertEquals(State.Ended(End.Bye(HubState.Reason.REPLACED, "Other phone")), states.last())
        assertTrue(last.stopped)
        clock.advance(3_600_000)
        assertEquals(1, connections.size)
    }

    @Test
    fun onlyAConnectionThatPlayedIsResumed() {
        session.start()
        assertNull(last.awayMs)
        report { failed(Failure.UNREACHABLE) }
        clock.advance(CastSession.FIRST_DELAY_MS)
        assertNull(last.awayMs)
        report { playing() }
        report { failed(Failure.DROPPED) }
        clock.advance(2 * CastSession.FIRST_DELAY_MS)
        assertEquals(2 * CastSession.FIRST_DELAY_MS, last.awayMs)
        report { taken("Other phone") }
        assertEquals(State.Ended(End.Taken("Other phone")), states.last())
    }

    /** That decides whether the device of this name that plays on the host now can still be this one. */
    @Test
    fun knowsHowLongItHasBeenAway() {
        play()
        report { failed(Failure.DROPPED) }
        clock.advance(CastSession.FIRST_DELAY_MS)
        report { failed(Failure.UNREACHABLE) }
        clock.advance(2 * CastSession.FIRST_DELAY_MS)
        assertEquals("an attempt that failed does not count", 3 * CastSession.FIRST_DELAY_MS, last.awayMs)
        report { connecting() }
        clock.advance(10_000)
        report { failed(Failure.DROPPED) }
        clock.advance(4 * CastSession.FIRST_DELAY_MS)
        assertEquals("one that got an answer does", 4 * CastSession.FIRST_DELAY_MS, last.awayMs)
        report { playing() }
        clock.advance(60_000)
        session.restart()
        assertEquals(0L, last.awayMs)
    }

    @Test
    fun permissionInterruptedWhileReconnectingNeedsAnotherTap() {
        play()
        report { failed(Failure.DROPPED) }
        clock.advance(CastSession.FIRST_DELAY_MS)
        report { waitingForAllow() }
        report { failed(Failure.DROPPED) }
        assertEquals(State.Ended(End.PermissionInterrupted), states.last())
        session.networkChanged()
        clock.advance(3_600_000)
        assertEquals(2, connections.size)
        assertNull(session.sink)
        assertTrue(last.stopped)
    }

    @Test
    fun waitingForAllowDoesNotTimeOutHere() {
        session.start()
        report { waitingForAllow() }
        clock.advance(300_000)
        assertEquals(State.WaitingForAllow(pc), states.last())
        report { connecting() }
        report { playing() }
        assertEquals(State.Playing(pc), states.last())
    }

    @Test
    fun aHostThatReconnectsItsSpeakerIsNotAFailure() {
        play()
        report { connecting() }
        assertEquals(State.Connecting(pc), states.last())
        report { playing() }
        assertEquals(State.Playing(pc), states.last())
        assertEquals(1, connections.size)
    }

    @Test
    fun lateReportsFromAnOldConnectionAreIgnored() {
        play()
        val old = last
        session.restart()
        assertTrue(old.stopped)
        assertEquals(2, connections.size)
        old.link.failed(Failure.DROPPED)
        old.link.bye(HubState.Reason.TURNED_OFF, "")
        old.link.playing()
        clock.advance(0)
        assertEquals(State.Connecting(pc), states.last())
        report { playing() }
        assertEquals(State.Playing(pc), states.last())
        assertEquals(2, connections.size)
    }

    @Test
    fun stopIsFinalInEveryState() {
        val prepare = listOf<() -> Unit>(
            {},
            { report { waitingForAllow() } },
            { report { playing() } },
            { report { playing() }; report { failed(Failure.DROPPED) } }
        )
        for (p in prepare) {
            connections.clear()
            val seen = ArrayList<State>()
            val s = CastSession(pc, clock, { t, l, r -> Connection(t, l, r).also { connections.add(it) } }, { it }, { seen.add(it) })
            s.start()
            p()
            s.stop()
            assertEquals(State.Ended(End.Stopped), seen.last())
            assertTrue(connections.all { it.stopped })
            val n = connections.size
            s.networkChanged()
            s.restart()
            s.stop()
            clock.advance(3_600_000)
            assertEquals(n, connections.size)
            assertEquals(1, seen.count { it is State.Ended })
            assertNull(s.sink)
        }
    }
}
