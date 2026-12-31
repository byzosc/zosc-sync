package com.zosc.oscsync.hub

import com.zosc.oscsync.hub.HubState.Receiver
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HubCommandsTest {
    private val a = Receiver("ab000001", "Room", false, 30)
    private val b = a.copy(id = "ab000001aa")
    private val ready = HubState(HubState.Phase.ON, receivers = listOf(a, b), canRoute = true)
    private val queue = HubCommands()

    @Test
    fun aSelectionWaitsForItsOwnAcknowledgementAndNeverOverwritesRegistrations() {
        val both = ready.copy(targets = HubState.Targets(true, true), acks = 0)
        queue.update(both)
        queue.add(a.select(true))
        assertTrue(queue.add("targets 0 1"))
        assertFalse(queue.add("targets 0 0"))
        assertFalse(queue.add("on"))
        assertFalse(queue.add("calibrate"))
        assertTrue(queue.add(b.select(true)))
        assertEquals(listOf(a.select(true), "targets 0 1", b.select(true)), generateSequence(queue::removeFirstOrNull).toList())
        queue.update(both.copy(acks = 1, errorCode = "not_found"))
        assertTrue(queue.changingTargets)
        queue.update(both.copy(acks = 2, targets = HubState.Targets(false, true)))
        assertFalse(queue.changingTargets)
        assertFalse(queue.add("calibrate"))
        assertFalse(queue.add("speaker 10"))
        assertTrue(queue.add("podvol 20"))
    }

    @Test
    fun unavailableMalformedDuplicateOrRevokedTargetsStayOffTheWire() {
        val both = ready.copy(targets = HubState.Targets(true, true))
        for (state in listOf(ready, both.copy(phase = HubState.Phase.WAITING), both.copy(calibration = "running"), both.copy(listener = true))) {
            queue.update(state)
            assertFalse(queue.add("targets 0 1"))
        }
        queue.update(both)
        for (cmd in listOf("targets", "targets 0", "targets 1 1", "targets 0 2", "targets 0 true", "targets 0  1", "targets 0 1\noff"))
            assertFalse(cmd, queue.add(cmd))
        assertTrue(queue.add("targets 0 1"))
        queue.update(ready)
        assertTrue(queue.isEmpty())
        assertFalse(queue.changingTargets)
    }

    @Test
    fun coalescesByVerbAndWholeRegistrationId() {
        queue.update(ready)
        queue.add(a.select(true))
        queue.add(b.select(true))
        repeat(75) {
            queue.add(a.setVolume(it))
            queue.add(b.setVolume(100 - it))
        }
        queue.add(a.select(false))
        assertEquals(listOf("receiver ab000001aa 1", "rvol ab000001 74", "rvol ab000001aa 26", "receiver ab000001 0"),
            generateSequence(queue::removeFirstOrNull).toList())
    }

    @Test
    fun staleQueuedChangesAreDroppedBeforeTheWriterGetsThem() {
        queue.update(ready)
        queue.add(a.select(true))
        queue.add(b.setVolume(60))
        queue.add("next")
        val replacement = a.copy(id = "ab000002")
        queue.update(ready.copy(receivers = listOf(replacement, b)))
        assertFalse(queue.add(a.select(true)))
        assertEquals(b.setVolume(60), queue.removeFirstOrNull())
        assertTrue(queue.add(replacement.select(true)))
        queue.update(ready.copy(canRoute = false))
        assertEquals("next", queue.removeFirstOrNull())
        assertTrue(queue.isEmpty())
    }

    @Test
    fun rejectsMalformedOrUnauthorizedChanges() {
        assertFalse(queue.add(a.select(true)))
        queue.update(ready)
        for (cmd in listOf("receiver ab000001 2", "rvol ab000001 -1", "rvol ab000001 101", "rvol ab000001 1.2",
            "receiver ab000001 0 extra", "receiver AB000001 1", "receiver ab000001 1\noff", "rvol ab000002 5")) {
            assertFalse(cmd, queue.add(cmd))
        }
        assertTrue(queue.isEmpty())
        queue.update(ready.copy(receivers = null))
        assertFalse(queue.add(b.setVolume(0)))
    }
}
