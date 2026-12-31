package com.zosc.oscsync

import com.zosc.oscsync.Volumes.One
import com.zosc.oscsync.hub.HubState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VolumesTest {
    @Test fun tappingUsesTheFillScaleWhilePreservingLinksAndLimits() {
        assertNull(Volumes.position(1f, 0))
        assertNull(Volumes.position(Float.NaN, 320))
        assertEquals(0.0, Volumes.position(-1f, 320))
        assertEquals(50.0, Volumes.position(160f, 320))
        assertEquals(80.0, Volumes.position(256f, 320))
        assertEquals(100.0, Volumes.position(326f, 320))
        val solo = listOf(One("podvol", 18))
        val tap = requireNotNull(Volumes.position(256f, 320)).toInt()
        assertEquals(listOf("podvol" to 80), volumes.set("podvol", tap, solo, now))
        val linked = listOf(One("speaker", 22), One("podvol", 40), One("extra", 15))
        assertEquals(listOf("speaker" to 62, "podvol" to 80, "extra" to 55),
            volumes.set("podvol", tap, linked, now + 1_000))
        val safe = listOf(One("speaker", 5, Volumes.SAFE))
        assertEquals(listOf("speaker" to Volumes.SAFE), volumes.set("speaker", 100, safe, now + 2_000))
    }

    private val computer = Target(Target.Kind.HOST, "Host", "", 0)
    private val speaker = Target(Target.Kind.SPEAKER, "Speaker", "", 0)
    private val on = HubState(HubState.Phase.ON, podVolume = 50, speakerVolume = 20)
    private val volumes = Volumes()
    private var now = 10_000L

    /** What the host shows afterwards. */
    private fun HubState.after(changes: List<Pair<String, Int>>) = changes.fold(this) { s, (verb, v) -> if (verb == "speaker") s.copy(speakerVolume = v) else s.copy(podVolume = v) }

    /** A press on a volume key, [pause] milliseconds after the last one. */
    private fun press(direction: Int, hub: HubState?, volume: Int = 0, pause: Long = 1000): List<Pair<String, Int>> {
        now += pause
        val ui = Cast.Ui(target = if (hub == null) speaker else computer, phase = Cast.Phase.PLAYING, hub = hub, volume = volume.toFloat())
        return volumes.step(direction, Volumes.heard(ui), now)
    }

    private fun both(speaker: Int, pod: Int) = listOf(One("speaker", speaker, Volumes.SAFE), One("podvol", pod))
    private fun at(speaker: Double, pod: Double) = mapOf("speaker" to speaker, "podvol" to pod)

    @Test
    fun aSingleSpeaker() {
        assertEquals(listOf("podvol" to 34), press(1, null, 30))
        assertEquals(listOf("podvol" to 100), press(1, null, 98))
        assertEquals(listOf("podvol" to 0), press(-1, null, 3))
        assertEquals("nothing to do", emptyList<Any>(), press(-1, null, 0))
    }

    @Test
    fun keysChangeBothSpeakersByTheSame() = assertEquals(listOf("speaker" to 16, "podvol" to 46), press(-1, on))

    @Test
    fun aLinkNeverPullsInAnUncheckedOrMissingSpeaker() {
        val pod = on.copy(targets = HubState.Targets(false, true), linked = true)
        val pc = pod.copy(targets = HubState.Targets(true, false))
        val silent = pod.copy(targets = HubState.Targets(false, false))
        assertEquals(listOf("podvol" to 54), press(1, pod))
        assertEquals(listOf("speaker" to 21), press(1, pc))
        assertEquals(emptyList<Any>(), press(1, silent))
        assertEquals(emptyList<Any>(), press(1, pc.copy(speakerVolume = -1)))
        assertEquals(emptyList<Any>(), press(1, pod.copy(changingTargets = true)))
        val ui = Cast.Ui(target = computer)
        val remote = Remote.Ui(computer, state = pod.copy(phase = HubState.Phase.OFF))
        assertEquals(listOf(One("podvol", 50)), Volumes.heard(ui, remote))
    }

    @Test
    fun theKeysFollowTheLinkAndLeaveAMutedComputerAlone() {
        assertEquals(listOf("podvol" to 54), press(1, on.copy(linked = false)))
        assertEquals(listOf("podvol" to 54), press(1, on.copy(linked = true, mute = true)))
        assertEquals(listOf("speaker" to 24, "podvol" to 54), press(1, on.copy(linked = true)))
    }

    @Test
    fun noControlsBeforeAllow() {
        assertTrue(press(1, on.copy(phase = HubState.Phase.WAITING)).isEmpty())
    }

    @Test
    fun theCurrentConnectionChoosesTheGroup() {
        val ui = Cast.Ui(target = computer, linked = false)
        val old = Remote.Ui(computer, state = on)
        val linked = old.copy(state = on.copy(linked = true))
        val pod = listOf(One("podvol", 50))
        assertEquals("old host uses this phone's switch", pod, Volumes.heard(ui, old))
        assertEquals("new host has its own switch", both(20, 50), Volumes.heard(ui, linked))
        val playing = ui.copy(phase = Cast.Phase.PLAYING, hub = on.copy(linked = false))
        assertEquals("the remote can still show an older value", pod, Volumes.heard(playing, linked))
        assertTrue(Volumes.heard(ui, linked.copy(away = true)).isEmpty())
        assertTrue(Volumes.heard(ui, linked.copy(host = computer.copy(uid = "other"))).isEmpty())
        for (phase in listOf(Cast.Phase.LOST, Cast.Phase.CONNECTING, Cast.Phase.WAITING)) {
            val paused = playing.copy(phase = phase)
            assertTrue(Volumes.heard(paused, linked).isEmpty())
            assertTrue(Volumes.heard(paused).isEmpty())
        }
        assertTrue("direct speaker is also offline", Volumes.heard(playing.copy(target = speaker, phase = Cast.Phase.LOST)).isEmpty())
    }

    @Test
    fun aSilentHomePodIsLeftAlone() = assertEquals(listOf("speaker" to 21), press(1, on.copy(phase = HubState.Phase.OFF)))

    @Test
    fun aHostWithoutSpeakers() = assertEquals(listOf("podvol" to 54), press(1, on.copy(speakerVolume = -1)))

    @Test
    fun keysRestAtTheLimitBeforeTheyPassIt() {
        var s = on.copy(speakerVolume = 38)
        s = s.after(press(1, s))
        assertEquals("both stop where the first of them has to", 40 to 52, s.speakerVolume to s.podVolume)
        assertEquals("held down", emptyList<Any>(), press(1, s, pause = 50))
        assertEquals("pressed again right away", emptyList<Any>(), press(1, s, pause = 300))
        s = s.after(press(1, s, pause = 500))
        assertEquals("after a rest it goes on", 44 to 56, s.speakerVolume to s.podVolume)
        s = s.after(press(1, s, pause = 50))
        assertEquals("and further without another one", 48 to 60, s.speakerVolume to s.podVolume)
    }

    @Test
    fun theDifferenceStaysAllTheWayDownAndUp() {
        var s = on.copy(speakerVolume = 6, podVolume = 14)
        repeat(6) { s = s.after(press(-1, s)) }
        assertEquals("nothing is left to hear", 0 to 0, s.speakerVolume to s.podVolume)
        repeat(3) { s = s.after(press(1, s)) }
        assertEquals("the louder one comes first", 4 to 12, s.speakerVolume to s.podVolume)
        s = s.copy(speakerVolume = 30) // somebody else turned it up
        s = s.after(press(1, s))
        assertEquals(34 to 16, s.speakerVolume to s.podVolume)
    }

    @Test
    fun aFingerMovesAllThatAreLinked() {
        val pull = volumes.grab("podvol", both(20, 50))
        assertEquals("the computer's limit counts for both", 70.0, pull.stop, 0.0)
        assertEquals(at(30.5, 60.5), pull.move(60.5))
        assertEquals("the quieter one waits at the bottom", at(0.0, 10.0), pull.move(10.0))
        assertEquals("the next pull still knows how far below", at(20.0, 50.0), volumes.grab("podvol", both(0, 10)).move(50.0))
    }

    @Test
    fun theOneAtTheBottomStartsFromThereUnderItsOwnFinger() {
        volumes.grab("podvol", both(20, 50)).move(10.0)
        assertEquals(at(5.0, 15.0), volumes.grab("speaker", both(0, 10)).move(5.0))
    }

    @Test
    fun theSecondPullPassesTheLimit() {
        assertEquals(40.0, volumes.grab("speaker", both(20, 30)).stop, 0.0)
        assertEquals(100.0, volumes.grab("speaker", both(40, 30)).stop, 0.0)
        assertEquals("but not over the end of the other one", 50.0, volumes.grab("speaker", both(40, 90)).stop, 0.0)
        assertEquals("alone it can go on", 100.0, volumes.grab("speaker", listOf(One("speaker", 40, Volumes.SAFE))).stop, 0.0)
    }

    /** They would write over each other's sums. */
    @Test
    fun aKeyInTheMiddleOfAPull() {
        val pull = volumes.grab("podvol", listOf(One("podvol", 50)))
        assertEquals(listOf("speaker" to 21), press(1, on.copy(phase = HubState.Phase.OFF)))
        assertEquals(mapOf("podvol" to 60.0), pull.move(60.0))
    }

    @Test
    fun theSliderInTheVolumePanel() {
        assertEquals(listOf("speaker" to 30, "podvol" to 60), volumes.set("podvol", 60, both(20, 50), now))
        assertEquals("still the same pull", listOf("speaker" to 40, "podvol" to 70), volumes.set("podvol", 90, both(30, 60), now + 50))
        assertEquals(emptyList<Any>(), volumes.set("podvol", 90, both(40, 70), now + 100))
    }
}
