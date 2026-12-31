import AVFoundation
import Accelerate

/// Turns the sound iOS hands over into what the host takes: 16-bit little-endian stereo at one fixed sample rate.
///
/// iOS may deliver integers or floats, big-endian or little-endian, mono or stereo, and it may change the format half-way
/// (for example when headphones are plugged in). The host is told the sample rate only once, so the output never changes.
final class SoundConverter {
    static let rate = 44100

    /// The loudest sample of the last buffer, 0 to 1
    private(set) var peak: Float = 0

    private var converter: AVAudioConverter?
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(SoundConverter.rate), channels: 2, interleaved: true)!

    func convert(_ sample: CMSampleBuffer) -> Data? {
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames > 0, CMSampleBufferDataIsReady(sample), let d = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: d)
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        b.frameLength = AVAudioFrameCount(frames)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: b.mutableAudioBufferList) == noErr else { return nil }
        return convert(b)
    }

    func convert(_ input: AVAudioPCMBuffer) -> Data? {
        guard input.frameLength > 0 else { return nil }
        if converter?.inputFormat != input.format {
            guard let c = AVAudioConverter(from: input.format, to: target) else { return nil }
            if input.format.channelCount == 1 { c.channelMap = [0, 0] } else if input.format.channelCount > 2 { c.downmix = true }
            // No fade-in of the filter: every new converter would otherwise swallow its first milliseconds
            c.primeMethod = .none; converter = c
        }
        let room = AVAudioFrameCount(Double(input.frameLength) * target.sampleRate / input.format.sampleRate) + 64
        guard let c = converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room) else { return nil }
        var given = false, failed: NSError?
        // "No data now" keeps the resampler's memory, so consecutive buffers join without a click
        let r = c.convert(to: out, error: &failed) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return input
        }
        guard r != .error, out.frameLength > 0, let p = out.int16ChannelData?[0] else { return nil }
        let n = Int(out.frameLength) * 2; var f = [Float](repeating: 0, count: n), m: Float = 0
        vDSP_vflt16(p, 1, &f, 1, vDSP_Length(n)); vDSP_maxmgv(f, 1, &m, vDSP_Length(n)); peak = m / 32768
        return Data(bytes: p, count: n * 2)
    }
}
