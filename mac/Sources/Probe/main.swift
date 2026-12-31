// 开发用的命令行：不出声、不弹窗地测各一段。
//   receiver <端口> <秒数>                 只连本机回环，接收远端时间戳，假音箱检查非零样本和播放时间
//   send <地址> <端口> <秒数> <音量>      只测发给 HomePod 那一路（windows/test/fake_homepod.py 就这么调它）
//   host <端口> <HomePod 端口> <录音文件> [ppm] [ask] [fast] [hasty]   整台主机，只听本机，假音箱（test/host_flow.py 用它）
//        标准输入：yes / no / forget / key（要一把二维码里的钥匙）/ swap（音箱被拔）/ quit / 任意遥控命令
//   speaker <秒数>                        往内置扬声器写全零，看时间戳稳不稳
//   tone <地址:端口>                      当声源传 5 秒 440Hz
//   tap                                   抓 3 秒系统声音报电平（会弹授权，要人在）
//   shot <文件夹>                         把面板的各种样子画成图，不开窗口
import Foundation
import OscSyncHost
import OscSyncShared
import os

setvbuf(stdout, nil, _IOLBF, 0)
let a = Array(CommandLine.arguments.dropFirst())
func die(_ s: String) -> Never { print("FAIL \(s)"); exit(1) }

func send(_ host: String, _ port: Int, _ seconds: Int, _ vol: Double) {
    let s = AirPlaySender(host: host, port: port, latency: 22050), dead = OSAllocatedUnfairLock(initialState: ""); s.log = { print($0) }; s.dead = { w in dead.withLock { $0 = w } }
    do { try s.connect() } catch { die(error.localizedDescription) }
    let t0 = Clock.nanos(); s.begin(at: t0, volume: vol); var pcm = [Int16](repeating: 0, count: 704), n = 0
    while n < seconds * 44100, dead.withLock({ $0 }).isEmpty {
        if vol > 0 { for i in 0..<352 { pcm[i * 2] = Int16(6000 * sin(2 * Double.pi * 440 * Double(n + i) / 44100)); pcm[i * 2 + 1] = Int16(3000 * sin(2 * Double.pi * 660 * Double(n + i) / 44100)) } }
        let w = t0 + Int64(n) * 1_000_000_000 / 44100 - Clock.nanos(); if w > 0 { Thread.sleep(forTimeInterval: Double(w) / 1e9) }; s.sendFrames(pcm); n += 352
    }
    s.close(); let d = dead.withLock { $0 }; if !d.isEmpty { die(d) }; print("OK 发了 \(s.sent) 个采样，要求重发 \(s.lostAsked)")
}

/// 假的“Mac 自己的声音”：440Hz，跟真抽头一样按 48k 一小块一小块来
final class FakeOwn: SoundSource {
    let ring = Ring(), rate = 48000, bursty = false, on = OSAllocatedUnfairLock(initialState: false); var level: Float { 0.2 }
    func open() throws { on.withLock { $0 = true }; Thread.detachNewThread { [self] in var n = 0; let t0 = Date(); while on.withLock({ $0 }) { for _ in 0..<512 { let v = Float(0.2 * sin(2 * Double.pi * 440 * Double(n) / 48000)); ring.add(v, v); n += 1 }; ring.commit(); Thread.sleep(until: t0.addingTimeInterval(Double(n) / 48000)) } } }
    func close() { on.withLock { $0 = false } }
}

/// 假麦克风：听得见假音箱，也听得见 HomePod（真实晚 late 毫秒），外加一点墙面回声和底噪
final class FakeMic: Mic {
    private let lk = NSLock(), R = 48000.0, late: Double; private var air: [Int64: Float] = [:]
    private var recording = false
    init(late: Double) { self.late = late }
    private func add(_ at: Int64, _ v: Float, _ rate: Double, _ i: Int) { let k = Int64((Double(at) / 1e9 + Double(i) / rate) * R); air[k, default: 0] += v }
    func speaker(_ at: Int64, _ s: UnsafeBufferPointer<Float>) { lk.withLock { guard recording else { return }; for i in 0..<(s.count / 2) { let v = s[i * 2]; if v != 0 { add(at, v * 0.3, 48000, i); add(at + 11_000_000, v * 0.12, 48000, i) } } } }
    func pod(_ at: Int64, _ p: [Int16]) { lk.withLock { guard recording else { return }; for i in 0..<(p.count / 2) where p[i * 2] != 0 { let v = Float(p[i * 2]) / 32768; add(at + Int64(late * 1e6), v * 0.2, 44100, i); add(at + Int64(late * 1e6) + 17_000_000, v * 0.1, 44100, i) } } }
    func record(seconds: Double) throws -> (sound: [Float], rate: Double, at: Int64) {
        print("模拟采集")
        let at = Clock.nanos()
        lk.withLock { recording = true }
        Thread.sleep(forTimeInterval: seconds + 0.1)
        // 只在锁里交接这一段。逐采样加底噪时不能拦着假声卡和发送线程。
        var captured = [Int64: Float]()
        lk.withLock { recording = false; swap(&air, &captured) }
        let k0 = Int64(Double(at) / 1e9 * R)
        let samples = (0..<Int64(seconds * R)).map { (captured[k0 + $0] ?? 0) + Float.random(in: -0.002...0.002) }
        return (samples, R, at)
    }
}

func host(_ port: UInt16, _ pod: Int, _ file: String, _ more: [String]) {
    let ppm = more.lazy.compactMap(Double.init).first ?? 0, speakers = OSAllocatedUnfairLock(uncheckedState: FakeSpeaker?.none)
    FileManager.default.createFile(atPath: file, contents: nil); guard let f = FileHandle(forWritingAtPath: file) else { die("写不了 \(file)") }
    let suite = "oscsync-probe-\(getpid())", box = UserDefaults(suiteName: suite)!, volume = OSAllocatedUnfairLock(initialState: 20.0)
    // 录音：墙上时刻（微秒）、个数、左右交错浮点。引擎的钟和墙上的钟差多少只在开头量一次，跟发送端一样
    let gap = Int64(Date().timeIntervalSince1970 * 1e6) - Clock.nanos() / 1000, names = ["usb": "桌面音箱", "tv": "电视"]
    let mic = FakeMic(late: 312), gate = Gate(settings: box); var world = HostSync.World(
        outputs: { names.sorted { $0.key > $1.key }.map { .init(raw: $0.key, name: $0.value, on: $0.key == "usb") } },
        speaker: { raw in print("音箱 \(raw)"); let s = FakeSpeaker(ppm: ppm) { at, s in var h = [at / 1000 + gap, Int64(s.count)]; mic.speaker(at, s); f.write(Data(bytes: &h, count: 16) + Data(buffer: s)) }; speakers.withLockUnchecked { $0 = s }; return s },
        volume: { _ in volume.withLock { $0 } }, setVolume: { _, v in volume.withLock { $0 = v } },
        pods: { _, _ in [Pod(name: "假 HomePod", host: "127.0.0.1", port: pod)] }, scan: { print("重新找") }, own: { FakeOwn() }); world.mic = { mic }
    let muted = OSAllocatedUnfairLock(initialState: false)
    world.muted = { _ in muted.withLock { $0 } }
    world.setMuted = { _, on in muted.withLock { $0 = on }; print(on ? "设备静音" : "设备放开") }
    let sync = HostSync(world, settings: box, host: { (gate.hostId, "测试 Mac") }); sync.prepare = { $0.overhear = mic.pod }
    sync.log = { print("记 \($0)") }; sync.changed = { print("态 \($0.phase.rawValue) \($0.source) \($0.message) \($0.problem?.code ?? "")") }; gate.log = sync.log
    let hub = HubServer(gate), waiting = OSAllocatedUnfairLock(initialState: Gate.Visitor?.none)
    hub.log = sync.log; hub.arrived = sync.play; hub.command = { print("令 \($0)"); return sync.command($0) }; hub.state = sync.state
    gate.ask = { v in print("问 \(v.name) \(v.code)"); waiting.withLock { $0 = v } }; gate.withdraw = { v, _ in print("不问了 \(v.name)"); waiting.withLock { $0 = nil } }
    if more.contains("ask") { hub.alwaysAsk() }; if more.contains("fast") { sync.retryStep = 0.1; sync.patience = 3 }; if more.contains("hasty") { gate.quiet = 4 }
    do { try hub.start(port: port, loopback: true) } catch { die(error.localizedDescription) }; 
    let web = WebRemote(gate: gate, assets: ProcessInfo.processInfo.environment["OSCSYNC_WEB"].map { URL(fileURLWithPath: $0) }, state: sync.state, command: { print("令 \($0)"); return sync.command($0) }); if more.contains("ask") { web.alwaysAsk() }
    do { try web.start(port: 0, loopback: true) } catch { die(error.localizedDescription) }; print("好了 \(hub.bound) \(web.bound)")
    while let l = readLine() {
        if l == "yes" || l == "no" { if let v = waiting.withLock({ $0 }) { gate.reply(v, l == "yes") } } else if l == "forget" { gate.allowed.keys.forEach(gate.forget) } else if l == "key" { print("钥匙 \(gate.newKey())") } else if l == "swap" { speakers.withLockUnchecked { $0 }?.changed() } else if l == "quit" { break } else if let e = sync.command(l) { print("错 \(e.code) \(e.text)") }
    }
    sync.turnOff(); web.stop(); hub.stop(); Thread.sleep(forTimeInterval: 0.3); box.removePersistentDomain(forName: suite); print("收了")
}

func speaker(_ seconds: Double) {
    guard let d = Device.speaker(), d.isBuiltIn else { die("现在的输出不是内置扬声器，不跑") }
    do {
        let s = try DeviceSpeaker(d); s.hush = true; let seen = OSAllocatedUnfairLock(initialState: [(Int64, Int, Int64)]())
        try s.start { at, n, out in for i in 0..<(n * 2) { out[i] = 0 }; let now = Clock.nanos(); seen.withLock { $0.append((at, n, now)) } }
        Thread.sleep(forTimeInterval: seconds); s.stop(); let l = seen.withLock { $0 }; guard l.count > 10 else { die("声卡没来要声音") }
        // 时间戳应该按采样率匀速走：用头尾算出真实快慢，再看中间最多偏多少
        let total = l.dropLast().reduce(0) { $0 + $1.1 }, real = Double(total) / (Double(l.last!.0 - l[0].0) / 1e9); var k = 0, worst = 0.0
        for x in l { worst = max(worst, abs(Double(x.0 - l[0].0) / 1e9 - Double(k) / real)); k += x.1 }
        print("OK \(d.name) 标称 \(s.rate) 实际 \(String(format: "%.3f", real)) 每次 \(l[0].1) 个，时间戳最多偏 \(String(format: "%.4f", worst * 1000)) 毫秒，提前 \(String(format: "%.1f", Double(l[5].0 - l[5].2) / 1e6)) 毫秒要")
    } catch { die(error.localizedDescription) }
}

func tone(_ to: String) {
    let l = HubLink(), end = OSAllocatedUnfairLock(initialState: (got: false, bad: "")); l.onLine = { _ in end.withLock { $0.got = true } }; l.onClosed = { e in end.withLock { $0.bad = "\(e)" } }
    l.open(HubLink.address(to), rate: 48000, name: "Mac 测试"); Thread.sleep(forTimeInterval: 1); var n = 0; let t0 = Date()
    while n < 48000 * 5, end.withLock({ $0.bad.isEmpty }) {
        var f = [Float](repeating: 0, count: 960); for i in 0..<480 { let v = Float(0.25 * sin(2 * Double.pi * 440 * Double(n + i) / 48000)); f[i * 2] = v; f[i * 2 + 1] = v }
        f.withUnsafeBufferPointer { l.pcm(Stereo(l: $0.baseAddress!, r: $0.baseAddress! + 1, stride: 2, count: 480).pcm16().data) }; n += 480; Thread.sleep(until: t0.addingTimeInterval(Double(n) / 48000))
    }
    let r = end.withLock { $0 }; if r.got, r.bad.isEmpty { print("OK") } else { die(r.bad) }
}

switch a.first {
case "receiver": receiverProbe(a)
case "send" where a.count >= 5: send(a[1], Int(a[2])!, Int(a[3])!, Double(a[4])!)
case "host" where a.count >= 4: host(UInt16(a[1])!, Int(a[2])!, a[3], Array(a[4...]))
case "speaker" where a.count >= 2: speaker(Double(a[1])!)
case "tone" where a.count >= 2: tone(a[1])
case "tap":
    let t = SystemTap(), got = OSAllocatedUnfairLock(initialState: (n: 0, peak: Float(0)))
    do { let r = try t.begin(mute: true) { s in let p = s.pcm16().peak; got.withLock { $0.n += s.count; $0.peak = max($0.peak, p) } }; Thread.sleep(forTimeInterval: 3); t.stop(); let g = got.withLock { $0 }; print("OK \(r)Hz 收到 \(g.n) 个采样 最大电平 \(g.peak)") } catch { die(error.localizedDescription) }
case "shot" where a.count >= 2: MainActor.assumeIsolated { shots(a[1]) }
default: print("用法见 Sources/Probe/main.swift 开头"); exit(2)
}
