package com.zosc.oscsync.hub

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class HubStateTest {
    @Test
    fun layoutIsOnlyAPreviewOfStillRegisteredSpeakers() {
        val token = "1234abcd".repeat(4)
        val state = """{"phase":"on","host":{"id":"host-a"},"layoutEpoch":"$token","canRoute":true,
            "receivers":[{"id":"ab001234","on":true,"name":"A","volume":37},
            {"id":"ab001235","on":false,"name":"A","volume":50}]}""".replace("\n", "")
        val before = HubState.parse(state)!!
        val stop = state.replace("\"on\",", "\"off\",").replace("\"on\":true", "\"on\":false")
        val idle = HubState.parse(stop)!!
        assertFalse(idle.canRoute)
        assertEquals(mapOf("ab001234" to 37), idle.previewLevels(before))
        for (s in listOf(stop.replace("host-a","host-b"), stop.replace(token, "a".repeat(32)),
            stop.replace("ab001234","ff001234"), stop.replace(token, token.uppercase()),
            stop.replace("layoutEpoch","old"), stop.replace("\"off\"", "\"waiting\""),
            stop.replace("{\"phase", "{\"listener\":\"aa000123\",\"phase"),
            stop.replace("{\"phase", "{\"bye\":true,\"phase"))) {
            assertTrue(HubState.parse(s)!!.previewLevels(before).isEmpty())
        }
        assertTrue(idle.previewLevels(before.copy(canRoute = false)).isEmpty())
    }

    @Test
    fun targetsAreStrictAndIndependentOfAvailabilitySyncAndMute() {
        for (phase in listOf("off", "connecting", "on")) for (speaker in listOf(false, true)) for (pod in listOf(false, true)) {
            val state = HubState.parse("""{"phase":"$phase","targets":{"speaker":$speaker,"pod":$pod},"mute":true,"err":0.1}""")!!
            assertEquals(HubState.Targets(speaker, pod), state.targets)
            assertEquals("targets ${if (speaker) 1 else 0} ${if (pod) 1 else 0}", state.targets!!.command())
            assertTrue(state.canSelectTargets)
            assertEquals(speaker && pod, state.pair)
            assertEquals(speaker && pod && phase == "on", state.inStep)
            if (!state.pair) assertNull(state.errorMs)
        }
    }

    @Test
    fun noInferredSelectionForOldOrBrokenHosts() {
        for (value in listOf("null", "false", "[]", "{}", """{"speaker":false}""", """{"pod":true}""",
            """{"speaker":"false","pod":true}""", """{"speaker":true,"pod":1}""", """{"speaker":null,"pod":true}""")) {
            val state = HubState.parse("""{"phase":"on","targets":$value,"linked":true,"speakerVolume":0}""")!!
            assertNull(state.targets)
            assertFalse(state.canSelectTargets)
            assertTrue(state.inStep)
        }
        val listener = HubState.parse("""{"phase":"on","targets":{"speaker":false,"pod":true},"listener":"aa000001"}""")!!
        assertFalse(listener.canSelectTargets)
    }

    @Test
    fun readsEverythingANewHostSends() {
        val s = HubState.parse(
            """{"phase":"on","message":"","podVolume":30,"speakerVolume":20,"rear":true,"offset":-12.5,"latency":66150,"source":"Phone","mute":true,
               "media":{"app":"Music","title":"A \"song\"","artist":null,"playing":true},"outputs":[{"id":"1","name":"USB","on":true},{"id":"2","name":"HDMI","on":false}],
               "pods":[{"id":"x","name":"Pod","on":true}],"acks":3,"error":"no such speaker","lang":"en","linked":false}"""
        )!!
        assertEquals(HubState.Media("Music", "A \"song\"", "", true), s.media)
        assertEquals(listOf(HubState.Choice("1", "USB", true), HubState.Choice("2", "HDMI", false)), s.outputs)
        assertEquals("Pod", s.pods.single().name)
        assertEquals(true, s.mute)
        assertEquals("no such speaker", s.error)
        assertEquals("en", s.lang)
        assertEquals(false, s.linked)
        assertTrue(s.hasPlayer)
    }

    @Test
    fun anOldHostOffersLess() {
        val s = HubState.parse("""{"phase":"off","message":"","podVolume":30,"speakerVolume":-1,"rear":false,"offset":250,"latency":22050,"source":""}""")!!
        assertNull(s.mute)
        assertNull("it leaves that to us", s.linked)
        assertFalse(s.hasPlayer)
        assertTrue(s.outputs.isEmpty() && s.pods.isEmpty())
        assertEquals("it does not say which language it speaks", "", s.lang)
        assertTrue("nor whether it has played", s.played)
        assertNull(s.receivers)
        assertFalse(s.canRoute)
    }

    @Test
    fun receiverSupportAndAuthorizationAreSeparate() {
        val empty = HubState.parse("""{"phase":"on","receivers":[]}""")!!
        assertTrue(empty.receivers!!.isEmpty())
        assertFalse(empty.canRoute)
        for (line in listOf(
            """{"phase":"on","canRoute":true}""",
            """{"phase":"on","receivers":null,"canRoute":true}""",
            """{"phase":"waiting","receivers":[],"canRoute":true}""",
            """{"phase":"off","receivers":[],"canRoute":true}""",
            """{"phase":"on","receivers":[],"canRoute":"true"}""",
            """{"phase":"on","receivers":[],"listener":"ab000001","canRoute":true}"""
        )) assertFalse(HubState.parse(line)!!.canRoute)
        assertTrue(HubState.parse("""{"phase":"connecting","receivers":[],"canRoute":true}""")!!.canRoute)
    }

    @Test
    fun onlyValidUniqueRegistrationsSurvive() {
        fun item(id: String, volume: String = "30") = """{"id":"$id","name":"Test","on":false,"volume":$volume}"""
        val items = listOf(
            item("abcd1234", "0"), item("a".repeat(32), "100"),
            item("ABCDEF99"), item("1234567"), item("a".repeat(33)), item("aaaa0000 1"), item("12345678", "101"),
            item("aaaa1111", "-1"), item("aaaa1112", "1.5"), item("aaaa1113", "null"), item("abcd0000"), item("abcd0000"),
            """{"id":"abcd2222","on":"false","volume":10}""", """{"id":12345678,"on":true,"volume":10}"""
        )
        val state = HubState.parse("""{"phase":"on","receivers":[${items.joinToString()}],"canRoute":true}""")!!
        assertEquals(listOf("abcd1234", "a".repeat(32)), state.receivers!!.map { it.id })
        assertEquals(listOf(0, 100), state.receivers.map { it.volume })
    }

    @Test
    fun listenerPacketsCannotOverwriteSourceState() {
        for (line in listOf("""{"clock":5,"t2":6,"t3":7}""", """{"stream":1,"frame":0,"at":10,"pcm":""}""", """{"flush":true}""")) {
            assertNull(HubState.parse(line))
        }
    }

    @Test
    fun aPrivateLookingLabelIsNotShownAsAComputerName() {
        val label = "a".repeat(32)
        val state = HubState.parse("""{"phase":"on","receivers":[{"id":"abc00001","name":"$label","on":false,"volume":30}]}""")!!
        assertEquals("", state.receivers!!.single().name)
    }

    @Test
    fun aHostThatCannotTellWhatPlaysStillHasAPlayer() {
        val s = HubState.parse("""{"phase":"on","media":null}""")!!
        assertTrue(s.hasPlayer)
        assertNull(s.media)
    }

    @Test
    fun goodbyesHaveAReason() {
        fun reason(json: String) = HubState.parse("""{"phase":"off","bye":true,"message":"x"$json}""")!!.reason
        assertEquals(HubState.Reason.REPLACED, reason(""","reason":"replaced""""))
        assertEquals(HubState.Reason.NOT_ALLOWED, reason(""","reason":"not_allowed""""))
        for ((code, why) in listOf(
            "refused" to HubState.Reason.NOT_ALLOWED, "expired" to HubState.Reason.NOBODY_CLICKED,
            "many" to HubState.Reason.ASKED_TOO_OFTEN, "closed" to HubState.Reason.NO_NEW_DEVICES
        )) assertEquals(why, reason(""","reason":"not_allowed","errorCode":"$code""" + '"'))
        assertEquals("old hosts do not say", HubState.Reason.TURNED_OFF, reason(""))
        assertEquals("newer hosts may have more", HubState.Reason.TURNED_OFF, reason(""","reason":"moon_phase""""))
    }

    @Test
    fun waitingShowsTheSameNumberAsTheHost() {
        val s = HubState.parse("""{"phase":"waiting","message":"click Allow","code":"0417"}""")!!
        assertEquals("0417", s.code)
    }

    @Test
    fun nobodyIsAskedYet() {
        fun why(reason: String) = HubState.parse("""{"phase":"waiting","message":"wait","reason":"$reason"}""")!!.also { assertEquals("", it.code) }.holdUp
        assertEquals(HubState.HoldUp.QUEUE, why("queue"))
        assertEquals(HubState.HoldUp.LOCKED, why("locked"))
        assertEquals(HubState.HoldUp.FULL_SCREEN, why("full_screen"))
        assertEquals("newer hosts may have more", HubState.HoldUp.QUEUE, why("moon_phase"))
    }

    @Test
    fun whatIsWrongAndWhoseSoundEnded() {
        val s = HubState.parse("""{"phase":"off","trouble":"homepod_lost","played":true,"ended":"Phone"}""")!!
        assertEquals("homepod_lost", s.trouble)
        assertEquals("Phone", s.ended)
        assertFalse(HubState.parse("""{"phase":"connecting","trouble":"homepod_lost","played":false}""")!!.played)
    }

    @Test
    fun nothingMeasuredIsNotZero() {
        assertNull(HubState.parse("""{"phase":"on","err":null,"acks":0}""")!!.errorMs)
        assertFalse(HubState.parse("""{"phase":"on","err":null,"acks":0}""")!!.inStep)
        assertTrue(HubState.parse("""{"phase":"on","err":-0.4,"acks":0}""")!!.inStep)
        assertFalse(HubState.parse("""{"phase":"connecting","err":0.1,"acks":0}""")!!.inStep)
    }

    @Test
    fun nonsenseIsNotAState() {
        for (line in listOf("", "x", "[]", "{", "null")) assertNull(line, HubState.parse(line))
    }
}
