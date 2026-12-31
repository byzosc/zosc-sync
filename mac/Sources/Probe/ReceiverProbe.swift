// 跨端联调只接受本机端口。既不打开声卡，也不写录音、设备编号或网络端点。
import Foundation
import Network
import OscSyncHost
import os

func receiverProbe(_ args: [String]) {
    guard args.count == 3, let port = UInt16(args[1]), port > 0,
          let seconds = Double(args[2]), seconds > 0, seconds <= 600 else {
        print("usage: oscsync-probe receiver <port> <seconds>"); exit(2)
    }
    struct Heard {
        var nonzero = 0, late = 0, skipped = 0, wake: Int64 = 0, render: Int64 = 0
        var first: Double?
    }
    let heard = OSAllocatedUnfairLock(initialState: Heard())
    let done = DispatchSemaphore(value: 0)
    let receiver = MacReceiver(speaker: {
        let speaker = FakeSpeaker(rate: 48_000, ppm: 80) { at, samples in
            let now = Clock.nanos()
            heard.withLockUnchecked { h in
                for i in 0..<samples.count where samples[i] != 0 {
                    let time = Double(at) + Double(i / 2) * 1e9 / 48_000
                    if h.first == nil { h.first = time / 1000 }
                    if Double(now) > time { h.late += 1 }
                    h.nonzero += 1
                }
            }
        }
        speaker.timing = { skipped, expired, wake, render in
            heard.withLock { h in
                h.skipped += skipped; h.late += expired
                h.wake = max(h.wake, wake); h.render = max(h.render, render)
            }
        }
        return speaker
    }, change: { status in
        if case .ended = status { done.signal() }
    })
    receiver.start(.hostPort(host: .ipv4(.loopback), port: .init(rawValue: port)!),
                   name: "OscSync Probe", id: UUID().uuidString)
    let end = DispatchTime.now() + seconds
    var ready = false
    while DispatchTime.now() < end {
        if done.wait(timeout: min(end, .now() + 0.02)) == .success { break }
        if !ready, receiver.statistics.probes > 0 { print("READY receiver"); ready = true }
    }
    receiver.stop()
    let s = receiver.statistics, h = heard.withLock { $0 }
    let firstError = h.first.flatMap { first in s.firstDueUS.map { abs(first - $0) } }
    let error = firstError.map { max(s.maxErrorUS, $0) } ?? -1
    let ok = s.probes > 0 && s.packets > 0 && h.nonzero > 0 && h.late == 0 && h.skipped == 0
        && s.outputStalls == 0 && (0...2000).contains(error)
    if s.outputStalls > 0 {
        print("outputStalls=\(s.outputStalls) expiredOnStall=\(s.expiredOnStall)")
    }
    print("\(ok ? "OK" : "FAIL") receiver clocks=\(s.probes) packets=\(s.packets) missing=\(s.missing) late=\(s.late) invalid=\(s.invalid) overruns=\(s.overruns) flushes=\(s.flushes) frames=\(s.rendered) nonzero=\(h.nonzero) skippedFrames=\(h.skipped) maxWakeUs=\(h.wake / 1000) maxRenderUs=\(h.render / 1000) lateSamples=\(h.late) maxErrorUs=\(Int(ceil(error)))")
    if !ok { exit(1) }
}
