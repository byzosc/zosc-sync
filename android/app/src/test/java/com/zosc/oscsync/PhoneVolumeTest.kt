package com.zosc.oscsync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.Parameterized

/** Everything twice: Android tells about a new volume first and about the end of a mute afterwards, but nobody promises that. */
@RunWith(Parameterized::class)
class PhoneVolumeTest(private val muteFirst: Boolean) {
    /** Behaves like Android's AudioService (looked up in versions 12 to 17): a volume per output, one mute for all of them. */
    private class FakePhone(private val muteFirst: Boolean, override val max: Int = 15) : PhoneVolume.Phone {
        val volumes = hashMapOf("speaker" to 9, "headphones" to 6, "earpiece" to 7)
        override var muted = false
        override var inCall = false

        /** Where music goes. */
        var route = "speaker"

        /** Android 12 cannot tell that during a call. */
        var old = false
        override val output get() = route.takeUnless { old && inCall }

        /** Android 17 ignores apps in the background without a word. */
        var deaf = false
        var loudest = 0
        var listener: PhoneVolume? = null

        override val volume get() = if (muted) 0 else volumes[route]!!

        /** Broadcasts that are on their way. They arrive when whatever caused them is over. */
        private val news = ArrayDeque<PhoneVolume.() -> Unit>()

        fun settle() {
            while (true) (news.removeFirstOrNull() ?: return)(listener!!)
        }

        private fun change(index: Int, mute: Boolean) {
            val was = volumes.put(route, index)!!
            val both = ArrayList<PhoneVolume.() -> Unit>()
            if (index != was) both.add { changed(index, was) }
            if (mute != muted) both.add { check() }
            muted = mute
            news.addAll(if (muteFirst) both.reversed() else both)
        }

        override fun set(volume: Int) {
            if (!deaf) change(volume, volume == 0)
        }

        override fun mute(on: Boolean) {
            if (!deaf) change(volumes[route]!!, on)
        }

        /** Someone sets it, with a slider for example. */
        fun slide(to: Int) {
            change(to, to == 0)
            settle()
        }

        fun press(up: Boolean, step: Int = 1) {
            change((volumes[route]!! + if (up) step else -step).coerceIn(0, max), muted && !up)
            loudest = maxOf(loudest, volume)
            settle()
        }

        /** Android ends a mute when headphones are connected, without a change of the volume. */
        fun plugIn() {
            route = "headphones"
            change(volumes[route]!!, false)
            settle()
            listener!!.check()
            settle()
        }

        fun unplug() {
            route = "speaker"
            listener!!.check()
            settle()
        }

        fun call(on: Boolean) {
            inCall = on
            route = if (on) "earpiece" else "speaker"
            listener!!.check()
            settle()
        }
    }

    private var phone = FakePhone(muteFirst)
    private var memory: String? = null
    private val keys = ArrayList<Int>()
    private var volume = start()

    /** What happens when the app starts, also after it was killed. */
    private fun start() = PhoneVolume(phone, memory) { memory = it }.also {
        it.onKey = { k -> keys.add(k) }
        phone.listener = it
        it.giveBack()
        phone.settle()
    }

    private fun hold() {
        volume.hold()
        phone.settle()
    }

    private fun release() {
        volume.release()
        phone.settle()
    }

    /** The person mutes the phone before anything of this begins. */
    private fun muteByHand() {
        phone.mute(true)
        phone.settle()
    }

    @Test
    fun thePhoneIsSilentWhileItPlaysElsewhere() {
        hold()
        assertEquals(0, phone.volume)
        release()
        assertEquals(9, phone.volume)
        assertFalse(volume.owes)
        assertTrue("none of that was a key", keys.isEmpty())
    }

    @Test
    fun keysOfTheAppInFrontReachTheSpeakers() {
        hold()
        repeat(3) { phone.press(up = true) }
        repeat(2) { phone.press(up = false) }
        assertEquals(listOf(1, 1, 1, -1, -1), keys)
        assertEquals(0, phone.volume)
        assertTrue("and are hardly heard from the phone", phone.loudest <= 2)
        release()
        assertEquals("the phone is as loud as before", 9, phone.volume)
    }

    /** Some phones count to 150, and a key moves by ten. */
    @Test
    fun keysOnAPhoneWithAFineScale() {
        phone = FakePhone(muteFirst, 150).also { it.volumes["speaker"] = 90 }
        volume = start()
        hold()
        repeat(2) { phone.press(up = true, step = 10) }
        repeat(3) { phone.press(up = false, step = 10) }
        assertEquals(listOf(1, 1, -1, -1, -1), keys)
        assertEquals(0, phone.volume)
        for (v in 2..60) phone.slide(v)
        assertTrue("${keys.size - 5} presses", keys.size - 5 <= 2)
        release()
        assertEquals(90, phone.volume)
    }

    @Test
    fun connectingAgainDoesNotForgetTheVolume() {
        hold()
        hold()
        release()
        assertEquals(9, phone.volume)
    }

    @Test
    fun headphonesThatComeAndGo() {
        hold()
        phone.plugIn()
        assertEquals("quiet as well", 0, phone.volume)
        release()
        assertEquals(6, phone.volume)
        phone.unplug()
        assertEquals(9, phone.volume)
        assertFalse(volume.owes)
        assertTrue("none of that was a key", keys.isEmpty())
    }

    @Test
    fun headphonesThatOnlyPassThroughAreNotTouched() {
        hold()
        phone.plugIn()
        assertEquals(6, phone.volumes["headphones"])
        phone.unplug()
        assertEquals(0, phone.volume)
        release()
        assertEquals(9, phone.volume)
        assertFalse(volume.owes)
    }

    @Test
    fun keysWithHeadphonesThatCameLater() {
        hold()
        phone.plugIn()
        phone.press(up = false)
        phone.press(up = true)
        assertEquals(listOf(-1, 1), keys)
        assertEquals(0, phone.volume)
        release()
        assertEquals(6, phone.volume)
        phone.unplug()
        assertEquals(9, phone.volume)
    }

    @Test
    fun nothingIsForgottenWhileAndroidDoesNotListen() {
        hold()
        phone.plugIn()
        release()
        phone.deaf = true
        phone.unplug()
        assertTrue(volume.owes)
        phone.deaf = false
        volume.giveBack()
        assertEquals(9, phone.volume)
    }

    @Test
    fun anAppThatWasKilledPutsItRightLater() {
        hold()
        volume = start()
        assertEquals(9, phone.volume)
        assertFalse(volume.owes)
    }

    /** During a call, music goes to the earpiece. Its volume is not the one that was lowered. */
    @Test
    fun stoppingDuringACall() {
        for (old in listOf(false, true)) {
            phone.old = old
            hold()
            phone.call(true)
            release()
            assertTrue("it has to wait for the end of the call", volume.waitsForCall)
            assertEquals("the earpiece is not touched", 7, phone.volumes["earpiece"])
            phone.call(false)
            assertEquals(9, phone.volume)
            assertFalse(volume.owes || volume.waitsForCall)
        }
    }

    @Test
    fun startingDuringACall() {
        for (old in listOf(false, true)) {
            phone.old = old
            phone.call(true)
            hold()
            assertEquals(0, phone.volume)
            assertEquals(7, phone.volumes["earpiece"])
            phone.call(false)
            assertEquals("still quiet", 0, phone.volume)
            keys.clear()
            phone.press(up = true)
            assertEquals(listOf(1), keys)
            release()
            assertEquals(9, phone.volume)
            assertFalse(volume.owes)
        }
    }

    @Test
    fun aCallInTheMiddle() {
        hold()
        phone.call(true)
        phone.call(false)
        assertEquals(0, phone.volume)
        release()
        assertEquals(9, phone.volume)
    }

    @Test
    fun aVolumeThatSomeoneSetInTheMeantimeStays() {
        hold()
        phone.plugIn()
        release()
        phone.deaf = true
        phone.unplug()
        phone.deaf = false
        phone.slide(4)
        volume.giveBack()
        assertEquals(4, phone.volume)
        assertFalse(volume.owes)
    }

    @Test
    fun aPhoneThatWasMutedStaysMuted() {
        muteByHand()
        hold()
        release()
        assertTrue(phone.muted)
        assertEquals("and is as loud as before once that ends", 9, phone.volumes["speaker"])
        assertFalse(volume.owes)
    }

    @Test
    fun keysOnAPhoneThatWasMuted() {
        muteByHand()
        hold()
        phone.press(up = true) // which ends a mute
        phone.press(up = false)
        assertEquals(listOf(1, -1), keys)
        assertEquals(0, phone.volume)
        release()
        assertTrue("nobody asked the phone itself to make a sound", phone.muted)
        assertEquals(9, phone.volumes["speaker"])
    }

    /** A slider that was pulled down to zero mutes the phone as well. */
    @Test
    fun aPhoneThatWasSilentStaysSilent() {
        phone.slide(0)
        hold()
        phone.press(up = false)
        assertEquals("down still works for the speakers", listOf(-1), keys)
        release()
        assertEquals(0, phone.volume)
        assertEquals(0, phone.volumes["speaker"])
        assertFalse(volume.owes)
    }

    @Test
    fun aMutedPhoneWhoseAppIsKilledStaysMuted() {
        muteByHand()
        hold()
        volume = start()
        assertTrue(phone.muted)
        assertEquals(9, phone.volumes["speaker"])
        assertFalse(volume.owes)
    }

    /** Video apps change the phone's volume when someone swipes over the picture. That must not blast the speakers. */
    @Test
    fun anAppThatSetsTheVolumeDoesNotMoveTheSpeakers() {
        hold()
        for (v in 5..15) phone.slide(v)
        assertTrue(keys.isEmpty())
        assertEquals(0, phone.volume)
        release()
        assertEquals(9, phone.volume)
    }

    @Test
    fun nothingIsHeardWhenItIsNotHolding() {
        phone.press(up = true)
        assertTrue(keys.isEmpty())
        assertEquals(10, phone.volume)
    }

    companion object {
        @JvmStatic
        @Parameterized.Parameters(name = "muteFirst={0}")
        fun orders() = listOf(false, true)
    }
}
