package com.zosc.oscsync.hub

import org.json.JSONException
import org.json.JSONObject
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64
import java.util.concurrent.atomic.AtomicBoolean

/** A listener has its own connection. It never takes the source slot or selects itself. */
enum class Listening { JOINING, WAITING, READY, SYNCING, RECEIVING, PAUSED, FAILED }

internal interface SpeakerOutput {
    fun start(audio: TimedAudio, failed: () -> Unit)
    fun stop()
}

/** Only the network reader mutates the registration and clock. Reconnect creates a new session. */
internal class SpeakerSession(
    private val expectedHost: String,
    private val output: SpeakerOutput,
    private val report: (Listening) -> Unit,
    private val failed: () -> Unit
) {
    private val clock = SpeakerClock()
    private val audio = TimedAudio()
    private var requested: Long? = null
    private var registration: String? = null
    private var lastState: Long? = null
    private var lastProbe: Long? = null
    private var lastReply = 0L
    private var lastBlock: Long? = null
    private var stream: Long? = null
    private var status: Listening? = null
    private var allowed = false
    private var stopped = false

    private fun show(next: Listening) {
        if (status != next) { status = next; report(next) }
    }

    private fun silence(reset: Boolean = false) {
        audio.clear(reset)
        if (lastBlock != null) output.stop()
        lastBlock = null
        stream = null
    }

    @Synchronized fun close() {
        stopped = true
        allowed = false
        clock.reset()
        silence(true)
    }

    private fun refuse(): Nothing {
        close()
        throw IOException("Speaker session ended")
    }

    private fun JSONObject.integer(key: String): Long = when (val v = opt(key)) {
        is Int -> v.toLong()
        is Long -> v
        else -> -1L
    }

    /** Returns only listen or a timestamp probe. Audio, probes and state share one ordered stream. */
    @Synchronized fun read(line: String, now: Long): String? {
        if (stopped) return null
        val j = try { JSONObject(line) } catch (_: JSONException) { refuse() }
        if (j.optBoolean("bye") || j.has("errorCode") || j.has("error")) refuse()
        if (registration != null && (now - (lastState ?: now) > 5_000_000 || now - lastReply > 5_000_000)) refuse()
        if (clock.expire(now)) { silence(true); if (allowed) show(Listening.SYNCING) }
        when {
            j.opt("flush") == true -> {
                silence()
                if (registration != null) show(Listening.READY)
            }
            j.has("clock") -> {
                if (registration != null) {
                    if (clock.reply(j.integer("clock"), j.integer("t2"), j.integer("t3"), now)) {
                        lastReply = now
                        clock.offset?.let { audio.sync(it, now) }
                    } else if (clock.offset == null && lastBlock != null) {
                        silence(true)
                        show(Listening.SYNCING)
                    }
                }
            }
            j.has("stream") -> receive(j, now)
            else -> {
                lastState = now
                val phase = j.optString("phase")
                if (phase == "waiting") {
                    if (requested != null) refuse()
                    show(Listening.WAITING)
                    return null
                }
                if (phase != "off" && phase != "connecting" && phase != "on") refuse()
                if (expectedHost.isBlank() || j.optJSONObject("host")?.opt("id") != expectedHost) refuse()
                val list = j.optJSONArray("receivers") ?: refuse()
                if (requested == null) { requested = now; return "listen" }
                val id = j.opt("listener") as? String
                if (id == null) {
                    if (registration != null || now - requested!! > 5_000_000) refuse()
                    return null
                }
                if (!ID.matches(id) || registration?.let { it != id } == true) refuse()
                var selected: Boolean? = null
                for (i in 0 until list.length()) {
                    val row = list.optJSONObject(i) ?: continue
                    if (row.opt("id") != id) continue
                    if (selected != null) refuse()
                    selected = row.opt("on") as? Boolean ?: refuse()
                }
                if (selected == null) refuse()
                if (registration == null) { registration = id; lastReply = now }
                allowed = selected && phase == "on" && (!j.has("mute") || j.opt("mute") == false) &&
                    j.optString("calibration") != "running"
                if (!allowed) {
                    silence()
                    show(if (selected && phase == "on") Listening.PAUSED else Listening.READY)
                } else if (lastBlock == null) show(Listening.SYNCING)
            }
        }
        if (registration == null) return null
        if (lastBlock?.let { now - it > 500_000 } == true && audio.queued == 0) {
            silence()
            show(Listening.READY)
        }
        val interval = if (clock.offset == null) 200_000L else 500_000L
        if (lastProbe?.let { now - it < interval } == true) return null
        lastProbe = now
        return clock.probe(now)
    }

    private fun receive(j: JSONObject, now: Long) {
        if (!allowed || clock.offset == null) return
        val id = j.integer("stream")
        if (id <= 0) return
        if (stream != null && stream != id) silence()
        val text = j.opt("pcm") as? String ?: return
        if (text.length != 1880) return
        val data = try { Base64.getDecoder().decode(text) } catch (_: IllegalArgumentException) { return }
        if (!audio.offer(id, j.integer("frame"), j.integer("at"), data, now)) return
        stream = id
        val start = lastBlock == null
        lastBlock = now
        if (start) output.start(audio, failed)
        show(Listening.RECEIVING)
    }

    companion object { private val ID = Regex("[0-9a-f]{8,32}") }
}

internal class PhoneSpeaker(
    private val host: String, private val port: Int, hostId: String,
    private val deviceId: String, private val name: String,
    private val prepare: (Socket) -> Unit, output: SpeakerOutput,
    private val report: (Listening) -> Unit
) {
    private val socket = Socket()
    private val closed = AtomicBoolean()
    private val session = SpeakerSession(hostId, output, report) { runCatching { socket.close() } }

    fun start() = Thread({
        try {
            if (closed.get()) return@Thread
            prepare(socket)
            socket.connect(InetSocketAddress(host, port), 4500)
            socket.tcpNoDelay = true
            socket.soTimeout = 5000
            val out = socket.getOutputStream()
            out.write(HubClient.hello(0, deviceId, name))
            val lines = HubClient.LineReader(socket.getInputStream())
            while (!closed.get()) {
                val line = lines.next() ?: break
                val command = session.read(line, System.nanoTime() / 1000) ?: continue
                val bytes = command.toByteArray(Charsets.US_ASCII)
                out.write(ByteBuffer.allocate(5 + bytes.size).order(ByteOrder.LITTLE_ENDIAN)
                    .put(2).putInt(bytes.size).put(bytes).array())
            }
        } catch (_: Exception) {
            // A failed registration is never resumed by display name.
        } finally {
            session.close()
            runCatching { socket.close() }
            if (!closed.getAndSet(true)) report(Listening.FAILED)
        }
    }, "homesound-listener").apply { isDaemon = true; start() }

    fun stop() {
        closed.set(true)
        session.close()
        runCatching { socket.close() }
    }
}
