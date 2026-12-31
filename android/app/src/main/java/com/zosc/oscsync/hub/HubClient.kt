package com.zosc.oscsync.hub

import com.zosc.oscsync.Sink
import com.zosc.oscsync.design.Osc
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.ConnectException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Client side of the ZoscSync protocol, version 2 (docs/protocol.md).
 *
 * With a [rate] above zero this is a source: [pushPcm] streams sound to the host. With [rate] zero it is a
 * remote: it only sends commands and receives status. An instance is good for one connection; to reconnect,
 * create a new one.
 */
class HubClient(
    private val host: String,
    private val port: Int,
    private val rate: Int,
    private val deviceId: String,
    private val deviceName: String,
    private val listener: Listener,
    /**
     * For a connection that continues an earlier session: how many milliseconds ago that one broke. If another device
     * plays on the host by now, it is left alone.
     */
    private val awayMs: Long? = null,
    private val timeouts: Timeouts = DEFAULT_TIMEOUTS,
    /** Called with the socket before it connects, to choose the network it uses. */
    private val prepare: (Socket) -> Unit = {}
) : Sink {
    /** Called on network threads. */
    interface Listener {
        fun onState(state: HubState)

        /** Called at most once: not at all when [stop] came first. */
        fun onEnd(end: End)
    }

    sealed interface End {
        /** The host ended the session on purpose. Do not reconnect. */
        data class Bye(val reason: HubState.Reason, val message: String) : End

        /** Another device started to play while we were away, or the host its own sound. Then [by] is empty. */
        data class Taken(val by: String) : End

        /** The connection failed or broke. Reconnecting may help. */
        data class Lost(val cause: Cause) : End
    }

    enum class Cause {
        /** The computer answered, but nothing listens on the port: ZoscSync is not running there. */
        REFUSED,

        /** No answer: the computer is off, asleep or on another network. */
        UNREACHABLE,

        /** The host closed the connection before it said anything. It does not trust this network, or it is too old. */
        REJECTED,

        /** The connection worked and then broke or went quiet. */
        DROPPED
    }

    class Timeouts(
        val connectMs: Int = 5000,
        /** Until the first regular status line. The host may be busy closing an earlier session. */
        val firstStateMs: Int = 10_000,
        /** Between status lines. They come every 500 ms. */
        val stateMs: Int = 6000,
        /** How long a host may say "off" to a device that is sending sound. It has lost track of us then. */
        val offMs: Int = 5000,
        /** The host takes a source for gone when it is silent for ten seconds. */
        val aliveMs: Int = 4000,
        /** After this long a host has let go of a device that is gone, also when it was asleep itself in the meantime. */
        val forgottenMs: Int = 12_000,
        /** How long the speakers may be out of step before that counts. One bad measurement is not worth a scene. */
        val looseMs: Int = Osc.Slip.looseFor
    )

    private class Failed(val why: Cause) : IOException()

    private val lock = Object()

    // Guarded by lock.
    private val commands = HubCommands()
    private val pcm = ArrayDeque<ByteArray>()
    private var pcmBytes = 0
    internal val queuedPcmBytes: Int get() = synchronized(lock) { pcmBytes }
    private var pcmOpen = false // for a source, once the host has let it in: only then it reads sound
    private var expected: HubState.Targets? = null
    private var expectedHost: String? = null
    private var groupHost: String? = null
    private val pinnedSource get() = rate > 0 && (expectedHost != null || groupHost != null)
    private var controlReady = true
    private var over = false
    private var socket: Socket? = null

    override fun start() {
        // Keep the initial latency setting, but accept no new gestures until the source is admitted.
        synchronized(lock) { if (pinnedSource) controlReady = false }
        Thread(::run, "hub-send").start()
    }

    /** A foreground remote must see a fresh, admitted status before any gesture can reach a new socket. */
    internal fun watchHost(id: String?) = synchronized(lock) {
        check(rate == 0 && socket == null && !over && commands.isEmpty())
        expectedHost = id?.takeIf { it.isNotBlank() }
        controlReady = false
    }

    internal val canControl: Boolean get() = synchronized(lock) { !over && controlReady }

    /** Pin both the chosen computer and the primary switches across the hand-off to a source. */
    fun expectTargets(targets: HubState.Targets?, hostId: String? = null) {
        synchronized(lock) {
            check(rate > 0 && socket == null && !over)
            expected = targets
            expectedHost = hostId?.takeIf { it.isNotBlank() }
        }
    }

    val changingTargets: Boolean get() = synchronized(lock) { commands.changingTargets }

    internal fun confirmGroup(group: PlaybackGroup) = synchronized(lock) {
        check(rate > 0 && socket == null && !over && awayMs == null)
        groupHost = group.host
        commands.prepare(group)
    }

    internal fun captureGroup(): PlaybackGroup? = synchronized(lock) {
        if (rate > 0 && !over) commands.capture() else null
    }

    fun selectTargets(targets: HubState.Targets): Boolean = enqueue(targets.command())

    /** Ends the session without calling [Listener.onEnd]. For a source this stops playback on the host. */
    override fun stop() = finish(null)

    /** Dropped while the host is not ready for it, so that no delay builds up. */
    override fun pushPcm(samples: ShortArray, rate: Int) {
        if (this.rate == 0 || rate != this.rate) return
        var from = 0
        while (from < samples.size) {
            val n = minOf(samples.size - from, MAX_PAYLOAD / 2)
            val bytes = ByteBuffer.allocate(n * 2).order(ByteOrder.LITTLE_ENDIAN)
            bytes.asShortBuffer().put(samples, from, n)
            from += n
            synchronized(lock) {
                if (!pcmOpen || over) return
                pcm.addLast(bytes.array())
                pcmBytes += n * 2
                while (pcmBytes > maxQueuedBytes && pcm.size > 1) pcmBytes -= pcm.removeFirst().size
                lock.notifyAll()
            }
        }
    }

    override fun setVolume(pct: Double) = command("podvol ${pct.toInt()}")

    /**
     * Queues a command such as `podvol 40`. A newer value replaces an older one that has not been sent yet.
     * Commands without a value, such as `next`, count every time.
     */
    fun command(text: String) {
        enqueue(text)
    }

    private fun enqueue(text: String): Boolean = synchronized(lock) {
        if (over || !controlReady || !commands.add(text)) return false
        if (commands.changingTargets) {
            pcmOpen = false
            pcm.clear()
            pcmBytes = 0
        }
        lock.notifyAll()
        true
    }

    private val maxQueuedBytes = maxOf(rate, 1) * 4 / 2 // half a second

    private fun run() {
        try {
            // A nonzero-rate hello can replace another source before any PCM is written.
            if (awayMs != null) checkBeforeResuming(awayMs)?.let { return finish(it) }
            else if (pinnedSource) lookThere().rejection()?.let { return finish(it) }
            val s = connect(rate)
            Thread({ read(s) }, "hub-read").start()
            try {
                write(BufferedOutputStream(s.getOutputStream(), 1 shl 13))
            } catch (e: IOException) {
                // The reader decides how the session ended: a goodbye from the host may still be waiting to be read.
            }
        } catch (e: Failed) {
            finish(End.Lost(e.why))
        } catch (e: IOException) {
            finish(End.Lost(Cause.DROPPED))
        }
    }

    private fun connect(rate: Int): Socket {
        val s = Socket()
        synchronized(lock) {
            if (over) throw Failed(Cause.DROPPED)
            socket = s
        }
        try {
            s.sendBufferSize = SEND_BUFFER
            prepare(s)
            s.connect(InetSocketAddress(host, port), timeouts.connectMs)
        } catch (e: IOException) {
            s.close()
            val refused = e is ConnectException && generateSequence<Throwable>(e) { it.cause }.any { it.message.orEmpty().contains("refused", ignoreCase = true) }
            throw Failed(if (refused) Cause.REFUSED else Cause.UNREACHABLE)
        }
        s.tcpNoDelay = true
        s.soTimeout = timeouts.firstStateMs
        s.getOutputStream().write(hello(rate, deviceId, deviceName))
        return s
    }

    /**
     * A name like ours may be our last connection, which the host still believes in, or another phone of the same
     * model. Return null only if we can resume.
     */
    private fun checkBeforeResuming(awayMs: Long): End? {
        val state = lookThere()
        val first = state.blockingSource()
        // Hosts with per-source routing know the owner of the current stream.
        // A second phone with the same display name is not that owner.
        if (first is End.Taken && state.receivers != null) return if (state.canRoute) null else first
        // Older protocol versions have no receiver list or ownership field.
        if (first !is End.Taken || !isMe(first.by)) return first
        if (awayMs < FORGOTTEN_MS) return null
        // The host may have slept and not have noticed yet that we are gone. Another phone is still there after a while.
        synchronized(lock) {
            val until = System.nanoTime() + timeouts.forgottenMs * 1_000_000L
            while (!over) {
                val left = until - System.nanoTime()
                if (left <= 0) break
                lock.wait(left / 1_000_000 + 1)
            }
            if (over) throw Failed(Cause.DROPPED)
        }
        return lookThere().blockingSource()
    }

    private fun HubState.rejection(checkOutputs: Boolean = true): End.Bye? = when {
        bye -> End.Bye(reason, message)
        phase == HubState.Phase.WAITING -> null
        expectedHost != null && hostId != expectedHost || groupHost != null && hostId != groupHost ||
            checkOutputs && expected != null && targets != expected -> End.Bye(HubState.Reason.OUTPUTS_CHANGED, "")
        else -> null
    }

    private fun HubState.blockingSource(): End? = rejection() ?: when {
        phase == HubState.Phase.WAITING || phase == HubState.Phase.OFF -> null
        else -> End.Taken(source)
    }

    /** Looks without touching anything. */
    private fun lookThere(): HubState {
        val s = connect(0)
        try {
            val lines = LineReader(s.getInputStream())
            while (true) {
                val state = HubState.parse(lines.next() ?: throw Failed(Cause.REJECTED)) ?: continue
                if (!pinnedSource || state.bye || state.phase != HubState.Phase.WAITING) return state
                // Keep the same permission request open. Waiting states carry no verified host ID.
                listener.onState(state)
            }
        } finally {
            s.close()
        }
    }

    /** Whether that is our name. Hosts drop special characters from names, and shorten long ones. */
    private fun isMe(source: String): Boolean {
        fun plain(s: String) = s.filter { it.isLetterOrDigit() }
        val mine = plain(deviceName.ifBlank { NO_NAME })
        val theirs = plain(source)
        return theirs.isNotEmpty() && (theirs == mine || source.length >= HOST_NAME_MAX - 1 && mine.startsWith(theirs))
    }

    private fun write(out: BufferedOutputStream) {
        val head = ByteBuffer.allocate(5).order(ByteOrder.LITTLE_ENDIAN)
        while (true) {
            var type = TYPE_COMMAND
            var data: ByteArray? = null
            var more = false
            synchronized(lock) {
                val since = System.nanoTime()
                while (!over && (!controlReady || commands.isEmpty() && pcm.isEmpty())) {
                    val left = timeouts.aliveMs - (System.nanoTime() - since) / 1_000_000
                    when {
                        !pcmOpen -> lock.wait()
                        left > 0 -> lock.wait(left)
                        // No sound for a while, perhaps because Android's audio service restarts. An empty packet will do.
                        else -> break
                    }
                }
                if (over) return
                val command = commands.removeFirstOrNull()
                if (command != null) {
                    data = command.toByteArray(Charsets.US_ASCII)
                } else {
                    type = TYPE_PCM
                    data = pcm.removeFirstOrNull()?.also { pcmBytes -= it.size } ?: ByteArray(0)
                }
                more = !commands.isEmpty() || pcm.isNotEmpty()
            }
            val d = data!!
            head.clear()
            head.put(type).putInt(d.size)
            out.write(head.array())
            out.write(d)
            // A roster update can discard the last queued command before the next iteration. A remote has no
            // audio packets to flush an earlier command then. Write it out while we have it.
            if (type == TYPE_COMMAND || !more) out.flush()
        }
    }

    private fun read(s: Socket) {
        var admitted = false
        var opened = false
        var heard = false
        var offSince: Long? = null
        var inStepAt: Long? = null
        try {
            val lines = LineReader(s.getInputStream())
            while (true) {
                var state = HubState.parse(lines.next() ?: break) ?: continue
                heard = true
                if (state.phase != HubState.Phase.ON || state.errorMs == null) inStepAt = null
                else if (state.inStep) inStepAt = System.nanoTime()
                else if (inStepAt != null && System.nanoTime() - inStepAt <= timeouts.looseMs * 1_000_000L) state = state.copy(steady = true)
                else inStepAt = null
                // Recheck the actual source socket, even after a matching idle snapshot.
                state.rejection(checkOutputs = !opened)?.let { return finish(it) }
                // Losing admission invalidates the entire connection, including queued source audio.
                if (admitted && state.phase == HubState.Phase.WAITING)
                    return finish(End.Bye(HubState.Reason.NOT_ALLOWED, ""))
                if (!admitted && state.phase != HubState.Phase.WAITING) {
                    admitted = true
                    s.soTimeout = timeouts.stateMs
                }
                if (rate > 0 && state.phase == HubState.Phase.OFF) {
                    val since = offSince ?: System.nanoTime().also { offSince = it }
                    if (System.nanoTime() - since > timeouts.offMs * 1_000_000L) return finish(End.Lost(Cause.DROPPED))
                } else {
                    offSince = null
                }
                synchronized(lock) {
                    if (over) return
                    if (rate == 0) {
                        controlReady = admitted
                        if (!admitted) commands.clear()
                    } else if (pinnedSource && !controlReady) {
                        controlReady = admitted && state.phase != HubState.Phase.OFF &&
                            (state.receivers == null || state.canRoute)
                    }
                    commands.update(state)
                    if (commands.changingTargets) state = state.copy(changingTargets = true)
                    pcmOpen = rate > 0 && admitted && !commands.restoring && !state.changingTargets &&
                        state.phase != HubState.Phase.OFF && (opened || state.receivers == null || state.canRoute)
                    if (pcmOpen) opened = true
                    if (!commands.isEmpty()) lock.notifyAll()
                    if (pcmOpen) lock.notifyAll() else {
                        pcm.clear()
                        pcmBytes = 0
                    }
                }
                listener.onState(state)
            }
        } catch (e: SocketTimeoutException) {
            return finish(End.Lost(Cause.DROPPED))
        } catch (e: IOException) {
            // Falls through: same as the end of the stream.
        }
        finish(End.Lost(if (heard) Cause.DROPPED else Cause.REJECTED))
    }

    private fun finish(end: End?) {
        val s: Socket?
        synchronized(lock) {
            if (over) return
            over = true
            commands.clear()
            pcm.clear()
            s = socket
            lock.notifyAll()
        }
        runCatching { s?.close() }
        if (end != null) listener.onEnd(end)
    }

    /** Reads UTF-8 lines and refuses to buffer an endless one. */
    internal class LineReader(private val input: InputStream) {
        private val chunk = ByteArray(4096)
        private var pos = 0
        private var end = 0

        fun next(): String? {
            val line = ByteArrayOutputStream()
            while (true) {
                if (pos == end) {
                    end = input.read(chunk)
                    pos = 0
                    if (end <= 0) {
                        end = 0
                        return null
                    }
                }
                val b = chunk[pos++].toInt()
                if (b == '\n'.code) return line.toString("UTF-8")
                line.write(b)
                if (line.size() > MAX_LINE) throw IOException("status line too long")
            }
        }
    }

    companion object {
        private val DEFAULT_TIMEOUTS = Timeouts()
        const val DEFAULT_PORT = 8791
        const val MAX_PAYLOAD = 65536
        private const val MAX_HELLO = 200

        private const val NO_NAME = "Android"

        /** A host lets go of a device that sends nothing after ten seconds. A name like ours later than this needs a second look. */
        private const val FORGOTTEN_MS = 20_000L

        /** Hosts keep this much of a name. */
        private const val HOST_NAME_MAX = 40
        private const val MAX_LINE = 1 shl 16
        private const val SEND_BUFFER = 1 shl 16 // about 0.35 s of sound; a larger one would hide a slow network as delay
        private const val TYPE_PCM: Byte = 1
        private const val TYPE_COMMAND: Byte = 2

        /** The first line of a connection. The name is cut on a character boundary so that the line stays within 200 bytes. */
        fun hello(rate: Int, deviceId: String, deviceName: String): ByteArray {
            val prefix = "OSCSYNC 2 $rate $deviceId "
            val room = MAX_HELLO - prefix.length
            val name = StringBuilder()
            var used = 0
            val clean = deviceName.map { if (it.isISOControl()) ' ' else it }.joinToString("").trim().ifEmpty { NO_NAME }
            var i = 0
            while (i < clean.length) {
                val cp = clean.codePointAt(i)
                val size = String(Character.toChars(cp)).toByteArray(Charsets.UTF_8).size
                if (used + size > room) break
                name.appendCodePoint(cp)
                used += size
                i += Character.charCount(cp)
            }
            return "$prefix$name\n".toByteArray(Charsets.UTF_8)
        }
    }
}
