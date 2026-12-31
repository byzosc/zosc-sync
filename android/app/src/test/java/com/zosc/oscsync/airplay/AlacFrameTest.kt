package com.zosc.oscsync.airplay

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Random

class AlacFrameTest {
    @get:Rule
    val folder = TemporaryFolder()

    private fun encode(pcm: ShortArray): ByteArray = ByteArray(AlacFrame.SIZE).also { assertEquals(it.size, AlacFrame.encode(pcm, it, 0)) }

    private fun littleEndian(pcm: ShortArray): ByteArray =
        ByteBuffer.allocate(pcm.size * 2).order(ByteOrder.LITTLE_ENDIAN).also { it.asShortBuffer().put(pcm) }.array()

    /** Reads a frame bit by bit, in the order in which Apple's reference decoder does. Returns little-endian PCM. */
    private fun decode(frame: ByteArray): ByteArray {
        var pos = 0
        fun bits(n: Int): Int {
            var v = 0
            repeat(n) {
                v = (v shl 1) or ((frame[pos shr 3].toInt() shr (7 - (pos and 7))) and 1)
                pos++
            }
            return v
        }
        assertEquals("channel pair", 1, bits(3))
        assertEquals("element instance", 0, bits(4))
        assertEquals("unused header", 0, bits(12))
        val hasLength = bits(1)
        assertEquals("shifted bytes", 0, bits(2))
        assertEquals("escape", 1, bits(1))
        val frames = if (hasLength == 1) (bits(16) shl 16) or bits(16) else AlacFrame.FRAMES
        val out = ByteArray(frames * 4)
        for (i in 0 until frames * 2) {
            val v = bits(16)
            out[i * 2] = v.toByte()
            out[i * 2 + 1] = (v shr 8).toByte()
        }
        assertEquals("end of frame", 7, bits(3))
        while (pos and 7 != 0) assertEquals("padding", 0, bits(1))
        assertEquals("no bytes left over", frame.size, pos / 8)
        return out
    }

    private fun assertSameBytes(pcm: ShortArray) = assertArrayEquals(littleEndian(pcm), decode(encode(pcm)))

    @Test
    fun everySampleValueSurvives() {
        // All 65536 values, once in the left channel and once in the right.
        for (shift in 0..1) {
            for (from in 0 until 65536 step AlacFrame.FRAMES * 2 - 1) {
                assertSameBytes(ShortArray(AlacFrame.FRAMES * 2) { (from + it + shift).toShort() })
            }
        }
    }

    @Test
    fun edgesSurvive() {
        val n = AlacFrame.FRAMES * 2
        assertSameBytes(ShortArray(n))
        assertSameBytes(ShortArray(n) { -1 })
        assertSameBytes(ShortArray(n) { Short.MAX_VALUE })
        assertSameBytes(ShortArray(n) { Short.MIN_VALUE })
        assertSameBytes(ShortArray(n) { if (it % 2 == 0) Short.MIN_VALUE else Short.MAX_VALUE })
        for (i in intArrayOf(0, 1, n - 2, n - 1)) assertSameBytes(ShortArray(n).also { it[i] = 0x5AA5.toShort() })
    }

    @Test
    fun noiseSurvives() {
        val random = Random(42)
        repeat(500) { assertSameBytes(ShortArray(AlacFrame.FRAMES * 2) { random.nextInt().toShort() }) }
    }

    @Test
    fun writesOnlyItsOwnBytes() {
        val out = ByteArray(AlacFrame.SIZE + 20) { 0x55 }
        AlacFrame.encode(ShortArray(AlacFrame.FRAMES * 2) { -1 }, out, 12)
        assertTrue(out.take(12).all { it.toInt() == 0x55 })
        assertTrue(out.takeLast(8).all { it.toInt() == 0x55 })
    }

    @Test
    fun aPacketFitsIntoOneEthernetFrame() {
        // RTP header, tag, nonce, and 4 more bytes when it is sent again on request.
        assertTrue(12 + AlacFrame.SIZE + 16 + 8 + 4 <= 1500 - 20 - 8)
    }

    /** Lets the decoder that ships with macOS read the frames. Skipped elsewhere. */
    @Test
    fun appleDecodesTheSameBytes() {
        val afconvert = File("/usr/bin/afconvert")
        assumeTrue(afconvert.canExecute())
        val random = Random(7)
        val packets = 200
        val pcm = ShortArray(AlacFrame.FRAMES * 2 * packets) { i ->
            if (i < AlacFrame.FRAMES * 100) random.nextInt().toShort() else (12000 * Math.sin(i / 2 * 0.0627)).toInt().toShort()
        }
        val caf = folder.newFile("in.caf")
        val wav = File(folder.root, "out.wav")
        caf.writeBytes(caf(pcm))
        val p = ProcessBuilder(afconvert.path, "-f", "WAVE", "-d", "LEI16", caf.path, wav.path).redirectErrorStream(true).start()
        val said = p.inputStream.bufferedReader().readText()
        assertEquals(said, 0, p.waitFor())
        val bytes = wav.readBytes()
        val data = String(bytes, Charsets.ISO_8859_1).indexOf("data") + 8
        assertArrayEquals(littleEndian(pcm), bytes.copyOfRange(data, bytes.size))
    }

    /** A Core Audio file with one ALAC frame per packet. */
    private fun caf(pcm: ShortArray): ByteArray {
        val bytes = ByteArrayOutputStream()
        val out = DataOutputStream(bytes)
        fun chunk(type: String, body: ByteArray) {
            out.writeBytes(type)
            out.writeLong(body.size.toLong())
            out.write(body)
        }
        fun body(write: DataOutputStream.() -> Unit) = ByteArrayOutputStream().also { DataOutputStream(it).write() }.toByteArray()
        out.writeBytes("caff")
        out.writeShort(1)
        out.writeShort(0)
        chunk("desc", body {
            writeDouble(44100.0)
            writeBytes("alac")
            writeInt(1) // made from 16-bit samples
            writeInt(0) // packet sizes are in the "pakt" chunk
            writeInt(AlacFrame.FRAMES)
            writeInt(2)
            writeInt(0)
        })
        chunk("kuki", body {
            writeInt(AlacFrame.FRAMES)
            write(byteArrayOf(0, 16, 40, 10, 14, 2))
            writeShort(255)
            writeInt(0)
            writeInt(0)
            writeInt(44100)
        })
        val packets = pcm.size / 2 / AlacFrame.FRAMES
        chunk("pakt", body {
            writeLong(packets.toLong())
            writeLong(pcm.size / 2L)
            writeInt(0)
            writeInt(0)
            repeat(packets) { write(byteArrayOf((0x80 or (AlacFrame.SIZE shr 7)).toByte(), (AlacFrame.SIZE and 0x7F).toByte())) }
        })
        chunk("data", body {
            writeInt(0)
            for (i in pcm.indices step AlacFrame.FRAMES * 2) write(encode(pcm.copyOfRange(i, i + AlacFrame.FRAMES * 2)))
        })
        return bytes.toByteArray()
    }
}
