package com.zosc.oscsync.session

import com.zosc.oscsync.Target
import com.zosc.oscsync.hub.FakeHost
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.hub.HubState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** The session and the protocol client together, against hosts that come and go, in real time. */
class ReconnectTest {
    private val thread = Executors.newSingleThreadScheduledExecutor()
    private val clock = object : CastSession.Clock {
        override fun now() = System.nanoTime() / 1_000_000
        override fun after(ms: Long, action: () -> Unit): () -> Unit {
            val f = thread.schedule(action, ms, TimeUnit.MILLISECONDS)
            return { f.cancel(false) }
        }
    }
    private val states = LinkedBlockingQueue<CastSession.State>()
    private var host = FakeHost()

    @Volatile
    private var port = host.port
    private var expectedHost: String? = null

    private val session = CastSession(Target(Target.Kind.HOST, "PC", "127.0.0.1", port), clock, ::connect, { it.copy(port = port) }, { states.put(it) })

    private fun connect(t: Target, link: CastSession.Link, awayMs: Long?) = HubClient(t.host, t.port, 44100, "0123456789abcdef", "Phone", object : HubClient.Listener {
        override fun onState(state: HubState) = when (state.phase) {
            HubState.Phase.WAITING -> link.waitingForAllow()
            HubState.Phase.ON -> link.playing()
            else -> link.connecting()
        }

        override fun onEnd(end: HubClient.End) = when (end) {
            is HubClient.End.Bye -> link.bye(end.reason, end.message)
            is HubClient.End.Taken -> link.taken(end.by)
            is HubClient.End.Lost -> link.failed(if (end.cause == HubClient.Cause.REFUSED) Failure.NOT_RUNNING else Failure.DROPPED)
        }
    }, awayMs, HubClient.Timeouts(stateMs = 1000)).also { it.expectTargets(null, expectedHost) }

    private inline fun <reified T : CastSession.State> await(): T {
        val until = System.nanoTime() + 20_000_000_000L
        while (true) {
            val s = states.poll(until - System.nanoTime(), TimeUnit.NANOSECONDS) ?: throw AssertionError("no ${T::class.simpleName}")
            if (s is T) return s
        }
    }

    private fun begin() = thread.submit { session.start() }

    /** Lets sound flow until the host has some of it. */
    private fun soundReaches(h: FakeHost.Session) {
        val until = System.nanoTime() + 5_000_000_000L
        while (h.pcm.size() == 0) {
            session.sink?.pushPcm(ShortArray(1024) { 5 }, 44100)
            Thread.sleep(10)
            if (System.nanoTime() > until) throw AssertionError("no sound")
        }
    }

    /** Before it resumes, the phone looks who is playing. */
    private fun FakeHost.accept(playing: String = ""): FakeHost.Session {
        while (true) {
            val s = next()
            if (s.rate == 0) {
                s.phase("off", source = playing)
                continue
            }
            s.pump()
            s.phase("connecting")
            s.phase("on")
            return s
        }
    }

    @After
    fun tearDown() {
        thread.submit { session.stop() }.get()
        thread.shutdownNow()
        host.close()
    }

    @Test
    fun aHostThatRestartsGetsTheSoundBack() {
        begin()
        val first = host.accept()
        await<CastSession.State.Playing>()
        soundReaches(first)
        host.close()
        first.close()
        await<CastSession.State.Reconnecting>()
        Thread.sleep(2500) // nothing listens for a while
        host = FakeHost(port)
        val second = host.accept()
        await<CastSession.State.Playing>()
        soundReaches(second)
    }

    @Test
    fun aHostThatFreezesAndComesBackElsewhere() {
        begin()
        val first = host.accept()
        await<CastSession.State.Playing>()
        // It says nothing any more: no power, or the phone changed to another network.
        val moved = FakeHost()
        port = moved.port
        await<CastSession.State.Reconnecting>()
        val from = System.nanoTime()
        thread.submit { session.networkChanged() }
        val second = moved.accept()
        await<CastSession.State.Playing>()
        assertTrue("too slow", System.nanoTime() - from < 3_000_000_000L)
        soundReaches(second)
        first.close()
        moved.close()
    }

    @Test
    fun beingReplacedByAnotherPhoneIsNotFoughtOver() {
        begin()
        val s = host.accept()
        await<CastSession.State.Playing>()
        s.bye("Other phone", "replaced")
        s.close()
        assertEquals(CastSession.End.Bye(HubState.Reason.REPLACED, "Other phone"), await<CastSession.State.Ended>().end)
        assertTrue("it came back", host.nobodyConnects(2500))
    }

    @Test
    fun aPhoneThatStartedInTheMeantimeKeepsPlaying() {
        begin()
        val first = host.accept()
        await<CastSession.State.Playing>()
        first.close() // our Wi-Fi was gone for a moment, and we never got the goodbye
        val look = host.next()
        assertEquals(0, look.rate)
        look.phase("on", source = "Other phone")
        assertEquals(CastSession.End.Taken("Other phone"), await<CastSession.State.Ended>().end)
        assertTrue(host.nobodyConnects(1500))
    }

    @Test
    fun stoppingDuringTheReadOnlyCheckCancelsTheRetry() {
        begin()
        val first = host.accept()
        await<CastSession.State.Playing>()
        soundReaches(first)
        first.close()
        await<CastSession.State.Reconnecting>()
        val look = host.next()
        assertEquals(0, look.rate)
        thread.submit { session.stop() }.get()
        assertEquals(CastSession.End.Stopped, await<CastSession.State.Ended>().end)
        assertEquals("the probe is closed too", -1, look.socket.getInputStream().read())
        thread.submit { session.networkChanged() }.get()
        assertTrue(host.nobodyConnects(CastSession.FIRST_DELAY_MS + 100))
        assertTrue(states.isEmpty())
    }

    @Test
    fun allowOnTheHostThenPlay() {
        begin()
        val s = host.next()
        s.phase("waiting")
        await<CastSession.State.WaitingForAllow>()
        repeat(20) { session.sink?.pushPcm(ShortArray(1024) { 9 }, 44100) }
        s.pump()
        s.phase("connecting")
        s.phase("on")
        await<CastSession.State.Playing>()
        soundReaches(s)
        assertEquals("sound from before the click must not show up", 5, s.pcm.toByteArray()[0].toInt())
    }

    @Test
    fun aDroppedPermissionProbeDoesNotRequestAccessAgain() {
        expectedHost = "host-a"
        begin()
        val probe = host.next()
        assertEquals(0, probe.rate)
        probe.phase("waiting")
        await<CastSession.State.WaitingForAllow>()
        probe.close()
        assertTrue("another request followed the interrupted one", host.nobodyConnects(CastSession.FIRST_DELAY_MS + 450))
        assertEquals(CastSession.State.Ended(CastSession.End.PermissionInterrupted), states.poll(1, TimeUnit.SECONDS))
        thread.submit { session.networkChanged() }.get()
        assertTrue(host.nobodyConnects(200))
    }

    @Test
    fun denyOnTheHostIsFinal() {
        begin()
        val s = host.next()
        s.phase("waiting")
        await<CastSession.State.WaitingForAllow>()
        s.bye("", "not_allowed")
        assertEquals(CastSession.End.Bye(HubState.Reason.NOT_ALLOWED, ""), await<CastSession.State.Ended>().end)
        assertTrue(host.nobodyConnects(1500))
    }
}
