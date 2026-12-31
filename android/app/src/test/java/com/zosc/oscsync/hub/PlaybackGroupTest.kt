package com.zosc.oscsync.hub

import org.junit.Assert.*
import org.junit.Test

class PlaybackGroupTest {
    private val a = HubState.Receiver("1111aaaa", "Room", true, 37)
    private val b = HubState.Receiver("2222bbbb", "Room", true, 45)
    private val c = HubState.Receiver("3333cccc", "Other", false, 25)
    private val live = HubState(HubState.Phase.ON, hostId = "desktop", layoutEpoch = "a".repeat(32),
        receivers = listOf(a, b, c), targets = HubState.Targets(false, true), canRoute = true, acks = 0)
    private val start = live.copy(receivers = listOf(a.copy(on = false, volume = 25), b.copy(on = false), c))
    private val idle = start.copy(phase = HubState.Phase.OFF, canRoute = false)
    private val group = requireNotNull(PlaybackGroup.capture(live))

    @Test fun firstSelectionIsLocalEditableAndBoundToLiveIds() {
        val first = idle.copy(layoutEpoch = null)
        val one = requireNotNull(PlaybackGroup.choose(first, null, a.id, 12))
        val two = requireNotNull(PlaybackGroup.choose(first, one, b.id, 33))
        val edited = requireNotNull(PlaybackGroup.choose(first, two, a.id, 0))
        assertEquals(mapOf(a.id to 0, b.id to 33), edited.levels)
        assertEquals(mapOf(b.id to 33), PlaybackGroup.choose(first, edited, a.id, null)?.levels)
        assertNull(PlaybackGroup.choose(first, one, a.id, null))
        assertNull(PlaybackGroup.choose(first, null, "absent", 20))
        assertNull(PlaybackGroup.choose(first, null, a.id, 101))
        assertNull(one.preview(idle))
        assertNull(group.preview(first))
        val replacement = first.copy(receivers = listOf(a.copy(id = "aaaa2222", on = false), b.copy(on = false)))
        assertEquals(mapOf(b.id to 33), two.preview(replacement)?.preview(first)?.levels)
        for (bad in listOf(first.copy(acks = null), first.copy(listener = true), first.copy(bye = true),
            first.copy(changingTargets = true), first.copy(hostId = ""), first.copy(targets = null),
            first.copy(calibration = "running"), start)) {
            assertNull(PlaybackGroup.choose(bad, one, a.id, 10))
        }
        val editedOld = requireNotNull(PlaybackGroup.choose(idle, group, c.id, 7))
        assertEquals(group.levels + (c.id to 7), editedOld.levels)
        assertNull(editedOld.preview(first))
        assertNull(editedOld.preview(idle.copy(layoutEpoch = "c".repeat(32))))
    }

    @Test fun firstPlayPinsFreshEpochAndWaitsForVolumeAck() {
        val first = idle.copy(layoutEpoch = null)
        val chosen = requireNotNull(PlaybackGroup.choose(first, null, a.id, 18))
        val admitted = start.copy(receivers = listOf(a.copy(on = false, volume = 18)), acks = 1)
        val plan = RestoreGroup(chosen)
        assertNull(plan.next(first, 0))
        assertNull(plan.next(idle, 0))
        assertFalse(plan.done)
        assertNull(plan.next(first.copy(phase = HubState.Phase.CONNECTING), 1))
        assertEquals(a.setVolume(18), plan.next(start, 2))
        plan.sent(a.setVolume(18), 1, 3)
        assertNull(plan.next(start, 4))
        assertEquals(a.select(true), plan.next(admitted, 5))
        val rotated = RestoreGroup(chosen)
        assertNull(rotated.next(start.copy(phase = HubState.Phase.CONNECTING), 0))
        assertNull(rotated.next(start.copy(layoutEpoch = "d".repeat(32)), 1))
        assertTrue(rotated.done)
        val early = RestoreGroup(chosen)
        assertNull(early.next(idle, 0))
        assertNull(early.next(start.copy(layoutEpoch = "d".repeat(32)), 1))
        assertTrue(early.done)
        for (bad in listOf(start.copy(hostId = "other"), start.copy(layoutEpoch = null),
            start.copy(phase = HubState.Phase.WAITING), start.copy(listener = true),
            start.copy(receivers = listOf(a.copy(on = false, id = "aaaa2222"))), start.copy(canRoute = false))) {
            val reject = RestoreGroup(chosen)
            assertNull(reject.next(bad, 0))
            assertTrue(reject.done)
            assertNull(reject.next(start, 1))
        }
    }

    @Test fun onlyOldRegistrationsSurviveAndRemovalsStick() {
        val preview = requireNotNull(group.preview(idle))
        assertEquals(mapOf(a.id to 37, b.id to 45), preview.levels)
        assertEquals(mapOf(a.id to 37), preview.without(b.id)?.preview(idle)?.levels)
        val replacement = idle.copy(receivers = listOf(a.copy(id = "aaaa2222", on = false), b.copy(on = false)))
        assertEquals(mapOf(b.id to 45), preview.preview(replacement)?.preview(idle)?.levels)
        assertNull(preview.preview(idle.copy(layoutEpoch = "b".repeat(32))))
        assertNull(preview.preview(idle.copy(hostId = "new")))
        assertNull(preview.preview(idle.copy(phase = HubState.Phase.WAITING)))
        assertNull(PlaybackGroup.capture(live.copy(changingTargets = true)))
        assertNull(PlaybackGroup.capture(live.copy(canRoute = false)))
    }

    @Test fun beforeAdmissionWaitWithoutAuthorityAndRequireFreshProof() {
        for (phase in listOf(HubState.Phase.OFF, HubState.Phase.CONNECTING)) {
            val early = idle.copy(phase = phase, layoutEpoch = null)
            val plan = RestoreGroup(group)
            assertNull(plan.next(early, 0))
            assertFalse(plan.done)
            assertEquals(a.setVolume(37), plan.next(start, 1))
            for (bad in listOf(start.copy(layoutEpoch = null), start.copy(layoutEpoch = "b".repeat(32)),
                start.copy(canRoute = false), early.copy(hostId = "other"), early.copy(layoutEpoch = "b".repeat(32)))) {
                val reject = RestoreGroup(group)
                assertNull(reject.next(early, 0))
                assertNull(reject.next(bad, 1))
                assertTrue(reject.done)
                assertNull(reject.next(start, 2))
            }
        }
    }

    @Test fun lossOfAuthorityCannotReplayPendingSelection() {
        for (stale in listOf(start.copy(hostId = "new"), start.copy(layoutEpoch = null),
            start.copy(layoutEpoch = "b".repeat(32)), start.copy(canRoute = false),
            start.copy(phase = HubState.Phase.WAITING), start.copy(calibration = "running"), idle)) {
            val plan = RestoreGroup(group)
            plan.sent(requireNotNull(plan.next(start, 1)), 1, 2)
            assertNull(plan.next(stale.copy(acks = 1), 3))
            assertNull(plan.next(start.copy(acks = 2), 4))
            assertTrue(plan.done)
        }
    }

    @Test fun refusalOrLostRegistrationSkipsOnlyThatRow() {
        for (reply in listOf(start.copy(errorCode = "not_found"), start,
            start.copy(receivers = listOf(b.copy(on = false), c)))) {
            val plan = RestoreGroup(group)
            assertEquals(a.setVolume(37), plan.next(start, 1))
            plan.sent(a.setVolume(37), 1, 2)
            assertNull(plan.next(start, 3))
            assertEquals(b.select(true), plan.next(reply.copy(acks = 1), 4))
            plan.sent(b.select(true), 2, 5)
            assertNull(plan.next(start.copy(acks = 2), 6))
            assertTrue(plan.done)
        }
    }

    @Test fun adjustingOnePlayingRowDuringReplayKeepsTheRestOfTheGroup() {
        val commands = HubCommands()
        val initial = listOf(a, b, c.copy(on = true))
        val playing = initial.map { it.copy(on = false) }.toMutableList()
        var replies = 0
        fun report() = commands.update(live.copy(receivers = playing.toList(), acks = replies))
        commands.prepare(PlaybackGroup.capture(live.copy(receivers = initial)))
        report()
        assertEquals(a.select(true), commands.removeFirstOrNull())
        playing[0] = a
        replies++
        report()
        assertTrue(commands.add(a.setVolume(14)))
        assertTrue(commands.add(a.setVolume(12)))
        assertTrue("editing an active volume dropped the rest of the group", commands.restoring)
        assertNull(commands.capture())
        val remaining = mutableSetOf(a.setVolume(12), b.select(true), c.select(true))
        repeat(3) {
            val command = requireNotNull(commands.removeFirstOrNull())
            assertTrue("unexpected or duplicate command $command", remaining.remove(command))
            when (command) {
                a.setVolume(12) -> playing[0] = a.copy(volume = 12)
                b.select(true) -> playing[1] = b
                c.select(true) -> playing[2] = c.copy(on = true)
            }
            replies++
            report()
        }
        assertTrue(commands.isEmpty())
        assertEquals(mapOf(a.id to 12, b.id to 45, c.id to 25), commands.capture()?.levels)
    }

    @Test fun manualEditsWinAndMissingRepliesCannotBlockForever() {
        // An offline row is not a playing volume control. An explicit choice
        // for that row must not implicitly resume any other speaker.
        for (operation in listOf(a.setVolume(22), a.select(false), b.select(true), "off", "targets 1 0")) {
            val pending = HubCommands()
            pending.prepare(group)
            pending.update(start)
            assertTrue(pending.add(operation))
            assertFalse(pending.restoring)
            assertEquals(operation, pending.removeFirstOrNull())
            assertTrue(pending.isEmpty())
        }
        val commands = HubCommands()
        commands.prepare(group)
        commands.update(start)
        assertTrue(commands.add(b.select(false)))
        assertFalse(commands.restoring)
        assertEquals(b.select(false), commands.removeFirstOrNull())
        assertTrue(commands.isEmpty())
        val plan = RestoreGroup(group)
        plan.sent(requireNotNull(plan.next(start, 0)), 1, 1)
        assertNull(plan.next(start, 3_000_000_001))
        assertTrue(plan.done)
    }
}
