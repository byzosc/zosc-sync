package com.zosc.oscsync.ui

import com.zosc.oscsync.Cast
import com.zosc.oscsync.Cast.Phase
import com.zosc.oscsync.Notice
import com.zosc.oscsync.R
import com.zosc.oscsync.Remote
import com.zosc.oscsync.Target
import com.zosc.oscsync.Volumes
import com.zosc.oscsync.Words
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.SyncDisc.Is
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.hub.HubState
import com.zosc.oscsync.session.CastSession
import com.zosc.oscsync.session.Failure
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SceneTest {
    private val pc = Target(Target.Kind.HOST, "Studio", "192.0.2.3", 8791)
    private val pod = Target(Target.Kind.SPEAKER, "Kitchen", "192.0.2.4", 7000)
    private val there = HubState.Choice("p", "Living room", true)
    private val on = HubState(HubState.Phase.ON, podVolume = 58, speakerVolume = 32, errorMs = 0.31, hasPlayer = true, acks = 0, mute = false, pods = listOf(there), pod = there.name)
    private val used = Cast.Ui(hasPlayed = true)

    @Test fun reconnectingRemoteKeepsRowsReadOnlyAndLosesItsPreview() {
        val lost = HubClient.End.Lost(HubClient.Cause.DROPPED)
        val before = Remote.Ui(pc, state = on, preview = mapOf("aaaa1234" to 53))
        val away = before.interrupted(lost, brief = true)
        assertTrue(away.away)
        assertFalse(away.needsRetryTap)
        assertTrue(away.preview.isEmpty())
        val screen = scene(used.copy(target = pc), away)!!
        assertFalse(screen.ready)
        assertEquals(2, screen.bars.size)
        val waiting = before.copy(state = on.copy(phase = HubState.Phase.WAITING))
        for (brief in listOf(false, true)) {
            val paused = waiting.interrupted(lost, brief)
            assertTrue(paused.needsRetryTap)
            assertNull(paused.state)
            assertTrue(paused.preview.isEmpty())
            assertEquals(Do.ASK_HOST, scene(used.copy(target = pc), paused)!!.main!!.does)
        }
        assertTrue(before.interrupted(HubClient.End.Bye(HubState.Reason.NOT_ALLOWED, ""), true).needsRetryTap)
    }

    @Test fun stoppedPermissionWaitOffersPlayOrControlWithoutAskingAgain() {
        val paused = Remote.Ui(pc, needsRetryTap = true)
        val ui = used.copy(target = pc)
        assertNull(Scene.waitingFor(ui, paused))
        val view = scene(ui, paused)!!
        assertEquals(Do.PLAY, view.main!!.does)
        assertEquals(Do.CONTROL, view.plain!!.does)
        assertNull(view.receivers)
        val notice = requireNotNull(Notice.of(pc, CastSession.End.PermissionInterrupted))
        assertEquals(Notice.Action.RETRY, notice.action)
        assertEquals(R.string.host_not_allowed_do, notice.body.id)
        assertEquals(Do.FIX, scene(ui.copy(trouble = notice), paused)!!.main!!.does)
    }

    @Test fun anAddressIsNotEnoughToKeepTheSameRemote() {
        val before = Remote.Ui(pc, state = on.copy(hostId = "desk-a"))
        assertTrue(before.matches(pc.copy(uid = "desk-a", name = "Renamed")))
        assertFalse(before.matches(pc.copy(uid = "desk-b")))
        assertFalse(before.matches(pc.copy(port = pc.port + 1)))
    }

    @Test fun mixerKeepsEachRegistrationAndExcludesOnlyTheOffRowsFromLinks() {
        val a = HubState.Receiver("aaaa1234", "Desk", true, 52)
        val b = HubState.Receiver("bbbb1234", "Desk", false, 33)
        val state = on.copy(targets = HubState.Targets(true, true), receivers = listOf(a,b), canRoute = true)
        val pair = casting(state)
        val mixed = pair.receivers!!.mixer(pair, "Speaker")
        assertEquals(4, mixed.slices)
        assertEquals(listOf(0,1,2,3), mixed.bars.map { it.slice })
        assertFalse(mixed.bars[2].name == mixed.bars[3].name)
        val group = mixed.bars[2].group(mixed.bars, true)
        assertEquals(listOf("speaker","podvol","rvol aaaa1234"), group.map { it.verb })
        assertFalse(mixed.bars[3].slides)
        assertEquals(listOf("rvol aaaa1234"), mixed.bars[2].group(mixed.bars, false).map { it.verb })
        val gone = casting(state.copy(receivers = listOf(b)))
        assertEquals(3, gone.receivers!!.mixer(gone, "Speaker").slices)
        val other = casting(state.copy(canRoute = false))
        assertEquals(2, other.receivers!!.mixer(other, "Speaker").bars.size)
    }

    @Test fun firstSendShowsEveryRegisteredOutputBeforePlayback() {
        val a = HubState.Receiver("aaaa1234", "Desk", false, 20)
        val b = a.copy(id = "bbbb1234")
        val idle = on.copy(phase = HubState.Phase.OFF, targets = HubState.Targets(false, false),
            hostId = "known", receivers = listOf(a, b))
        val page = host(idle)
        val panel = page.receivers!!
        val mixed = panel.mixer(page, "Speaker")
        assertEquals(listOf("speaker", "podvol", "rvol " + a.id, "rvol " + b.id), mixed.bars.map { it.verb })
        assertFalse(mixed.bars[2].name == mixed.bars[3].name)
        assertTrue(mixed.bars.none { it.slides })
        assertFalse(panel.canRoute)
    }

    @Test fun idleSpeakerTapsAndLinkedMovesStayLocalUntilPhonePlay() {
        val a = HubState.Receiver("aaaa1234", "Desk", false, 20)
        val b = a.copy(id = "bbbb1234")
        val idle = on.copy(phase = HubState.Phase.OFF, targets = HubState.Targets(false, false),
            hostId = "known", receivers = listOf(a, b))
        val ui = used.copy(target = pc)
        val remote = Remote.Ui(pc, state = idle, preview = mapOf(a.id to 32))
        val page = scene(ui, remote)!!
        val panel = page.receivers!!
        val mixed = panel.mixer(page, "Speaker")
        assertEquals(Do.PLAY, mixed.main?.does)
        assertEquals(Do.BOTH_ON, mixed.plain?.does)
        assertEquals(R.string.group_ready, mixed.title.id)
        assertFalse(mixed.note?.id == R.string.outputs_silent)
        assertEquals(Is.OFF, mixed.disc)
        assertEquals(1, panel.selected)
        assertEquals(32, mixed.bars[2].volume)
        assertEquals(listOf("rvol " + a.id), mixed.bars[2].group(mixed.bars, true).map { it.verb })
        val edits = mutableListOf<Pair<String, Int?>>()
        val actions = java.lang.reflect.Proxy.newProxyInstance(Actions::class.java.classLoader,
            arrayOf(Actions::class.java)) { _, method, args ->
            assertEquals("prepareSpeaker", method.name)
            assertEquals(idle, args[0])
            edits.add((args[1] as String) to (args[2] as Int?))
            null
        } as Actions
        panel.toggle(panel.items[1], true, actions)
        panel.adjust("rvol " + a.id, 17, actions)
        panel.adjust("rvol " + b.id, 66, actions)
        panel.toggle(panel.items[0], false, actions)
        assertEquals(listOf(b.id to 20, a.id to 17, a.id to null), edits)
        val linked = scene(ui, remote.copy(preview = mapOf(a.id to 20, b.id to 50)))!!
        val bars = linked.receivers!!.mixer(linked, "Speaker").bars
        assertEquals(2, bars[2].group(bars, true).size)
        assertEquals(1, bars[2].group(bars, false).size)
        assertTrue(idle.receivers!!.none { it.on })
        val pending = scene(ui, remote.copy(state = idle.copy(changingTargets = true)))!!
        val locked = pending.receivers!!
        val waiting = locked.mixer(pending, "Speaker")
        assertEquals(mixed.slices, waiting.slices)
        assertEquals(mixed.bars[2].volume, waiting.bars[2].volume)
        assertFalse(locked.canPrepare)
        assertFalse(waiting.ready)
        assertFalse(waiting.bars.any { it.slides })
        locked.adjust("rvol " + a.id, 90, actions)
        locked.toggle(locked.items[0], false, actions)
        assertEquals(3, edits.size)
        for (other in listOf(remote.copy(listening = com.zosc.oscsync.hub.Listening.READY),
            remote.copy(state = idle.copy(acks = null)),
            remote.copy(state = idle.copy(phase = HubState.Phase.ON)))) {
            val blocked = ReceiverPanel.of(ui, other)!!
            assertFalse(blocked.canPrepare)
            assertTrue(blocked.preview.isEmpty())
        }
    }

    @Test fun idlePreviewIsBoundToTheCurrentVisibleRegistrationAndHost() {
        val a = HubState.Receiver("aaaa1234", "Desk", false, 20)
        val state = on.copy(phase = HubState.Phase.OFF, targets = HubState.Targets(true,true), hostId = "known",
            receivers = listOf(a), layoutEpoch = "a".repeat(32))
        val remote = Remote.Ui(pc, state = state, preview = mapOf(a.id to 52, "bbbb1234" to 41))
        val ui = used.copy(target = pc)
        assertEquals(mapOf(a.id to 52), ReceiverPanel.of(ui, remote)?.preview)
        assertTrue(ReceiverPanel.of(ui, remote.copy(state = state.copy(layoutEpoch = null)))!!.preview.isEmpty())
        assertTrue(ReceiverPanel.of(ui, remote.copy(state = state.copy(phase = HubState.Phase.ON)))!!.preview.isEmpty())
        assertNull(ReceiverPanel.of(ui, remote.copy(away = true)))
    }

    @Test fun mainMixerKeepsOffRowsAndOnlySwitchesOneAtATime() {
        val main = HubState.Targets(false, true)
        val panel = ReceiverPanel(on.copy(targets = main))
        val active = Bar("podvol", 0, Words(R.string.outputs_pod), 58)
        val rows = panel.mixerBars(listOf(active))
        assertEquals(listOf("speaker", "podvol"), rows.map { it.verb })
        assertFalse(rows[0].slides)
        assertEquals(listOf(Volumes.One("podvol", 58)), active.group(rows, true))
        assertEquals(HubState.Targets(true, true), panel.toggleTarget("speaker"))
        assertEquals(HubState.Targets(false, false), panel.toggleTarget("podvol"))
        assertNull(panel.toggleTarget("other"))
        assertNull(ReceiverPanel(panel.state.copy(changingTargets = true)).toggleTarget("speaker"))
        assertNull(ReceiverPanel(panel.state.copy(calibration = "running")).toggleTarget("speaker"))
        val silent = ReceiverPanel(on.copy(targets = HubState.Targets(false, false)))
        assertEquals(2, silent.mixerBars(emptyList()).count { !it.slides })
    }

    @Test fun foregroundSpeakerNeedsAnAdmittedComputerAndStopsWhenCasting() {
        val ui = used.copy(target = pc)
        val state = on.copy(hostId = "hub", receivers = emptyList(), targets = HubState.Targets(true, true))
        val remote = Remote.Ui(pc, state = state, listening = com.zosc.oscsync.hub.Listening.READY)
        val panel = ReceiverPanel.of(ui, remote)!!
        assertTrue(panel.canListen)
        assertEquals(com.zosc.oscsync.hub.Listening.READY, panel.listening)
        assertNull(ReceiverPanel.of(ui, remote.copy(away = true)))
        assertNull(ReceiverPanel.of(ui, remote.copy(isNew = true)))
        assertFalse(ReceiverPanel.of(ui, remote.copy(state = state.copy(hostId = "")))!!.canListen)
        assertFalse(ReceiverPanel.of(ui, remote.copy(state = state.copy(receivers = null)))!!.canListen)
        val sender = ReceiverPanel.of(ui.copy(phase = Phase.PLAYING, hub = state), remote)!!
        assertFalse(sender.canListen)
        assertNull(sender.listening)
    }
    private val steps = listOf(0L, Scene.AT_ONCE_MS, Osc.Wait.lost, Osc.Wait.slow, Osc.Wait.giveUp)
    private val troubles = listOf("homepod_missing", "homepod_lost", "homepod_refused", "speaker_missing", "speaker_lost", "no_capture", "signed_out", "late", "other")

    private fun scene(ui: Cast.Ui, remote: Remote.Ui = Remote.Ui(), waited: Long = 0, lang: String = "en") = Scene.of(ui, remote, waited, lang)
    private fun host(state: HubState, waited: Long = 0) = scene(used.copy(target = pc), Remote.Ui(pc, state = state), waited)!!
    private fun casting(state: HubState, waited: Long = 0) = scene(used.copy(target = pc, phase = Phase.PLAYING, hub = state.copy(source = "Phone")), waited = waited)!!
    private fun Scene.bar(verb: String) = bars.single { it.verb == verb }

    @Test
    fun idleControlCanChooseBeforeEitherPlaybackButtonAndMustWaitForConfirmation() {
        val both = HubState.Targets(true, true)
        val hub = on.copy(phase = HubState.Phase.OFF, targets = both)
        val before = host(hub)
        assertTrue(before.source && before.ready)
        assertEquals(both, before.receivers!!.state.targets)
        val pending = host(hub.copy(changingTargets = true))
        assertFalse(pending.ready)
        assertFalse(pending.source)
        assertEquals(both, pending.receivers!!.state.targets)
        assertTrue(pending.bars.none { it.slides })
        val after = host(hub.copy(targets = HubState.Targets(false, true)))
        assertTrue(after.source && after.ready)
        assertEquals(R.string.outputs_play, after.main?.label)
        assertEquals(listOf("podvol"), after.bars.map { it.verb })
        assertNull(after.note)
        val ui = used.copy(target = pc)
        assertNull(scene(ui, Remote.Ui(pc, state = hub, away = true))!!.receivers)
        assertNull(scene(ui, Remote.Ui(pc.copy(uid = "different"), state = hub))!!.receivers)
        assertNull(scene(ui, Remote.Ui(pc, state = hub.copy(phase = HubState.Phase.WAITING)))!!.receivers)
    }

    @Test
    fun singlePrimaryHasOneBarAndNeverClaimsPairSyncOrFallsBack() {
        for (speaker in listOf(false, true)) {
            val state = on.copy(targets = HubState.Targets(speaker, !speaker), linked = true)
            val verb = if (speaker) "speaker" else "podvol"
            val title = if (speaker) R.string.outputs_computer else R.string.outputs_pod
            for (page in listOf(casting(state), host(state))) {
                assertEquals(1, page.slices)
                assertEquals(title, page.title.id)
                assertEquals(0, page.bars.single().slice)
                assertEquals(listOf(verb), page.bars.single().group(page.bars, true).map { it.verb })
                assertNotNull(page.receivers)
            }
            val ui = used.copy(target = pc, hub = state, phase = Phase.PLAYING)
            assertNull(Scene.waitingFor(ui, Remote.Ui()))
            assertEquals(R.string.outputs_muted, casting(state.copy(mute = true)).note?.id)
            val missing = state.copy(phase = HubState.Phase.CONNECTING, trouble = if (speaker) "speaker_missing" else "homepod_missing")
            val page = host(missing, Osc.Wait.giveUp)
            assertEquals(Is.FAULT, page.disc)
            assertEquals(verb, page.bars.single().verb)
            assertEquals(Do.BOTH_OFF, page.main?.does)
            assertNotNull(page.receivers)
        }
    }

    @Test
    fun primarySelectionDoesNotRequireAnOptionalDeviceListOrUseOffToSelectTheComputer() {
        val podOnly = on.copy(targets = HubState.Targets(false, true), pods = emptyList(), pod = "")
        assertTrue(casting(podOnly).bar("podvol").slides)
        assertTrue(host(podOnly.copy(phase = HubState.Phase.OFF)).bar("podvol").slides)
        val missing = podOnly.copy(phase = HubState.Phase.OFF, trouble = "homepod_missing")
        assertFalse(host(missing).bar("podvol").slides)
        val pair = missing.copy(targets = HubState.Targets(true, true))
        assertEquals(R.string.ok, host(pair).plain?.label)
        val stop = host(pair.copy(phase = HubState.Phase.CONNECTING), Osc.Wait.giveUp).plain
        assertEquals(R.string.stop, stop?.label)
        assertEquals(Do.BOTH_OFF, stop?.does)
    }

    @Test
    fun noPrimaryCanMeanSilenceOrOnlyRegisteredSpeakersAndStillHasStop() {
        val item = HubState.Receiver("cd000001", "Room", false, 20)
        val hub = on.copy(targets = HubState.Targets(false, false), receivers = listOf(item), canRoute = true)
        val silent = casting(hub)
        assertEquals(Is.OFF, silent.disc)
        assertEquals(R.string.outputs_none, silent.title.id)
        assertEquals(Do.STOP, silent.main?.does)
        assertTrue(silent.bars.isEmpty())
        val active = casting(hub.copy(receivers = listOf(item.copy(on = true))))
        assertEquals(R.string.receivers, active.title.id)
        assertEquals(1, active.receivers!!.selected)
        assertTrue(active.receivers!!.canRoute)
        assertTrue(active.bars.isEmpty())
        val pending = casting(hub.copy(changingTargets = true))
        assertEquals(Do.STOP, pending.main?.does)
        assertTrue(pending.ready)
    }

    @Test
    fun onlyTheActivePhoneGetsTheExtraSpeakerEntry() {
        val hub = on.copy(receivers = emptyList(), canRoute = true)
        val source = used.copy(target = pc, phase = Phase.PLAYING, hub = hub)
        val panel = scene(source)!!.receivers!!
        assertTrue(panel.canRoute && panel.items.isEmpty())
        assertEquals(Do.STOP, scene(source)!!.main?.does)
        assertFalse(casting(hub.copy(canRoute = false)).receivers!!.canRoute)
        assertTrue(casting(hub.copy(mute = true)).receivers!!.suspended)
        assertTrue(casting(hub.copy(calibration = "running")).receivers!!.suspended)
        assertTrue(casting(hub.copy(phase = HubState.Phase.CONNECTING)).receivers!!.canRoute)
        assertTrue(scene(source.copy(phase = Phase.CONNECTING, hub = hub.copy(phase = HubState.Phase.CONNECTING)))!!.receivers!!.canRoute)
        assertNull("old host", casting(on).receivers)
        assertNull("watching another source", host(hub).receivers)
        assertNull("a direct speaker", scene(source.copy(target = pod))!!.receivers)
        for (phase in listOf(Phase.LOST, Phase.WAITING, Phase.IDLE)) {
            assertNull(scene(source.copy(phase = phase), Remote.Ui(pc, state = hub))!!.receivers)
        }
    }

    @Test
    fun repeatedNamesHaveStableDistinctLabelsAndStayOutsideTheLink() {
        val first = HubState.Receiver("20000001", "Room", true, 15)
        val second = first.copy(id = "30000001", on = false)
        val scene = casting(on.copy(receivers = listOf(first, second), canRoute = true))
        val panel = scene.receivers!!
        assertEquals(1, panel.selected)
        assertFalse(panel.label(first, "Computer") == panel.label(second, "Computer"))
        assertEquals(panel.label(first, "Computer"), panel.copy(state = panel.state.copy(receivers = panel.items.reversed())).label(first, "Computer"))
        assertEquals(listOf("speaker", "podvol"), scene.bars.map { it.verb })
        assertEquals(listOf("speaker", "podvol"), scene.bars.first().group(scene.bars, true).map { it.verb })
    }

    /** Every state the app can be in, as far as this screen is concerned. */
    private fun all(): List<Scene> {
        val away = listOf(emptyList(), listOf(there.copy(on = false)))
        val wrong = troubles.flatMap { t -> listOf(HubState.Phase.OFF, HubState.Phase.CONNECTING).flatMap { p -> (away + listOf(on.pods)).map { on.copy(phase = p, trouble = t, pods = it) } } }
            .flatMap { listOf(it, it.copy(played = false), it.copy(ended = "Phone")) }
        val hubs = listOf(
            null, on, on.copy(source = "Phone"), on.copy(mute = true), on.copy(phase = HubState.Phase.OFF), on.copy(phase = HubState.Phase.OFF, pods = emptyList()), on.copy(phase = HubState.Phase.OFF, pods = emptyList(), pod = ""),
            on.copy(phase = HubState.Phase.CONNECTING), on.copy(phase = HubState.Phase.WAITING, code = "0417"), on.copy(speakerVolume = -1), on.copy(errorMs = null), on.copy(acks = null, pods = emptyList(), mute = null)
        ) + wrong + HubState.HoldUp.entries.map { on.copy(phase = HubState.Phase.WAITING, holdUp = it) }
        val ends = listOf(null) + HubState.Reason.entries.map { HubClient.End.Bye(it, "Phone") } + HubClient.Cause.entries.map { HubClient.End.Lost(it) }
        val notices = Failure.entries.flatMap { f -> listOf(pc, pod).flatMap { t -> listOf(Notice.of(t, f, false), Notice.of(t, f, true)) } } + HubState.Reason.entries.map { Notice.of(pc, it, "") }
        val uis = ArrayList<Cast.Ui>()
        // While nothing plays, only the remote control talks to the host.
        for (played in listOf(false, true)) for (t in listOf(null, pc, pod)) for (phase in Phase.entries) for (hub in if (phase == Phase.IDLE) listOf(null) else hubs) for (quiet in listOf(0, 60)) for (offer in listOf(false, true)) {
            uis.add(Cast.Ui(target = t, phase = phase, hub = hub, hasPlayed = played, silentSeconds = quiet, offerNotifications = offer, devices = listOfNotNull(t)))
        }
        for (x in notices) uis.add(used.copy(target = pc, trouble = x))
        uis.add(Cast.Ui(onWifi = false))
        val remotes = hubs.map { Remote.Ui(pc, state = it) } + ends.map { Remote.Ui(pc, end = it) } + Remote.Ui(pc, isNew = true)
        // While the phone plays, what the remote control sees makes no difference.
        return uis.flatMap { ui -> (if (ui.phase == Phase.IDLE) remotes else remotes.take(1)).flatMap { r -> steps.mapNotNull { scene(ui, r, it) } } }.distinct()
    }

    @Test
    fun thereIsAlwaysAWayOn() {
        for (s in all()) if (!s.blank) assertTrue("$s", listOfNotNull(s.main, s.quiet, s.plain).isNotEmpty())
    }

    @Test
    fun atMostOneMainButtonAndNoButtonTwice() {
        for (s in all()) {
            val b = listOfNotNull(s.main, s.quiet, s.plain)
            assertEquals("$s", b.size, b.map { it.does }.toSet().size)
            assertFalse("$s", s.main != null && s.quiet != null)
        }
    }

    /** What plays has to be easy to stop. Giving up before it does is less important. */
    @Test
    fun stopIsTheMainButton() {
        for (s in listOf(host(on), casting(on), host(on.copy(errorMs = null)), casting(on.copy(phase = HubState.Phase.CONNECTING)), scene(used.copy(target = pc, phase = Phase.LOST, hub = on))!!)) assertEquals("$s", R.string.stop, s.main!!.label)
        val cancel = scene(used.copy(target = pc, phase = Phase.CONNECTING, hub = on.copy(phase = HubState.Phase.CONNECTING)))!!
        assertNull(cancel.main)
        assertEquals(R.string.cancel, cancel.quiet!!.label)
        for (s in all()) assertTrue("$s", s.quiet?.label != R.string.stop)
    }

    @Test
    fun stopStaysInPlaceWhileTheHostRealignsThisPhone() {
        val reconnecting = on.copy(phase = HubState.Phase.CONNECTING, source = "Phone", played = true)
        val ui = used.copy(target = pc, phase = Phase.CONNECTING, hub = reconnecting)
        val stop = Choice(R.string.stop, Do.STOP)
        assertEquals(stop, scene(ui)!!.main)
        assertEquals(stop, scene(ui.copy(hub = reconnecting.copy(trouble = "homepod_lost")))!!.main)
        assertEquals(Choice(R.string.cancel, Do.STOP), scene(ui.copy(hub = reconnecting.copy(played = false)))!!.quiet)
        assertEquals(Choice(R.string.stop, Do.BOTH_OFF), host(reconnecting).main)
    }

    @Test
    fun onlyBarsThatPlayMoveTogether() {
        assertEquals(listOf(true, true), host(on).bars.map { it.moves })
        for (s in listOf(host(on.copy(errorMs = null)), host(on.copy(phase = HubState.Phase.OFF, trouble = "homepod_lost")), host(on.copy(phase = HubState.Phase.OFF, mute = true)))) assertEquals("$s", 1, s.bars.count { it.moves })
        assertEquals("muted, each can be set by itself", listOf(true to false, true to false), host(on.copy(mute = true)).bars.map { it.slides to it.moves })
    }

    @Test
    fun troubleSaysWhatHappenedAndWhatToDo() {
        for (s in all().filter { it.disc == Is.FAULT }) {
            assertNotNull("$s", s.note)
            // While the host is still trying, the speaker that is gone offers to try again.
            assertTrue("$s", s.main != null || s.title.id == R.string.lost_short)
        }
    }

    @Test
    fun barsAndSlicesBelongTogether() {
        for (s in all()) {
            assertTrue("$s", s.bars.all { it.slice in 0 until s.slices } && s.bars.map { it.slice }.toSet().size == s.bars.size)
            for (b in s.bars) {
                val button = b.look == Bar.Look.BAD || b.look == Bar.Look.OUT
                assertEquals("a bar without a volume does something else: $s", button, b.tap != null)
                if (b.look == Bar.Look.BAD) assertTrue("$s", s.disc == Is.FAULT && s.failed == b.slice)
            }
        }
    }

    @Test
    fun aHostThatGaveUpKeepsItsOwnSpeakers() {
        val s = host(on.copy(phase = HubState.Phase.OFF, trouble = "homepod_missing", pods = emptyList()))
        assertEquals(Is.FAULT, s.disc)
        assertEquals("the HomePod's slice", 1, s.failed)
        assertNotNull(s.player)
        assertEquals("it is asked to try again", Do.AGAIN, s.main!!.does)
        assertEquals("or not to", Do.BOTH_OFF, s.plain!!.does)
        assertEquals(Bar.Look.BAD, s.bar("podvol").look)
        assertEquals(Bar.Look.REST, s.bar("speaker").look)
        assertEquals("the computer's slice", 0, host(on.copy(phase = HubState.Phase.OFF, trouble = "speaker_lost")).failed)
        assertEquals("a code from the future", Is.FAULT, host(on.copy(phase = HubState.Phase.OFF, trouble = "moon_phase")).disc)
    }

    @Test
    fun aLostSpeakerFillsTheScreenOnlyAfterAWhile() {
        val gone = on.copy(phase = HubState.Phase.CONNECTING, trouble = "homepod_lost")
        for (s in listOf(host(gone), casting(gone))) {
            assertEquals(R.string.lost_short, s.title.id)
            assertEquals(listOf(Bar.Look.REST, Bar.Look.BAD), s.bars.map { it.look })
            assertFalse(s.alone)
        }
        val own = host(gone, Osc.Wait.lost)
        assertTrue(own.alone)
        assertEquals("its own sound goes on", R.string.still_on, own.note!!.id)
        assertEquals("and that may be enough", Do.BOTH_OFF, own.plain!!.does)
        val mine = casting(gone, Osc.Wait.lost)
        assertEquals("a phone's sound does not", R.string.on_hold, mine.note!!.id)
        assertEquals(Do.STOP, mine.plain!!.does)
        assertEquals("nobody promises that it comes back once the host has given up", R.string.homepod_do, host(gone.copy(phase = HubState.Phase.OFF)).note!!.id)
    }

    /** Before anything has played, "connection lost" would be wrong. */
    @Test
    fun nothingIsLostThatNeverPlayed() {
        val looking = on.copy(phase = HubState.Phase.CONNECTING, trouble = "homepod_missing", played = false, pods = emptyList())
        for (s in listOf(host(looking), casting(looking))) {
            assertEquals(Is.SEEK, s.disc)
            assertEquals(R.string.seek_speaker, s.title.id)
        }
        assertEquals("any will do", R.string.seek_speakers, host(looking.copy(pod = "")).title.id)
        val silent = looking.copy(trouble = "homepod_lost", pods = on.pods)
        assertEquals(R.string.no_answer, host(silent).title.id)
        assertEquals(Is.DRIFT, host(silent).disc)
        assertEquals(R.string.speaker_unreachable, host(silent, Osc.Wait.lost).title.id)
        assertEquals(R.string.trying_again, host(looking.copy(trouble = "late")).title.id)
        assertEquals("it played, and did not return", R.string.homepod_gone, host(silent.copy(phase = HubState.Phase.OFF, played = true)).title.id)
        for (t in troubles) for (ms in steps) assertFalse(t, host(looking.copy(trouble = t), ms).title.id == R.string.lost_short)
    }

    @Test
    fun waitingWouldNotHelp() {
        val s = host(on.copy(phase = HubState.Phase.CONNECTING, trouble = "signed_out"))
        assertTrue("somebody has to do something, so it says so at once", s.alone)
        assertEquals(R.string.signed_out, s.title.id)
    }

    @Test
    fun whoeverIsBeingLookedForIsNotToBeLookedFor() {
        val looking = host(on.copy(phase = HubState.Phase.CONNECTING, trouble = "homepod_missing", played = false, pods = emptyList())).bar("podvol")
        assertEquals(R.string.bar_searching, looking.note!!.id)
        assertNull("it is being done already", looking.tap)
        val none = on.copy(phase = HubState.Phase.OFF, pods = emptyList())
        assertEquals("scan", host(none).bar("podvol").tap)
        assertEquals("after the tap", R.string.bar_searching, host(none.copy(searching = true)).bar("podvol").note!!.id)
        assertEquals("the same word as in the title", R.string.bar_missing, host(none.copy(trouble = "homepod_missing")).bar("podvol").note!!.id)
    }

    @Test
    fun aComputerWithoutSpeakersCannotDoItAlone() {
        for (t in listOf("speaker_missing", "speaker_lost")) for (p in listOf(HubState.Phase.OFF, HubState.Phase.CONNECTING)) assertEquals(t, R.string.stop, host(on.copy(phase = p, trouble = t), Osc.Wait.lost).plain!!.label)
        assertEquals(R.string.only_computer, host(on.copy(phase = HubState.Phase.OFF, trouble = "homepod_lost")).plain!!.label)
    }

    /** The slices fall into step, and nothing else on the page moves then. */
    @Test
    fun thePageIsTheSameBeforeAndAfterItFallsIntoStep() {
        val music = on.copy(media = HubState.Media("Music", "Two Waves", "Demo Band", true))
        for (before in listOf(music.copy(phase = HubState.Phase.CONNECTING), music.copy(errorMs = null), music.copy(phase = HubState.Phase.CONNECTING, trouble = "homepod_lost"))) {
            val (a, b) = host(before) to host(music)
            assertEquals(listOf(b.player != null, b.source, b.main, b.bars.size), listOf(a.player != null, a.source, a.main, a.bars.size))
        }
        assertFalse("this phone's own sound does not offer itself", casting(music.copy(phase = HubState.Phase.CONNECTING)).source)
    }

    @Test
    fun afterTroubleWithThisPhonesSoundTheComputerIsStillThere() {
        val refused = Notice(R.string.need_sharing, R.string.need_sharing_do, Notice.Action.RETRY)
        assertEquals(Do.DISMISS, scene(used.copy(target = pc, trouble = refused), Remote.Ui(pc, state = on))!!.plain!!.does)
        assertEquals("it is not", Do.CHOOSE, scene(used.copy(target = pc, trouble = refused), Remote.Ui(pc, end = HubClient.End.Lost(HubClient.Cause.UNREACHABLE)))!!.plain!!.does)
        assertEquals("a speaker has nothing to control", Do.CHOOSE, scene(used.copy(target = pod, trouble = refused))!!.plain!!.does)
    }

    @Test
    fun aQuickAnswerNeedsNoAnnouncement() {
        val ui = used.copy(target = pc)
        assertEquals(Wait.HOST, Scene.waitingFor(ui, Remote.Ui(pc)))
        assertTrue(scene(ui, Remote.Ui(pc))!!.blank)
        assertEquals(R.string.connecting_to, scene(ui, Remote.Ui(pc), Scene.AT_ONCE_MS)!!.title.id)
        assertFalse(scene(ui, Remote.Ui(pc, state = on))!!.blank)
    }

    @Test
    fun aShortGapKeepsThePageOfTheComputer() {
        val s = scene(used.copy(target = pc), Remote.Ui(pc, state = on, away = true))!!
        assertEquals(R.string.lost_short, s.title.id)
        assertTrue(s.bars.size == 2 && s.bars.all { it.look == Bar.Look.DISABLED })
        assertEquals("the same button, but it cannot do anything", listOf(R.string.stop, false), listOf(s.main!!.label, s.ready))
        assertTrue("it is asking already", scene(used.copy(target = pc), Remote.Ui(pc, state = HubState(HubState.Phase.WAITING, code = "0417"), away = true))!!.ready)
    }

    @Test
    fun aDisconnectedRemoteCannotRetryAnEarlierSpeakerFailure() {
        val lost = on.copy(phase = HubState.Phase.CONNECTING, trouble = "homepod_lost")
        val s = scene(used.copy(target = pc), Remote.Ui(pc, state = lost, away = true), Osc.Wait.lost)!!
        assertFalse(s.ready)
        assertEquals(Do.CHOOSE, s.plain?.does)
    }

    @Test
    fun aRetryShowsAtOnce() {
        val s = scene(used.copy(target = pc, phase = Phase.LOST, hub = on), waited = Osc.Wait.lost)!!.trying()
        assertTrue(s.busy && s.disc == Is.DRIFT)
        assertEquals("the words stay", R.string.lost_long, s.title.id)
    }

    @Test
    fun aSoundThatEndedWithTheTrouble() {
        val s = host(on.copy(phase = HubState.Phase.OFF, trouble = "homepod_lost", ended = "Phone"))
        assertEquals(listOf("Phone"), s.note!!.args)
        assertEquals("trying again would play the computer's sound, not that of the phone", Do.BOTH_ON, s.main!!.does)
        assertEquals(R.string.play_both, s.main!!.label)
        assertEquals(R.string.ok, s.plain!!.label)
    }

    @Test
    fun aHostThatGaveUpSaysWhy() {
        val end = CastSession.End.Bye(HubState.Reason.FAILED, "")
        assertEquals(R.string.homepod_gone, Notice.of(pc, end, on.copy(phase = HubState.Phase.OFF, trouble = "homepod_lost"))!!.title.id)
        for (hub in listOf(null, on, on.copy(trouble = "moon_phase"))) assertEquals(R.string.host_failed, Notice.of(pc, end, hub)!!.title.id)
        assertEquals("other ends have reasons of their own", R.string.host_turned_off, Notice.of(pc, CastSession.End.Bye(HubState.Reason.TURNED_OFF, ""), on.copy(trouble = "homepod_lost"))!!.title.id)
    }

    @Test
    fun anotherSpeakerIsOneTapAway() {
        val spare = HubState.Choice("q", "Bedroom", false)
        val s = host(on.copy(phase = HubState.Phase.OFF, trouble = "homepod_missing", pods = listOf(spare)))
        assertEquals(Bar.Look.OUT, s.bar("podvol").look)
        assertEquals("Bedroom", s.bar("podvol").name.args.single())
        assertEquals("pod q", s.bar("podvol").tap)
        assertEquals("the button does what the words above it say", Do.AGAIN, s.main!!.does)
        val alone = host(on.copy(phase = HubState.Phase.CONNECTING, trouble = "homepod_missing", pods = listOf(spare)), Osc.Wait.lost)
        assertEquals("without a bar to tap, the button leads there", Do.PICK_HOMEPOD, alone.main!!.does)
        assertEquals(Do.PICK_SPEAKER, host(on.copy(phase = HubState.Phase.OFF, trouble = "speaker_lost", outputs = listOf(spare))).main!!.does)
        val none = host(on.copy(phase = HubState.Phase.OFF, pods = emptyList(), pod = "")).bar("podvol")
        assertEquals(R.string.no_other_speaker, none.name.id)
        assertEquals("scan", none.tap)
        assertEquals("old hosts do not say what is there", Bar.Look.REST, host(on.copy(acks = null, pods = emptyList(), pod = "")).bar("podvol").look)
    }

    @Test
    fun muteSilencesBothWhileTheyPlayTogether() {
        assertEquals(listOf(Bar.Look.MUTED, Bar.Look.MUTED), host(on.copy(mute = true)).bars.map { it.look })
        assertEquals(listOf(Bar.Look.MUTED, Bar.Look.REST), host(on.copy(mute = true, phase = HubState.Phase.OFF)).bars.map { it.look })
        for (s in listOf(host(on.copy(mute = true)), casting(on.copy(mute = true)))) assertEquals(listOf(R.string.both_muted, R.string.both_muted_note), listOf(s.title.id, s.note!!.id))
    }

    @Test
    fun theHostIsOnlyQuotedInOurLanguage() {
        val s = on.copy(phase = HubState.Phase.OFF, message = "Turned off", lang = "en")
        fun note(state: HubState, lang: String) = scene(used.copy(target = pc), Remote.Ui(pc, state = state), 0, lang)!!.note!!
        assertEquals(listOf("Turned off"), note(s, "en").args)
        assertEquals(R.string.off_note, note(s, "zh").id)
        assertEquals("old hosts do not say which language it is", listOf("Turned off"), note(s.copy(lang = ""), "zh").args)
    }

    @Test
    fun inStepIsMeasuredNotAssumed() {
        assertEquals("the first second", Is.DRIFT, host(on.copy(errorMs = null)).disc)
        assertEquals("too far apart", Is.DRIFT, host(on.copy(errorMs = -3.0)).disc)
        assertEquals("only for a moment", Is.LOCK, host(on.copy(errorMs = -3.0, steady = true)).disc)
        assertEquals("a host that cannot measure", Is.LOCK, host(on.copy(errorMs = null, acks = null)).disc)
        assertEquals("the same while this phone plays", Is.DRIFT, casting(on.copy(errorMs = null)).disc)
    }

    @Test
    fun theLongerItTakesTheMoreItSays() {
        val aligning = on.copy(phase = HubState.Phase.CONNECTING)
        assertEquals(R.string.aligning_note, host(aligning).note!!.id)
        assertEquals(R.string.aligning_slow, host(aligning, Osc.Wait.slow).note!!.id)
        fun wait(ui: Cast.Ui, state: HubState? = null) = Scene.waitingFor(ui, Remote.Ui(pc, state = state))
        val idle = used.copy(target = pc)
        assertEquals(Wait.SEARCHING, wait(Cast.Ui()))
        assertEquals(Wait.ALIGNING, wait(idle, aligning))
        assertEquals(Wait.TROUBLE, wait(idle, aligning.copy(trouble = "homepod_lost")))
        assertEquals(Wait.ALIGNING, wait(idle.copy(phase = Phase.PLAYING, hub = aligning)))
        assertEquals(Wait.LOST, wait(idle.copy(phase = Phase.LOST, hub = on)))
        for (s in listOf(on, on.copy(phase = HubState.Phase.OFF, trouble = "homepod_missing"), on.copy(phase = HubState.Phase.WAITING))) assertNull("$s", wait(idle, s))
    }

    @Test
    fun oneSlicePerSpeaker() {
        assertEquals(2, host(on).slices)
        assertEquals(1, scene(used.copy(target = pod))!!.slices)
        assertEquals(listOf("speaker", "podvol"), host(on).bars.map { it.verb })
    }

    @Test
    fun theFirstStart() {
        assertEquals(Is.SEEK, scene(Cast.Ui())!!.disc)
        assertEquals(Is.OFF, scene(Cast.Ui(), waited = Osc.Wait.giveUp)!!.disc)
        assertEquals(Do.WIFI, scene(Cast.Ui(onWifi = false))!!.main!!.does)
        val s = scene(Cast.Ui(target = pc, devices = listOf(pc)), Remote.Ui(pc, isNew = true))!!
        assertEquals("one tap away", Do.PLAY, s.main!!.does)
        assertEquals("says what Android is about to ask", R.string.first_time_note, s.hint!!.id)
    }

    @Test
    fun severalDevicesAndNoneChosen() {
        assertEquals("more may be coming", Is.SEEK, scene(Cast.Ui(devices = listOf(pc, pod)))!!.disc)
        assertNull(scene(Cast.Ui(devices = listOf(pc, pod), settled = true)))
    }

    @Test
    fun theHostPlaysItsOwnMusic() {
        val s = host(on.copy(media = HubState.Media("Music", "Two Waves", "Demo Band", true)))
        assertEquals("0.3", s.note!!.args.single())
        assertEquals("early is as far apart as late", "0.3", host(on.copy(errorMs = -0.31)).note!!.args.single())
        assertEquals("the same sentence with another number", s.note!!.sentence, host(on.copy(errorMs = 0.1)).note!!.sentence)
        assertEquals("nothing to hear yet", R.string.nothing_yet, host(on.copy(media = HubState.Media("Music", "Two Waves", "Demo Band", false))).note!!.id)
        assertNotNull(s.player)
        assertTrue("this phone is one tap away", s.source)
        assertNull("not while another device plays", host(on.copy(source = "Phone")).player)
    }

    @Test
    fun theHostIsOff() {
        val s = host(on.copy(phase = HubState.Phase.OFF))
        assertEquals(Is.OFF, s.disc)
        assertEquals("both volumes can be set before it starts", 2, s.bars.size)
        assertEquals(Do.BOTH_ON, s.main!!.does)
        assertTrue("this phone is one tap away", s.source)
    }

    @Test
    fun waitingShowsTheNumber() {
        fun waiting(code: String, why: HubState.HoldUp = HubState.HoldUp.QUEUE) = scene(used.copy(target = pc, phase = Phase.WAITING, hub = on.copy(phase = HubState.Phase.WAITING, code = code, holdUp = why)))!!
        assertEquals("0417", waiting("0417").code)
        assertEquals("no number yet: somebody else is asked about first", R.string.allow_queue, waiting("").title.id)
        assertEquals(R.string.allow_locked, waiting("", HubState.HoldUp.LOCKED).title.id)
        assertEquals(R.string.allow_full_screen, waiting("", HubState.HoldUp.FULL_SCREEN).title.id)
    }

    @Test
    fun aShortLossKeepsTheScreen() {
        val ui = used.copy(target = pc, phase = Phase.LOST, hub = on)
        val s = scene(ui)!!
        assertFalse(s.alone)
        assertTrue(s.bars.isNotEmpty() && s.bars.all { it.look == Bar.Look.DISABLED })
        val long = scene(ui, waited = Osc.Wait.lost)!!
        assertTrue(long.alone)
        assertEquals(Do.TRY_NOW, long.main!!.does)
        assertEquals(Do.STOP, long.plain!!.does)
    }

    @Test
    fun onlyTheComputerHasALimit() = assertEquals(listOf(Volumes.SAFE, null), host(on).bars.map { it.limit })

    @Test
    fun everyEndHasWords() {
        for (t in listOf(pc, pod)) {
            for (f in Failure.entries) for (played in listOf(false, true)) assertNotNull(Notice.of(t, CastSession.End.Failed(f, played)))
            assertNull(Notice.of(t, CastSession.End.Stopped))
        }
        assertEquals(listOf("Studio", "Phone"), Notice.of(pc, CastSession.End.Taken("Phone"))!!.title.args)
    }
}
