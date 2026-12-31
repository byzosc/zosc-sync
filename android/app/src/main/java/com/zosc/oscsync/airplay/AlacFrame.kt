package com.zosc.oscsync.airplay

/**
 * Packs 16-bit stereo PCM into an uncompressed Apple Lossless frame ("escape" mode).
 *
 * Realtime AirPlay audio has to be ALAC, but the format lets a frame carry its samples as they are. That costs
 * about 1.5 Mbit/s instead of 0.9 and needs no encoder. The layout follows the stereo element of Apple's reference
 * decoder (https://github.com/macosforge/alac, ALACDecoder.cpp):
 *
 * ```
 * bits  value
 *    3  1      element type: channel pair
 *    4  0      element instance
 *   12  0      unused
 *    1  1      the frame length follows
 *    2  0      no low bytes stored separately
 *    1  1      escape: samples are not compressed
 *   32  352    frames in this packet
 *   16  ...    left, right, left, right, ... big endian
 *    3  7      end of frame
 *    6  0      padding
 * ```
 */
object AlacFrame {
    /** Stereo sample pairs in one frame. AirPlay's realtime stream uses this number. */
    const val FRAMES = 352

    /** Bytes in one encoded frame. */
    const val SIZE = (55 + FRAMES * 2 * 16 + 3 + 7) / 8

    /** Writes one frame of interleaved [pcm] to [out] at [offset] and returns [SIZE]. */
    fun encode(pcm: ShortArray, out: ByteArray, offset: Int): Int {
        require(pcm.size == FRAMES * 2)
        // The first 48 of the 55 header bits.
        val header = (1L shl 45) or (1L shl 28) or (1L shl 25) or (FRAMES.toLong() shr 7)
        for (i in 0 until 6) out[offset + i] = (header shr (40 - i * 8)).toByte()
        // The last 7 header bits and the top bit of the first sample share a byte. From there on every sample
        // starts at the lowest bit of a byte.
        var p = offset + 6
        var pending = (FRAMES and 0x7F) shl 1
        for (s in pcm) {
            val v = s.toInt() and 0xFFFF
            out[p++] = (pending or (v shr 15)).toByte()
            out[p++] = (v shr 7).toByte()
            pending = (v shl 1) and 0xFF
        }
        out[p++] = (pending or 1).toByte()
        out[p++] = 0xC0.toByte()
        return p - offset
    }
}
