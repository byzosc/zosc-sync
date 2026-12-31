package com.zosc.oscsync.hub

import com.zosc.oscsync.audio.PhoneOutput
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.net.InetAddress
import java.util.Base64
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

class PhoneSpeakerTest {
    private val packet by lazy {
        requireNotNull(javaClass.getResourceAsStream("/homesound-desktop.json")).bufferedReader().use { it.readText() }
    }
    private val pcm by lazy { Base64.getDecoder().decode(JSONObject(packet).getString("pcm")) }
    private val first = """{"phase":"on","host":{"id":"hub"},"receivers":[]}"""
    private val on = """{"phase":"on","host":{"id":"hub"},"listener":"abcd1234","receivers":[{"id":"abcd1234","name":"A","on":true,"volume":25}]}"""
    private val off = on.replace("true","false")

    private class Memory : SpeakerOutput {
        var starts = 0
        var stops = 0
        @Volatile var queue: TimedAudio? = null
        override fun start(audio: TimedAudio, failed: () -> Unit) { starts++; queue = audio }
        override fun stop() { stops++; queue = null }
    }

    private fun reply(t: Long, delta: Long = 2000) =
        JSONObject().put("clock", t).put("t2", t + delta + 100).put("t3", t + delta + 100).toString()

    private fun active(out: Memory): SpeakerSession {
        val s = SpeakerSession("hub", out, {}, { fail("unexpected output failure") })
        assertEquals("listen", s.read(first, 1_000))
        assertEquals("clock 2000", s.read(on, 2_000))
        s.read(reply(2_000), 2_200)
        s.read(packet, 4_000)
        assertEquals(0, out.starts)
        assertEquals("clock 202000", s.read(on, 202_000))
        s.read(reply(202_000), 202_200)
        return s
    }

    @Test fun readsBothDesktopEncodersAtTheIntendedTimeAndGain() {
        val q = TimedAudio()
        q.sync(2000.0, 2_000)
        val j = JSONObject(packet)
        assertTrue(q.offer(j.getLong("stream"), j.getLong("frame"), j.getLong("at"), pcm, 4_000))
        val data = ShortArray(96)
        q.render(49_000, data, 48000)
        assertTrue(data.all { it.toInt() == 0 })
        q.render(50_000, data, 48000)
        assertEquals(6000, data[0].toInt())
        assertEquals(-5000, data[1].toInt())
        q.clear()
        q.render(51_000, data, 48000)
        assertTrue(data.all { it.toInt() == 0 })
    }

    @Test fun noAudioBeforeTwoProbesAndSelection() {
        val out = Memory()
        val s = active(out)
        val due = JSONObject(packet).put("at", 252000).toString()
        s.read(off, 203_000)
        s.read(due, 204_000)
        assertEquals(0, out.starts)
        s.read(on, 205_000)
        s.read(due, 206_000)
        val q = out.queue!!
        s.read(JSONObject(due).put("pcm", "!".repeat(1880)).toString(), 207_000)
        assertEquals(1, q.queued)
        assertEquals(1, out.starts)
        val data = ShortArray(10)
        q.render(250_000, data, 48000)
        assertEquals(6000, data[0].toInt())
        s.read("""{"flush":true}""", 251_000)
        assertEquals(0, q.queued)
        assertEquals(1, out.stops)
        s.close()
    }

    @Test fun pauseDeselectAndCalibrationSilenceTheOldQueue() {
        for (blocked in listOf(off, on.replace("\"phase\":\"on\"", "\"phase\":\"off\""),
            JSONObject(on).put("mute", true).toString(), JSONObject(on).put("calibration", "running").toString())) {
            val out = Memory()
            val s = active(out)
            val due = JSONObject(packet).put("at", 252000).toString()
            s.read(due, 204_000)
            val q = out.queue!!
            s.read(blocked, 205_000)
            s.read(due, 206_000)
            assertEquals(0, q.queued)
            assertNull(out.queue)
            assertEquals(1, out.starts)
        }
    }

    @Test fun waitingRevocationHostOrRegistrationChangeEndTheSession() {
        for (bad in listOf("""{"phase":"waiting"}""", """{"bye":true}""", first, on.replace("hub","other"),
            on.replace("abcd1234","efef1234"), on.replace("true","1"))) {
            val out = Memory()
            val s = active(out)
            val due = JSONObject(packet).put("at", 252000).toString()
            s.read(due, 204_000)
            val q = out.queue!!
            try { s.read(bad, 205_000); fail("stale registration") } catch (_: IOException) { }
            s.read(on, 206_000)
            s.read(due, 207_000)
            assertEquals(0, q.queued)
            assertNull(out.queue)
        }
    }

    @Test fun rejectsDuplicateProbesAndSurvivesOneSlowWifiReply() {
        val c = SpeakerClock()
        for (t in listOf(1000L, 201000L)) {
            c.probe(t)
            assertTrue(c.reply(t, t+1000, t+1000, t+2000))
            assertFalse(c.reply(t, t+1000, t+1000, t+2000))
        }
        val t = 2_001_000L
        c.probe(t)
        assertTrue(c.reply(t, t+1000, t+1000, t+58000))
        assertEquals(0.0, c.offset!!, 0.01)
        assertTrue(c.expire(t + 3_060_000))
        assertNull(c.offset)
    }

    @Test fun fastConfirmationOfSlowFirstProbeCanStartTheFirstPacket() {
        val out = Memory()
        val s = SpeakerSession("hub", out, {}, { fail("unexpected output failure") })
        s.read(first, 1_000)
        assertEquals("clock 2000", s.read(on, 2_000))
        s.read(reply(2_000), 60_000)
        val due = JSONObject(packet).put("at", 252000).toString()
        s.read(due, 62_000)
        assertEquals(0, out.starts)
        assertEquals("clock 202000", s.read(on, 202_000))
        s.read(reply(202_000), 202_200)
        s.read(due, 204_000)
        assertEquals(1, out.starts)
        val samples = ShortArray(80)
        out.queue!!.render(250_000, samples, 48000)
        assertTrue(samples.any { it.toInt() != 0 })
    }

    @Test fun contradictoryClocksStillRequireFreshConfirmation() {
        val clock = SpeakerClock()
        for (t in listOf(1_000L, 201_000L, 401_000L, 601_000L)) {
            clock.probe(t)
            val host = t + if (t == 1_000L) 100 else 30_100
            clock.reply(t, host, host, t + 200)
            if (t < 601_000L) assertNull(clock.offset)
        }
        assertEquals(30_000.0, clock.offset!!, 0.01)
        clock.probe(801_000)
        assertFalse(clock.reply(801_000, 801_100, 801_100, 801_200))
        assertNull(clock.offset)
    }

    @Test fun continuousPacketsHaveNoArtificialZerosAtDeviceRate() {
        val q = TimedAudio()
        val data = ByteArray(TimedAudio.BYTES) { 1 }
        val start = 1_000_000L
        q.sync(0.0, start - 10_000)
        repeat(360) {
            val frame = it * 352L
            assertTrue(q.offer(1, frame, start + frame * 1_000_000 / 44100, data, start - 5_000))
        }
        for (chunk in 0 until 540) {
            val samples = ShortArray(480)
            q.render(start + chunk * 5_000L, samples, 48000)
            assertTrue("unexpected gap in chunk $chunk", samples.all { it.toInt() == 257 })
        }
    }

    @Test fun clockCorrectionDoesNotSeekWhileDeviceTimeAdvancesNormally() {
        val q = TimedAudio()
        val data = java.nio.ByteBuffer.allocate(TimedAudio.BYTES).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        repeat(352) { i -> repeat(2) { data.putShort((i + 1).toShort()) } }
        q.sync(0.0, 990_000)
        assertTrue(q.offer(1, 0, 1_000_000, data.array(), 990_000))
        val samples = ShortArray(128)
        q.render(1_000_000, samples, 44100)
        q.sync(1_600.0, 1_001_400)
        q.render(1_001_451, samples, 44100)
        assertEquals(65.0, samples[0].toDouble(), 1.0)
        q.sync(-1_200.0, 1_002_900)
        q.render(1_002_902, samples, 44100)
        assertEquals(129.0, samples[0].toDouble(), 2.0)
        q.render(1_050_000, samples, 44100)
        assertTrue(samples.all { it.toInt() == 0 })
    }

    @Test fun independentPacketsLeaveSilenceInGapsAndExpire() {
        val q = TimedAudio()
        q.sync(0.0, 1_000)
        assertTrue(q.offer(1, 0, 50_000, pcm, 2_000))
        assertFalse(q.offer(1, 0, 50_000, pcm, 3_000))
        assertTrue(q.offer(1, 704, 65_964, pcm, 4_000))
        val data = ShortArray(80)
        q.render(60_000, data, 44100)
        assertTrue(data.all { it.toInt() == 0 })
        q.render(65_964, data, 44100)
        assertEquals(6000, data[0].toInt())
        assertTrue(q.offer(2, 0, 100_000, pcm, 70_000))
        assertEquals(1, q.queued)
        q.render(3_010_000, data, 44100)
        assertEquals(0, q.queued)
        assertTrue(data.all { it.toInt() == 0 })
    }

    @Test fun presentationUsesTheNextWrittenFrame() {
        assertEquals(1_010_000L, PhoneOutput.presentationUs(1_000_000_000, 480, 960, 1_003_000_000))
        assertNull(PhoneOutput.presentationUs(1_000_000_000, 960, 480, 1_003_000_000))
        assertNull(PhoneOutput.presentationUs(1_000_000_000, 0, 480, 1_800_000_000))
    }

    @Test fun loopbackRoutesAFrameOnlyAfterSelectionAndStopsOnRevocation() {
        FakeHost().use { host ->
            val memory = Memory()
            val events = LinkedBlockingQueue<Listening>()
            val client = PhoneSpeaker(InetAddress.getLoopbackAddress().hostAddress!!, host.port, "hub",
                "b".repeat(32), "Phone", {}, memory) { events.add(it) }
            val thread = client.start()
            try {
                host.next().use { peer ->
                    peer.pump()
                    peer.say(first)
                    assertEquals("listen", peer.command())
                    peer.say(off)
                    assertEquals(Listening.READY, events.poll(2, TimeUnit.SECONDS))
                    fun sync() {
                        val probe = peer.command().substringAfter("clock ").toLong()
                        val timestamp = System.nanoTime() / 1000
                        peer.say(JSONObject().put("clock", probe).put("t2", timestamp).put("t3", timestamp).toString())
                    }
                    sync()
                    Thread.sleep(250)
                    peer.say(on)
                    assertEquals(Listening.SYNCING, events.poll(2, TimeUnit.SECONDS))
                    sync()
                    peer.say(JSONObject(packet).put("at", System.nanoTime() / 1000 + 200_000).toString())
                    assertEquals(Listening.RECEIVING, events.poll(2, TimeUnit.SECONDS))
                    val queue = memory.queue!!
                    assertEquals(1, queue.queued)
                    peer.say("""{"phase":"waiting"}""")
                    assertEquals(Listening.FAILED, events.poll(2, TimeUnit.SECONDS))
                    assertNull(memory.queue)
                    assertEquals(0, queue.queued)
                    assertEquals(0, peer.pcm.size())
                }
            } finally { client.stop(); thread.join(2000) }
        }
    }

    @Test fun loopbackRegistersSilentlyAndLeavesWithoutTurningOffTheHost() {
        FakeHost().use { host ->
            val memory = Memory()
            val events = LinkedBlockingQueue<Listening>()
            val client = PhoneSpeaker(InetAddress.getLoopbackAddress().hostAddress!!, host.port, "hub",
                "a".repeat(32), "Phone", {}, memory) { events.add(it) }
            val thread = client.start()
            try {
                host.next().use { peer ->
                    assertEquals(0, peer.rate)
                    peer.pump()
                    peer.say("""{"phase":"waiting"}""")
                    assertEquals(Listening.WAITING, events.poll(2, TimeUnit.SECONDS))
                    assertTrue(peer.commands.isEmpty())
                    peer.say(first)
                    assertEquals("listen", peer.command())
                    peer.say(off)
                    assertEquals(Listening.READY, events.poll(2, TimeUnit.SECONDS))
                    assertTrue(peer.command().startsWith("clock "))
                    peer.say(packet)
                    client.stop()
                    thread.join(2000)
                    assertFalse(thread.isAlive)
                    assertTrue(peer.commands.none { it == "off" || it.startsWith("receiver ") })
                    assertEquals(0, memory.starts)
                }
            } finally { client.stop() }
        }
    }
}
