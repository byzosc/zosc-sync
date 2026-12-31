import AVFoundation
import XCTest
@testable import OscSync

/// Sound as iOS hands it over, made by hand
enum Made {
    static func sample(rate: Double, channels: UInt32, float: Bool, bigEndian: Bool, frames: Int, _ value: (_ frame: Int, _ channel: Int) -> Double) -> CMSampleBuffer {
        let bytes: UInt32 = float ? 4 : 2
        var f = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: (float ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) | kAudioFormatFlagIsPacked | (bigEndian ? kAudioFormatFlagIsBigEndian : 0),
                                            mBytesPerPacket: bytes * channels, mFramesPerPacket: 1, mBytesPerFrame: bytes * channels, mChannelsPerFrame: channels, mBitsPerChannel: bytes * 8, mReserved: 0)
        var d: CMAudioFormatDescription?; CMAudioFormatDescriptionCreate(allocator: nil, asbd: &f, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &d)
        var data = Data()
        for i in 0..<frames { for c in 0..<Int(channels) {
            let v = value(i, c)
            if float { let b = Float(v).bitPattern; withUnsafeBytes(of: bigEndian ? b.bigEndian : b.littleEndian) { data.append(contentsOf: $0) } }
            else { let b = Int16((v * 32767).rounded()); withUnsafeBytes(of: bigEndian ? b.bigEndian : b.littleEndian) { data.append(contentsOf: $0) } }
        } }
        var block: CMBlockBuffer?; CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: 0, blockBufferOut: &block)
        data.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: data.count) }
        var s: CMSampleBuffer?; CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: d!, sampleCount: frames, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &s)
        return s!
    }
    static func ints(_ d: Data) -> [Int16] { d.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)).map(Int16.init(littleEndian:)) } }
    static func tone(_ i: Int, _ rate: Double, _ hz: Double = 440) -> Double { 0.5 * sin(2 * .pi * hz * Double(i) / rate) }
}

final class SoundConverterTests: XCTestCase {
    /// What broadcast extensions usually get: 16-bit, big-endian, 44.1 kHz. Every bit has to survive.
    func testBigEndianIntegersArriveBitForBit() throws {
        let c = SoundConverter(), s = Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 1024) { i, ch in ch == 0 ? Double(i - 512) / 600 : -Made.tone(i, 44100) }
        let got = Made.ints(try XCTUnwrap(c.convert(s))); XCTAssertEqual(got.count, 2048)
        for i in 0..<1024 { XCTAssertEqual(got[i * 2], Int16((Double(i - 512) / 600 * 32767).rounded())); XCTAssertEqual(got[i * 2 + 1], Int16((-Made.tone(i, 44100) * 32767).rounded())) }
        XCTAssertEqual(c.peak, 512 / 600, accuracy: 0.001)
    }

    func testMonoPlaysOnBothSides() throws {
        let got = Made.ints(try XCTUnwrap(SoundConverter().convert(Made.sample(rate: 44100, channels: 1, float: true, bigEndian: false, frames: 500) { i, _ in Made.tone(i, 44100) })))
        XCTAssertEqual(got.count, 1000); XCTAssertGreaterThan(got.max()!, 16000)
        for i in 0..<500 { XCTAssertEqual(got[i * 2], got[i * 2 + 1]) }
    }

    /// 48 kHz comes out as 44.1 kHz, and the seams between buffers don't click
    func testResamplingKeepsPitchAndHasNoClicks() throws {
        let c = SoundConverter(); var got: [Int16] = []
        for k in 0..<94 { got += Made.ints(try XCTUnwrap(c.convert(Made.sample(rate: 48000, channels: 2, float: true, bigEndian: false, frames: 512) { i, _ in Made.tone(k * 512 + i, 48000) }))) }
        let left = stride(from: 0, to: got.count, by: 2).map { Double(got[$0]) / 32767 }
        XCTAssertEqual(Double(left.count), 94 * 512 * 44100 / 48000, accuracy: 64)
        let ups = zip(left.dropFirst(500), left.dropFirst(501)).filter { $0 < 0 && $1 >= 0 }.count
        XCTAssertEqual(Double(ups) / (Double(left.count - 501) / 44100), 440, accuracy: 3)
        let steepest = 0.5 * 2 * .pi * 440 / 44100
        for (a, b) in zip(left.dropFirst(200), left.dropFirst(201)) { XCTAssertLessThan(abs(a - b), steepest * 1.1) }
    }

    /// Plugging in headphones can change the format in the middle
    func testFormatMayChangeHalfWay() throws {
        let c = SoundConverter()
        for (rate, ch, float, big) in [(44100.0, UInt32(2), false, true), (48000, 2, true, false), (24000, 1, false, false), (44100, 2, false, true)] {
            let d = try XCTUnwrap(c.convert(Made.sample(rate: rate, channels: ch, float: float, bigEndian: big, frames: 2048) { i, _ in Made.tone(i, rate) }))
            XCTAssertEqual(Double(d.count / 4), 2048 * 44100 / rate, accuracy: 80)
        }
    }

    func testNothingInNothingOut() { XCTAssertNil(SoundConverter().convert(AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!, frameCapacity: 16)!)) }
}

final class SoundPumpTests: XCTestCase {
    func testKnowsWhenThereIsNothingToHear() {
        var t = 100.0, sent = 0; let p = SoundPump(now: { t }) { sent += $0.count }
        p.take(Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 100) { i, _ in Made.tone(i, 44100) })
        XCTAssertEqual(sent, 400); t = 103; var c = p.check(); XCTAssertEqual(c.silent, 0, "a phone call is not silence"); XCTAssertEqual(c.nothing, 3); XCTAssertGreaterThan(c.peak, 0.4)
        // Silence is still sent, but it is not something to hear
        for _ in 0..<10 { p.take(Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 441) { _, _ in 0 }) }
        XCTAssertEqual(sent, 400 + 17640); t = 110; c = p.check(); XCTAssertEqual(c.silent, 0.1, accuracy: 0.001); XCTAssertEqual(c.nothing, 7); XCTAssertEqual(c.peak, 0)
        p.take(Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 100) { i, _ in Made.tone(i, 44100) }); XCTAssertEqual(p.check().silent, 0)
    }
}
