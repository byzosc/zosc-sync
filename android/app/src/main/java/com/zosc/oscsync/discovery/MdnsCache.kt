package com.zosc.oscsync.discovery

import java.io.ByteArrayOutputStream

/** A DNS-SD service instance with at least one address. [type] looks like `_airplay._tcp`. */
data class Service(
    val type: String,
    val name: String,
    val addresses: List<String>,
    val port: Int,
    /** Keys are lower case. */
    val txt: Map<String, String> = emptyMap()
)

/**
 * Turns multicast DNS packets into a list of services. No sockets and no Android classes in here.
 * Not thread safe.
 */
class MdnsCache(private val types: Set<String>, private val ttlMs: Long = 30_000) {

    private class Instance(val type: String, val name: String) {
        var target: String? = null
        var port = 0
        var txt: Map<String, String> = emptyMap()
        var seenAt = 0L
    }

    private val instances = LinkedHashMap<String, Instance>()
    private val addresses = HashMap<String, List<String>>()

    fun services(): List<Service> = instances.values.mapNotNull { i ->
        val ips = i.target?.let { addresses[it] }.orEmpty()
        if (i.port == 0 || ips.isEmpty()) null else Service(i.type, i.name, ips, i.port, i.txt)
    }

    /** Feeds one received packet. Returns the services (type to name) that said goodbye in it. */
    fun accept(packet: ByteArray, nowMs: Long): Set<Pair<String, String>> {
        val records = parse(packet)
        val gone = HashSet<Pair<String, String>>()
        val fresh = HashMap<String, LinkedHashSet<String>>()
        for (r in records) {
            when (r) {
                is Record.Ptr -> instance(r.target)?.let { if (r.ttl == 0L) gone.add(forget(it)) else it.seenAt = nowMs }
                is Record.Srv -> instance(r.name)?.let {
                    if (r.ttl == 0L) {
                        gone.add(forget(it))
                        return@let
                    }
                    it.target = r.target.lowercase()
                    it.port = r.port
                    it.seenAt = nowMs
                }
                is Record.Txt -> if (r.ttl != 0L) instance(r.name)?.txt = r.entries
                is Record.A -> if (r.ttl != 0L) fresh.getOrPut(r.name.lowercase()) { LinkedHashSet() }.add(r.address)
            }
        }
        // A responder puts all addresses of a host in one packet, so a new packet replaces the old set.
        for ((host, ips) in fresh) addresses[host] = ips.toList()
        return gone
    }

    /** Drops and returns what has not answered for a while: a computer that lost power never says goodbye. */
    fun expire(nowMs: Long): Set<Pair<String, String>> {
        val old = instances.values.filter { nowMs - it.seenAt > ttlMs }
        old.forEach(::forget)
        val used = instances.values.mapNotNull { it.target }.toSet()
        addresses.keys.retainAll(used)
        return old.map { it.type to it.name }.toSet()
    }

    private fun forget(i: Instance): Pair<String, String> {
        instances.values.remove(i)
        return i.type to i.name
    }

    private fun instance(fullName: String): Instance? {
        val type = types.firstOrNull { fullName.endsWith(".$it.local", ignoreCase = true) } ?: return null
        return instances.getOrPut(fullName.lowercase()) { Instance(type, fullName.dropLast(type.length + ".local".length + 1)) }
    }

    private sealed class Record {
        class Ptr(val target: String, val ttl: Long) : Record()
        class Srv(val name: String, val target: String, val port: Int, val ttl: Long) : Record()
        class Txt(val name: String, val entries: Map<String, String>, val ttl: Long) : Record()
        class A(val name: String, val address: String, val ttl: Long) : Record()
    }

    private fun parse(d: ByteArray): List<Record> {
        val out = ArrayList<Record>()
        if (d.size < 12 || d[2].toInt() and 0x80 == 0) return out // only answers
        var off = 12
        repeat(u16(d, 4)) {
            off = readName(d, off).second + 4
            if (off > d.size) return out
        }
        repeat(u16(d, 6) + u16(d, 8) + u16(d, 10)) {
            val (name, afterName) = readName(d, off)
            if (afterName + 10 > d.size) return out
            val type = u16(d, afterName)
            val ttl = (u16(d, afterName + 4).toLong() shl 16) or u16(d, afterName + 6).toLong()
            val start = afterName + 10
            val end = start + u16(d, afterName + 8)
            if (end > d.size) return out
            when (type) {
                1 -> if (end - start == 4) out.add(Record.A(name, (start until end).joinToString(".") { (d[it].toInt() and 0xFF).toString() }, ttl))
                12 -> out.add(Record.Ptr(readName(d, start).first, ttl))
                16 -> out.add(Record.Txt(name, readTxt(d, start, end), ttl))
                33 -> if (end - start >= 7) out.add(Record.Srv(name, readName(d, start + 6).first, u16(d, start + 4), ttl))
            }
            off = end
        }
        return out
    }

    private fun readTxt(d: ByteArray, start: Int, end: Int): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        var p = start
        while (p < end) {
            val n = d[p++].toInt() and 0xFF
            if (p + n > end) break
            val item = String(d, p, n, Charsets.UTF_8)
            val eq = item.indexOf('=')
            if (eq > 0) out[item.substring(0, eq).lowercase()] = item.substring(eq + 1)
            p += n
        }
        return out
    }

    /** Returns the name and the offset after it. Follows compression pointers. */
    private fun readName(d: ByteArray, start: Int): Pair<String, Int> {
        val labels = ArrayList<String>()
        var off = start
        var end = -1
        var jumps = 0
        while (off < d.size) {
            val n = d[off].toInt() and 0xFF
            if (n == 0) {
                if (end < 0) end = off + 1
                break
            }
            if (n and 0xC0 == 0xC0) {
                if (off + 1 >= d.size || ++jumps > 16) break
                if (end < 0) end = off + 2
                off = ((n and 0x3F) shl 8) or (d[off + 1].toInt() and 0xFF)
                continue
            }
            if (off + 1 + n > d.size) break
            labels.add(String(d, off + 1, n, Charsets.UTF_8))
            off += 1 + n
        }
        return labels.joinToString(".") to (if (end < 0) d.size else end)
    }

    private fun u16(d: ByteArray, off: Int) = ((d[off].toInt() and 0xFF) shl 8) or (d[off + 1].toInt() and 0xFF)

    /**
     * The next packet to send: who offers our types, plus whatever is still missing for the ones already heard of.
     * [unicastReply] asks responders to answer this socket directly.
     */
    fun query(unicastReply: Boolean): ByteArray {
        val questions = ArrayList<Pair<List<String>, Int>>()
        for (t in types) questions.add("$t.local".split('.') to 12)
        for (i in instances.values.take(20)) {
            val target = i.target
            if (target == null) {
                val full = listOf(i.name) + "${i.type}.local".split('.')
                questions.add(full to 33)
                questions.add(full to 16)
            } else if (addresses[target] == null) {
                questions.add(target.split('.') to 1)
            }
        }
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0, 0, 0, 0, 0, questions.size.toByte(), 0, 0, 0, 0, 0, 0))
        for ((labels, type) in questions) {
            for (label in labels) {
                val b = label.toByteArray(Charsets.UTF_8)
                out.write(b.size)
                out.write(b)
            }
            out.write(byteArrayOf(0, 0, type.toByte(), if (unicastReply) 0x80.toByte() else 0, 1))
        }
        return out.toByteArray()
    }
}
