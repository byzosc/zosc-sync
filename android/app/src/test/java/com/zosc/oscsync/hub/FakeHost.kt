package com.zosc.oscsync.hub

import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.DataInputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** A host that speaks docs/protocol.md. The test decides what it says and when. */
class FakeHost(port: Int = 0) : Closeable {
    private val server = ServerSocket(port, 5, InetAddress.getLoopbackAddress())
    private val sessions = LinkedBlockingQueue<Session>()

    val port: Int get() = server.localPort

    init {
        Thread({
            try {
                while (true) sessions.add(Session(server.accept()))
            } catch (e: Exception) {
                // closed
            }
        }, "fake-host").apply { isDaemon = true }.start()
    }

    fun next(): Session = sessions.poll(5, TimeUnit.SECONDS) ?: throw AssertionError("nobody connected")

    fun nobodyConnects(ms: Long) = sessions.poll(ms, TimeUnit.MILLISECONDS) == null

    override fun close() = server.close()

    class Session(val socket: Socket) : Closeable {
        private val input = DataInputStream(socket.getInputStream().buffered())
        val hello: String

        /** 0 for a remote. */
        val rate: Int get() = hello.split(' ')[2].toInt()

        val pcm = ByteArrayOutputStream()
        val commands = LinkedBlockingQueue<String>()

        @Volatile
        var closed = false

        init {
            socket.soTimeout = 5000
            val line = ByteArrayOutputStream()
            while (true) {
                val b = input.readUnsignedByte()
                if (b == '\n'.code) break
                line.write(b)
            }
            hello = line.toString("UTF-8")
        }

        fun say(json: String) {
            socket.getOutputStream().write((json + "\n").toByteArray())
        }

        fun phase(phase: String, message: String = "", source: String = "") =
            say("""{"phase":"$phase","message":"$message","podVolume":30,"offset":250,"rear":false,"latency":22050,"source":"$source","speakerVolume":8}""")

        fun targets(phase: String, selection: HubState.Targets, acks: Int = 0, error: String = "") =
            say("""{"phase":"$phase","targets":{"speaker":${selection.speaker},"pod":${selection.pod}},"acks":$acks,"errorCode":"$error","speakerVolume":20,"podVolume":30,"linked":true}""")

        fun bye(message: String, reason: String = "turned_off") = say("""{"phase":"off","bye":true,"message":"$message","reason":"$reason"}""")

        /** The test decides when a command is confirmed, refused or superseded by a new registration. */
        fun receivers(items: List<HubState.Receiver>?, canRoute: Boolean?, acks: Int = 0, error: String = "") {
            val state = JSONObject().put("phase", "on").put("acks", acks).put("errorCode", error).put("err", 0)
            if (canRoute != null) state.put("canRoute", canRoute)
            if (items != null) state.put("receivers", JSONArray().apply {
                for (r in items) put(JSONObject().put("id", r.id).put("name", r.name).put("on", r.on).put("volume", r.volume))
            })
            say(state.toString())
        }

        /** Reads packets in the background until the client leaves. */
        fun pump() {
            Thread({
                try {
                    while (true) readPacket()
                } catch (e: Exception) {
                    closed = true
                }
            }, "fake-host-pump").apply { isDaemon = true }.start()
        }

        fun readPacket(): Int {
            val head = ByteArray(5)
            input.readFully(head)
            val size = ByteBuffer.wrap(head, 1, 4).order(ByteOrder.LITTLE_ENDIAN).int
            require(size in 0..65536) { "bad length $size" }
            val data = ByteArray(size)
            input.readFully(data)
            when (head[0].toInt()) {
                1 -> synchronized(pcm) { pcm.write(data) }
                2 -> commands.add(String(data, Charsets.US_ASCII))
                else -> throw IllegalStateException("bad type ${head[0]}")
            }
            return head[0].toInt()
        }

        fun command(): String = commands.poll(5, TimeUnit.SECONDS) ?: throw AssertionError("no command")

        override fun close() = socket.close()
    }
}
