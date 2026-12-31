package com.zosc.oscsync.airplay

import com.zosc.oscsync.airplay.AirplayCrypto.chacha20Poly1305Decrypt
import com.zosc.oscsync.airplay.AirplayCrypto.chacha20Poly1305Encrypt
import com.zosc.oscsync.airplay.AirplayCrypto.counterNonce8
import com.zosc.oscsync.airplay.AirplayCrypto.hkdfSha512
import com.zosc.oscsync.airplay.AirplayCrypto.sha512
import java.io.Closeable
import java.io.EOFException
import java.io.InputStream
import java.math.BigInteger
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

/**
 * The receiving end of an AirPlay 2 realtime stream, on the loopback interface: pairing, the encrypted control
 * channel, the event channel and the audio packets. The same as windows/test/fake_homepod.py, plus ways to misbehave.
 */
class FakeSpeaker : Closeable {
    class Packet(val sequence: Int, val timestamp: Long, val first: Boolean, val pcm: ShortArray, val raw: ByteArray, val arrived: Double)

    /** "The sample with this [timestamp] is due at this moment." In seconds. */
    class Sync(val first: Boolean, val timestamp: Long, val due: Double)

    private val loopback = InetAddress.getLoopbackAddress()
    private val server = ServerSocket(0, 5, loopback)
    private val events = ServerSocket(0, 5, loopback)
    private val audio = DatagramSocket(0, loopback)
    private val control = DatagramSocket(0, loopback)
    private val timing = DatagramSocket(0, loopback)

    val port: Int get() = server.localPort

    /** Stops answering and reading, like a speaker whose plug was pulled. The connection stays open. */
    @Volatile
    var dead = false

    /** Never answers feedback requests. */
    @Volatile
    var ignoresFeedback = false

    /** Answers pairing with this HTTP status. */
    @Volatile
    var refuseWith = 0

    /** Waits before it answers the first request. */
    @Volatile
    var slowMs = 0L

    val connections = AtomicInteger()
    val requests = CopyOnWriteArrayList<String>()
    val volumes = CopyOnWriteArrayList<String>()
    val packets = CopyOnWriteArrayList<Packet>()
    val syncs = CopyOnWriteArrayList<Sync>()
    val resent = CopyOnWriteArrayList<ByteArray>()

    /** How far the sender's clock is from this computer's, in seconds. */
    val clockErrors = CopyOnWriteArrayList<Double>()
    private val open = CopyOnWriteArrayList<Socket>()

    @Volatile
    private var audioKey = ByteArray(0)

    @Volatile
    private var senderControlPort = 0

    init {
        background("accept") {
            while (true) {
                val s = server.accept()
                connections.incrementAndGet()
                open.add(s)
                background("rtsp") { serve(s) }
            }
        }
        background("audio") {
            val p = DatagramPacket(ByteArray(4096), 4096)
            while (true) {
                audio.receive(p)
                if (!dead) packets.add(decode(p.data.copyOf(p.length)))
            }
        }
        background("control") {
            val p = DatagramPacket(ByteArray(4096), 4096)
            while (true) {
                control.receive(p)
                when (p.data[1].toInt() and 0x7F) {
                    0x54 -> ByteBuffer.wrap(p.data).let { b -> syncs.add(Sync(p.data[0] == 0x90.toByte(), b.getInt(4).toLong() and 0xFFFFFFFFL, seconds(b, 8))) }
                    0x56 -> resent.add(p.data.copyOfRange(4, p.length))
                }
            }
        }
    }

    /** Asks the sender for the time, like NTP. Real speakers do so during the setup and refuse a sender that is mute. */
    private fun askTime(port: Int) = background("timing") {
        val asked = ByteBuffer.allocate(32).put(0x80.toByte()).put(0xD2.toByte()).putShort(7).putInt(24, 123).putInt(28, 456).array()
        timing.send(DatagramPacket(asked, 32, loopback, port))
        val p = DatagramPacket(ByteArray(64), 64)
        timing.receive(p)
        val b = ByteBuffer.wrap(p.data)
        if (p.length != 32 || p.data[1] != 0xD3.toByte() || b.getInt(8) != 123 || b.getInt(12) != 456) throw AssertionError("wrong answer")
        clockErrors.add(seconds(b, 24) - now())
    }

    private fun now() = System.currentTimeMillis() / 1000.0

    /** An NTP timestamp as seconds since 1970. */
    private fun seconds(b: ByteBuffer, at: Int) = (b.getInt(at).toLong() and 0xFFFFFFFFL) - 2_208_988_800L + (b.getInt(at + 4).toLong() and 0xFFFFFFFFL) / 4294967296.0

    /** How long before its moment a packet got here. */
    fun early(p: Packet): Double = syncs[0].let { it.due + (p.timestamp - it.timestamp) / 44100.0 - p.arrived }

    private fun background(name: String, work: () -> Unit) {
        Thread({
            try {
                work()
            } catch (e: Exception) {
                // closed
            }
        }, "fake-speaker-$name").apply { isDaemon = true }.start()
    }

    /** Asks the sender for [count] packets again, starting at [sequence]. */
    fun askAgain(sequence: Int, count: Int) {
        val b = ByteBuffer.allocate(8).put(0x80.toByte()).put(0xD5.toByte()).putShort(0).putShort(sequence.toShort()).putShort(count.toShort())
        control.send(DatagramPacket(b.array(), 8, loopback, senderControlPort))
    }

    fun hangUp() = open.forEach { it.close() }

    override fun close() {
        hangUp()
        listOf(server, events, audio, control, timing).forEach { it.close() }
    }

    private fun decode(p: ByteArray): Packet {
        val head = ByteBuffer.wrap(p)
        val frame = chacha20Poly1305Decrypt(audioKey, p.copyOfRange(p.size - 8, p.size), p.copyOfRange(12, p.size - 8), p.copyOfRange(4, 12))
            ?: throw AssertionError("audio packet does not decrypt")
        // An uncompressed ALAC frame: 55 bits of header, then the samples.
        fun bits(from: Int, n: Int) = (0 until n).fold(0) { v, i -> (v shl 1) or ((frame[(from + i) shr 3].toInt() shr (7 - ((from + i) and 7))) and 1) }
        val pcm = ShortArray(bits(23, 32) * 2) { bits(55 + it * 16, 16).toShort() }
        return Packet(head.getShort(2).toInt() and 0xFFFF, head.getInt(4).toLong() and 0xFFFFFFFFL, p[1] == 0xE0.toByte(), pcm, p, now())
    }

    private class Request(val method: String, val uri: String, val headers: Map<String, String>, val body: ByteArray)

    /** One direction of an encrypted channel is a counter and a key. */
    private inner class Channel(private val socket: Socket) {
        private val input = socket.getInputStream()
        private var plain = ByteArray(0)
        private var received = 0L
        private var sent = 0L
        var keys: Pair<ByteArray, ByteArray>? = null

        fun next(): Request {
            while (true) {
                val text = String(plain, Charsets.ISO_8859_1)
                val end = text.indexOf("\r\n\r\n")
                if (end >= 0) {
                    val lines = text.substring(0, end).split("\r\n")
                    val headers = lines.drop(1).associate { it.substringBefore(':').lowercase() to it.substringAfter(':').trim() }
                    val total = end + 4 + (headers["content-length"]?.toInt() ?: 0)
                    if (plain.size >= total) {
                        val body = plain.copyOfRange(end + 4, total)
                        plain = plain.copyOfRange(total, plain.size)
                        val (method, uri) = lines[0].split(' ')
                        return Request(method, uri, headers, body)
                    }
                }
                more()
            }
        }

        private fun more() {
            while (dead) Thread.sleep(20)
            val k = keys
            if (k == null) {
                val b = ByteArray(65536)
                val n = input.read(b)
                if (n < 0) throw EOFException()
                plain += b.copyOf(n)
            } else {
                val length = input.exactly(2)
                val size = (length[0].toInt() and 0xFF) or ((length[1].toInt() and 0xFF) shl 8)
                plain += chacha20Poly1305Decrypt(k.first, counterNonce8(received++), input.exactly(size + 16), length)
                    ?: throw AssertionError("control frame does not decrypt")
            }
        }

        private fun InputStream.exactly(n: Int): ByteArray {
            val b = ByteArray(n)
            var have = 0
            while (have < n) {
                val r = read(b, have, n - have)
                if (r < 0) throw EOFException()
                have += r
            }
            return b
        }

        fun write(data: ByteArray) {
            val out = socket.getOutputStream()
            val k = keys ?: return out.write(data)
            for (from in data.indices step 1024) {
                val part = data.copyOfRange(from, minOf(from + 1024, data.size))
                val length = byteArrayOf(part.size.toByte(), (part.size shr 8).toByte())
                out.write(length + chacha20Poly1305Encrypt(k.second, counterNonce8(sent++), part, length))
            }
        }

        fun reply(to: Request, body: ByteArray = ByteArray(0), status: Int = 200) =
            write("RTSP/1.0 $status X\r\nCSeq: ${to.headers["cseq"]}\r\nContent-Length: ${body.size}\r\n\r\n".toByteArray() + body)
    }

    private fun serve(socket: Socket) {
        val channel = Channel(socket)
        val salt = ByteArray(16) { it.toByte() }
        val x = int(sha512(salt + sha512("Pair-Setup:3939".toByteArray())))
        val verifier = G.modPow(x, N)
        val b = int(sha512(salt))
        val pubB = int(sha512(pad(N) + pad(G))).multiply(verifier).add(G.modPow(b, N)).mod(N)
        var secret = ByteArray(0)
        while (true) {
            val r = channel.next()
            if (slowMs > 0) Thread.sleep(slowMs)
            requests.add("${r.method} ${r.uri}")
            when {
                refuseWith != 0 -> channel.reply(r, status = refuseWith)
                r.uri == "/pair-setup" -> {
                    val t = Tlv8.decode(r.body)
                    if (t[Tlv8.STATE]!![0].toInt() == 1) {
                        channel.reply(r, Tlv8.encode(listOf(Tlv8.STATE to byteArrayOf(2), Tlv8.SALT to salt, Tlv8.PUBLIC_KEY to nat(pubB))))
                    } else {
                        val pubA = int(t[Tlv8.PUBLIC_KEY]!!)
                        val u = int(sha512(pad(pubA) + pad(pubB)))
                        secret = sha512(nat(pubA.multiply(verifier.modPow(u, N)).modPow(b, N)))
                        val hashes = sha512(nat(N)).zip(sha512(nat(G))) { p, q -> (p.toInt() xor q.toInt()).toByte() }.toByteArray()
                        val proof = sha512(hashes + sha512("Pair-Setup".toByteArray()) + salt + nat(pubA) + nat(pubB) + secret)
                        if (!proof.contentEquals(t[Tlv8.PROOF])) throw AssertionError("wrong SRP proof")
                        channel.reply(r, Tlv8.encode(listOf(Tlv8.STATE to byteArrayOf(4), Tlv8.PROOF to sha512(nat(pubA) + proof + secret))))
                        channel.keys = hkdfSha512("Control-Salt", "Control-Write-Encryption-Key", secret) to
                            hkdfSha512("Control-Salt", "Control-Read-Encryption-Key", secret)
                    }
                }
                r.method == "SETUP" -> {
                    val body = (Bplist.decode(r.body) as PValue.DictV).pairs.toMap()
                    val streams = body["streams"] as? PValue.ArrV
                    if (streams == null) {
                        askTime((body["timingPort"] as PValue.IntV).v.toInt())
                        val key = secret
                        background("event") {
                            val c = Channel(events.accept().also { open.add(it) })
                            c.keys = hkdfSha512("Events-Salt", "Events-Read-Encryption-Key", key) to hkdfSha512("Events-Salt", "Events-Write-Encryption-Key", key)
                            c.write("POST /command RTSP/1.0\r\nCSeq: 7\r\nContent-Length: 3\r\n\r\nabc".toByteArray())
                            requests.add("event ${c.next().uri}") // the answer: "RTSP/1.0 200 OK"
                        }
                        channel.reply(r, dict("eventPort" to events.localPort, "timingPort" to timing.localPort))
                    } else {
                        val s = (streams.items[0] as PValue.DictV).pairs.toMap()
                        audioKey = (s["shk"] as PValue.DataV).b
                        senderControlPort = (s["controlPort"] as PValue.IntV).v.toInt()
                        val stream = PValue.DictV(listOf("type" to PValue.IntV(96), "dataPort" to PValue.IntV(audio.localPort.toLong()), "controlPort" to PValue.IntV(control.localPort.toLong())))
                        channel.reply(r, Bplist.encode(PValue.DictV(listOf("streams" to PValue.ArrV(listOf(stream))))))
                    }
                }
                r.uri == "/feedback" && ignoresFeedback -> Unit
                else -> {
                    if (r.method == "SET_PARAMETER") volumes.add(String(r.body))
                    channel.reply(r)
                }
            }
        }
    }

    private fun dict(vararg p: Pair<String, Int>) = Bplist.encode(PValue.DictV(p.map { it.first to PValue.IntV(it.second.toLong()) }))

    private companion object {
        val G: BigInteger = BigInteger.valueOf(5)

        /** RFC 5054, 3072 bits. */
        val N = BigInteger(
            "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD" +
                "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED" +
                "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F" +
                "83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B" +
                "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510" +
                "15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7" +
                "ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C" +
                "BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF",
            16
        )

        fun int(b: ByteArray) = BigInteger(1, b)
        fun nat(x: BigInteger): ByteArray = x.toByteArray().let { if (it.size > 1 && it[0].toInt() == 0) it.copyOfRange(1, it.size) else it }
        fun pad(x: BigInteger): ByteArray = nat(x).let { ByteArray(384 - it.size) + it }
    }
}
