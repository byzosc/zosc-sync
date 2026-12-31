package com.zosc.oscsync.hub

import com.zosc.oscsync.Cast
import com.zosc.oscsync.Remote
import com.zosc.oscsync.Target
import com.zosc.oscsync.Volumes
import com.zosc.oscsync.ui.Do
import com.zosc.oscsync.ui.ReceiverPanel
import com.zosc.oscsync.ui.Scene
import com.zosc.oscsync.ui.refusalMessage
import com.zosc.oscsync.R
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

class HubClientTest {
    @Test
    fun aReplayCannotSendStartupSettingsToAnotherDesktop() {
        val playing = requireNotNull(HubState.parse("""{"phase":"on","host":{"id":"host-a"},"canRoute":true,"acks":0,
            "layoutEpoch":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","targets":{"speaker":false,"pod":true},
            "receivers":[{"id":"aa11bb22","name":"S","on":true,"volume":26}]}"""))
        val c = client(44100)
        c.expectTargets(podOnly)
        c.confirmGroup(requireNotNull(PlaybackGroup.capture(playing)))
        c.command("latency 22050")
        c.start()
        val s = host.next()
        s.pump()
        assertNull("startup command reached an unverified desktop", s.commands.poll(350, TimeUnit.MILLISECONDS))
        s.say("""{"phase":"off","host":{"id":"host-b"},"targets":{"speaker":false,"pod":true}}""")
        assertEquals(HubClient.End.Bye(HubState.Reason.OUTPUTS_CHANGED, ""), end())
        assertEquals(0, s.rate)
        assertTrue(host.nobodyConnects(200))
    }

    @Test
    fun pinnedSourceChecksTheComputerAndOutputBeforeTakingOver() {
        for (away in listOf(null, 2500L)) {
            for (status in listOf(
                """{"phase":"off","host":{"name":"Desk","id":"host-b"},"targets":{"speaker":false,"pod":true}}""",
                """{"phase":"off","targets":{"speaker":false,"pod":true}}""",
                """{"phase":"off","host":{"id":"host-a"},"targets":{"speaker":true,"pod":true}}""",
                """{"phase":"on","host":{"id":"host-b"},"source":"Test phone","receivers":[],"canRoute":true,"targets":{"speaker":false,"pod":true}}"""
            )) {
                val c = client(44100, awayMs = away)
                c.expectTargets(podOnly, "host-a")
                c.start()
                val probe = host.next()
                assertEquals(0, probe.rate)
                probe.say(status)
                assertEquals(HubClient.End.Bye(HubState.Reason.OUTPUTS_CHANGED, ""), end())
                assertTrue(states.isEmpty())
                assertTrue(host.nobodyConnects(50))
            }
        }
    }

    @Test
    fun pinnedSourceRechecksAfterTheSecondLookAndOnTheActualSocket() {
        val c = client(44100, awayMs = 60000L, timeouts = HubClient.Timeouts(forgottenMs = 30))
        c.expectTargets(null, "host-a")
        c.start()
        host.next().say("""{"phase":"on","host":{"id":"host-a"},"source":"Test phone"}""")
        host.next().also {
            assertEquals(0, it.rate)
            it.say("""{"phase":"off","host":{"id":"host-b"}}""")
        }
        assertEquals(HubClient.End.Bye(HubState.Reason.OUTPUTS_CHANGED, ""), end())
        assertTrue(host.nobodyConnects(100))

        val next = client(44100)
        next.expectTargets(null, "host-a")
        next.command("latency 22050")
        next.start()
        host.next().say("""{"phase":"off","host":{"id":"host-a"}}""")
        val s = host.next()
        assertEquals(44100, s.rate)
        s.pump()
        s.say("""{"phase":"off","host":{"id":"host-a"}}""")
        state()
        next.command("speaker 80")
        next.pushPcm(ShortArray(128) { 12 }, 44100)
        s.say("""{"phase":"on","host":{"id":"host-b"}}""")
        assertEquals(HubClient.End.Bye(HubState.Reason.OUTPUTS_CHANGED, ""), end())
        eventually("closed") { s.closed }
        assertTrue(s.commands.isEmpty())
        assertEquals(0, s.pcm.size())
    }

    @Test
    fun pinnedSourceWaitsOnceThenReleasesOnlyTheRequestedSettingAndFreshAudio() {
        val c = client(44100, awayMs = 2000)
        c.expectTargets(podOnly, "host-a")
        c.command("latency 22050")
        c.start()
        val probe = host.next()
        probe.pump()
        probe.phase("waiting")
        assertEquals(HubState.Phase.WAITING, state().phase)
        assertTrue(host.nobodyConnects(120))
        assertFalse(c.canControl)
        c.command("speaker 90")
        probe.say("""{"phase":"off","host":{"id":"host-a"},"targets":{"speaker":false,"pod":true}}""")
        val s = host.next()
        s.pump()
        s.phase("waiting")
        assertEquals(HubState.Phase.WAITING, state().phase)
        c.pushPcm(ShortArray(128) { 8 }, 44100)
        c.command("podvol 88")
        assertNull(s.commands.poll(100, TimeUnit.MILLISECONDS))
        s.say("""{"phase":"on","host":{"id":"host-a"},"targets":{"speaker":false,"pod":true},"receivers":[],"canRoute":true}""")
        assertEquals(HubState.Phase.ON, state().phase)
        assertTrue(c.canControl)
        assertEquals("latency 22050", s.command())
        val fresh = ShortArray(128) { 9 }
        c.pushPcm(fresh, 44100)
        eventually("new samples") { s.pcm.size() >= 256 }
        assertArrayEquals(bytes(fresh), s.pcm.toByteArray())
        assertTrue(probe.commands.isEmpty() && s.commands.isEmpty())
    }

    @Test
    fun pinnedSourceHonorsRefusalAndStopWhileWaiting() {
        for (stop in listOf(false, true)) {
            val c = client(44100)
            c.expectTargets(null, "host-a")
            c.start()
            val probe = host.next()
            probe.pump()
            probe.phase("waiting")
            state()
            if (stop) c.stop() else {
                probe.bye("", "not_allowed")
                assertEquals(HubClient.End.Bye(HubState.Reason.NOT_ALLOWED, ""), end())
            }
            eventually("closed probe") { probe.closed }
            assertTrue(host.nobodyConnects(100))
            assertTrue(ends.isEmpty())
        }
    }

    @Test
    fun sameNameDoesNotStealAReceiverCapableHost() {
        client(44100, awayMs = 2000).start()
        val check = host.next()
        assertEquals(0, check.rate)
        check.say("""{"phase":"on","source":"Test phone","receivers":[],"canRoute":false,"host":{"id":"host-a"}}""")
        assertTrue("same name alone must not start a second source", host.nobodyConnects(500))
        assertEquals(HubClient.End.Taken("Test phone"), end())
    }

    @Test
    fun routingOwnerMayResumeEvenAfterARename() {
        client(44100, awayMs = 2000).start()
        val check = host.next()
        check.say("""{"phase":"on","source":"Renamed","receivers":[],"canRoute":true,"host":{"id":"host-a"}}""")
        assertEquals(44100, host.next().rate)
    }

    @Test
    fun confirmedGroupWaitsForEachAckAndStopsBeforePcm() {
        val epoch = "a".repeat(32)
        fun status(phase: String, active: Boolean, volume: Int, ack: Int) = """
            {"phase":"$phase","host":{"id":"host-a"},"layoutEpoch":"$epoch","canRoute":true,"acks":$ack,
             "targets":{"speaker":false,"pod":true},"receivers":[{"id":"aa11bb22","name":"S","on":$active,"volume":$volume}]}
        """.trimIndent().replace("\n", "")
        val first = client(44100)
        first.start()
        val session = host.next()
        session.say(status("on", true, 36, 0))
        state()
        val group = requireNotNull(first.captureGroup())
        first.stop()
        val off = requireNotNull(HubState.parse(status("off", false, 12, 0)))
        val next = requireNotNull(group.preview(off))
        val restarted = client(44100)
        restarted.expectTargets(off.targets)
        restarted.confirmGroup(next)
        restarted.start()
        val probe = host.next()
        assertEquals(0, probe.rate)
        probe.say(status("off", false, 12, 0))
        val s = host.next()
        s.pump()
        s.say(status("off", false, 12, 0).replace("\"layoutEpoch\":\"$epoch\",", ""))
        state()
        restarted.pushPcm(ShortArray(64) { 42 }, 44100)
        s.say(status("on", false, 12, 0))
        state()
        assertEquals("rvol aa11bb22 36", s.command())
        restarted.pushPcm(ShortArray(64) { 42 }, 44100)
        s.say(status("on", false, 12, 0))
        state()
        s.say(status("on", false, 36, 1))
        state()
        assertEquals("receiver aa11bb22 1", s.command())
        assertNull(restarted.captureGroup())
        restarted.pushPcm(ShortArray(64) { 42 }, 44100)
        s.say(status("on", true, 36, 2))
        state()
        val expected = ShortArray(32) { 7 }
        restarted.pushPcm(expected, 44100)
        eventually("confirmed PCM") { s.pcm.size() >= 64 }
        assertArrayEquals(bytes(expected), s.pcm.toByteArray())
        assertEquals(mapOf("aa11bb22" to 36), restarted.captureGroup()?.levels)
    }

    private val id = "0123456789abcdef0123456789abcdef"
    private val host = FakeHost()
    private val states = LinkedBlockingQueue<HubState>()
    private val ends = LinkedBlockingQueue<HubClient.End>()
    private val listener = object : HubClient.Listener {
        override fun onState(state: HubState) = states.put(state)
        override fun onEnd(end: HubClient.End) = ends.put(end)
    }
    private val clients = ArrayList<HubClient>()

    private fun client(
        rate: Int, port: Int = host.port, awayMs: Long? = null, timeouts: HubClient.Timeouts = HubClient.Timeouts(), name: String = "Test phone", prepare: (Socket) -> Unit = {}
    ) = HubClient("127.0.0.1", port, rate, id, name, listener, awayMs, timeouts, prepare).also { clients.add(it) }

    private fun end(): HubClient.End = ends.poll(8, TimeUnit.SECONDS) ?: throw AssertionError("the session did not end")
    private fun state(): HubState = states.poll(5, TimeUnit.SECONDS) ?: throw AssertionError("no status")

    private fun eventually(what: String, check: () -> Boolean) {
        val until = System.nanoTime() + 5_000_000_000L
        while (!check()) {
            if (System.nanoTime() > until) throw AssertionError(what)
            Thread.sleep(5)
        }
    }

    private fun bytes(samples: ShortArray): ByteArray =
        ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN).also { it.asShortBuffer().put(samples) }.array()

    @After
    fun tearDown() {
        clients.forEach { it.stop() }
        host.close()
    }

    @Test
    fun helloFollowsTheProtocol() {
        client(48000).start()
        assertEquals("OSCSYNC 2 48000 $id Test phone", host.next().hello)
    }

    @Test
    fun aWaitingRemoteDropsOldControlsAndAllowsFreshOnesOnlyAfterAdmission() {
        val c = client(0)
        c.start()
        val s = host.next()
        s.pump()
        s.phase("waiting")
        assertEquals(HubState.Phase.WAITING, state().phase)
        c.command("speaker 61")
        c.command("on")
        s.phase("off")
        assertEquals(HubState.Phase.OFF, state().phase)
        c.command("podvol 19")
        assertEquals("podvol 19", s.command())
        assertTrue(s.commands.isEmpty())
        assertEquals(0, s.pcm.size())
    }

    @Test
    fun aReconnectingRemoteReadsTheNewSelectionBeforeTakingAnotherGesture() {
        fun status(computer: Boolean, ack: Int) =
            """{"phase":"off","host":{"id":"host-a"},"targets":{"speaker":$computer,"pod":true},"acks":$ack}"""
        val first = client(0)
        first.watchHost("host-a")
        first.start()
        val old = host.next()
        old.pump()
        old.say(status(true, 0))
        assertTrue(state().targets!!.speaker)
        assertTrue(first.selectTargets(HubState.Targets(false, true)))
        assertEquals("targets 0 1", old.command())
        old.close()
        assertTrue(end() is HubClient.End.Lost)
        assertFalse(first.canControl)
        val fresh = client(0)
        fresh.watchHost("host-a")
        fresh.start()
        val s = host.next()
        s.pump()
        assertFalse(fresh.canControl)
        fresh.command("on")
        fresh.command("speaker 90")
        s.phase("waiting")
        assertEquals(HubState.Phase.WAITING, state().phase)
        assertFalse(fresh.canControl)
        s.say(status(false, 0))
        assertFalse(state().targets!!.speaker)
        assertTrue(fresh.canControl)
        assertFalse(fresh.changingTargets)
        assertTrue(fresh.selectTargets(HubState.Targets(true, true)))
        assertEquals("targets 1 1", s.command())
        s.say(status(true, 1))
        assertTrue(state().targets!!.speaker)
        assertFalse(fresh.changingTargets)
        assertEquals(0, s.pcm.size())
    }

    @Test
    fun aReconnectingRemoteRejectsAReplacementWithTheSameName() {
        val c = client(0)
        c.watchHost("host-a")
        c.start()
        val s = host.next()
        s.pump()
        c.command("podvol 80")
        s.say("""{"phase":"off","host":{"id":"host-b","name":"Desk"}}""")
        assertEquals(HubClient.End.Bye(HubState.Reason.OUTPUTS_CHANGED, ""), end())
        assertFalse(c.canControl)
        assertTrue(states.isEmpty())
        assertTrue(s.commands.isEmpty())
    }

    @Test
    fun legacyRemoteCanLearnAHostOnlyAfterItsFirstStatus() {
        val c = client(0)
        c.watchHost(null)
        c.start()
        val s = host.next()
        s.pump()
        c.command("on")
        s.phase("off")
        assertEquals(HubState.Phase.OFF, state().phase)
        assertTrue(c.canControl)
        c.command("podvol 20")
        assertEquals("podvol 20", s.command())
        s.phase("waiting")
        assertEquals(HubClient.End.Bye(HubState.Reason.NOT_ALLOWED, ""), end())
        assertFalse(c.canControl)
    }

    @Test
    fun aRemoteSaysRateZeroAndSendsOnlyCommands() {
        val c = client(0)
        c.start()
        val s = host.next()
        assertEquals("OSCSYNC 2 0 $id Test phone", s.hello)
        s.pump()
        s.phase("on")
        state()
        c.pushPcm(ShortArray(1024), 44100)
        c.pushPcm(ShortArray(1024), 0)
        c.command("rear 1")
        assertEquals("rear 1", s.command())
        Thread.sleep(200) // sound comes after commands
        assertEquals(0, s.pcm.size())
    }

    private val left = HubState.Receiver("abc00001", "Room", false, 30)
    private val right = left.copy(id = "abc00002")
    private val candidates = listOf(left, right)
    private val both = HubState.Targets(true, true)
    private val podOnly = HubState.Targets(false, true)

    @Test
    fun selectBeforePlaybackAndWaitForTheSourceToConfirmBeforeAnyPcm() {
        val remote = client(0)
        remote.start()
        val control = host.next()
        control.pump()
        control.targets("off", both)
        assertEquals(both, state().targets)
        assertTrue(remote.selectTargets(podOnly))
        assertEquals("targets 0 1", control.command())
        control.targets("off", both)
        val waiting = state()
        assertTrue(waiting.changingTargets)
        assertEquals(both, waiting.targets)
        control.targets("off", podOnly, 1)
        val confirmed = state()
        assertEquals(podOnly, confirmed.targets)
        assertFalse(confirmed.changingTargets)
        assertEquals(0, control.pcm.size())
        remote.stop()

        val source = client(48000)
        source.expectTargets(confirmed.targets)
        source.start()
        val s = host.next()
        s.pump()
        s.phase("waiting")
        state()
        source.pushPcm(ShortArray(40) { 1 }, 48000)
        s.targets("connecting", podOnly)
        assertEquals(podOnly, state().targets)
        val fresh = ShortArray(40) { 2 }
        source.pushPcm(fresh, 48000)
        eventually("fresh PCM") { s.pcm.size() >= 80 }
        assertArrayEquals(bytes(fresh), s.pcm.toByteArray())
    }

    @Test
    fun earlyRoomCannotOpenAudioBeforeSourceAdmission() {
        val c = client(48000)
        c.start()
        val s = host.next()
        s.pump()
        s.receivers(candidates, false)
        state()
        c.pushPcm(ShortArray(512) { 42 }, 48000)
        s.receivers(candidates, true)
        state()
        val fresh = ShortArray(64) { 7 }
        c.pushPcm(fresh, 48000)
        eventually("admitted audio") { s.pcm.size() >= 128 }
        assertArrayEquals(bytes(fresh), s.pcm.toByteArray())
    }

    @Test
    fun idleSnapshotCannotAuthorizeDifferentOutputsAtFirstAudio() {
        val c = client(48000)
        c.expectTargets(podOnly)
        c.start()
        val s = host.next()
        s.pump()
        s.targets("off", podOnly)
        assertEquals(HubState.Phase.OFF, state().phase)
        s.targets("on", both)
        eventually("after idle") { states.isNotEmpty() || ends.isNotEmpty() }
        c.pushPcm(ShortArray(512) { 42 }, 48000)
        eventually("closed or leaked") { ends.isNotEmpty() || s.pcm.size() > 0 }
        assertEquals(0, s.pcm.size())
        assertEquals(HubClient.End.Bye(HubState.Reason.OUTPUTS_CHANGED, ""), end())
    }

    @Test
    fun restartOrLegacyDowngradeCannotTurnTheComputerOnAtFirstPacket() {
        for (legacy in listOf(false, true)) {
            val c = client(48000, awayMs = 50)
            c.expectTargets(podOnly)
            c.start()
            host.next().targets("off", podOnly)
            val s = host.next()
            s.pump()
            if (legacy) s.phase("on") else s.targets("connecting", both)
            repeat(10) { c.pushPcm(ShortArray(40), 48000) }
            assertEquals(HubClient.End.Bye(HubState.Reason.OUTPUTS_CHANGED, ""), end())
            assertEquals(0, s.pcm.size())
        }
    }

    @Test
    fun aLiveChangeDropsBufferedPcmAndARefusalLeavesConfirmedChecks() {
        val c = client(48000)
        c.start()
        val s = host.next()
        s.pump()
        s.targets("on", podOnly)
        state()
        assertTrue(c.selectTargets(HubState.Targets(false, false)))
        assertEquals("targets 0 0", s.command())
        c.pushPcm(ShortArray(70) { 1 }, 48000)
        s.targets("on", podOnly, 1, "not_allowed")
        val refused = state()
        assertEquals(R.string.refused_permission, refusalMessage(refused))
        assertEquals(podOnly, refused.targets)
        assertFalse(refused.changingTargets)
        c.command("targets 1 0")
        assertEquals("targets 1 0", s.command())
        s.targets("on", podOnly, 1)
        assertTrue(state().changingTargets)
        c.pushPcm(ShortArray(70) { 2 }, 48000)
        s.targets("connecting", HubState.Targets(true, false), 2)
        assertFalse(state().changingTargets)
        val fresh = ShortArray(60) { 3 }
        c.pushPcm(fresh, 48000)
        eventually("change applied on same socket") { s.pcm.size() >= 120 }
        assertArrayEquals(bytes(fresh), s.pcm.toByteArray())
    }

    @Test
    fun oldOrMalformedHostOnlyGetsLegacyCommands() {
        val c = client(0)
        c.start()
        val s = host.next()
        s.pump()
        for (line in listOf("""{"phase":"off"}""", """{"phase":"on","targets":{"speaker":0,"pod":true}}""")) {
            s.say(line)
            assertNull(state().targets)
            assertFalse(c.selectTargets(podOnly))
            c.command("targets 0 1")
            c.command("mute 1")
            assertEquals("mute 1", s.command())
        }
    }

    @Test
    fun aStreamingPhoneAddsAdjustsAndRemovesTwoComputers() {
        val c = client(48000)
        c.start()
        val s = host.next()
        assertEquals(48000, s.rate)
        s.pump()
        val ui = Cast.Ui(target = Target(Target.Kind.HOST, "Host", "", host.port), phase = Cast.Phase.PLAYING)
        fun confirm(items: List<HubState.Receiver>, acks: Int): ReceiverPanel {
            s.receivers(items, true, acks)
            val hub = state()
            assertEquals(acks, hub.acks)
            return Scene.of(ui.copy(hub = hub), Remote.Ui(), 0, "en")!!.receivers!!
        }
        val before = confirm(candidates, 0)
        assertTrue(before.canRoute)
        assertEquals(false, before.phoneOutput)
        assertEquals(true, ReceiverPanel.of(ui.copy(mutePhone = false, hub = before.state))?.phoneOutput)
        c.pushPcm(ShortArray(704), 48000)
        before.items.forEach { c.command(it.select(true)) }
        assertEquals("receiver abc00001 1", s.command())
        assertEquals("receiver abc00002 1", s.command())
        assertEquals("commands alone do not light the checkboxes", 0, before.selected)
        val both = confirm(candidates.map { it.copy(on = true) }, 2)
        assertEquals(2, both.selected)
        c.command(left.setVolume(0))
        c.command(right.setVolume(100))
        assertEquals("rvol abc00001 0", s.command())
        assertEquals("rvol abc00002 100", s.command())
        assertEquals(listOf(30, 30), both.items.map { it.volume })
        val changed = listOf(left.copy(on = true, volume = 0), right.copy(on = true, volume = 100))
        assertEquals(listOf(0, 100), confirm(changed, 4).items.map { it.volume })
        c.command(left.select(false))
        c.command(right.select(false))
        assertEquals("receiver abc00001 0", s.command())
        assertEquals("receiver abc00002 0", s.command())
        assertEquals(0, confirm(changed.map { it.copy(on = false) }, 6).selected)
        c.pushPcm(ShortArray(704), 48000)
        eventually("the same source keeps sending") { s.pcm.size() == 2816 }
        assertTrue(host.nobodyConnects(100))
        assertNull(ends.poll())
    }

    @Test
    fun refusalKeepsConfirmedValuesAndTheStream() {
        val c = client(44100)
        c.start()
        val s = host.next()
        s.pump()
        s.receivers(candidates, true)
        state()
        for ((i, code) in listOf("bad_value", "not_found", "not_allowed").withIndex()) {
            c.command(left.select(true))
            assertEquals("receiver abc00001 1", s.command())
            s.receivers(candidates, code != "not_allowed", i + 1, code)
            val denied = state()
            assertEquals(candidates, denied.receivers)
            assertEquals(i + 1, denied.acks)
            assertEquals(listOf(R.string.refused_value, R.string.refused_not_found, R.string.refused_permission)[i], refusalMessage(denied))
        }
        c.command(left.setVolume(55))
        c.command("speaker 25")
        assertEquals("speaker 25", s.command())
        c.pushPcm(ShortArray(704), 44100)
        eventually("a rejected change must not disconnect the source") { s.pcm.size() == 1408 }
        assertNull(ends.poll())
    }

    @Test
    fun noRoutingThroughAnOldHostOrAnUnrelatedRemote() {
        for (rate in listOf(0, 44100)) {
            val c = client(rate)
            c.start()
            val s = host.next()
            s.pump()
            for ((items, allowed) in listOf(null to null, candidates to null, candidates to false, emptyList<HubState.Receiver>() to true)) {
                s.receivers(items, allowed)
                state()
                c.command(left.select(true))
                c.command(left.setVolume(20))
                c.command("next")
                assertEquals("next", s.command())
            }
            c.stop()
        }
    }

    @Test
    fun reconnectDoesNotSelectAComputerByItsOldName() {
        val first = client(44100)
        first.start()
        val gone = host.next()
        gone.receivers(listOf(left.copy(on = true)), true)
        state()
        gone.close()
        assertEquals(HubClient.End.Lost(HubClient.Cause.DROPPED), end())
        val second = client(44100, awayMs = 2000)
        second.start()
        host.next().phase("off")
        val fresh = host.next()
        fresh.pump()
        second.command(left.select(true)) // before any acknowledgement on this connection
        fresh.receivers(listOf(right), true)
        assertEquals(listOf(right), state().receivers)
        second.command(left.setVolume(80))
        second.command(left.select(true))
        second.command("next")
        assertEquals("next", fresh.command())
        second.command(right.select(true))
        assertEquals("receiver abc00002 1", fresh.command())
    }

    /** Exercise the remote's bar selection, volume rules and wire commands together, without an Android device. */
    @Test
    fun linkedDragsAndRemoteStopReachTheHost() {
        val c = client(0)
        c.start()
        val s = host.next()
        s.pump()
        val ui = Cast.Ui(target = Target(Target.Kind.HOST, "Host", "", host.port))
        val volumes = Volumes()
        fun drag(speaker: Int, pod: Int, linked: Boolean, verb: String, to: Double) {
            s.say("""{"phase":"on","speakerVolume":$speaker,"podVolume":$pod,"linked":$linked}""")
            val hub = state()
            val screen = Scene.of(ui, Remote.Ui(ui.target, state = hub), 0, "en")!!
            assertEquals(Do.BOTH_OFF, screen.main?.does)
            val bar = screen.bars.single { it.verb == verb }
            val group = bar.group(screen.bars, ui.together(hub))
            val pull = volumes.grab(verb, group)
            for ((name, value) in pull.move(to)) c.command("$name ${value.toInt()}")
        }
        drag(35, 14, true, "podvol", 50.0)
        assertEquals("speaker 40", s.command())
        assertEquals("podvol 19", s.command())
        drag(40, 19, true, "speaker", 50.0)
        assertEquals("speaker 50", s.command())
        assertEquals("podvol 29", s.command())
        c.command("link 0")
        assertEquals("link 0", s.command())
        drag(50, 29, false, "podvol", 20.0)
        c.command("off")
        assertEquals("podvol 20", s.command())
        assertEquals("off", s.command())
        s.phase("off")
        assertEquals(HubState.Phase.OFF, state().phase)
        assertEquals(0, s.pcm.size())
    }

    @Test
    fun longNamesAreCutBetweenCharacters() {
        for (name in listOf("手".repeat(100), "a" + "🎧".repeat(60), "x".repeat(300), "é".repeat(150))) {
            val line = HubClient.hello(44100, id, name)
            assertTrue("${line.size}", line.size - 1 <= 200)
            assertEquals('\n'.code.toByte(), line.last())
            val text = String(line, Charsets.UTF_8)
            assertTrue("broken character in $text", !text.contains('\uFFFD'))
            assertTrue(name.startsWith(text.trim().substringAfter("$id ")))
        }
    }

    @Test
    fun aNameCannotBreakTheLine() {
        val line = String(HubClient.hello(0, id, " My\nphone\r\u0000 "), Charsets.UTF_8)
        assertEquals("OSCSYNC 2 0 $id My phone", line.trimEnd())
        assertEquals(1, line.count { it == '\n' })
        assertEquals("OSCSYNC 2 0 $id Android\n", String(HubClient.hello(0, id, "\n"), Charsets.UTF_8))
    }

    @Test
    fun soundArrivesUnchanged() {
        val c = client(44100)
        c.start()
        val s = host.next()
        s.pump()
        s.phase("connecting")
        state()
        val sound = ShortArray(44100) { (it * 7919).toShort() } // more than one packet can hold
        for (from in sound.indices step 1024) {
            c.pushPcm(sound.copyOfRange(from, minOf(from + 1024, sound.size)), 44100)
            Thread.sleep(1)
        }
        eventually("not everything arrived") { s.pcm.size() == sound.size * 2 }
        assertArrayEquals(bytes(sound), s.pcm.toByteArray())
    }

    @Test
    fun aBigChunkIsSplitIntoValidPackets() {
        val c = client(192000)
        c.start()
        val s = host.next()
        s.pump()
        s.phase("on")
        state()
        val sound = ShortArray(100_000) { it.toShort() }
        c.pushPcm(sound, 192000)
        eventually("not everything arrived") { s.pcm.size() == sound.size * 2 }
        assertArrayEquals(bytes(sound), s.pcm.toByteArray())
    }

    @Test
    fun nothingIsSentWhileWaitingForAllow() {
        val c = client(44100)
        c.start()
        c.command("latency 22050")
        c.command("podvol 40")
        val s = host.next()
        s.pump()
        s.phase("waiting", "click Allow")
        assertEquals(HubState.Phase.WAITING, state().phase)
        repeat(50) { c.pushPcm(ShortArray(1024) { 1 }, 44100) } // old sound, must not show up later
        assertEquals("latency 22050", s.command())
        assertEquals("podvol 40", s.command())
        Thread.sleep(100)
        assertEquals(0, s.pcm.size())
        s.phase("connecting")
        assertEquals(HubState.Phase.CONNECTING, state().phase)
        c.pushPcm(ShortArray(1024) { 2 }, 44100)
        eventually("no sound") { s.pcm.size() == 2048 }
        assertArrayEquals(bytes(ShortArray(1024) { 2 }), s.pcm.toByteArray())
    }

    @Test
    fun renewedPermissionWaitCannotLeakAnotherFrame() {
        val c = client(44100)
        c.start()
        val s = host.next()
        s.pump()
        s.phase("on")
        assertEquals(HubState.Phase.ON, state().phase)
        s.phase("waiting")
        eventually("no reply to revocation") { ends.isNotEmpty() || states.isNotEmpty() }
        c.pushPcm(ShortArray(512) { 1 }, 44100)
        eventually("stream did not close") { s.closed || s.pcm.size() > 0 }
        assertEquals(0, s.pcm.size())
        assertEquals(HubClient.End.Bye(HubState.Reason.NOT_ALLOWED, ""), end())
    }

    @Test
    fun aStalledNetworkDoesNotBuildUpDelay() {
        val c = client(44100)
        c.start()
        val s = host.next()
        s.phase("on")
        state()
        // The host reads nothing while 20 seconds of sound come in.
        val chunks = 44100 * 20 / 512
        repeat(chunks) { i -> c.pushPcm(ShortArray(1024) { i.toShort() }, 44100) }
        Thread.sleep(100)
        s.pump()
        c.command("rear 0")
        assertEquals("rear 0", s.command())
        eventually("the newest sound is missing") {
            val b = synchronized(s.pcm) { s.pcm.toByteArray() }
            b.size >= 2 && ByteBuffer.wrap(b, b.size - 2, 2).order(ByteOrder.LITTLE_ENDIAN).short == (chunks - 1).toShort()
        }
        // What the system's buffers and ours hold at most. The rest was dropped.
        assertTrue("${s.pcm.size() / 176400.0} s were kept", s.pcm.size() < 176400 * 5)
    }

    @Test
    fun commandsWithoutAValueCountEveryTime() {
        val c = client(0)
        for (text in listOf("next", "podvol 1", "next", "play", "next")) c.command(text)
        c.start()
        val s = host.next()
        s.pump()
        assertEquals(listOf("next", "podvol 1", "next", "play", "next"), List(5) { s.command() })
    }

    @Test
    fun onlyTheLastValueOfASliderIsSent() {
        val c = client(0)
        for (v in 0..100) c.command("podvol $v")
        c.command("on")
        c.command("off")
        c.command("speaker 5")
        c.start()
        val s = host.next()
        s.pump()
        assertEquals("podvol 100", s.command())
        assertEquals("off", s.command())
        assertEquals("speaker 5", s.command())
    }

    @Test
    fun aFullQueueStillTakesStopAndTheFinalLinkedVolumes() {
        val c = client(0)
        c.command("on")
        c.command("speaker 20")
        c.command("podvol 50")
        repeat(100) { c.command("next") }
        c.command("speaker 25")
        c.command("podvol 55")
        c.command("off")
        c.start()
        val s = host.next()
        s.pump()
        val sent = List(100) { s.command() }
        assertEquals(listOf("speaker 25", "podvol 55", "off"), sent.filterNot { it == "next" })
    }

    @Test
    fun stopAlsoFitsWithoutAPendingStart() {
        val c = client(0)
        repeat(100) { c.command("next") }
        repeat(3) { c.command("off") }
        c.start()
        val s = host.next()
        s.pump()
        repeat(100) { assertEquals("next", s.command()) }
        assertEquals("off", s.command())
        assertNull(s.commands.poll(100, TimeUnit.MILLISECONDS))
    }

    @Test
    fun goodbyeIsNotMistakenForABrokenConnection() {
        // The host closes right after its goodbye while sound is still coming in, which resets the connection.
        repeat(20) {
            val c = client(44100)
            c.start()
            val s = host.next()
            s.phase("on")
            state()
            val feeding = Thread { repeat(300) { c.pushPcm(ShortArray(1024), 44100) } }.also { it.start() }
            s.bye("Other phone", "replaced")
            s.close()
            assertEquals(HubClient.End.Bye(HubState.Reason.REPLACED, "Other phone"), end())
            feeding.join()
        }
    }

    @Test
    fun aHostThatVanishesIsNoticed() {
        val c = client(44100, timeouts = HubClient.Timeouts(stateMs = 300))
        c.start()
        val s = host.next()
        s.phase("on")
        state()
        // No goodbye and no close: the computer lost power.
        assertEquals(HubClient.End.Lost(HubClient.Cause.DROPPED), end())
    }

    @Test
    fun aHostThatQuitsIsNoticed() {
        client(44100).start()
        val s = host.next()
        s.phase("on")
        state()
        s.close()
        assertEquals(HubClient.End.Lost(HubClient.Cause.DROPPED), end())
    }

    @Test
    fun beingTurnedAwayIsDifferentFromADrop() {
        client(44100).start()
        host.next().close()
        assertEquals(HubClient.End.Lost(HubClient.Cause.REJECTED), end())
    }

    @Test
    fun nothingListeningMeansRefused() {
        val free = ServerSocket(0).use { it.localPort }
        client(44100, free).start()
        assertEquals(HubClient.End.Lost(HubClient.Cause.REFUSED), end())
    }

    @Test
    fun stopIsSilentAndClosesTheConnection() {
        val c = client(44100)
        c.start()
        val s = host.next()
        s.pump()
        s.phase("on")
        state()
        c.stop()
        eventually("still connected") { s.closed }
        assertNull(ends.poll(200, TimeUnit.MILLISECONDS))
    }

    @Test
    fun stopBeforeStart() {
        val c = client(44100)
        c.stop()
        c.start()
        assertTrue(host.nobodyConnects(200))
        assertNull(ends.poll())
    }

    @Test
    fun stopWhileConnecting() {
        val connecting = CountDownLatch(1)
        val stopped = CountDownLatch(1)
        val c = client(44100) {
            connecting.countDown()
            stopped.await()
        }
        c.start()
        assertTrue(connecting.await(5, TimeUnit.SECONDS))
        c.stop()
        stopped.countDown()
        assertTrue(host.nobodyConnects(300))
        assertNull(ends.poll())
    }

    @Test
    fun aHostThatLostTrackOfUsIsNotWaitedForForever() {
        client(44100, timeouts = HubClient.Timeouts(offMs = 400)).start()
        val s = host.next()
        s.pump()
        repeat(3) {
            s.phase("off")
            Thread.sleep(150)
        }
        s.phase("connecting") // it was only slow
        Thread.sleep(500)
        assertNull(ends.poll())
        Thread { runCatching { repeat(20) { s.phase("off"); Thread.sleep(100) } } }.start()
        assertEquals(HubClient.End.Lost(HubClient.Cause.DROPPED), end())
    }

    @Test
    fun aRemoteMayWatchAHostThatIsOff() {
        client(0, timeouts = HubClient.Timeouts(offMs = 100)).start()
        val s = host.next()
        repeat(6) {
            s.phase("off")
            Thread.sleep(100)
        }
        assertNull(ends.poll())
    }

    @Test
    fun resumingLeavesAnotherDeviceAlone() {
        client(44100, awayMs = 2000).start()
        val look = host.next()
        assertEquals("only looks", 0, look.rate)
        look.phase("on", source = "Other phone")
        assertEquals(HubClient.End.Taken("Other phone"), end())
        assertTrue(host.nobodyConnects(300))
    }

    @Test
    fun aGoodbyeDuringEitherCheckEndsTheAttempt() {
        for (second in listOf(false, true)) {
            val c = client(44100, awayMs = 60_000, timeouts = HubClient.Timeouts(forgottenMs = 50))
            c.start()
            if (second) host.next().phase("on", source = "Test phone")
            val look = host.next()
            assertEquals(0, look.rate)
            look.bye("", "not_allowed")
            assertTrue("it must not start streaming after a refusal", host.nobodyConnects(300))
            assertEquals(HubClient.End.Bye(HubState.Reason.NOT_ALLOWED, ""), end())
            assertNull(states.poll())
        }
    }

    @Test
    fun resumingGoesOnWhenNobodyElsePlays() {
        // Nobody, the host still holding on to our old connection, and a host that asks for permission again.
        for (say in listOf<FakeHost.Session.() -> Unit>({ phase("off") }, { phase("on", source = "Test phone") }, { phase("waiting") })) {
            val c = client(44100, awayMs = 2000)
            c.start()
            host.next().say()
            val s = host.next()
            assertEquals(44100, s.rate)
            s.pump()
            s.phase("on")
            state()
            c.stop()
        }
        assertNull(ends.poll())
    }

    @Test
    fun aSimilarNameIsNotThisPhone() {
        client(44100, awayMs = 2000, name = "Pixel 9 Pro").start()
        host.next().phase("on", source = "Pixel 9")
        assertEquals(HubClient.End.Taken("Pixel 9"), end())
        assertTrue(host.nobodyConnects(300))
    }

    /** Phones are named after their model, so there are often two of the same name in a house. */
    @Test
    fun anotherPhoneOfTheSameName() {
        client(44100, awayMs = 60_000, timeouts = HubClient.Timeouts(forgottenMs = 200)).start()
        repeat(2) { host.next().phase("on", source = "Test phone") }
        assertEquals("the host has had the time to let go of us", HubClient.End.Taken("Test phone"), end())
        assertTrue(host.nobodyConnects(300))
    }

    /** A computer that wakes up still believes in the connections it had before. */
    @Test
    fun aHostThatSleptTakesAMomentToForgetUs() {
        client(44100, awayMs = 120_000, timeouts = HubClient.Timeouts(forgottenMs = 200)).start()
        host.next().phase("on", source = "Test phone")
        assertTrue("it does not push itself in", host.nobodyConnects(100))
        host.next().phase("off")
        assertEquals(44100, host.next().rate)
        assertNull(ends.poll())
    }

    @Test
    fun stoppingWhileWaitingForTheSecondLook() {
        val c = client(44100, awayMs = 120_000, timeouts = HubClient.Timeouts(forgottenMs = 400))
        c.start()
        host.next().phase("on", source = "Test phone")
        Thread.sleep(100)
        c.stop()
        assertTrue(host.nobodyConnects(600))
        assertNull(ends.poll())
    }

    @Test
    fun aNameThatHostsLeaveEmptyIsNotTheHostItself() {
        client(44100, awayMs = 2000, name = "🎧🎧").start()
        host.next().phase("on", source = "")
        assertEquals(HubClient.End.Taken(""), end())
    }

    @Test
    fun aNameThatTheHostCutIsStillThisPhone() {
        val name = "A phone with a name that goes on and on and on"
        client(44100, awayMs = 2000, name = name).start()
        host.next().phase("on", source = name.take(40).trim())
        assertEquals(44100, host.next().rate)
    }

    @Test
    fun resumingLeavesTheHostsOwnSoundAlone() {
        for (phase in listOf("on", "connecting")) {
            client(44100, awayMs = 2000).start()
            host.next().phase(phase)
            assertEquals(HubClient.End.Taken(""), end())
        }
        assertTrue(host.nobodyConnects(300))
    }

    /** Hosts take a source for gone when nothing comes for ten seconds. */
    @Test
    fun aSourceWithoutSoundGivesASignOfLife() {
        val timeouts = HubClient.Timeouts(aliveMs = 200)
        client(44100, timeouts = timeouts).start()
        val s = host.next()
        s.phase("waiting")
        s.socket.soTimeout = 700
        assertTrue("before it is let in, it must be quiet", runCatching { s.readPacket() }.isFailure)
        client(44100, timeouts = timeouts).start()
        val t = host.next()
        t.phase("on")
        repeat(3) { assertEquals(1, t.readPacket()) }
        assertEquals("the packets are empty", 0, t.pcm.size())
        client(0, timeouts = timeouts).start()
        val remote = host.next()
        remote.phase("on")
        remote.socket.soTimeout = 700
        assertTrue("a remote has nothing to say", runCatching { remote.readPacket() }.isFailure)
    }

    /** One measurement out of range is not worth a scene, three seconds of them are. */
    @Test
    fun aBlinkDoesNotMeanOutOfStep() {
        client(0, timeouts = HubClient.Timeouts(looseMs = 1000)).start()
        val s = host.next()
        fun say(err: Double?, phase: String = "on"): HubState {
            s.say("""{"phase":"$phase","err":$err,"acks":0}""")
            return state()
        }
        assertFalse("never in step so far", say(3.0).inStep)
        assertTrue(say(0.2).inStep)
        assertTrue("a blink", say(3.0).inStep)
        assertTrue(say(0.2).inStep)
        Thread.sleep(400)
        assertTrue("another one", say(-2.0).inStep)
        Thread.sleep(800)
        assertFalse("too long", say(-2.0).inStep)
        assertFalse("and only a good measurement ends that", say(-2.0).inStep)
        assertTrue(say(-0.4).inStep)
        assertFalse("starting over is no blink", say(0.2, "connecting").inStep)
        assertFalse(say(3.0).inStep)
    }

    @Test
    fun badStatusLinesAreSkipped() {
        client(0).start()
        val s = host.next()
        s.say("not json")
        s.say("""{"phase":"on","podVolume":41.5,"offset":249.6,"latency":66150,"rear":true,"source":"Phone","speakerVolume":-1,"future":[1]}""")
        assertEquals(HubState(HubState.Phase.ON, "", 41, -1, true, 249, 66150, "Phone"), state())
    }
}
