package com.zosc.oscsync.discovery

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream

class MdnsCacheTest {
    private val cache = MdnsCache(setOf("_oscsync._tcp", "_airplay._tcp"))

    /** Builds answers the way real responders do, without name compression unless a test adds it. */
    private class Packet(private val response: Boolean = true) {
        private val body = ByteArrayOutputStream()
        private var count = 0

        fun name(vararg labels: String): ByteArray {
            val o = ByteArrayOutputStream()
            for (l in labels) l.toByteArray().let { o.write(it.size); o.write(it) }
            o.write(0)
            return o.toByteArray()
        }

        fun record(name: ByteArray, type: Int, data: ByteArray, ttl: Int = 120) = apply {
            count++
            body.write(name)
            body.write(byteArrayOf(0, type.toByte(), 0x80.toByte(), 1, 0, 0, (ttl shr 8).toByte(), ttl.toByte(), (data.size shr 8).toByte(), data.size.toByte()))
            body.write(data)
        }

        fun service(type: String, instance: String, host: String, port: Int, ips: List<String>, txt: List<String> = emptyList(), ttl: Int = 120) = apply {
            val t = type.split('.').toTypedArray()
            val full = name(instance, *t, "local")
            record(name(*t, "local"), 12, full, ttl)
            record(full, 33, byteArrayOf(0, 0, 0, 0, (port shr 8).toByte(), port.toByte()) + name(host, "local"), ttl)
            record(full, 16, txt.fold(ByteArray(0)) { a, x -> a + x.length.toByte() + x.toByteArray() }, ttl)
            for (ip in ips) record(name(host, "local"), 1, ip.split('.').map { it.toInt().toByte() }.toByteArray(), ttl)
        }

        fun bytes(): ByteArray = byteArrayOf(0, 0, if (response) 0x84.toByte() else 0, 0, 0, 0, 0, count.toByte(), 0, 0, 0, 0) + body.toByteArray()
    }

    @Test
    fun readsACompleteAnswer() {
        cache.accept(Packet().service("_oscsync._tcp", "Studio PC", "studio", 8791, listOf("192.0.2.5"), listOf("v=2", "OS=windows")).bytes(), 0)
        assertEquals(
            listOf(Service("_oscsync._tcp", "Studio PC", listOf("192.0.2.5"), 8791, mapOf("v" to "2", "os" to "windows"))),
            cache.services()
        )
    }

    @Test
    fun namesMayContainDotsAndAnyScript() {
        cache.accept(Packet().service("_airplay._tcp", "客厅 No.1", "pod", 7000, listOf("192.0.2.9")).bytes(), 0)
        assertEquals("客厅 No.1", cache.services().single().name)
    }

    @Test
    fun recordsMayComeInSeparatePackets() {
        val p = Packet()
        val full = p.name("PC", "_oscsync", "_tcp", "local")
        cache.accept(Packet().record(p.name("_oscsync", "_tcp", "local"), 12, full).bytes(), 0)
        assertTrue(cache.services().isEmpty())
        cache.accept(Packet().record(full, 33, byteArrayOf(0, 0, 0, 0, 0x22, 0x57) + p.name("Box", "local")).bytes(), 1)
        assertTrue(cache.services().isEmpty())
        cache.accept(Packet().record(p.name("box", "local"), 1, byteArrayOf(10, 0, 0, 7)).bytes(), 2)
        assertEquals(Service("_oscsync._tcp", "PC", listOf("10.0.0.7"), 8791), cache.services().single())
    }

    @Test
    fun followsCompressedNames() {
        // The service type is at offset 12, the instance name points back to it.
        val p = Packet()
        val type = p.name("_oscsync", "_tcp", "local")
        val instance = byteArrayOf(2) + "PC".toByteArray() + byteArrayOf(0xC0.toByte(), 12)
        cache.accept(p.record(type, 12, instance).bytes(), 0)
        val q = cache.query(false)
        assertTrue("asks for the details of PC", String(q, Charsets.ISO_8859_1).contains("\u0002PC\u0008_oscsync\u0004_tcp"))
    }

    @Test
    fun aNewAddressReplacesTheOldOne() {
        cache.accept(Packet().service("_oscsync._tcp", "PC", "pc", 8791, listOf("192.0.2.5")).bytes(), 0)
        cache.accept(Packet().service("_oscsync._tcp", "PC", "pc", 8791, listOf("192.0.2.77", "198.51.100.1")).bytes(), 10)
        assertEquals(listOf("192.0.2.77", "198.51.100.1"), cache.services().single().addresses)
    }

    @Test
    fun goodbyeRemovesAtOnce() {
        cache.accept(Packet().service("_oscsync._tcp", "PC", "pc", 8791, listOf("192.0.2.5")).bytes(), 0)
        val gone = cache.accept(Packet().service("_oscsync._tcp", "PC", "pc", 8791, listOf("192.0.2.5"), ttl = 0).bytes(), 10)
        assertEquals(setOf("_oscsync._tcp" to "PC"), gone)
        assertTrue(cache.services().isEmpty())
    }

    @Test
    fun silenceRemovesAfterAWhile() {
        cache.accept(Packet().service("_oscsync._tcp", "PC", "pc", 8791, listOf("192.0.2.5")).bytes(), 0)
        assertTrue(cache.expire(30_000).isEmpty())
        assertEquals(1, cache.services().size)
        assertEquals(setOf("_oscsync._tcp" to "PC"), cache.expire(30_001))
        assertTrue(cache.services().isEmpty())
    }

    @Test
    fun ignoresQuestionsAndOtherServices() {
        cache.accept(cache.query(false), 0)
        cache.accept(Packet().service("_printer._tcp", "P", "p", 631, listOf("192.0.2.1")).bytes(), 0)
        cache.accept(Packet(response = false).service("_oscsync._tcp", "PC", "pc", 8791, listOf("192.0.2.5")).bytes(), 0)
        assertTrue(cache.services().isEmpty())
    }

    @Test
    fun brokenPacketsDoNoHarm() {
        val good = Packet().service("_oscsync._tcp", "PC", "pc", 8791, listOf("192.0.2.5"), listOf("v=2")).bytes()
        for (n in good.indices) cache.accept(good.copyOf(n), 0)
        val random = java.util.Random(1)
        repeat(20_000) {
            val b = good.copyOf()
            repeat(1 + random.nextInt(8)) { b[random.nextInt(b.size)] = random.nextInt().toByte() }
            MdnsCache(setOf("_oscsync._tcp")).apply {
                accept(b, 0)
                services()
                query(true)
            }
        }
        // A name that points at itself.
        cache.accept(byteArrayOf(0, 0, 0x84.toByte(), 0, 0, 0, 0, 1, 0, 0, 0, 0, 0xC0.toByte(), 12, 0, 12, 0, 1, 0, 0, 0, 1, 0, 2, 0xC0.toByte(), 12), 0)
    }

    @Test
    fun picksTheAddressOnOurNetwork() {
        val mine = listOf(LocalNetworkTest.ip(192, 168, 1, 20) to 24, LocalNetworkTest.ip(100, 100, 1, 1) to 32)
        assertEquals("192.168.1.5", LocalNetwork.pick(listOf("172.17.0.1", "192.168.1.5", "10.0.0.5"), mine))
        assertEquals("172.17.0.1", LocalNetwork.pick(listOf("172.17.0.1", "10.0.0.5"), mine))
        assertEquals("fe80::1", LocalNetwork.pick(listOf("fe80::1"), mine))
    }

    private object LocalNetworkTest {
        fun ip(a: Int, b: Int, c: Int, d: Int) = (a shl 24) or (b shl 16) or (c shl 8) or d
    }
}
