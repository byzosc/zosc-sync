package com.zosc.oscsync

import com.zosc.oscsync.discovery.Service
import org.junit.Assert.assertEquals
import org.junit.Test

class TargetTest {
    private fun from(vararg s: Service) = Target.from(s.toList()) { it.first() }

    @Test
    fun hostsComeFirstThenHomePods() {
        val list = from(
            Service("_airplay._tcp", "A TV", listOf("192.0.2.1"), 7000, mapOf("model" to "AppleTV11,1")),
            Service("_airplay._tcp", "Pod", listOf("192.0.2.2"), 7000, mapOf("model" to "AudioAccessory5,1")),
            Service("_oscsync._tcp", "PC", listOf("192.0.2.3"), 8791)
        )
        assertEquals(listOf("PC", "Pod", "A TV"), list.map { it.name })
        assertEquals(Target.Kind.HOST, list[0].kind)
    }

    @Test
    fun aSpeakerWithTwoServicesIsListedOnce() {
        val list = from(
            Service("_raop._tcp", "AABBCCDDEEFF@Pod", listOf("192.0.2.2"), 7000, mapOf("am" to "AudioAccessory5,1")),
            Service("_airplay._tcp", "Pod", listOf("192.0.2.2"), 7000, mapOf("model" to "AudioAccessory5,1"))
        )
        assertEquals(listOf("Pod"), list.map { it.name })
        assertEquals("AudioAccessory5,1", list[0].model)
    }

    @Test
    fun bothServicesOfASpeakerHaveTheSameIdentity() {
        val old = from(Service("_raop._tcp", "AABBCCDDEEFF@Pod", listOf("192.0.2.2"), 5000)).single()
        val new = from(Service("_airplay._tcp", "Pod", listOf("192.0.2.2"), 7000, mapOf("deviceid" to "aa:bb:cc:dd:ee:ff"))).single()
        assertEquals(old.id, new.id)
    }

    @Test
    fun twoSpeakersWithTheSameNameAreDifferent() {
        val list = from(
            Service("_raop._tcp", "AABBCCDDEE01@Kitchen", listOf("192.0.2.4"), 5000),
            Service("_airplay._tcp", "Kitchen", listOf("192.0.2.5"), 7000, mapOf("model" to "AudioAccessory5,1", "deviceid" to "AA:BB:CC:DD:EE:02"))
        )
        assertEquals(2, list.map { it.id }.toSet().size)
    }

    @Test
    fun survivesBeingSaved() {
        for (t in listOf(
            Target(Target.Kind.HOST, "客厅 \"PC\"", "192.0.2.3", 8791),
            Target(Target.Kind.SPEAKER, "Pod", "192.0.2.2", 7000, "AudioAccessory5,1", "AABBCCDDEEFF")
        )) assertEquals(t, Target.fromJson(t.toJson()))
        assertEquals(null, Target.fromJson("{}"))
        assertEquals(null, Target.fromJson("""{"kind":"TOASTER","name":"x","host":"y","port":1}"""))
    }

    @Test
    fun anOldSpeakerKeepsItsName() = assertEquals("Kitchen", from(Service("_raop._tcp", "AABBCCDDEEFF@Kitchen", listOf("192.0.2.4"), 5000)).single().name)

    @Test
    fun theIdSurvivesANewAddress() {
        val a = from(Service("_oscsync._tcp", "PC", listOf("192.0.2.3"), 8791)).single()
        val b = from(Service("_oscsync._tcp", "PC", listOf("192.0.2.99"), 8791)).single()
        assertEquals(a.id, b.id)
    }
}
