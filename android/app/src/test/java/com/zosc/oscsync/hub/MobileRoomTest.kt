package com.zosc.oscsync.hub

import java.io.File
import java.net.InetAddress
import java.util.Base64
import java.util.UUID
import kotlin.math.max
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.json.JSONArray

/** Opt-in, loopback only. The two mobile test runners and an isolated host share a Mac. */
class MobileRoomTest {
    /** With an iOS sink, start with two or three selected outputs. No audio devices. */
    @Test fun sourceReplayOnDesktop() {
        val port = System.getenv("HOMESOUND_SOURCE_PORT")?.toIntOrNull() ?: 0
        assumeTrue(port in 1025..65535)
        val address = requireNotNull(InetAddress.getLoopbackAddress().hostAddress)
        val room = "homesound-test-room"
        val role = System.getenv("HOMESOUND_PAIR_ROLE")
        if (role == "sink") return receiveFromIOS(address, port, room)
        val three = role == "all" || role == "remove" || role == "replace" || role == "adjust"
        val mixed = role == "source" || role == "trim" || three
        require(role == null || mixed) { "Unknown mobile role" }
        val off = HubState.Targets(false, false)
        val device = UUID.randomUUID().toString()
        val control = State()
        val observer = HubClient(address, port, 0, device, "Observer", control)
        val chosen = Memory()
        val extra = Memory()
        val extraName = if (three) "Third" else "Silent"
        fun listen(name: String, sink: Memory) = PhoneSpeaker(address, port, room,
            UUID.randomUUID().toString(), name, {}, sink) {}
        val listeners = mutableListOf(listen("Chosen", chosen), listen(extraName, extra))
        try {
            observer.watchHost(room)
            observer.start()
            await("isolated desktop") {
                control.value?.let { it.hostId == room && it.phase == HubState.Phase.OFF && it.targets == off } == true
            }
            listeners.forEach { it.start() }
            val count = if (mixed) 3 else 2
            await("listeners registered", if (mixed) 60 else 12) { control.value?.receivers?.size == count }
            val rows = requireNotNull(control.value?.receivers)
            val local = rows.single { it.name == "Chosen" }
            val third = rows.single { it.name == extraName }
            val selected = mutableMapOf(local to 40)
            if (three) selected[third] = 60
            if (mixed) selected[rows.single { it.name == "Guest" }] = 24
            var levels = selected.mapKeys { it.key.id }
            val refused = java.util.concurrent.atomic.AtomicReference<HubClient.End>()
            val exposed = java.util.concurrent.atomic.AtomicBoolean()
            val wrong = HubClient(address, port, 44100, device, "Sender", object : HubClient.Listener {
                override fun onState(state: HubState) { exposed.set(true) }
                override fun onEnd(end: HubClient.End) { refused.set(end) }
            })
            try {
                wrong.expectTargets(off, "different-room")
                wrong.command("latency 22050")
                wrong.start()
                await("mismatched desktop refused") { refused.get() != null }
                assertEquals(HubClient.End.Bye(HubState.Reason.OUTPUTS_CHANGED, ""), refused.get())
                assertFalse(exposed.get())
                assertEquals(HubState.Phase.OFF, control.value?.phase)
            } finally { wrong.stop() }

            var preview: PlaybackGroup? = null
            val hits = IntArray(2)
            val extraHits = IntArray(2)
            for (part in 0..1) {
                val keepThird = third.id in levels
                val starts = extra.starts
                var extraQueue: TimedAudio? = null
                val adjusted = java.util.concurrent.atomic.AtomicReference<HubState.Receiver>()
                lateinit var client: HubClient
                val state = State { live ->
                    // Adjust as soon as the first selected row appears, before the
                    // reader can consume the two remaining acknowledgements.
                    if (role == "adjust" && part == 1 && live.canRoute) {
                        val row = live.receivers?.singleOrNull { it.on }
                        if (row != null && adjusted.compareAndSet(null, row)) client.command(row.setVolume(12))
                    }
                }
                client = HubClient(address, port, 44100, device, "Sender", state)
                val captured: PlaybackGroup
                try {
                    client.expectTargets(off, room)
                    if (part == 1) client.confirmGroup(requireNotNull(preview))
                    else if (three) {
                        val idle = requireNotNull(control.value)
                        assertFalse(idle.canRoute)
                        assertTrue(idle.receivers!!.none { it.on })
                        var planned: PlaybackGroup? = null
                        for ((id, volume) in levels) planned = PlaybackGroup.choose(idle, planned, id, volume)
                        val confirmed = requireNotNull(planned?.preview(requireNotNull(control.value)))
                        assertEquals(levels, confirmed.levels)
                        assertTrue(control.value!!.receivers!!.none { it.on })
                        println("preselected before source start: " + confirmed.levels.values.sorted() +
                            " idleEpoch=" + (idle.layoutEpoch != null))
                        client.confirmGroup(confirmed)
                    }
                    client.start()
                    await("sender admitted") {
                        state.value?.let { it.phase == HubState.Phase.ON && it.canRoute && it.targets == off } == true
                    }
                    if (part == 0 && !three) {
                        assertTrue(state.value!!.receivers!!.none { it.on })
                        for ((row, volume) in selected) {
                            client.command(row.setVolume(volume))
                            await("level confirmed before enabling") {
                                state.value?.receivers?.any { it.id == row.id && it.volume == volume && !it.on } == true
                            }
                            client.command(row.select(true))
                            await("selection confirmed") {
                                state.value?.receivers?.any { it.id == row.id && it.on } == true
                            }
                        }
                    }
                    if (role == "adjust" && part == 1) {
                        await("early volume confirmed") {
                            val first = adjusted.get() ?: return@await false
                            client.captureGroup()?.levels?.get(first.id) == 12
                        }
                        val first = requireNotNull(adjusted.get())
                        val changed = requireNotNull(client.captureGroup()).levels
                        println("adjusted first to 12, active=" + changed.size + " levels=" + changed.values.sorted())
                        assertTrue("manual volume dropped a selected row", changed == levels + (first.id to 12))
                        client.command(first.setVolume(levels.getValue(first.id)))
                    }
                    await("only selected registrations and levels") {
                        state.value?.receivers?.size == count && client.captureGroup()?.levels == levels
                    }
                    // Different stereo polarity after replay exposes any previous stream still in the queue.
                    val sign = if (part == 0) 1 else -1
                    val stereo = ShortArray(882) { ((if (it % 2 == 0) 12000 else -8000) * sign).toShort() }
                    val received = ShortArray(960)
                    val start = System.nanoTime()
                    val chosenTrace = RenderTrace(start)
                    val extraTrace = RenderTrace(start)
                    var previousPush = start
                    var maxPushGapUs = 0L
                    var maxPending = 0
                    repeat(360) { index ->
                        val pushed = System.nanoTime()
                        maxPushGapUs = max(maxPushGapUs, (pushed - previousPush) / 1000)
                        previousPush = pushed
                        client.pushPcm(stereo, 44100)
                        maxPending = max(maxPending, client.queuedPcmBytes)
                        chosen.queue?.let { queue ->
                            chosenTrace.render(queue, received)
                            if (received[0] * sign in 4700..4900 && received[1] * sign in -3300..-3100) hits[part]++
                            assertFalse("previous audio", received[0] * sign < -1000 && received[1] * sign > 600)
                        }
                        extra.queue?.let { queue ->
                            extraQueue = queue
                            extraTrace.render(queue, received)
                            if (received[0] * sign in 7100..7300 && received[1] * sign in -4900..-4700) extraHits[part]++
                            assertFalse("previous audio on third", received[0] * sign < -1000 && received[1] * sign > 600)
                        }
                        Thread.sleep(max(0L, (start + (index + 1L) * 10_000_000 - System.nanoTime()) / 1_000_000))
                    }
                    println("FLOW part=$part maxPushGapUs=$maxPushGapUs maxQueuedBytes=$maxPending " +
                        "endQueuedBytes=${client.queuedPcmBytes} hits=${hits[part]}/${extraHits[part]}")
                    println("FLOW chosen $chosenTrace")
                    println("FLOW third $extraTrace")
                    if (local.id in levels) {
                        assertTrue("part $part stereo matches=" + hits[part] + " starts=" + chosen.starts, hits[part] >= 20)
                    } else {
                        assertEquals("removed speaker played", 0, hits[part])
                        assertEquals("removed speaker restarted", 1, chosen.starts)
                    }
                    if (keepThird) {
                        assertTrue("third speaker matches=" + extraHits[part], extraHits[part] >= 20)
                    } else {
                        assertEquals("unselected speaker played", 0, extraHits[part])
                    }
                    captured = requireNotNull(client.captureGroup())
                    assertEquals(levels, captured.levels)
                } finally { client.stop() }
                await("stopped and flushed") {
                    control.value?.let { it.phase == HubState.Phase.OFF && it.targets == off &&
                        it.receivers?.none { r -> r.on } == true && it.layoutEpoch == captured.epoch } == true &&
                        chosen.queue == null && extra.queue == null
                }
                if (keepThird) {
                    val stopped = System.nanoTime() / 1000
                    val tail = ShortArray(960)
                    repeat(32) { n ->
                        requireNotNull(extraQueue).render(stopped + n * 10000L, tail, 48000)
                        assertTrue("third retained audio", tail.all { it == 0.toShort() })
                    }
                }
                assertEquals("unexpected extra start", starts + (if (keepThird) 1 else 0), extra.starts)
                val idle = requireNotNull(control.value)
                preview = captured.preview(idle)
                assertEquals(levels, preview?.levels)
                if (role == "replace" && part == 0) {
                    listeners[1].stop()
                    await("old registration gone") { control.value?.receivers?.size == count - 1 }
                    listeners[1] = listen(extraName, extra)
                    listeners[1].start()
                    await("same name, new registration") {
                        val live = control.value?.receivers
                        live?.size == count && live.any { it.name == extraName && it.id != third.id && !it.on }
                    }
                    levels = levels - third.id
                    preview = requireNotNull(preview).preview(requireNotNull(control.value))
                    assertEquals(levels, preview?.levels)
                    println("PASS same name, new registration excluded from preview")
                } else if ((role == "trim" || role == "remove") && part == 0) {
                    val removed = if (role == "trim") local.id else third.id
                    val level = levels.getValue(removed)
                    preview = requireNotNull(preview).without(removed)?.preview(idle)
                    levels = levels - removed
                    assertEquals(levels, preview?.levels)
                    println("PASS removed level $level in preview, kept levels " + levels.values.sorted())
                }
                assertEquals(if (local.id in levels) part + 1 else 1, chosen.starts)
                assertNull(chosen.queue)
                assertNull(extra.queue)
                assertTrue(control.value?.receivers?.none { it.on } == true)
                if (three) println("PASS third round=" + (part + 1) + " active=$keepThird hits=" + extraHits[part] +
                    " starts=" + extra.starts + " silentAfterStop=" + if (keepThird) 32 else 0)
            }
            listeners.forEach { it.stop() }
            await("no registrations left") { control.value?.receivers?.isEmpty() == true }
            println("source replay OK hits=" + hits.joinToString("/") + " starts=" + chosen.starts +
                " extra=" + extra.starts + " stops=2 remaining=0 levels=" + levels.values.sorted())
        } finally {
            listeners.forEach { it.stop() }
            observer.stop()
        }
    }

    /** Only for the private desktop control fixtures. Never address an installed host. */
    @Test fun reconnectDesktopRemote() {
        val port = System.getenv("HOMESOUND_CONTROL_PORT")?.toIntOrNull() ?: 0
        assumeTrue(port in 1025..65535)
        val off = HubState.Targets(false, false)
        val wireless = HubState.Targets(false, true)
        val computer = HubState.Targets(true, false)
        val device = UUID.randomUUID().toString()
        val endpoint = InetAddress.getLoopbackAddress().hostAddress
        val room = "homesound-test-room"
        fun session(initial: HubState.Targets, steps: List<HubState.Targets>, drop: Boolean) {
            val status = State()
            val socket = java.util.concurrent.atomic.AtomicReference<java.net.Socket>()
            val c = HubClient(endpoint, port, 0, device, "RoomControl", status, prepare = socket::set)
            c.watchHost(room)
            try {
                c.start()
                await("current room and selection") {
                    status.value?.let { it.hostId == room && it.phase == HubState.Phase.OFF &&
                        it.targets == initial && it.acks == 0 } == true
                }
                for ((index, target) in steps.withIndex()) {
                    assertTrue(c.canControl)
                    assertTrue(c.selectTargets(target))
                    await("confirmed selection") {
                        status.value?.let { it.phase == HubState.Phase.OFF && it.targets == target &&
                            it.acks == index + 1 && !it.changingTargets && it.errorCode.isEmpty() } == true
                    }
                    Thread.sleep(160)
                }
                if (drop) {
                    socket.get().close()
                    await("control socket lost") { !c.canControl && status.value == null }
                    assertFalse(c.selectTargets(off))
                }
            } finally { c.stop() }
        }
        session(off, listOf(wireless), true)
        session(wireless, listOf(computer, off), false)
        println("remote control OK: off / wireless / reconnect / computer / off")
    }

    @Test fun desktopBroadcast() {
        val port = System.getenv("HOMESOUND_GROUP_PORT")?.toIntOrNull() ?: 0
        assumeTrue(port in 1025..65535)
        val root = "homesound-test-room"
        val host = InetAddress.getLoopbackAddress().hostAddress
        val id = UUID.randomUUID().toString()
        val memory = Memory()
        val receiver = PhoneSpeaker(host, port, root, id, "SinkB", {}, memory) {}
        val data = ShortArray(1440)
        val matched = IntArray(3)
        try {
            receiver.start()
            for (part in 0..2) await("desktop segment $part", if (part == 0) 150 else 10) {
                memory.queue?.let {
                    it.render(System.nanoTime() / 1000, data, 48000)
                    if ((if (part == 1) data[0] < -1000 else data[0] > 1000) &&
                        (if (part == 0) data[1] < -1000 else data[1] > 1000)) matched[part]++
                }
                matched[part] >= 20
            }
            await("queue cleared before switching") { memory.queue == null }
            println("HS08 Android matched " + matched.joinToString() + " starts " + memory.starts)
        } finally { receiver.stop() }
        val current = State()
        val source = HubClient(host, port, 44100, id, "SourceB", current)
        try {
            source.expectTargets(HubState.Targets(false, false))
            source.start()
            await("fresh Android source on Windows") {
                val s = current.value
                s?.hostId == root && s.canRoute && s.receivers?.map { it.name }?.toSet() == setOf("Desk", "SinkA")
            }
            val rows = requireNotNull(current.value?.receivers)
            assertTrue(rows.none { it.on })
            for (row in rows) {
                source.command(row.setVolume(50))
                source.command(row.select(true))
            }
            await("both choices applied") {
                current.value?.receivers?.count { it.on && it.volume == 50 } == 2
            }
            val stereo = ShortArray(882) { -12000 }
            val start = System.nanoTime()
            repeat(360) { i ->
                source.pushPcm(stereo, 44100)
                Thread.sleep(max(0L, (start + (i + 1L) * 10_000_000 - System.nanoTime()) / 1_000_000))
            }
            assertTrue(current.value?.canRoute == true)
        } finally { source.stop() }
    }

    @Test fun windowsGroupTrace() {
        val path = System.getenv("HOMESOUND_TRACE")
        assumeTrue(!path.isNullOrBlank())
        val rows = File(requireNotNull(path)).readLines()
        assertEquals(75, rows.size)
        val tracks = List(3) { TimedAudio() }
        var stream = 0L
        var due = 0L
        var packets = 0
        for ((n, line) in rows.withIndex()) {
            val part = n / 25
            val index = n % 25
            val row = JSONArray(line)
            assertEquals(3, row.length())
            for ((lane, audio) in tracks.withIndex()) {
                if (part == 1 && lane == 1) {
                    assertTrue(row.isNull(lane))
                    assertEquals(0, audio.queued)
                    continue
                }
                val j = row.getJSONObject(lane)
                val output = ShortArray(96) { 1 }
                if (index == 24) {
                    assertTrue(j.getBoolean("flush"))
                    audio.clear()
                    audio.render(due + 3000, output, 48000)
                    assertTrue(output.all { it == 0.toShort() })
                    continue
                }
                val id = j.getLong("stream")
                val at = j.getLong("at")
                val frame = j.getLong("frame")
                if (lane == 0) {
                    if (index == 0) { assertNotEquals(stream, id); stream = id }
                    due = at
                }
                assertEquals(stream, id)
                assertEquals(due, at)
                assertEquals(index * 352L, frame)
                if (index == 0) audio.sync(0.0, at - 50000)
                assertTrue(audio.offer(id, frame, at, Base64.getDecoder().decode(j.getString("pcm")), at - 50000))
                audio.render(at + 1000, output, 48000)
                val gain = (if (part == 1) -1 else 1) * (lane + 1)
                assertEquals((12000 + index * 100) * gain / 4, output[0].toInt())
                assertEquals((-8000 - part * 1000) * gain / 4, output[1].toInt())
                packets++
            }
        }
        assertEquals(192, packets)
    }

    // Keep the same registration over both streams and render with the host clock.
    // Sample polarity exposes delayed frames, amplitude distinguishes the two levels.
    private fun receiveFromIOS(address: String, port: Int, room: String) {
        val memory = Memory()
        val receiver = PhoneSpeaker(address, port, room, UUID.randomUUID().toString(), "Guest", {}, memory) {}
        val data = ShortArray(1440)
        try {
            receiver.start()
            for (part in 0..1) {
                await("guest started", if (part == 0) 60 else 12) { memory.queue != null }
                val audio = requireNotNull(memory.queue)
                val sign = if (part == 0) 1 else -1
                var matches = 0
                var stale = 0
                await("guest stopped") {
                    if (memory.queue == null) return@await true
                    audio.render(System.nanoTime() / 1000, data, 48000)
                    for (i in data.indices step 2) {
                        val l = data[i] * sign
                        val r = data[i + 1] * sign
                        // iOS sends +0.38/-0.25. At 24% that is +2988/-1966.
                        if (l in 2888..3088 && r in -2066..-1866) matches++
                        if (l < -600 && r > 600) stale++
                    }
                    false
                }
                assertTrue("guest part $part matches=$matches", matches >= 4410)
                assertEquals("old audio", 0, stale)
                assertEquals("unexpected restarts", part + 1, memory.starts)
                val stopped = System.nanoTime() / 1000
                repeat(32) { n ->
                    audio.render(stopped + n * 15000L, data, 48000)
                    assertTrue("guest retained audio", data.all { it == 0.toShort() })
                }
                println("PASS guest ${part + 1} level=24 stereoFrames=$matches stale=$stale silentAfterStop=32")
            }
            Thread.sleep(1000) // Leave after the source has observed the second stop.
        } finally { receiver.stop() }
    }

    private class State(private val observe: (HubState) -> Unit = {}) : HubClient.Listener {
        @Volatile var value: HubState? = null
        override fun onState(state: HubState) { value = state; observe(state) }
        override fun onEnd(end: HubClient.End) { value = null }
    }

    private class Memory : SpeakerOutput {
        @Volatile var queue: TimedAudio? = null
        @Volatile var starts = 0
        override fun start(audio: TimedAudio, failed: () -> Unit) { starts++; queue = audio }
        override fun stop() { queue = null }
    }

    // Test data only. Retain aggregate timing, never PCM or device identifiers.
    private class RenderTrace(private val start: Long) {
        private var firstUs = -1L
        private var last = 0L
        private var maxGapUs = 0L
        private var maxDepth = 0
        private var calls = 0
        private var emptyAfterStart = 0
        private var zerosAfterStart = 0

        fun render(queue: TimedAudio, samples: ShortArray) {
            val now = System.nanoTime()
            if (calls++ > 0) maxGapUs = max(maxGapUs, (now - last) / 1000)
            last = now
            val depth = queue.queued
            maxDepth = max(maxDepth, depth)
            queue.render(now / 1000, samples, 48000)
            if (samples.any { it.toInt() != 0 }) {
                if (firstUs < 0) firstUs = (now - start) / 1000
            } else if (firstUs >= 0) {
                zerosAfterStart++
                if (depth == 0) emptyAfterStart++
            }
        }

        override fun toString() = "calls=$calls firstUs=$firstUs maxRenderGapUs=$maxGapUs " +
            "maxBlocks=$maxDepth zeroAfterStart=$zerosAfterStart emptyAfterStart=$emptyAfterStart"
    }

    private fun await(label: String, seconds: Int = 12, check: () -> Boolean) {
        val until = System.nanoTime() + seconds * 1_000_000_000L
        while (!check()) {
            if (System.nanoTime() >= until) fail(label)
            Thread.sleep(15)
        }
    }

    @Test fun sendThenReceive() {
        val port = System.getenv("HOMESOUND_ROOM_PORT")?.toIntOrNull() ?: 0
        assumeTrue(port in 1025..65535)
        val host = InetAddress.getLoopbackAddress().hostAddress
        val id = UUID.randomUUID().toString()
        val root = "homesound-test-room"
        val off = HubState.Targets(false, false)
        val control = State()
        val remote = HubClient(host, port, 0, id, "ControlB", control)
        val memory = Memory()
        val receiver = PhoneSpeaker(host, port, root, id, "SinkB", {}, memory) {}
        val current = State()
        val source = HubClient(host, port, 44100, id, "SourceB", current)
        try {
            remote.start()
            await("isolated host") { control.value?.hostId == root && control.value?.targets == off }
            receiver.start()
            await("both phones and a desktop", 125) {
                control.value?.receivers?.map { it.name }?.toSet() == setOf("SinkA", "SinkB", "Desk")
            }
            source.expectTargets(off)
            source.start()
            await("admitted Android source") { current.value?.canRoute == true && current.value?.phase == HubState.Phase.ON }
            val state = requireNotNull(current.value)
            val rows = requireNotNull(state.receivers)
            assertTrue(rows.none { it.on })
            val desk = rows.single { it.name == "Desk" }
            val ios = rows.single { it.name == "SinkA" }
            source.command(ios.setVolume(40))
            source.command(ios.select(true))
            source.command(desk.select(true))
            await("two selected outputs") {
                current.value?.receivers?.filter { it.on }?.map { it.id }?.toSet() == setOf(desk.id, ios.id)
            }
            val stereo = ShortArray(882) { if (it % 2 == 0) 12000 else -8000 }
            val start = System.nanoTime()
            repeat(400) { i ->
                source.pushPcm(stereo, 44100)
                Thread.sleep(max(0L, (start + (i + 1L) * 10_000_000 - System.nanoTime()) / 1_000_000))
            }
            val after = requireNotNull(current.value?.receivers)
            assertTrue(after.any { it.name == "Desk" && it.id != desk.id && !it.on })
            assertTrue(after.any { it.id == ios.id && it.on && it.volume == 40 })
            assertEquals(0, memory.starts)
            val captured = requireNotNull(source.captureGroup())
            source.stop()
            await("old source cleared") {
                control.value?.phase == HubState.Phase.OFF && control.value?.receivers?.none { it.on } == true
            }
            assertEquals(mapOf(ios.id to 40), control.value!!.previewLevels(requireNotNull(current.value)))
            await("host changed the idle level") {
                control.value?.receivers?.any { it.id == ios.id && it.volume == 12 && !it.on } == true
            }
            val preview = requireNotNull(captured.preview(control.value!!))
            val resume = State()
            val again = HubClient(host, port, 44100, id, "SourceB", resume)
            try {
                again.expectTargets(off)
                again.confirmGroup(preview)
                again.start()
                await("only the surviving registration, with the saved level") {
                    val enabled = resume.value?.receivers?.filter { it.on }?.singleOrNull()
                    enabled?.id == ios.id && enabled.volume == 40
                }
                repeat(220) { again.pushPcm(stereo, 44100); Thread.sleep(10) }
                assertEquals(0, memory.starts)
            } finally { again.stop() }
            await("restored group stopped") { control.value?.phase == HubState.Phase.OFF }
            val data = ShortArray(1920)
            var blocks = 0
            await("iOS file through the desktop") {
                memory.queue?.let {
                    it.render(System.nanoTime() / 1000, data, 48000)
                    if ((data.indices step 2).any { i -> data[i] < -1500 && data[i + 1] > 1000 }) blocks++
                }
                blocks >= 20
            }
            assertFalse(control.value?.canRoute == true)
            assertNull(control.value?.layoutEpoch)
            await("file ended and queue stopped") {
                memory.queue == null && control.value?.phase == HubState.Phase.OFF
            }
            assertTrue(control.value!!.receivers.orEmpty().none { it.on })
            blocks = 0
            await("both channels from Mac") {
                memory.queue?.let {
                    it.render(System.nanoTime() / 1000, data, 48000)
                    if ((data.indices step 2).any { i -> data[i] > 900 && data[i + 1] > 900 }) blocks++
                }
                blocks >= 20
            }
            assertNull(control.value?.layoutEpoch)
            await("Mac stopped and receiver is silent") {
                memory.queue == null && control.value?.phase == HubState.Phase.OFF
            }
        } finally {
            source.stop()
            receiver.stop()
            remote.stop()
        }
    }

    @Test fun desktopInput() {
        val port = System.getenv("HOMESOUND_INPUT_PORT")?.toIntOrNull() ?: 0
        assumeTrue(port in 1025..65535)
        val state = State()
        val source = HubClient(InetAddress.getLoopbackAddress().hostAddress, port,
            44100, UUID.randomUUID().toString(), "SourceB", state)
        try {
            source.expectTargets(HubState.Targets(false, false))
            source.start()
            await("isolated desktop input") {
                state.value?.hostId == "homesound-test-room" && state.value?.canRoute == true &&
                    state.value?.receivers?.singleOrNull()?.on == true
            }
            val pcm = ShortArray(882) { if (it % 2 == 0) 12000 else -8000 }
            repeat(180) { source.pushPcm(pcm, 44100); Thread.sleep(10) }
            assertTrue(state.value?.canRoute == true)
        } finally { source.stop() }
    }
}
