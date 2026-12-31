package com.zosc.oscsync.airplay

import com.zosc.oscsync.airplay.AirplayCrypto.chacha20Poly1305Decrypt
import com.zosc.oscsync.airplay.AirplayCrypto.chacha20Poly1305Encrypt
import com.zosc.oscsync.airplay.AirplayCrypto.counterNonce8
import com.zosc.oscsync.airplay.AirplayCrypto.hkdfSha512
import com.zosc.oscsync.session.Failure
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.Inet4Address
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.net.SocketException
import java.net.SocketTimeoutException
import java.security.SecureRandom
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.locks.LockSupport
import android.os.SystemClock

/**
 * AirPlay 2 realtime audio sender (HomePod, Apple TV 4K, macOS). Falls back to AirPlay 1 for older speakers.
 *
 * Derived from AirBridge (Apache-2.0), which follows airplay2-sender-cpp and pyatv; see NOTICE. Modified: other audio
 * frames, typed failures, a watchdog for speakers that go silent, a clean stop, packet priority, network binding.
 */
class RaopSender(
    private val device: AirplayDevice,
    private val listener: Listener,
    private val network: Network = Network.Default
) : com.zosc.oscsync.Sink {
    val deviceName: String get() = device.name

    interface Listener {
        fun onState(state: State)
        fun onLog(message: String)
        fun onStarted()

        /** Called once per [start]. Null after [stop]. */
        fun onStopped(failure: Failure?)
    }

    /** Chooses the network that the sockets of a session use. */
    interface Network {
        fun bind(socket: Socket)
        fun bind(socket: DatagramSocket)

        object Default : Network {
            override fun bind(socket: Socket) = Unit
            override fun bind(socket: DatagramSocket) = Unit
        }
    }

    enum class State { IDLE, CONNECTING, PAIRING, HANDSHAKE, STREAMING, STOPPING }

    companion object {
        private const val FRAMES_PER_PACKET = AlacFrame.FRAMES
        private const val RATE = 44100
        private const val CHANNELS = 2
        private const val BACKLOG_SIZE = 2048
        private const val AUDIO_TX_MAX = 1024
        private const val CONNECT_MS = 6000
        private const val LISTEN_MS = 1000
        private const val FEEDBACK_AP1_MS = 25_000L

        /** How long to wait for a speaker to answer the goodbye. One that is there takes a tenth of that. */
        private const val GOODBYE_MS = 500L

        /** Longer than a thread has to wait for its turn on a busy phone. */
        private const val STALL_NANOS = 30_000_000L

        /** After so many seconds without a sign of life, a new connection is better than a long silence. */
        private const val MAX_BEHIND_S = 5

        /** Expedited forwarding, DSCP 46. The low two bits of the byte are not part of it. */
        private const val TRAFFIC_CLASS = 46 shl 2
    }

    /** How much the speaker buffers, in frames, and the range it is offered. Longest first. */
    enum class LatencyMode(val frames: Int, val min: Int, val max: Int, /** What a host calls it. */ val hubFrames: Int) {
        // For weak Wi-Fi: 2 seconds. On a real HomePod 3 and 4 seconds went silent, 2 was the most stable.
        SAFE(88200, 44100, 176400, 66150),
        STABLE(66150, 11025, 88200, 22050),
        LOW(11025, 4410, 44100, 11025),
        ULTRA(4410, 2205, 22050, 11025)
    }

    private val ring = PcmRingBuffer(RATE * 3)
    private val audioFrames = ShortArray(FRAMES_PER_PACKET * CHANNELS)
    private val audioWire = ByteArray(2048)
    private val writeLock = Any()
    private val backlogLock = Any()
    private val backlog = arrayOfNulls<ByteArray>(BACKLOG_SIZE)
    private val backlogSeq = IntArray(BACKLOG_SIZE) { -1 }

    @Volatile
    private var running = false

    @Volatile
    private var state = State.IDLE

    @Volatile
    private var wasUserStop = false

    @Volatile
    var latencyMode = LatencyMode.STABLE

    @Volatile
    var robustMode = false

    /** Volume in percent right after connecting. */
    @Volatile
    var initialVolume = 25.0

    /** How often the speaker is asked for a sign of life. */
    internal var feedbackMs = 2000L

    @Volatile
    private var latencyFrames = LatencyMode.STABLE.frames

    private var wallMs0 = 0L
    private var elapsedNanos0 = 0L

    private var sessionThread: Thread? = null
    private var pacerThread: Thread? = null
    private var syncThread: Thread? = null
    private var feedbackThread: Thread? = null
    private var volumeFlushThread: Thread? = null
    private var udpControlThread: Thread? = null
    private var udpTimingThread: Thread? = null
    private var eventThread: Thread? = null

    private var rtsp: Socket? = null
    private var eventSock: Socket? = null
    private var preferredLocalIp: String? = null
    private var audioSock: DatagramSocket? = null
    private var controlSock: DatagramSocket? = null
    private var timingSock: DatagramSocket? = null
    private var deviceAddress: InetAddress? = null

    // Session identity
    private val fakeMac: String = run {
        val rnd = java.security.SecureRandom()
        val b = ByteArray(6) { (rnd.nextInt(256) and 0xFF).toByte() }
        b.joinToString(":") { "%02X".format(it.toInt() and 0xFF) }
    }
    private var sessionId = 0L
    private var dacpId = ""
    private var activeRemote = 0L
    private val cseq = AtomicInteger()
    private var lastCseq = 0
    @Volatile
    private var feedbackCseq = -1
    @Volatile
    private var goodbyeCseq = -1
    private var sessionUuid = ""

    // Crypto state
    private var controlEncrypted = false
    private var ctrlSendCtr = 0L
    private var ctrlRecvCtr = 0L
    private var controlOut = ByteArray(0)
    private var controlIn = ByteArray(0)
    private var eventOut = ByteArray(0)
    private var eventIn = ByteArray(0)
    private var eventSendCtr = 0L
    private var eventRecvCtr = 0L
    private var eventFrameCount = 0
    private var audioKey = ByteArray(0)
    private var audioNonce = 0L
    private var encryptAudio = false

    // Stream state
    private var serverPort = 0
    private var controlPort = 0
    private var eventPort = 0
    @Volatile private var startTs = 0L
    @Volatile private var timelineRuns = false
    private var timelineNanos = 0L
    @Volatile private var framesSent = 0L
    private var seq = 0
    private var firstAudio = true
    private var pendingVolumeDb = -1000.0
    private var lastVolumeSentAt = 0L
    private var volumeDirty = false
    private val volumeLock = Any()
    private var encBytesReceived = 0L
    private var airplay2 = true
    private var rtspSession = ""
    // Plaintext RX accumulator for the (possibly encrypted) control channel
    private val plainRxBuf = ByteArrayOutputStream()

    // Packets the speaker asked for again (type 0x55 on the control port).
    private val lossRequests = java.util.concurrent.atomic.AtomicLong()
    private val lossRetransmits = java.util.concurrent.atomic.AtomicLong()
    private val lossMisses = java.util.concurrent.atomic.AtomicLong()
    private val lossPackets = java.util.concurrent.atomic.AtomicLong()
    private val lossThrottled = java.util.concurrent.atomic.AtomicLong()

    // While very many packets get lost, sending copies would only make it worse.
    @Volatile
    private var lossStorm = false
    // Limits how often packets are sent again. Only the control thread uses these.
    private val lastReplyAt = LongArray(BACKLOG_SIZE)
    private var replyWindowStart = 0L
    private var replyWindowCount = 0

    // Sends a copy of each packet a little later, because Wi-Fi loses packets in bursts.
    @Volatile
    private var adaptiveRedundancy = false
    private class DelayedSend(
        val data: ByteArray,
        val sock: DatagramSocket?,
        val addr: InetAddress?,
        val port: Int,
        val dueNanos: Long,
        val usefulUntilNanos: Long
    )
    private val delayedLock = Any()
    private val delayedSends = java.util.ArrayDeque<DelayedSend>()
    private var delayedThread: Thread? = null
    private val redSent = java.util.concurrent.atomic.AtomicLong()
    private val timingProbes = java.util.concurrent.atomic.AtomicLong()
    private val redSkipped = java.util.concurrent.atomic.AtomicLong()

    // The pacer only keeps time. Its packets go out on another thread, so that a slow network cannot hold it up.
    private class TxItem(
        val data: ByteArray,
        val sock: DatagramSocket?,
        val addr: InetAddress?,
        val port: Int,
        val usefulUntilNanos: Long
    )
    private val audioTxQueue = java.util.ArrayDeque<TxItem>()
    private val audioTxLock = Any()
    private val ctrlTxQueue = java.util.ArrayDeque<TxItem>()
    private val ctrlTxLock = Any()
    private var audioTxThread: Thread? = null
    private var ctrlTxThread: Thread? = null
    private val txDrops = java.util.concurrent.atomic.AtomicLong()

    private var resampler: Pair<Int, Resampler>? = null

    // ------------------------------------------------------------------

    override fun start() {
        stop()
        wasUserStop = false
        latencyFrames = latencyMode.frames
        synchronized(volumeLock) {
            pendingVolumeDb = -1000.0
            volumeDirty = false
            lastVolumeSentAt = 0L
        }
        resampler = null
        adaptiveRedundancy = false
        lossStorm = false
        java.util.Arrays.fill(lastReplyAt, 0L)
        running = true
        setState(State.CONNECTING)
        sessionThread = thread("session", ::runSession)
    }

    /** May take [GOODBYE_MS] when the speaker does not answer any more. */
    override fun stop() {
        wasUserStop = true
        if (running && state == State.STREAMING) sayGoodbye()
        running = false
        closeAll()
        interruptThreads()
        setState(State.IDLE)
    }

    /**
     * Tells the speaker that it is free again, and waits until it has heard that. Closing the connection while the
     * answer to an earlier request is still coming in would throw the goodbye away, and the speaker would hold on to us.
     */
    private fun sayGoodbye() {
        val number = cseq.getAndIncrement()
        goodbyeCseq = number
        try {
            val extra = if (rtspSession.isNotEmpty()) listOf("Session" to rtspSession) else emptyList()
            writeControl(buildRtspRequest("TEARDOWN", rtspUri(), null, ByteArray(0), extra = extra, number = number))
            sessionThread?.join(GOODBYE_MS) // it ends with the answer, see listen()
        } catch (_: IOException) {
            // The connection is gone already.
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    override fun setVolume(pct: Double) {
        val p = pct.coerceIn(0.0, 100.0)
        initialVolume = p // in case it has not started yet
        val dbfs = pctToDbfs(p)
        synchronized(volumeLock) {
            pendingVolumeDb = dbfs
            volumeDirty = true
        }
        // Socket I/O stays on the background volume-flush thread.
    }

    /** Feed captured PCM (interleaved stereo 16-bit) into the send ring. */
    @Synchronized
    override fun pushPcm(samples: ShortArray, rate: Int) {
        if (!running || rate <= 0) return
        if (rate == RATE) return ring.write(samples)
        val r = resampler?.takeIf { it.first == rate } ?: (rate to Resampler(rate, RATE)).also { resampler = it }
        ring.write(r.second.convert(samples))
    }

    // ------------------------------------------------------------------
    // Session

    /** The speaker answered and said no, for example because only people of the home may play. */
    private class RejectedException(message: String) : IOException(message)

    /** The speaker closed the connection. When it loses power or Wi-Fi it cannot do that, so it was on purpose. */
    private class HungUpException : IOException("the speaker hung up")

    private fun runSession() {
        var failure: Failure? = null
        try {
            connectRtsp()
            try {
                runAp2()
            } catch (first: IOException) {
                listener.onLog("AirPlay 2 session setup failed: ${first.message}")
                checkRunning()
                listener.onLog("Falling back to AirPlay 1 mode...")
                closeAll()
                try {
                    connectRtsp()
                    runAp1()
                } catch (second: IOException) {
                    listener.onLog("AirPlay 1 failed too: ${second.message}")
                    throw if (first is RejectedException) first else second
                }
            }
            listen()
        } catch (e: Exception) {
            failure = when {
                state == State.STREAMING -> if (e is HungUpException) Failure.HUNG_UP else Failure.DROPPED
                e is RejectedException -> Failure.REJECTED
                state == State.CONNECTING -> Failure.UNREACHABLE
                else -> Failure.DROPPED
            }
            if (running) listener.onLog("Session failed: ${e.message ?: e.javaClass.simpleName}")
        } finally {
            running = false
            closeAll()
            setState(State.IDLE)
            listener.onStopped(if (wasUserStop) null else failure ?: Failure.DROPPED)
        }
    }

    /** Reads the replies to volume and feedback requests until the session ends. */
    private fun listen() {
        val silenceMs = if (airplay2) 5 * feedbackMs else 3 * FEEDBACK_AP1_MS
        var answersFeedback = false
        var lastReply = SystemClock.elapsedRealtime()
        while (running) {
            try {
                val reply = readControlResponse(LISTEN_MS, quiet = true)
                if (reply.cseq != null && reply.cseq == goodbyeCseq) return
                if (reply.cseq != null && reply.cseq == feedbackCseq) answersFeedback = true
                lastReply = SystemClock.elapsedRealtime()
            } catch (e: SocketTimeoutException) {
                // A speaker that lost power or Wi-Fi never closes the connection. If it used to answer feedback
                // requests and has stopped, it is gone. One that never answered them proves nothing by silence.
                if (answersFeedback && SystemClock.elapsedRealtime() - lastReply > silenceMs) throw IOException("the speaker went silent")
            } catch (e: SocketException) {
                // The other way of closing a connection, when something was still on its way.
                throw if (e.message.orEmpty().contains("reset", ignoreCase = true)) HungUpException() else e
            }
        }
    }

    private fun checkRunning() {
        if (!running) throw IOException("stopped")
    }

    private fun runAp2() {
        airplay2 = true
        pairTransient()
        controlEncrypted = true
        setState(State.HANDSHAKE)
        listener.onLog("Pairing complete, starting AirPlay 2 session")
        ap2GetInfo()
        ap2SetupSession()
        openEventChannel()
        ap2Record()
        ap2SetupStream()
        startStreaming()
    }

    private fun runAp1() {
        airplay2 = false
        controlEncrypted = false
        encryptAudio = false
        audioKey = ByteArray(0)
        controlOut = ByteArray(0)
        controlIn = ByteArray(0)
        setState(State.HANDSHAKE)
        listener.onLog("AirPlay 1 mode: OPTIONS/ANNOUNCE/SETUP/RECORD")
        sendOptions()
        sendAnnounce()
        sendSetupAp1()
        sendRecordAp1()
        startStreaming()
    }

    private fun sendOptions() {
        val req = buildRtspRequest("OPTIONS", "*", null, ByteArray(0))
        writeControl(req)
        checkCode(readControlResponse(expectedCseq = lastCseq), "OPTIONS")
        listener.onLog("OPTIONS ok")
    }

    private fun sendAnnounce() {
        val localIp = preferredLocalIp ?: "127.0.0.1"
        val remoteIp = device.host
        val sdp = "v=0\r\n" +
            "o=iTunes $sessionId 0 IN IP4 $localIp\r\n" +
            "s=iTunes\r\n" +
            "c=IN IP4 $remoteIp\r\n" +
            "t=0 0\r\n" +
            "m=audio 0 RTP/AVP 96\r\n" +
            "a=rtpmap:96 L16/44100/2\r\n" +
            "a=fmtp:96 352 0 16 40 10 14 2 255 0 0 44100\r\n"
        val req = buildRtspRequest("ANNOUNCE", rtspUri(), "application/sdp", sdp.toByteArray(Charsets.US_ASCII))
        writeControl(req)
        checkCode(readControlResponse(expectedCseq = lastCseq), "ANNOUNCE")
        listener.onLog("ANNOUNCE ok")
    }

    private fun sendSetupAp1() {
        val portCtl = controlSock!!.localPort
        val portTim = timingSock!!.localPort
        // TuneBlade's captured wire format uses camelCase timingPort; the
        // pyatv/owntone style uses timing_port. Try both URI forms too.
        val variants = listOf(
            Triple(rtspUri(), "control_port=$portCtl;timing_port=$portTim", "rtsp + timing_port"),
            Triple(rtspUri(), "control_port=$portCtl;timingPort=$portTim", "rtsp + timingPort"),
            Triple("/$sessionId", "control_port=$portCtl;timing_port=$portTim", "path + timing_port"),
            Triple("/$sessionId", "control_port=$portCtl;timingPort=$portTim", "path + timingPort")
        )
        var lastError: Exception? = null
        for ((uri, transport, label) in variants) {
            try {
                listener.onLog("AP1 SETUP attempt [$label]")
                val req = buildRtspRequest(
                    "SETUP", uri, null, ByteArray(0),
                    extra = listOf("Transport" to "RTP/AVP/UDP;unicast;interleaved=0-1;mode=record;$transport")
                )
                writeControl(req)
                val resp = readControlResponse(4000, lastCseq)
                checkCode(resp, "SETUP (AP1) [$label]")
                serverPort = 0
                controlPort = 0
                var timingPortRemote = 0
                for (opt in (resp.headers["transport"] ?: "").split(';')) {
                    val eq = opt.indexOf('=')
                    if (eq <= 0) continue
                    val k = opt.substring(0, eq).trim()
                    val v = opt.substring(eq + 1).trim().toIntOrNull() ?: 0
                    when (k) {
                        "server_port" -> serverPort = v
                        "control_port" -> controlPort = v
                        "timing_port" -> timingPortRemote = v
                    }
                }
                if (serverPort == 0) throw IOException("AP1 SETUP returned no server_port")
                if (controlPort == 0) controlPort = serverPort
                rtspSession = resp.headers["session"] ?: "1"
                listener.onLog("AP1 SETUP ok [$label]: server=$serverPort control=$controlPort timing=$timingPortRemote session=$rtspSession")
                return
            } catch (e: SocketTimeoutException) {
                lastError = e
                listener.onLog("AP1 SETUP [$label] timed out; reconnecting and trying next variant")
                closeAll()
                connectRtsp()
                sendOptions()
                sendAnnounce()
            } catch (e: Exception) {
                lastError = e
                listener.onLog("AP1 SETUP [$label] failed: ${e.message}")
                throw e
            }
        }
        throw IOException("AP1 SETUP timed out (tried 4 variants)", lastError)
    }

    private fun sendRecordAp1() {
        val rtpInfo = "seq=$seq;rtptime=${rtptime32()}"
        val req = buildRtspRequest(
            "RECORD", rtspUri(), null, ByteArray(0),
            extra = listOf(
                "Range" to "npt=0-",
                "RTP-Info" to rtpInfo,
                "Session" to rtspSession
            )
        )
        writeControl(req)
        checkCode(readControlResponse(expectedCseq = lastCseq), "RECORD (AP1)")
        listener.onLog("RECORD ok")
    }

    private fun connectRtsp() {
        val rnd = SecureRandom()
        sessionId = rnd.nextInt().toLong() and 0xFFFFFFFFL
        dacpId = java.lang.Long.toHexString(rnd.nextLong()).uppercase(Locale.US)
        activeRemote = rnd.nextLong() and 0xFFFFFFFFL
        sessionUuid = UUID.randomUUID().toString().uppercase(Locale.US)
        cseq.set(0)
        feedbackCseq = -1
        goodbyeCseq = -1
        serverPort = 0
        controlPort = 0
        eventPort = 0
        rtspSession = ""
        encryptAudio = false
        audioNonce = 0
        encBytesReceived = 0
        controlEncrypted = false
        ctrlSendCtr = 0
        ctrlRecvCtr = 0
        eventSendCtr = 0
        eventRecvCtr = 0
        framesSent = 0
        firstAudio = true
        seq = rnd.nextInt(65536)
        plainRxBuf.reset()

        listener.onLog("Connecting to ${device.name} (${device.host}:${device.port}) ...")
        val s = Socket()
        rtsp = s // before it connects, so that stop() can interrupt it
        checkRunning()
        network.bind(s)
        s.connect(InetSocketAddress(device.host, device.port), CONNECT_MS)
        s.tcpNoDelay = true
        s.soTimeout = 10000

        timingSock = DatagramSocket(0).also(network::bind)
        controlSock = DatagramSocket(0).also(network::bind)
        audioSock = DatagramSocket(0).also(network::bind)
        deviceAddress = InetAddress.getByName(device.host)
        // Larger UDP buffers reduce drops during Wi-Fi hiccups.
        try {
            audioSock!!.sendBufferSize = 512 * 1024
            controlSock!!.receiveBufferSize = 256 * 1024
            timingSock!!.receiveBufferSize = 256 * 1024
        } catch (_: Exception) {
        }
        // Asks Wi-Fi and the router to send these packets first.
        try {
            audioSock!!.trafficClass = TRAFFIC_CLASS
            controlSock!!.trafficClass = TRAFFIC_CLASS
            timingSock!!.trafficClass = TRAFFIC_CLASS
        } catch (_: Exception) {
        }
        wallMs0 = System.currentTimeMillis()
        elapsedNanos0 = android.os.SystemClock.elapsedRealtimeNanos()
        // HomePod probes the sender's UDP timing/control ports DURING SETUP;
        // start the responders now so SETUP doesn't wait 30s and fail.
        startUdpReaders()
        // The answers to those probes go through the send queue, so its threads have to run by now too.
        startTxThreads()
        listener.onLog("TCP connected, starting transient pairing")
        val sockLocal = s.localAddress.hostAddress ?: "?"
        val picked = pickLocalIp()
        preferredLocalIp = picked ?: sockLocal
        listener.onLog("Local address: socket=$sockLocal, picked=$preferredLocalIp")
    }

    private fun pairTransient() {
        setState(State.PAIRING)
        listener.onLog("POST /pair-setup (M1, transient)")
        val m1 = Tlv8.encode(
            listOf(
                Tlv8.METHOD to byteArrayOf(0),
                Tlv8.STATE to byteArrayOf(1),
                Tlv8.FLAGS to byteArrayOf(0x10)
            )
        )
        var resp = httpPost("/pair-setup", "application/octet-stream", m1)
        checkCode(resp, "/pair-setup M1")
        val m2 = Tlv8.decode(resp.body)
        if (m2.containsKey(Tlv8.ERROR)) throw RejectedException("Pairing rejected by device (error=${m2[Tlv8.ERROR]?.firstOrNull()})")
        val salt = m2[Tlv8.SALT] ?: throw IOException("Pairing response missing salt")
        val pubB = m2[Tlv8.PUBLIC_KEY] ?: throw IOException("Pairing response missing public key")

        val srp = AirplayCrypto.SrpClient()
        srp.start("3939")
        if (!srp.process(salt, pubB)) throw IOException("SRP parameter validation failed")

        val m3 = Tlv8.encode(
            listOf(
                Tlv8.STATE to byteArrayOf(3),
                Tlv8.PUBLIC_KEY to srp.publicA(),
                Tlv8.PROOF to srp.proofM1()
            )
        )
        resp = httpPost("/pair-setup", "application/octet-stream", m3)
        checkCode(resp, "/pair-setup M3")
        val m4 = Tlv8.decode(resp.body)
        if (m4.containsKey(Tlv8.ERROR)) throw RejectedException("Pairing PIN not accepted (error=${m4[Tlv8.ERROR]?.firstOrNull()})")
        val serverProof = m4[Tlv8.PROOF] ?: throw IOException("Pairing response missing server proof M2")
        if (!srp.verifyServerProof(serverProof)) throw IOException("Server SRP proof verification failed")

        val k = srp.sessionKey()
        controlOut = hkdfSha512("Control-Salt", "Control-Write-Encryption-Key", k, 32)
        controlIn = hkdfSha512("Control-Salt", "Control-Read-Encryption-Key", k, 32)
        eventIn = hkdfSha512("Events-Salt", "Events-Write-Encryption-Key", k, 32)
        eventOut = hkdfSha512("Events-Salt", "Events-Read-Encryption-Key", k, 32)
        audioKey = if (k.size > 32) k.copyOfRange(0, 32) else k
        audioNonce = 0
        encryptAudio = true
        listener.onLog("Transient pairing ok (M4)")
    }

    private fun ap2GetInfo() {
        val resp = sendAp2("GET", "/info", null, ByteArray(0))
        checkCode(resp, "GET /info")
        listener.onLog("GET /info ok")
    }

    private fun ap2SetupSession() {
        // Some receivers are picky about the SETUP body fields, URI form,
        // X-Apple-StreamID or X-Apple-HKP; try a matrix of variants.
        data class Variant(val uri: String, val streamId: Boolean, val minimalBody: Boolean, val hkp: Int?, val label: String)
        // Fast fallback: if the canonical variants get no reply, the receiver
        // probably wants legacy AirPlay 1; don't burn time on more variants.
        val variants = listOf(
            Variant(rtspUri(), true, false, null, "full fields rtsp://ip/id"),
            Variant(rtspUri(), true, true, null, "minimal fields rtsp://ip/id")
        )
        var lastError: Exception? = null
        for (v in variants) {
            try {
                val body = if (v.minimalBody) sessionSetupBodyMinimal() else sessionSetupBody()
                listener.onLog("SETUP session attempt [${v.label}] ${v.uri} (${body.size} bytes)")
                val resp = sendAp2(
                    "SETUP", v.uri, "application/x-apple-binary-plist", body,
                    streamId = v.streamId, hkp = v.hkp, timeoutMs = 4000
                )
                checkCode(resp, "SETUP session [${v.label}]")
                val root = Bplist.decode(resp.body) as? PValue.DictV
                eventPort = (root?.pairs?.firstOrNull { it.first == "eventPort" }?.second as? PValue.IntV)?.v?.toInt() ?: 0
                listener.onLog("SETUP session ok [${v.label}], eventPort=$eventPort")
                return
            } catch (e: SocketTimeoutException) {
                listener.onLog("SETUP [${v.label}] timed out; connection desynced, falling back to AirPlay 1")
                throw IOException("SETUP session timed out", e)
            } catch (e: Exception) {
                lastError = e
                listener.onLog("SETUP [${v.label}] failed: ${e.message}")
            }
        }
        throw IOException("SETUP session timed out (tried ${variants.size} variants)", lastError)
    }

    private fun sessionSetupBody(): ByteArray {
        return Bplist.encode(
            PValue.DictV(
                listOf(
                    "deviceID" to PValue.StrV(fakeMac),
                    "sessionUUID" to PValue.StrV(sessionUuid),
                    "timingPort" to PValue.IntV(timingSock!!.localPort.toLong()),
                    "timingProtocol" to PValue.StrV("NTP"),
                    "isMultiSelectAirPlay" to PValue.True,
                    "groupContainsGroupLeader" to PValue.False,
                    "macAddress" to PValue.StrV(fakeMac),
                    "model" to PValue.StrV("iPhone14,3"),
                    "name" to PValue.StrV("ZoscSync"),
                    "osBuildVersion" to PValue.StrV("20F66"),
                    "osName" to PValue.StrV("iPhone OS"),
                    "osVersion" to PValue.StrV("16.5"),
                    "senderSupportsRelay" to PValue.False,
                    "sourceVersion" to PValue.StrV("690.7.1"),
                    "statsCollectionEnabled" to PValue.False
                )
            )
        )
    }

    /** owntone-style minimal NTP session setup (works on most AirPlay 2 devices). */
    private fun sessionSetupBodyMinimal(): ByteArray {
        return Bplist.encode(
            PValue.DictV(
                listOf(
                    "deviceID" to PValue.StrV(fakeMac),
                    "sessionUUID" to PValue.StrV(sessionUuid),
                    "timingPort" to PValue.IntV(timingSock!!.localPort.toLong()),
                    "timingProtocol" to PValue.StrV("NTP")
                )
            )
        )
    }

    private fun openEventChannel() {
        if (eventPort == 0) {
            listener.onLog("Warning: device did not provide eventPort, continuing (some devices may reject)")
            return
        }
        val s = Socket()
        network.bind(s)
        s.connect(InetSocketAddress(device.host, eventPort), 5000)
        s.tcpNoDelay = true
        s.soTimeout = 2000
        eventSock = s
        listener.onLog("Event channel opened -> ${device.host}:$eventPort")
        eventThread = thread("event") { eventLoop(s) }
    }

    private fun ap2Record() {
        val resp = sendAp2("RECORD", rtspUri(), null, ByteArray(0))
        if (resp.code !in 200..299) listener.onLog("RECORD returned ${resp.code} (continuing)")
        else listener.onLog("RECORD ok")
    }

    private fun ap2SetupStream() {
        val stream = PValue.DictV(
            listOf(
                "audioFormat" to PValue.IntV(0x40000L),
                "audioMode" to PValue.StrV("default"),
                "controlPort" to PValue.IntV(controlSock!!.localPort.toLong()),
                "ct" to PValue.IntV(2),
                "isMedia" to PValue.True,
                "latencyMax" to PValue.IntV(latencyMode.max.toLong()),
                "latencyMin" to PValue.IntV(latencyMode.min.toLong()),
                "shk" to PValue.DataV(audioKey),
                "spf" to PValue.IntV(FRAMES_PER_PACKET.toLong()),
                "sr" to PValue.IntV(RATE.toLong()),
                "type" to PValue.IntV(0x60),
                "supportsDynamicStreamID" to PValue.False,
                "streamConnectionID" to PValue.IntV(sessionId)
            )
        )
        val body = Bplist.encode(PValue.DictV(listOf("streams" to PValue.ArrV(listOf(stream)))))
        val resp = sendAp2("SETUP", rtspUri(), "application/x-apple-binary-plist", body)
        checkCode(resp, "SETUP stream")
        val root = Bplist.decode(resp.body) as? PValue.DictV
        val streams = root?.pairs?.firstOrNull { it.first == "streams" }?.second as? PValue.ArrV
        val s0 = streams?.items?.firstOrNull() as? PValue.DictV
        serverPort = (s0?.pairs?.firstOrNull { it.first == "dataPort" }?.second as? PValue.IntV)?.v?.toInt() ?: 0
        controlPort = (s0?.pairs?.firstOrNull { it.first == "controlPort" }?.second as? PValue.IntV)?.v?.toInt() ?: serverPort
        if (serverPort == 0) throw IOException("SETUP stream returned no dataPort")
        listener.onLog("SETUP stream ok, dataPort=$serverPort controlPort=$controlPort")
    }

    private fun startStreaming() {
        checkRunning()
        setState(State.STREAMING)
        framesSent = 0
        firstAudio = true
        timelineRuns = false
        // Sound captured during the handshake is old. Starting with it would mean a burst of packets.
        ring.clear()
        // A connected UDP socket is a little cheaper per packet. Sending works without it too.
        try {
            val addr = deviceAddress ?: InetAddress.getByName(device.host)
            if (!audioSock!!.isConnected) {
                audioSock!!.connect(InetSocketAddress(addr, serverPort))
            }
        } catch (_: Exception) {
        }
        synchronized(volumeLock) {
            // Default to 25% on a fresh connection so users are not startled.
            if (pendingVolumeDb <= -999.0) pendingVolumeDb = pctToDbfs(initialVolume)
            volumeDirty = true
        }
        flushVolume()
        startPacer()
        startSyncTimer()
        startFeedback()
        startVolumeFlush()
        startDelayedSends()
        listener.onLog("Streaming: 44.1kHz 16bit stereo -> ${device.name} (prebuffer ${latencyFrames / RATE}.${(latencyFrames % RATE) * 10 / RATE}s)")
        listener.onStarted()
    }

    /**
     * Tells the speaker that the first sample is due one buffer length from now. Done right before that sample leaves,
     * so that the speaker gets its whole buffer.
     */
    private fun startTimeline() {
        startTs = ntp2ts(ntpNow(), RATE)
        timelineNanos = SystemClock.elapsedRealtimeNanos()
        timelineRuns = true
        try {
            sendSyncPacket(true)
        } catch (e: IOException) {
            listener.onLog("First clock packet failed: ${e.message}") // the next one follows in half a second
        }
    }

    private fun startVolumeFlush() {
        volumeFlushThread = thread("volume") {
            while (running) {
                try {
                    Thread.sleep(100)
                } catch (e: InterruptedException) {
                    break
                }
                flushVolume()
            }
        }
    }

    private fun flushVolume() {
        val db: Double
        synchronized(volumeLock) {
            if (!volumeDirty) return
            val now = System.currentTimeMillis()
            if (now - lastVolumeSentAt < 100) return
            volumeDirty = false
            lastVolumeSentAt = now
            db = pendingVolumeDb
        }
        try {
            sendVolume(db)
        } catch (e: Exception) {
            listener.onLog("Volume set failed: ${e.javaClass.simpleName}: ${e.message}")
            // mark dirty again so the flush thread retries
            synchronized(volumeLock) {
                volumeDirty = true
            }
        }
    }

    private fun pctToDbfs(pct: Double): Double =
        if (pct < 0.01) -144.0 else -30.0 + 0.3 * pct

    // ------------------------------------------------------------------
    // Control channel

    private fun rtspUri(): String = "rtsp://${preferredLocalIp ?: "127.0.0.1"}/$sessionId"

    private fun pickLocalIp(): String? {
        val devPrefix = device.host.substringBeforeLast('.')
        var fallback: String? = null
        try {
            val nets = NetworkInterface.getNetworkInterfaces() ?: return null
            for (n in nets) {
                if (!n.isUp || n.isLoopback) continue
                val addrs = n.inetAddresses
                while (addrs.hasMoreElements()) {
                    val a = addrs.nextElement()
                    if (a !is Inet4Address) continue
                    val ip = a.hostAddress ?: continue
                    if (ip.startsWith("$devPrefix.")) return ip
                    if (fallback == null && ip.startsWith("192.168.")) fallback = ip
                }
            }
        } catch (_: Exception) {
        }
        return fallback
    }

    private fun buildRtspRequest(
        method: String,
        uri: String,
        contentType: String?,
        body: ByteArray,
        extra: List<Pair<String, String>> = emptyList(),
        streamId: Boolean = false,
        hkp: Int? = null,
        number: Int = cseq.getAndIncrement()
    ): ByteArray {
        val sb = StringBuilder()
        lastCseq = number
        sb.append("$method $uri RTSP/1.0\r\n")
        sb.append("CSeq: $number\r\n")
        sb.append("User-Agent: AirPlay/550.10\r\n")
        sb.append("DACP-ID: $dacpId\r\n")
        sb.append("Active-Remote: $activeRemote\r\n")
        sb.append("Client-Instance: $dacpId\r\n")
        sb.append("X-Apple-Client-Name: ZoscSync\r\n")
        if (streamId) sb.append("X-Apple-StreamID: 1\r\n")
        if (hkp != null) sb.append("X-Apple-HKP: $hkp\r\n")
        for ((k, v) in extra) sb.append("$k: $v\r\n")
        if (contentType != null) sb.append("Content-Type: $contentType\r\n")
        if (body.isNotEmpty()) sb.append("Content-Length: ${body.size}\r\n")
        sb.append("\r\n")
        return sb.toString().toByteArray(Charsets.US_ASCII) + body
    }

    private fun httpPost(uri: String, contentType: String?, body: ByteArray): ControlResponse {
        val sb = StringBuilder()
        sb.append("POST $uri HTTP/1.1\r\n")
        lastCseq = cseq.getAndIncrement()
        sb.append("CSeq: $lastCseq\r\n")
        sb.append("User-Agent: AirPlay/550.10\r\n")
        sb.append("Connection: keep-alive\r\n")
        sb.append("X-Apple-HKP: 4\r\n")
        sb.append("DACP-ID: $dacpId\r\n")
        sb.append("Active-Remote: $activeRemote\r\n")
        sb.append("Client-Instance: $dacpId\r\n")
        sb.append("X-Apple-Client-Name: ZoscSync\r\n")
        if (contentType != null) sb.append("Content-Type: $contentType\r\n")
        sb.append("Content-Length: ${body.size}\r\n\r\n")
        writeControl(sb.toString().toByteArray(Charsets.US_ASCII) + body)
        return readControlResponse(expectedCseq = lastCseq)
    }

    private fun sendAp2(
        method: String,
        uri: String,
        contentType: String?,
        body: ByteArray,
        streamId: Boolean = method == "SETUP",
        hkp: Int? = null,
        timeoutMs: Int = 10000
    ): ControlResponse {
        val req = buildRtspRequest(method, uri, contentType, body, streamId = streamId, hkp = hkp)
        if (method == "SETUP" && com.zosc.oscsync.BuildConfig.DEBUG) {
            val hex = req.take(180).joinToString("") { "%02x".format(it) }
            listener.onLog("SETUP request first 180 bytes: $hex")
        }
        writeControl(req)
        return readControlResponse(timeoutMs, lastCseq)
    }

    private fun sendVolume(dbfs: Double) {
        val body = String.format(Locale.US, "volume: %.6f", dbfs).toByteArray(Charsets.US_ASCII)
        val extra = if (rtspSession.isNotEmpty()) listOf("Session" to rtspSession) else emptyList()
        val req = buildRtspRequest("SET_PARAMETER", rtspUri(), "text/parameters", body, extra = extra)
        writeControl(req)
    }

    private fun sendFeedback() {
        val sb = StringBuilder()
        sb.append("POST /feedback RTSP/1.0\r\n")
        val n = cseq.getAndIncrement()
        feedbackCseq = n
        sb.append("CSeq: $n\r\n")
        sb.append("User-Agent: AirPlay/550.10\r\n")
        sb.append("DACP-ID: $dacpId\r\n")
        sb.append("Active-Remote: $activeRemote\r\n")
        sb.append("Client-Instance: $dacpId\r\n")
        sb.append("Content-Length: 0\r\n\r\n")
        writeControl(sb.toString().toByteArray(Charsets.US_ASCII))
    }

    private fun writeControl(data: ByteArray) {
        synchronized(writeLock) {
            val out = rtsp!!.getOutputStream()
            if (controlEncrypted) {
                var off = 0
                while (off < data.size) {
                    val len = minOf(1024, data.size - off)
                    val lp = byteArrayOf((len and 0xFF).toByte(), ((len shr 8) and 0xFF).toByte())
                    val nonce = counterNonce8(ctrlSendCtr++)
                    val ct = chacha20Poly1305Encrypt(controlOut, nonce, data.copyOfRange(off, off + len), lp)
                    out.write(lp)
                    out.write(ct)
                    off += len
                }
            } else {
                out.write(data)
            }
            out.flush()
        }
    }

    private class ControlResponse(
        val code: Int,
        val headers: Map<String, String>,
        val body: ByteArray,
        val statusLine: String,
        val cseq: Int?
    )

    private fun readControlResponse(timeoutMs: Int = 10000, expectedCseq: Int? = null, quiet: Boolean = false): ControlResponse {
        checkRunning()
        rtsp!!.soTimeout = timeoutMs
        try {
            while (true) {
                val resp = parseControlResponse()
                if (resp != null) {
                    if (expectedCseq != null && resp.cseq != null && resp.cseq != expectedCseq) {
                        listener.onLog("Dropping stale response cseq=${resp.cseq} (expected $expectedCseq)")
                        continue
                    }
                    debugLog("readControlResponse returned code=${resp.code} body=${resp.body.size}B")
                    return resp
                }
                try {
                    fillPlainRx()
                    debugLog("readControlResponse: buffer=${plainRxBuf.size()}B")
                } catch (e: SocketTimeoutException) {
                    if (quiet) throw e
                    listener.onLog("Timed out waiting for a response, received $encBytesReceived encrypted bytes")
                    if (com.zosc.oscsync.BuildConfig.DEBUG) {
                    val cur = plainRxBuf.toByteArray()
                    val headEnd = findHeadEnd(cur)
                    val ascii = cur.take(300).joinToString("") { b ->
                        if (b.toInt() in 32..126) b.toInt().toChar().toString() else "."
                    }
                    listener.onLog("Timeout diag: plaintext=${cur.size} bytes, headEnd=$headEnd")
                    listener.onLog("Timeout diag (printable first 300): $ascii")
                    if (headEnd != null && headEnd > 0) {
                        listener.onLog(
                            "Timeout diag (response header): " +
                                String(cur, 0, minOf(headEnd, 600), Charsets.US_ASCII)
                        )
                    }
                    }
                    throw e
                }
            }
        } finally {
            rtsp!!.soTimeout = 10000
        }
    }

    private fun fillPlainRx() {
        if (controlEncrypted) {
            val frame = readEncryptedFrame()
            plainRxBuf.write(frame)
            if (plainRxBuf.size() > 1 shl 20) throw IOException("Control channel buffer too large")
        } else {
            val input = rtsp!!.getInputStream()
            var headEnd = findHeadEnd(plainRxBuf.toByteArray())
            if (headEnd == null) {
                var state = headState(plainRxBuf.toByteArray())
                while (state < 4) {
                    val b = input.read()
                    if (b < 0) throw HungUpException()
                    plainRxBuf.write(b)
                    state = when {
                        b == '\r'.code && (state == 0 || state == 2) -> state + 1
                        b == '\n'.code && (state == 1 || state == 3) -> state + 1
                        b == '\r'.code -> 1
                        else -> 0
                    }
                    if (plainRxBuf.size() > 1 shl 20) throw IOException("Control response too large")
                }
                headEnd = findHeadEnd(plainRxBuf.toByteArray()) ?: throw IOException("Control response header incomplete")
            }
            val contentLen = parseContentLength(
                String(plainRxBuf.toByteArray(), 0, headEnd, Charsets.US_ASCII)
            )
            val total = headEnd + 4 + contentLen
            while (plainRxBuf.size() < total) {
                val b = input.read()
                if (b < 0) throw IOException("Control connection closed")
                plainRxBuf.write(b)
            }
        }
    }

    private fun readEncryptedFrame(): ByteArray {
        val socket = rtsp!!
        val input = socket.getInputStream()
        // The caller's timeout only covers the wait for a frame. Giving up in the middle of one would lose its
        // first bytes and with them the rest of the encrypted stream.
        val first = input.read()
        if (first < 0) throw HungUpException()
        socket.soTimeout = 10000
        val lenData = try {
            byteArrayOf(first.toByte()) + readFully(input, 1)
        } catch (e: SocketTimeoutException) {
            throw IOException("a frame broke off", e)
        }
        encBytesReceived += 2
        val len = (lenData[0].toInt() and 0xFF) or ((lenData[1].toInt() and 0xFF) shl 8)
        debugLog("Received encrypted frame: plaintext length=$len")
        val ct = try {
            readFully(input, len + 16)
        } catch (e: SocketTimeoutException) {
            throw IOException("a frame broke off", e)
        }
        encBytesReceived += len + 16
        val nonce = counterNonce8(ctrlRecvCtr++)
        val pt = chacha20Poly1305Decrypt(controlIn, nonce, ct, lenData)
            ?: throw IOException("Control channel decryption failed")
        debugLog("Decrypted frame ok: ${pt.size} bytes")
        return pt
    }

    private fun readFully(input: InputStream, n: Int): ByteArray {
        val out = ByteArray(n)
        var off = 0
        while (off < n) {
            val r = input.read(out, off, n - off)
            if (r < 0) throw IOException("Connection closed")
            off += r
        }
        return out
    }

    private fun parseControlResponse(): ControlResponse? {
        val data = plainRxBuf.toByteArray()
        val headEnd = findHeadEnd(data) ?: return null
        debugLog("parseControlResponse: found response header, buffer=${data.size}B")
        val head = String(data, 0, headEnd, Charsets.US_ASCII)
        val lines = head.split("\r\n")
        if (lines.isEmpty()) return null
        val statusLine = lines[0]
        val parts = statusLine.split(" ")
        val code = parts.getOrNull(1)?.toIntOrNull() ?: return null
        val headers = HashMap<String, String>()
        for (i in 1 until lines.size) {
            val colon = lines[i].indexOf(':')
            if (colon > 0) {
                headers[lines[i].substring(0, colon).trim().lowercase(Locale.US)] =
                    lines[i].substring(colon + 1).trim()
            }
        }
        val contentLen = headers["content-length"]?.toIntOrNull() ?: 0
        val cseq = headers["cseq"]?.toIntOrNull()
        val total = headEnd + 4 + contentLen
        if (data.size < total) {
            listener.onLog("Parse: header complete but body incomplete (need $total, have ${data.size})")
            return null
        }
        val body = data.copyOfRange(headEnd + 4, total)
        val rem = data.copyOfRange(total, data.size)
        plainRxBuf.reset()
        plainRxBuf.write(rem)
        debugLog("parseControlResponse: consumed response code=$code body=${body.size}B remaining=${rem.size}B")
        return ControlResponse(code, headers, body, statusLine, cseq)
    }

    private fun debugLog(msg: String) {
        if (state == State.PAIRING || state == State.HANDSHAKE) {
            listener.onLog(msg)
        }
    }

    private fun findHeadEnd(data: ByteArray): Int? {
        for (i in 0 until data.size - 3) {
            if (data[i] == '\r'.code.toByte() && data[i + 1] == '\n'.code.toByte() &&
                data[i + 2] == '\r'.code.toByte() && data[i + 3] == '\n'.code.toByte()
            ) {
                return i
            }
        }
        return null
    }

    private fun headState(cur: ByteArray): Int {
        val tail = cur.copyOfRange(maxOf(0, cur.size - 3), cur.size)
        return when {
            tail.size >= 3 && tail[0] == '\r'.code.toByte() && tail[1] == '\n'.code.toByte() && tail[2] == '\r'.code.toByte() -> 3
            tail.size >= 2 && tail[0] == '\r'.code.toByte() && tail[1] == '\n'.code.toByte() -> 2
            tail.size >= 1 && tail[0] == '\r'.code.toByte() -> 1
            else -> 0
        }
    }

    private fun parseContentLength(head: String): Int {
        for (line in head.split("\r\n")) {
            if (line.startsWith("content-length:", ignoreCase = true)) {
                return line.substringAfter(':').trim().toIntOrNull() ?: 0
            }
        }
        return 0
    }

    private fun checkCode(resp: ControlResponse, step: String) {
        if (resp.code !in 200..299) {
            val hint = when (resp.code) {
                470 -> " (device requires PIN pairing)"
                403 -> " (rejected by device access control)"
                else -> ""
            }
            val message = "$step returned HTTP ${resp.code}$hint"
            throw if (hint.isEmpty()) IOException(message) else RejectedException(message)
        }
    }

    // ------------------------------------------------------------------
    // Event channel keep-alive

    private fun eventLoop(socket: Socket) {
        val input = socket.getInputStream()
        val plainBuf = ByteArrayOutputStream()
        val lenBytes = ByteArray(2)
        var lenHave = 0
        var ct: ByteArray? = null
        var ctHave = 0
        while (running) {
            try {
                if (ct == null) {
                    val r = input.read(lenBytes, lenHave, 2 - lenHave)
                    if (r < 0) break
                    lenHave += r
                    if (lenHave < 2) continue
                    val len = (lenBytes[0].toInt() and 0xFF) or ((lenBytes[1].toInt() and 0xFF) shl 8)
                    if (len > 4096) {
                        listener.onLog("Event frame length invalid len=$len, resetting event channel")
                        lenHave = 0
                        continue
                    }
                    ct = ByteArray(len + 16)
                    ctHave = 0
                    continue
                }
                val frame = ct!!
                val r = input.read(frame, ctHave, frame.size - ctHave)
                if (r < 0) break
                ctHave += r
                if (ctHave < frame.size) continue
                ct = null
                lenHave = 0
                val len = frame.size - 16
                val nonce = counterNonce8(eventRecvCtr)
                var pt = chacha20Poly1305Decrypt(eventIn, nonce, frame, lenBytes)
                if (pt == null) {
                    val swapped = chacha20Poly1305Decrypt(eventOut, nonce, frame, lenBytes)
                    val prevCtr = chacha20Poly1305Decrypt(eventIn, counterNonce8(eventRecvCtr - 1), frame, lenBytes)
                    val nextCtr = chacha20Poly1305Decrypt(eventIn, counterNonce8(eventRecvCtr + 1), frame, lenBytes)
                    listener.onLog(
                        "Event frame decryption failed len=$len ctr=$eventRecvCtr " +
                            "read=${swapped != null} ctr-1=${prevCtr != null} ctr+1=${nextCtr != null}"
                    )
                    when {
                        swapped != null -> {
                            listener.onLog("Event key direction reversed, swapped")
                            val t = eventIn
                            eventIn = eventOut
                            eventOut = t
                            pt = swapped
                        }
                        prevCtr != null -> {
                            listener.onLog("Event counter actually starts at -1")
                            pt = prevCtr
                        }
                        nextCtr != null -> {
                            listener.onLog("Event counter actually starts at +1")
                            eventRecvCtr++
                            pt = nextCtr
                        }
                        else -> {
                            listener.onLog("Cannot decrypt event frame, skipping")
                            continue
                        }
                    }
                }
                val out = pt ?: continue
                eventRecvCtr++
                plainBuf.write(out)
                if (plainBuf.size() > 1 shl 20) {
                    listener.onLog("Event channel plaintext buffer too large, disconnecting")
                    break
                }
                if (eventFrameCount < 5) {
                    eventFrameCount++
                    listener.onLog("Event frame decrypted ok len=$len")
                }
                while (true) {
                    val data = plainBuf.toByteArray()
                    val headEnd = findHeadEnd(data) ?: break
                    val head = String(data, 0, headEnd, Charsets.US_ASCII)
                    val contentLen = parseContentLength(head)
                    val total = headEnd + 4 + contentLen
                    if (data.size < total) break
                    var cseqLine: String? = null
                    for (line in head.split("\r\n")) {
                        if (line.startsWith("cseq:", ignoreCase = true)) {
                            cseqLine = line.substringAfter(':').trim()
                            break
                        }
                    }
                    val rem = data.copyOfRange(total, data.size)
                    plainBuf.reset()
                    plainBuf.write(rem)
                    sendEvent200(socket, cseqLine)
                }
            } catch (e: SocketTimeoutException) {
                // normal: keep partial bytes and continue
            } catch (e: IOException) {
                if (running) listener.onLog("Event channel closed: ${e.message}")
                break
            }
        }
    }

    private fun sendEvent200(socket: Socket, cseqLine: String?) {
        val sb = StringBuilder()
        sb.append("RTSP/1.0 200 OK\r\n")
        sb.append("Server: AirTunes/550.10\r\n")
        if (cseqLine != null) sb.append("CSeq: $cseqLine\r\n")
        sb.append("\r\n")
        val out = socket.getOutputStream()
        synchronized(writeLock) {
            val data = sb.toString().toByteArray(Charsets.US_ASCII)
            val ctr0 = eventSendCtr
            writeEncryptedFrames(out, eventOut, ctr0, data)
            eventSendCtr = ctr0 + (data.size + 1023) / 1024
        }
    }

    private fun writeEncryptedFrames(out: OutputStream, key: ByteArray, startCtr: Long, data: ByteArray) {
        var ctr = startCtr
        var off = 0
        while (off < data.size) {
            val len = minOf(1024, data.size - off)
            val lp = byteArrayOf((len and 0xFF).toByte(), ((len shr 8) and 0xFF).toByte())
            val nonce = counterNonce8(ctr++)
            val ct = chacha20Poly1305Encrypt(key, nonce, data.copyOfRange(off, off + len), lp)
            out.write(lp)
            out.write(ct)
            off += len
        }
        out.flush()
    }

    // ------------------------------------------------------------------
    // Streaming

    private fun startPacer() {
        pacerThread = thread("pacer") {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO)
            // Without a quarter of its buffer, a speaker still gets over most of what happens on Wi-Fi. It has to be more
            // than what is missing when a stall is only just too short to be noticed.
            val pacer = Pacer(RATE, FRAMES_PER_PACKET, spare = maxOf(latencyFrames / 4, Pacer.framesIn(STALL_NANOS * 4 / 3, RATE).toInt()))
            var nextSend = SystemClock.elapsedRealtimeNanos()
            var holes = 0L
            var padded = 0L
            var skipped = 0L
            var resyncs = 0L
            var lastSendAt = 0L
            var maxGapMs = 0
            var gapsOver20ms = 0L
            var lastStatsAt = SystemClock.elapsedRealtimeNanos()
            var cleanWindows = 0
            while (running) {
                val now = SystemClock.elapsedRealtimeNanos()
                if (now < nextSend) {
                    parkNanosPrecisely(nextSend)
                    continue
                }
                val late = now - nextSend
                if (timelineRuns && late > STALL_NANOS) {
                    // The whole app was held up. What the recorder has kept arrives in a moment, and shows how much is lost.
                    nextSend = now + STALL_NANOS / 3
                    resyncs++
                    continue
                }
                val take = pacer.take(ring.availableFrames(), behind(now))
                if (take == 0 && framesSent == 0L) {
                    // Waits for the first real sound instead of starting with silence.
                    nextSend = now + 1_000_000L
                    continue
                }
                if (!timelineRuns) {
                    startTimeline()
                    nextSend = now
                }
                if (behind(now) > MAX_BEHIND_S * RATE) {
                    listener.onLog("Held up for too long, starting over")
                    running = false
                    break
                }
                val quiet = readSound(take) && take == FRAMES_PER_PACKET
                if (take == FRAMES_PER_PACKET && pacer.skips(behind(now), quiet)) {
                    skipped++
                    nextSend += FRAMES_PER_PACKET * 1_000_000_000L / RATE
                    continue
                }
                // The timeline has no holes: what is missing is sent as silence.
                if (pacer.padding) padded++ else if (take < FRAMES_PER_PACKET && !pacer.filling) holes++
                try {
                    sendAudioPacket()
                } catch (e: Exception) {
                    listener.onLog("Audio send failed: ${e.message}")
                    running = false
                    break
                }
                nextSend += pacer.interval(ring.availableFrames(), behind(now), quiet)
                val t1 = SystemClock.elapsedRealtimeNanos()
                if (lastSendAt > 0) {
                    val gapMs = ((t1 - lastSendAt) / 1_000_000L).toInt()
                    if (gapMs > maxGapMs) maxGapMs = gapMs
                    if (gapMs > 20) gapsOver20ms++
                }
                lastSendAt = t1

                if (SystemClock.elapsedRealtimeNanos() - lastStatsAt > 10_000_000_000L) {
                    lastStatsAt = SystemClock.elapsedRealtimeNanos()
                    val overflow = ring.drainOverflowFrames()
                    val req = lossRequests.getAndSet(0)
                    val rt = lossRetransmits.getAndSet(0)
                    val miss = lossMisses.getAndSet(0)
                    val lp = lossPackets.getAndSet(0)
                    val rs = redSent.getAndSet(0)
                    val txd = txDrops.getAndSet(0)
                    val rskip = redSkipped.getAndSet(0)
                    val thr = lossThrottled.getAndSet(0)
                    if (lp >= 400) {
                        if (!lossStorm) {
                            lossStorm = true
                            listener.onLog("Packet loss too high, temporarily disabling redundancy to reduce link load")
                        }
                    } else if (lp < 100 && lossStorm) {
                        lossStorm = false
                        listener.onLog("Packet loss recovered, re-enabling redundancy")
                    }
                    if (!robustMode) {
                        if (lp >= 4 || req >= 2) {
                            if (!adaptiveRedundancy) {
                                adaptiveRedundancy = true
                                listener.onLog(
                                    "Packet loss detected, auto-enabled delayed redundancy (delay ${redundancyDelayNanos() / 1_000_000}ms)"
                                )
                            }
                            cleanWindows = 0
                        } else if (adaptiveRedundancy) {
                            cleanWindows++
                            if (cleanWindows >= 3) {
                                adaptiveRedundancy = false
                                listener.onLog("Network recovered, auto-disabled delayed redundancy")
                            }
                        }
                    }
                    val loss = if (req > 0) {
                        "$req reqs, retransmitted=$rt, missed=$miss, lost frames=$lp" +
                            (if (thr > 0) ", throttled=$thr" else "")
                    } else null
                    val redState = when {
                        lossStorm -> "storm-paused"
                        robustMode -> "manual"
                        adaptiveRedundancy -> "auto"
                        else -> "off"
                    }
                    listener.onLog(
                        String.format(
                            Locale.US,
                            "Audio pacing: reserve=%dms behind=%dms holes=%d padded=%d skipped=%d resyncs=%d gaps>20ms=%d maxGap=%dms overflow=%d txDrops=%d redundancy=%s%s%s%s",
                            ring.availableFrames() * 1000 / RATE, behind(t1) * 1000 / RATE, holes, padded, skipped, resyncs, gapsOver20ms, maxGapMs, overflow, txd,
                            redState,
                            if (loss != null) " loss[$loss]" else "",
                            if (rs > 0) " redundancySent=$rs" else "",
                            if (rskip > 0) " redundancySkipped=$rskip" else ""
                        )
                    )
                    holes = 0
                    padded = 0
                    skipped = 0
                    resyncs = 0
                    gapsOver20ms = 0
                    maxGapMs = 0
                }
                parkNanosPrecisely(nextSend)
            }
        }
    }

    /** Sleep until targetNanos with sub-millisecond accuracy (park + short busy wait). */
    private fun parkNanosPrecisely(targetNanos: Long) {
        var remaining = targetNanos - SystemClock.elapsedRealtimeNanos()
        while (remaining > 300_000L) {
            LockSupport.parkNanos(remaining - 200_000L)
            remaining = targetNanos - SystemClock.elapsedRealtimeNanos()
        }
        while (remaining > 0L) {
            remaining = targetNanos - SystemClock.elapsedRealtimeNanos()
        }
    }

    private fun startSyncTimer() {
        syncThread = thread("sync") {
            while (running) {
                // Tells the speaker twice per second which sample belongs to which moment.
                try {
                    Thread.sleep(500)
                } catch (e: InterruptedException) {
                    break
                }
                if (running && timelineRuns) {
                    try {
                        sendSyncPacket(false)
                    } catch (_: Exception) {
                    }
                }
            }
        }
    }

    private fun startFeedback() {
        feedbackThread = thread("feedback") {
            while (running) {
                val interval = if (airplay2) feedbackMs else FEEDBACK_AP1_MS
                try {
                    Thread.sleep(interval)
                } catch (e: InterruptedException) {
                    break
                }
                if (running) {
                    try {
                        sendFeedback()
                    } catch (_: Exception) {
                    }
                }
            }
        }
    }

    private fun startUdpReaders() {
        udpControlThread = thread("udp-control", ::udpControlLoop)
        udpTimingThread = thread("udp-timing", ::udpTimingLoop)
    }

    private fun udpControlLoop() {
        val sock = controlSock ?: return
        sock.soTimeout = 500
        val buf = ByteArray(65536)
        while (running) {
            try {
                val p = DatagramPacket(buf, buf.size)
                sock.receive(p)
                handleControlDatagram(p)
            } catch (e: SocketTimeoutException) {
                // normal
            } catch (e: IOException) {
                if (controlSock !== sock) break // socket replaced by a new session
                if (running) {
                    try {
                        Thread.sleep(500)
                    } catch (ie: InterruptedException) {
                        break
                    }
                }
            }
        }
    }

    private fun handleControlDatagram(dg: DatagramPacket) {
        val data = dg.data
        val size = dg.length
        if (size < 8) return
        val type = data[1].toInt() and 0x7F
        if (type != 0x55) return
        lossRequests.incrementAndGet()
        val lostSeq = ((data[4].toInt() and 0xFF) shl 8) or (data[5].toInt() and 0xFF)
        val lostCount = ((data[6].toInt() and 0xFF) shl 8) or (data[7].toInt() and 0xFF)
        lossPackets.addAndGet(lostCount.toLong())
        for (i in 0 until lostCount) {
            val s = (lostSeq + i) and 0xFFFF
            val slot = s and (BACKLOG_SIZE - 1)
            val now = SystemClock.elapsedRealtimeNanos()
            // The speaker repeats its requests. Answering the same one twice within 100 ms only adds traffic.
            if (now - lastReplyAt[slot] < 100_000_000L) {
                lossThrottled.incrementAndGet()
                continue
            }
            // At most 15 answers per 100 ms, so that a bad moment does not fill up the network.
            if (now - replyWindowStart > 100_000_000L) {
                replyWindowStart = now
                replyWindowCount = 0
            }
            if (replyWindowCount >= 15) {
                lossThrottled.incrementAndGet()
                continue
            }
            val pkt: ByteArray?
            synchronized(backlogLock) {
                pkt = if (backlogSeq[slot] == s) backlog[slot] else null
            }
            if (pkt != null) {
                val resp = ByteArray(4 + pkt.size)
                resp[0] = 0x80.toByte()
                resp[1] = 0xD6.toByte()
                resp[2] = ((s shr 8) and 0xFF).toByte()
                resp[3] = (s and 0xFF).toByte()
                System.arraycopy(pkt, 0, resp, 4, pkt.size)
                enqueueCtrl(resp, controlSock, dg.address, dg.port)
                lastReplyAt[slot] = now
                replyWindowCount++
                lossRetransmits.incrementAndGet()
            } else {
                lossMisses.incrementAndGet()
            }
        }
    }

    /** Sends the delayed copies when they are due. */
    private fun startDelayedSends() {
        delayedThread = thread("redundancy") {
            while (running) {
                var item: DelayedSend? = null
                val now = SystemClock.elapsedRealtimeNanos()
                synchronized(delayedLock) {
                    if (delayedSends.isNotEmpty() && delayedSends.first().dueNanos <= now) {
                        item = delayedSends.removeFirst()
                    }
                }
                if (item != null) {
                    if (now > item.usefulUntilNanos) {
                        redSkipped.incrementAndGet()
                        continue
                    }
                    try {
                        val sock = item.sock ?: continue
                        if (sock.isConnected) {
                            sock.send(DatagramPacket(item.data, item.data.size))
                        } else if (item.addr != null) {
                            sock.send(DatagramPacket(item.data, item.data.size, item.addr, item.port))
                        }
                        redSent.incrementAndGet()
                    } catch (_: Exception) {
                    }
                    continue
                }
                try {
                    Thread.sleep(20)
                } catch (e: InterruptedException) {
                    break
                }
            }
        }
    }

    private fun enqueueDelayed(
        data: ByteArray,
        sock: DatagramSocket?,
        addr: InetAddress?,
        port: Int,
        delayNanos: Long
    ) {
        if (sock == null) return
        val now = SystemClock.elapsedRealtimeNanos()
        val useful = if (sock === audioSock) {
            now + latencyFrames * 1_000_000_000L / RATE - 50_000_000L
        } else {
            now + 5_000_000_000L
        }
        synchronized(delayedLock) {
            delayedSends.addLast(
                DelayedSend(data, sock, addr, port, now + delayNanos, useful)
            )
        }
    }

    private fun enqueueCtrl(data: ByteArray, sock: DatagramSocket?, addr: InetAddress?, port: Int) {
        if (sock == null) return
        synchronized(ctrlTxLock) {
            ctrlTxQueue.addLast(TxItem(data, sock, addr, port, Long.MAX_VALUE))
        }
    }

    /** Threads that do the actual sending, so that a blocked socket holds up nothing else. */
    private fun startTxThreads() {
        if (audioTxThread == null || !audioTxThread!!.isAlive) {
            audioTxThread = thread("audio-tx") { txLoop(audioTxQueue, audioTxLock) }
        }
        if (ctrlTxThread == null || !ctrlTxThread!!.isAlive) {
            ctrlTxThread = thread("ctrl-tx") { txLoop(ctrlTxQueue, ctrlTxLock) }
        }
    }

    private fun txLoop(queue: java.util.ArrayDeque<TxItem>, lock: Any) {
        while (running) {
            var item: TxItem? = null
            synchronized(lock) {
                if (queue.isNotEmpty()) item = queue.removeFirst()
            }
            if (item != null) {
                if (SystemClock.elapsedRealtimeNanos() > item.usefulUntilNanos) continue
                try {
                    val sock = item.sock ?: continue
                    if (sock.isConnected) {
                        sock.send(DatagramPacket(item.data, item.data.size))
                    } else if (item.addr != null) {
                        sock.send(DatagramPacket(item.data, item.data.size, item.addr, item.port))
                    }
                } catch (_: Exception) {
                }
                continue
            }
            try {
                Thread.sleep(5)
            } catch (e: InterruptedException) {
                break
            }
        }
    }

    /** How much later the copy is sent. Less than the speaker buffers, or it would come too late to be played. */
    private fun redundancyDelayNanos(): Long = when (latencyMode) {
        LatencyMode.ULTRA -> 40_000_000L
        LatencyMode.LOW -> 100_000_000L
        LatencyMode.STABLE -> 200_000_000L
        LatencyMode.SAFE -> 1_000_000_000L
    }

    private fun udpTimingLoop() {
        val sock = timingSock ?: return
        sock.soTimeout = 500
        val buf = ByteArray(64)
        while (running) {
            try {
                val p = DatagramPacket(buf, buf.size)
                sock.receive(p)
                handleTimingDatagram(p)
            } catch (e: SocketTimeoutException) {
                // normal
            } catch (e: IOException) {
                if (timingSock !== sock) break // socket replaced by a new session
                if (running) {
                    try {
                        Thread.sleep(500)
                    } catch (ie: InterruptedException) {
                        break
                    }
                }
            }
        }
    }

    private fun handleTimingDatagram(dg: DatagramPacket) {
        val data = dg.data
        if (dg.length < 32) return
        if (timingProbes.getAndIncrement() == 0L) listener.onLog("Timing probe received from ${dg.address.hostAddress}")
        val now = ntpNow()
        val resp = ByteArray(32)
        resp[0] = data[0]
        resp[1] = 0xD3.toByte()
        resp[2] = 0
        resp[3] = 7
        System.arraycopy(data, 24, resp, 8, 8) // reftime = request sendtime
        putU32(resp, 16, (now ushr 32) and 0xFFFFFFFFL)
        putU32(resp, 20, now and 0xFFFFFFFFL)
        putU32(resp, 24, (now ushr 32) and 0xFFFFFFFFL)
        putU32(resp, 28, now and 0xFFFFFFFFL)
        enqueueCtrl(resp, timingSock, dg.address, dg.port)
    }

    /** How many frames more should have been sent by now. */
    private fun behind(now: Long): Int =
        if (timelineRuns) (Pacer.framesIn(now - timelineNanos, RATE) - framesSent).coerceIn(-MAX_BEHIND_S * 2L * RATE, MAX_BEHIND_S * 2L * RATE).toInt() else 0

    /** Fills the next packet with [frames] of captured sound and then with silence. Returns whether it is all silence. */
    private fun readSound(frames: Int): Boolean {
        val got = ring.read(audioFrames, frames)
        java.util.Arrays.fill(audioFrames, got * CHANNELS, audioFrames.size, 0.toShort())
        return audioFrames.all { it.toInt() == 0 }
    }

    /** Sends what [readSound] has prepared. */
    private fun sendAudioPacket() {
        val hdr = audioWire
        hdr[0] = 0x80.toByte()
        hdr[1] = if (firstAudio) 0xE0.toByte() else 0x60.toByte()
        hdr[2] = ((seq shr 8) and 0xFF).toByte()
        hdr[3] = (seq and 0xFF).toByte()
        putU32(hdr, 4, rtptime32())
        putU32(hdr, 8, sessionId)

        var wireLen: Int
        if (encryptAudio) {
            val payloadLen = AlacFrame.encode(audioFrames, audioWire, 12)
            val aad = hdr.copyOfRange(4, 12)
            val nonce = counterNonce8(audioNonce++)
            val ct = chacha20Poly1305Encrypt(audioKey, nonce, audioWire.copyOfRange(12, 12 + payloadLen), aad)
            System.arraycopy(ct, 0, audioWire, 12, ct.size)
            System.arraycopy(nonce, 0, audioWire, 12 + ct.size, nonce.size)
            wireLen = ct.size + nonce.size
        } else {
            wireLen = encodeL16(audioFrames, audioWire, 12)
        }
        val total = 12 + wireLen
        val pkt = audioWire.copyOf(total)
        val sock = audioSock ?: return
        // After this moment the speaker has already played past the packet, and it is dropped instead of sent.
        val usefulUntil = SystemClock.elapsedRealtimeNanos() +
            latencyFrames * 1_000_000_000L / RATE - 50_000_000L
        synchronized(audioTxLock) {
            if (audioTxQueue.size >= AUDIO_TX_MAX) {
                // Full: the oldest one goes. The speaker can still ask for it.
                audioTxQueue.removeFirst()
                txDrops.incrementAndGet()
            }
            audioTxQueue.addLast(TxItem(pkt, sock, deviceAddress, serverPort, usefulUntil))
        }
        synchronized(backlogLock) {
            backlog[seq and (BACKLOG_SIZE - 1)] = pkt
            backlogSeq[seq and (BACKLOG_SIZE - 1)] = seq
        }
        // The copy, see enqueueDelayed.
        if ((robustMode || adaptiveRedundancy) && !lossStorm) {
            enqueueDelayed(pkt, audioSock, deviceAddress, serverPort, redundancyDelayNanos())
        }
        firstAudio = false
        seq = (seq + 1) and 0xFFFF
        framesSent += FRAMES_PER_PACKET
    }

    private fun encodeL16(frames: ShortArray, out: ByteArray, off: Int): Int {
        var i = 0
        var p = off
        for (s in frames) {
            out[p++] = ((s.toInt() shr 8) and 0xFF).toByte()
            out[p++] = (s.toInt() and 0xFF).toByte()
        }
        return frames.size * 2
    }

    private fun sendSyncPacket(first: Boolean) {
        if (serverPort == 0 || controlPort == 0) return
        val sent = framesSent // once for both: another thread goes on counting
        val curNtp = ts2ntp(startTs + sent, RATE)
        val now = (latencyFrames + sent) and 0xFFFFFFFFL
        val pkt = ByteArray(20)
        pkt[0] = if (first) 0x90.toByte() else 0x80.toByte()
        pkt[1] = 0xD4.toByte()
        pkt[2] = 0
        pkt[3] = 7
        putU32(pkt, 4, (now - latencyFrames) and 0xFFFFFFFFL)
        putU32(pkt, 8, (curNtp ushr 32) and 0xFFFFFFFFL)
        putU32(pkt, 12, curNtp and 0xFFFFFFFFL)
        putU32(pkt, 16, now)
        val addr = deviceAddress ?: InetAddress.getByName(device.host)
        controlSock!!.send(DatagramPacket(pkt, pkt.size, addr, controlPort))
    }

    private fun rtptime32(): Long = (latencyFrames + framesSent) and 0xFFFFFFFFL

    private fun ntpNow(): Long {
        // Monotonic high-resolution clock anchored to wall time at connect:
        // microsecond precision without wall-clock jumps.
        val us = wallMs0 * 1000L + (android.os.SystemClock.elapsedRealtimeNanos() - elapsedNanos0) / 1000L
        val sec = us / 1_000_000L
        val frac = us % 1_000_000L
        return ((sec + 0x83AA7E80L) shl 32) or ((frac shl 32) / 1_000_000L)
    }

    private fun ntp2ts(ntp: Long, rate: Int): Long = ((ntp ushr 16) * rate.toLong()) ushr 16

    private fun ts2ntp(ts: Long, rate: Int): Long {
        val v = java.math.BigInteger.valueOf(ts)
            .shiftLeft(16)
            .divide(java.math.BigInteger.valueOf(rate.toLong()))
            .shiftLeft(16)
        return v.toLong()
    }

    private fun putU32(dst: ByteArray, off: Int, v: Long) {
        dst[off] = ((v shr 24) and 0xFF).toByte()
        dst[off + 1] = ((v shr 16) and 0xFF).toByte()
        dst[off + 2] = ((v shr 8) and 0xFF).toByte()
        dst[off + 3] = (v and 0xFF).toByte()
    }

    // ------------------------------------------------------------------

    private fun setState(s: State) {
        state = s
        listener.onState(s)
    }

    /** Starts a thread of this session. When the session ends, its sockets close under it, and then exceptions mean nothing. */
    private fun thread(name: String, work: () -> Unit) = Thread({
        try {
            work()
        } catch (e: Exception) {
            if (running) listener.onLog("$name: $e")
        }
    }, "raop-$name").also { it.start() }

    private fun closeAll() {
        synchronized(delayedLock) {
            delayedSends.clear()
        }
        synchronized(audioTxLock) {
            audioTxQueue.clear()
        }
        synchronized(ctrlTxLock) {
            ctrlTxQueue.clear()
        }
        try {
            rtsp?.close()
        } catch (_: Exception) {
        }
        try {
            eventSock?.close()
        } catch (_: Exception) {
        }
        try {
            audioSock?.close()
        } catch (_: Exception) {
        }
        try {
            controlSock?.close()
        } catch (_: Exception) {
        }
        try {
            timingSock?.close()
        } catch (_: Exception) {
        }
    }

    private fun interruptThreads() {
        for (t in listOf(sessionThread, pacerThread, syncThread, feedbackThread, volumeFlushThread, udpControlThread, udpTimingThread, eventThread, delayedThread, audioTxThread, ctrlTxThread)) {
            t?.interrupt()
        }
    }
}
