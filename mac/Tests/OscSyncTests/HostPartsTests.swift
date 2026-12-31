import CryptoKit
import Foundation
import Network
import os
import XCTest
@testable import OscSyncHost
import OscSyncShared

private func hex(_ s: String) -> Data { Data(stride(from: 0, to: s.count, by: 2).map { i in let a = s.index(s.startIndex, offsetBy: i); return UInt8(s[a..<s.index(a, offsetBy: 2)], radix: 16)! }) }
private extension Data { var text: String { map { String(format: "%02x", $0) }.joined() } }
private func sha(_ b: [UInt8]) -> String { SHA256.hash(data: b).map { String(format: "%02x", $0) }.joined() }

final class CryptoTests: XCTestCase {
    /// 对照值是用 Python 的大整数另算的
    func testBigNumbers() {
        typealias F = Field3072; let two = F.sub(F.load([]), F.load([2])); XCTAssertEqual(F.store(F.add(two, F.load([2]))), [UInt8](repeating: 0, count: 384))
        XCTAssertEqual(sha(F.store(F.pow(two, [UInt8](repeating: 255, count: 8)))), "f90fbe4c5ecaa5bdd579c8d8552a481bbbe43a668b9f25914fad9c8bcf77aea1")
        XCTAssertEqual(F.store(F.mul(F.load([3]), F.load([5]))).last, 15); XCTAssertEqual(F.store(F.pow(F.load([7]), [])).last, 1)
    }
    func testPairing() throws {
        var p = Srp(secret: Array(1...32)); XCTAssertEqual(sha([UInt8](p.publicKey)), "7f03c7c69567e4cfd421ffecf9e7eacfb0ba31682b66736d3eb58133c8b76ece")
        let b = hex("5563027d27c06183b6533ef1488292f181750451ed5752b9fa37c2639b0e320fc33ae978ed580150157536bc8d7e99f2189bb25827aa0efbe47f096e2857bb98ec7c0e58d025414111bb43703d0beae933b59c9728221cf5cb7faaa9898b8dcd3cb222c8dd23dbe09bb9af61acaae13a82775b3388d2f9251a3cee06bd7ce89b027b1704c817cea402846971f376508ec607f3199eed67427159762134c8638ec5711cc21f3728347874f0a2ce4bd78276b1219f68355addf569039ca23187590bf94bdcb2989821b9e0338db04913599f04dd5dd1e02dcf5a62d3b6a89e2a9469bbdd4a6ccd7d2ce5a97e21d40ea33c7e66d5d172f87eab23943942f073bc0be5ea127bd47da4e32ebaabc613278f039ca5f9a0aa9b8db2d965dac2636bec44907f27e9aeef5a9ee54476ccc5e8940f6019616194409d7a188d10ad9faf147ba021147ef85c48ed6c11ce96f380940b201d645812037a6f2af934f11964e0ba5b1fffce83874ad1ac11564848ca77122918788aace22932dbea99d3a203dcdd")
        try p.process(salt: Data(0..<16), serverKey: b)
        XCTAssertEqual(p.key.text, "8775e19a11c3b2ff5b64dbd4a3b6806cc6d394f0e1af32981176a64b18d45a3424a8bc839a05dd68c55bcd6074137e8c1b2e3b4910b96c8838c9d2c3bcb97d5b")
        XCTAssertEqual(p.proof.text, "f5baa0bcc5762b842effed0e75831b1dc9a35b16588670c0d13d37203be9c36f12731dade55bfcd3fd476fb1649f5b00e6665929490717ebb6ee889eade84c58")
        var m2 = hex("3f77d585cfa8fbaecb4e148d9f4c32eab2690f00d1659420e0a28e91d7926e149929918c23afa086862877226b75d39ac69a19ca926c6490400ebe3202b24756"); XCTAssertTrue(p.check(m2)); m2[5] ^= 1; XCTAssertFalse(p.check(m2)); XCTAssertFalse(p.check(nil)); XCTAssertFalse(p.check(Data()))
    }
    func testBadServerKeysAreRefused() { for b in [Data(), Data(count: 384), Data(Field3072.nBytes), Data(count: 385)] { var p = Srp(); XCTAssertThrowsError(try p.process(salt: Data(count: 16), serverKey: b)) } }

    /// 跟别家的库对不对得上，由 test/ 里的假 HomePod（用 Python 的 cryptography）查
    func testAead() throws {
        let k = SymmetricKey(data: hex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")); var a = Aead(k), b = Aead(k)
        for n in 0..<3 { let (c, i) = try a.seal(Data("第 \(n) 块".utf8), [1, 2]); XCTAssertEqual(i, UInt64(n)); XCTAssertEqual(try b.open(c, [1, 2]), Data("第 \(n) 块".utf8)) }
        var (c, _) = try a.seal(Data("x".utf8), [1]); c[0] ^= 1; XCTAssertThrowsError(try b.open(c, [1])); XCTAssertThrowsError(try b.open(Data(count: 5), [1]))
        XCTAssertEqual(Data(Array(Aead.nonce(0x0102030405060708))).text, "000000000807060504030201")
    }
}

final class WireTests: XCTestCase {
    func testTlv() {
        let long = Data((0..<600).map { UInt8(truncatingIfNeeded: $0) }), d = Tlv.encode([(6, Data([1])), (3, long), (4, Data())]); XCTAssertEqual(d.count, 3 + 600 + 6 + 2); let o = Tlv.decode(d); XCTAssertEqual(o[3], long); XCTAssertEqual(o[6], Data([1])); XCTAssertEqual(o[4], Data())
        XCTAssertEqual(Tlv.decode(Data([1, 200, 3])), [:]) // 说有 200 字节其实没有
    }

    func testRepliesArriveInPieces() throws {
        let k = SymmetricKey(size: .bits256); var s = Sealer(k); let body = Data(count: 2500), whole = try s.pack(Data("RTSP/1.0 200 OK\r\nCSeq: 5\r\nContent-Length: 2500\r\n\r\n".utf8) + body) + s.pack(Data("RTSP/1.0 403 Forbidden\r\ncseq:6\r\n\r\n".utf8))
        var r = RtspReader(); r.opener = Aead(k); var got: [RtspReader.Message] = []
        for i in stride(from: 0, to: whole.count, by: 7) { try r.feed(whole[(whole.startIndex + i)..<min(whole.endIndex, whole.startIndex + i + 7)]); while let m = r.next() { got.append(m) } }
        XCTAssertEqual(got.map(\.code), [200, 403]); XCTAssertEqual(got.map(\.seq), [5, 6]); XCTAssertEqual(got[0].body, body)
        var bad = RtspReader(); bad.opener = Aead(SymmetricKey(size: .bits256)); XCTAssertThrowsError(try bad.feed(whole))
    }

    func testAlacFrame() {
        let pcm = (0..<704).map { Int16(truncatingIfNeeded: $0 * 9973) }, b = Alac.raw(pcm); XCTAssertEqual(b.count, (55 + 352 * 32 + 3 + 7) / 8)
        func bits(_ at: Int, _ n: Int) -> UInt32 { (at..<(at + n)).reduce(0) { $0 << 1 | UInt32(b[$1 / 8] >> UInt8(7 - $1 % 8) & 1) } }
        XCTAssertEqual([bits(0, 3), bits(3, 16), bits(19, 1), bits(20, 2), bits(22, 1), bits(23, 32)], [1, 0, 1, 0, 1, 352]); for i in 0..<704 { XCTAssertEqual(Int16(bitPattern: UInt16(bits(55 + i * 16, 16))), pcm[i]) }; XCTAssertEqual(bits(55 + 704 * 16, 3), 7)
    }

    func testVolume() { XCTAssertEqual(AirPlaySender.decibels(0), -144); XCTAssertEqual(AirPlaySender.decibels(100), 0); XCTAssertEqual(AirPlaySender.decibels(50), -15); XCTAssertEqual(AirPlaySender.decibels(200), 0) }

    func testGreetings() {
        let id = String(repeating: "a", count: 32); func p(_ s: String) -> Greeting? { Greeting.parse(Data(s.utf8)) }
        XCTAssertEqual(p("OSCSYNC 2 48000 \(id) 我的 手机"), Greeting(version: 2, rate: 48000, id: id, name: "我的 手机")); XCTAssertEqual(p("OSCSYNC 2 0 \(id) x\r")?.name, "x"); XCTAssertEqual(p("OSCSYNC 1 44100 Mac 测试"), Greeting(version: 1, rate: 44100, id: "", name: "Mac 测试")); XCTAssertEqual(p("OSCSYNC 2 0 \(id) ")?.name, "Unnamed device")
        for s in ["", "OSCSYNC", "OSCSYNC 1 0 x", "OSCSYNC 2 100 \(id) x", "OSCSYNC 2 999999 \(id) x", "OSCSYNC 2 48000 短 x", "OSCSYNC 2 48000 \(id)", "OSCSYNC 3 48000 \(id) x", "OSCSYNC 2 +48000 \(id) x", "OSCSYNC 2 -1 \(id) x", "OSCSYNC 2 48000 \(String(repeating: "/", count: 32)) x", "GET / HTTP/1.1"] { XCTAssertNil(p(s), s) }
        XCTAssertNil(Greeting.parse(Data([0xff, 0xfe, 0x20]))); XCTAssertNil(p("OSCSYNC 2 48000 \(id) " + String(repeating: "长", count: 60)))
    }

    func testPackets() throws {
        let all = Data([1, 4, 0, 0, 0, 9, 9, 9, 9, 2, 2, 0, 0, 0, 0x6f, 0x6e, 1, 0, 0, 0, 0]); for step in 1...all.count {
            var p = Packets(), got: [(UInt8, Data)] = []; for i in stride(from: 0, to: all.count, by: step) { try p.feed(all[i..<min(all.count, i + step)]) { got.append(($0, Data($1))) } }
            XCTAssertEqual(got.map(\.0), [1, 2, 1]); XCTAssertEqual(got.map(\.1), [Data([9, 9, 9, 9]), Data("on".utf8), Data()])
        }
        for n: [UInt8] in [[1, 0, 1], [0, 0, 128], [255, 255, 255]] { var p = Packets(); XCTAssertThrowsError(try p.feed(Data([1] + n + [n[2]])) { _, _ in }) }
        var p = Packets(), n = 0; try p.feed(Data([1, 0, 0, 1, 0]) + Data(count: 65536)) { n = $1.count }; XCTAssertEqual(n, 65536)
    }
}

final class SoundTests: XCTestCase {
    func testResampling() {
        let r = Ring(); for k in 0..<4000 { let v = Float(sin(2 * Double.pi * 1000 * Double(k) / 44100)); r.add(v, -v) }; XCTAssertEqual(r.written, 0); r.commit(); XCTAssertEqual(r.written, 4000); var worst = 0.0
        for p in stride(from: 1000.0, to: 2000, by: 0.37) { let (a, b) = r.at(p, r.written); XCTAssertEqual(a, -b); worst = max(worst, abs(Double(a) - sin(2 * Double.pi * 1000 * p / 44100))) }; XCTAssertLessThan(worst, 0.002)
        for p in [-5, 0, 3999, 5000, 1e9] { XCTAssertEqual(r.at(p, r.written).0, 0, "没有的地方是静音") }
    }
    func testRingForgetsOldSound() { let r = Ring(); for _ in 0..<300_000 { r.add(1, 1) }; r.commit(); XCTAssertEqual(r.at(1000, r.written).0, 0); XCTAssertEqual(r.at(299_000, r.written).0, 1, accuracy: 0.001) }

    /// 音箱的钟快、慢 200 ppm（真的声卡差几十），时间戳还带正负 0.2 毫秒的抖动：十几秒后平均差不到 0.05 毫秒，一次都不跳
    func testChasingADriftingSpeaker() {
        for ppm in [-200.0, 0, 200] {
            let mix = Ring(), c = Engine.Chase(mix: mix, t0: 0, latency: 22050), out = UnsafeMutablePointer<Float>.allocate(capacity: 1024); defer { out.deallocate() }
            var heard = 0.5 + 0.25, w = 0, late: [Double] = [], x = SystemRandomNumberGenerator()
            for k in 0..<1700 {
                while Double(w) < (heard + 0.2) * 44100 { mix.add(Float(w % 100) / 100, 0); w += 1 }; mix.commit()
                let jitter = Double.random(in: -0.0002...0.0002, using: &x); c.fill(Int64((heard + jitter) * 1e9), 512, out, rate: 48000, offset: 250); heard += 512 / (48000 * (1 + ppm / 1e6)); if k > 1300 { late.append(c.errorMs) }
            }
            XCTAssertLessThan(abs(late.reduce(0, +) / Double(late.count)), 0.05, "\(ppm) ppm，平均"); XCTAssertLessThan(late.map(abs).max()!, 0.2, "\(ppm) ppm，最多"); XCTAssertEqual(c.jumps, 0)
        }
    }
    /// 录音里找那一声：早了晚了都认得出，墙面回声更响也取先到的那声，全是噪声就说没听清
    func testFindsTheChirp() {
        for rate in [44100.0, 48000] { for late in [-0.31, 0, 0.0123, 0.4] {
            var x = (0..<Int(rate * 2)).map { _ in Float.random(in: -0.01...0.01) }
            for (delay, loud) in [(0.0, Float(0.2)), (0.013, 0.26)] { for i in 0..<Int(Double(Align.chirp.count) * rate / 44100) { let p = Double(i) * 44100 / rate, k = Int(p); if k + 1 < Align.chirp.count { x[Int((1 + late + delay) * rate) + i] += loud * (Align.chirp[k] + (Align.chirp[k + 1] - Align.chirp[k]) * Float(p - Double(k))) } } }
            let r = Align.find(x, rate: rate, expect: 1); XCTAssertEqual(r.late, late, accuracy: 0.0005); XCTAssertGreaterThan(r.clear, 6)
        } }
        let quiet = Align.find((0..<96000).map { _ in Float.random(in: -0.05...0.05) }, rate: 48000, expect: 1); XCTAssertLessThan(quiet.clear, 6); XCTAssertEqual(Align.find([], rate: 48000, expect: 1).clear, 0); XCTAssertEqual(Align.find([Float](repeating: 0, count: 96000), rate: 48000, expect: 1).clear, 0)
    }
    func testChirpNoiseAndWeakSignal() {
        // 单个敲击也能产生很高的峰均比，但没有扫频的形状。
        var knock = [Float](repeating: 0, count: 88200)
        knock[44100] = 0.8
        XCTAssertLessThan(Align.find(knock, rate: 44100, expect: 1).clear, 6)
        for seed in 1...8 {
            var state = UInt64(seed)
            var x: [Float] = (0..<88200).map { _ in
                state = state &* 6364136223846793005 &+ 1
                return (Float(state >> 40) / 8388608 - 1) * 0.05
            }
            let noise = Align.find(x, rate: 44100, expect: 1)
            XCTAssertLessThan(noise.clear, 6, "seed \(seed)")
            if seed <= 3 {
                for i in Align.chirp.indices { x[44100 + i] += 0.025 * Align.chirp[i] }
                let weak = Align.find(x, rate: 44100, expect: 1)
                XCTAssertGreaterThan(weak.clear, 6)
                XCTAssertEqual(weak.late, 0, accuracy: 0.0005)
            }
        }
    }
    func testCalibrationRequiresTwoConsistentMeasurements() throws {
        XCTAssertThrowsError(try Align.consistentDelay([]))
        XCTAssertThrowsError(try Align.consistentDelay([1, .nan]))
        XCTAssertThrowsError(try Align.consistentDelay([1, 4, 9.1]))
        XCTAssertEqual(try Align.consistentDelay([9, 1]), 5)
        XCTAssertEqual(try Align.consistentDelay([-12, -14, -9]), -12)
    }
    func testBigShiftJumpsSmallOneSlides() {
        let mix = Ring(); for _ in 0..<200_000 { mix.add(0.5, 0.5) }; mix.commit(); let c = Engine.Chase(mix: mix, t0: 0, latency: 0), out = UnsafeMutablePointer<Float>.allocate(capacity: 1024); defer { out.deallocate() }; var t = 1.0
        func go(_ n: Int, _ off: Double, mute: Bool = false, gain: Float = 1) { for _ in 0..<n { c.fill(Int64(t * 1e9), 480, out, rate: 48000, offset: off, gain: mute ? 0 : gain); t += 0.01 } }
        go(50, 0); XCTAssertEqual(c.jumps, 0); go(1, 20); XCTAssertEqual(c.jumps, 0); go(100, 20); go(1, 200); XCTAssertEqual(c.jumps, 1); XCTAssertEqual(out[0], 0, "跳过去要从静音慢慢起来"); go(5, 200); XCTAssertEqual(out[900], 0.5, accuracy: 0.001)
        go(1, 200, mute: true); XCTAssertGreaterThan(out[10], 0.3, "静音也要收小，不能一刀切"); go(1, 200, mute: true); XCTAssertEqual(out[0], 0)
        go(2, 200, gain: 0.25); XCTAssertEqual(out[0], 0.125, accuracy: 0.001, "设备自己调不了音量的，在这儿调小"); go(1, 200, gain: 0.5); XCTAssertLessThan(out[0], 0.13, "慢慢走过去，不能一下子变"); go(1, 200, gain: 0.5); XCTAssertEqual(out[0], 0.25, accuracy: 0.001)
    }
    func testSurround() { var s = Engine.Surround(), centre = 0.0, side = 0.0; for i in 0..<44100 { let v = sin(2 * Double.pi * 1000 * Double(i) / 44100); var l = v, r = v; s.turn(&l, &r); XCTAssertEqual(l, r); if i > 1000 { centre = max(centre, abs(l)) } }; s = .init(); for i in 0..<44100 { let v = sin(2 * Double.pi * 1000 * Double(i) / 44100); var l = v, r = -v; s.turn(&l, &r); if i > 1000 { side = max(side, abs(l)) } }; XCTAssertGreaterThan(side, centre * 4, "人声留在前面") }
    /// 先乘后除的话，连放 58 小时就溢出崩掉
    func testClockForWeeks() { for h in [0, 1, 58, 59, 24 * 30, 24 * 365] { let n = Int64(h) * 3600 * 44100; XCTAssertEqual(Clock.nanos(frames: n), Int64(h) * 3600 * 1_000_000_000) }; XCTAssertEqual(Clock.nanos(frames: 44101), 1_000_022_675) }
    func testClip() { XCTAssertEqual(Engine.clip(2), 32767); XCTAssertEqual(Engine.clip(-2), -32767); XCTAssertEqual(Engine.clip(0), 0) }
}

final class GateTests: XCTestCase {
    private let suite = "oscsync-gate-tests-\(getpid())"; private var box: UserDefaults!, t = 1000.0, gate: Gate!, asked: [Gate.Visitor] = [], gone: [Gate.Visitor] = []
    private let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)
    override func setUp() { box = UserDefaults(suiteName: suite)!; box.removePersistentDomain(forName: suite); fresh() }
    override func tearDown() { box.removePersistentDomain(forName: suite) }
    private func fresh() { gate = Gate(settings: box, clock: { [unowned self] in self.t }); gate.ask = { [unowned self] in self.asked.append($0) }; gate.withdraw = { [unowned self] v, _ in self.gone.append(v) } }

    func testAllowOnceThenRemember() {
        guard case .wait(let say, let code?, "") = gate.check(a, "手机", "192.168.1.2") else { return XCTFail() }; XCTAssertEqual(asked.count, 1); XCTAssertEqual(asked[0].code, code); XCTAssertEqual(code.count, 4); XCTAssertTrue(say.contains(code))
        t += 0.5; XCTAssertEqual(gate.check(a, "手机", "192.168.1.2"), .wait(say: say, code: code)); XCTAssertEqual(asked.count, 1, "不能一直弹"); XCTAssertTrue(gate.reply(asked[0], true)); XCTAssertEqual(gone, asked); XCTAssertEqual(gate.check(a, "手机", "192.168.1.9"), .enter); fresh(); XCTAssertEqual(gate.check(a, "手机", "192.168.1.2"), .enter, "重开也记得"); XCTAssertEqual(gate.allowed, [a: "手机"])
    }
    private let other = Gate.Verdict.wait(say: "The Mac is asking about another device. One moment", code: nil, why: "queue"), soon = Gate.Verdict.wait(say: "The Mac has just asked about another device. One moment", code: nil, why: "queue")
    private func why(_ v: Gate.Verdict) -> String { if case .no(_, let w) = v { return w }; return "" }
    func testOneAtATime() { _ = gate.check(a, "甲", "192.168.1.2"); XCTAssertEqual(gate.check(b, "乙", "192.168.1.3"), other); XCTAssertEqual(asked.count, 1); gate.reply(asked[0], true); XCTAssertEqual(gate.check(b, "乙", "192.168.1.3"), soon, "刚点完，隔几秒再弹，免得连着点错"); t += 3; _ = gate.check(b, "乙", "192.168.1.3"); XCTAssertEqual(asked.map(\.name), ["甲", "乙"]) }
    func testRefusalsGetLonger() {
        for wait in [60.0, 600, 86400] { _ = gate.check(a, "x", "192.168.1.2"); gate.reply(asked.last!, false); t += wait - 1; XCTAssertEqual(why(gate.check(b, "换个暗号也不行", "192.168.1.2")), "refused"); t += 2 }
        XCTAssertEqual(asked.count, 3); if case .wait = gate.check(a, "x", "192.168.1.2") {} else { XCTFail("过了时间可以再问") }; XCTAssertTrue(gate.allowed.isEmpty)
    }
    /// 手机一锁屏就不来问了，人正往 Mac 这边走：窗替它留 45 秒，这期间点了算数
    func testClickCountsWhileTheVisitorIsAway() { _ = gate.check(a, "x", "192.168.1.2"); t += 44; gate.sweep(); XCTAssertTrue(gone.isEmpty); XCTAssertTrue(gate.reply(asked[0], true)); t += 600; XCTAssertEqual(gate.check(a, "x", "192.168.1.2"), .enter) }
    func testVisitorLeaves() {
        _ = gate.check(a, "x", "192.168.1.2"); t += 46; gate.sweep(); XCTAssertEqual(gone.count, 1, "走了太久窗要收掉"); XCTAssertFalse(gate.reply(asked[0], true), "窗都收了，点的不算数"); XCTAssertTrue(gate.allowed.isEmpty); XCTAssertEqual(gate.check(a, "x", "192.168.1.2"), soon); t += 3; _ = gate.check(a, "x", "192.168.1.2"); XCTAssertEqual(asked.count, 2, "回来了再问")
    }
    func testNobodyClicks() {
        var last = gate.check(a, "x", "192.168.1.2"); for _ in 0..<200 where why(last).isEmpty { t += 0.5; last = gate.check(a, "x", "192.168.1.2") }; XCTAssertEqual(why(last), "expired"); XCTAssertEqual(t, 1090.5, "90 秒"); XCTAssertEqual(gone.count, 1); t += 6; _ = gate.check(a, "x", "192.168.1.2"); XCTAssertEqual(asked.count, 2)
    }
    func testGivesWayToTheNext() { _ = gate.check(a, "甲", "192.168.1.2"); t += 5; XCTAssertEqual(gate.check(b, "乙", "192.168.1.3"), other); t += 2; XCTAssertEqual(gate.check(b, "乙", "192.168.1.3"), soon, "甲七秒没来，后面有人等着"); XCTAssertEqual(gone.map(\.name), ["甲"]); t += 3; _ = gate.check(b, "乙", "192.168.1.3"); XCTAssertEqual(asked.last?.name, "乙") }
    /// 换着暗号、换着地址来也刷不了屏：十分钟里白弹三次就先不弹
    func testStopsAskingInVain() {
        for i in 0..<3 { _ = gate.check(a + "\(i)", "x", "192.168.1.\(i)"); t += 46; gate.sweep(); t += 4 }; XCTAssertEqual(asked.count, 3); XCTAssertEqual(why(gate.check(b, "y", "192.168.1.9")), "many"); XCTAssertEqual(asked.count, 3)
        _ = gate.newKey(); _ = gate.check(b, "y", "192.168.1.9"); XCTAssertEqual(asked.count, 4, "有人在 Mac 前面打开了二维码，又可以弹了"); t += 700; _ = gate.check(a, "x", "192.168.1.2"); t += 3; _ = gate.check(a, "x", "192.168.1.2"); XCTAssertEqual(asked.count, 5)
    }
    /// 锁着屏、有东西占满屏幕：先不弹，对方知道在等什么；过去了才问。弹着的时候锁了屏，收起来，不算白弹
    func testWaitsUntilSomebodyCanSeeIt() {
        var now: Gate.Away? = .locked; gate.away = { now }; func why() -> String { if case .wait(_, nil, let w) = gate.check(a, "x", "192.168.1.2") { return w }; return "问了" }
        XCTAssertEqual(why(), "locked"); now = .fullScreen; XCTAssertEqual(why(), "full_screen"); XCTAssertTrue(asked.isEmpty); now = nil; XCTAssertEqual(why(), "问了"); XCTAssertEqual(asked.count, 1); now = .fullScreen; gate.sweep(); XCTAssertTrue(gone.isEmpty, "已经弹着的，全屏不收"); now = .locked; gate.sweep(); XCTAssertEqual(gone.count, 1); XCTAssertEqual(why(), "locked")
        for _ in 0..<5 { now = nil; XCTAssertEqual(why(), "问了"); now = .locked; gate.sweep(); t += 1 }; XCTAssertEqual(asked.count, 6, "锁屏收起来的不算白弹，不会就此不问了"); now = nil; XCTAssertEqual(why(), "问了"); XCTAssertTrue(gate.reply(asked.last!, true)); XCTAssertEqual(gate.check(a, "x", "192.168.1.2"), .enter)
    }
    /// 弹窗里要分得清：想放声音，还是只想遥控
    func testRemoteIsNotASource() { _ = gate.check(a, "x", "192.168.1.2", sound: false); XCTAssertEqual(asked.map(\.sound), [false]); gate.reply(asked[0], true); t += 3; _ = gate.check(b, "y", "192.168.1.3"); XCTAssertEqual(asked.last?.sound, true) }
    func testScannedKeyLetsInOnce() {
        var joined: [String] = []; gate.welcomed = { joined += [$0, $1, $2] }; let k = gate.newKey(); XCTAssertEqual(k.count, 16); XCTAssertEqual(gate.check(a, "手机", "192.168.1.2", key: k), .enter); XCTAssertEqual(joined, [a, "手机", "192.168.1.2"]); XCTAssertTrue(asked.isEmpty); XCTAssertEqual(gate.allowed, [a: "手机"])
        if case .wait = gate.check(b, "乙", "192.168.1.3", key: k) {} else { XCTFail("用一次就作废") }; gate.reply(asked[0], false); XCTAssertEqual(why(gate.check(b, "乙", "192.168.1.3", key: "")), "refused"); XCTAssertEqual(gate.check(b, "乙", "192.168.1.3", key: gate.newKey()), .enter, "点过不允许，自己拿着手机来扫也行")
        gate.newcomers = false; let c = String(repeating: "c", count: 20); for bad in ["", "猜的", k] { XCTAssertEqual(why(gate.check(c, "丙", "192.168.1.4", key: bad)), "closed") }; let old = gate.newKey(); t += 301; XCTAssertEqual(why(gate.check(c, "丙", "192.168.1.4", key: old)), "closed", "过期"); let shut = gate.newKey(); gate.dropKey(); XCTAssertEqual(why(gate.check(c, "丙", "192.168.1.4", key: shut)), "closed", "那一页关了"); XCTAssertEqual(gate.check(c, "丙", "192.168.1.4", key: gate.newKey()), .enter)
        let seen = gate.newKey(); XCTAssertEqual(gate.check(a, "手机", "192.168.1.2", key: seen), .enter); XCTAssertEqual(why(gate.check(String(repeating: "d", count: 20), "丁", "192.168.1.5", key: seen)), "closed", "允许过的又扫一遍，那把钥匙也用掉了")
    }
    func testNewcomersOffAndForget() {
        gate.newcomers = false; XCTAssertEqual(why(gate.check(a, "x", "192.168.1.2")), "closed"); XCTAssertTrue(asked.isEmpty); gate.newcomers = true; _ = gate.check(a, "x", "192.168.1.2"); gate.newcomers = false; XCTAssertEqual(gone.count, 1, "不问了，窗也收掉"); gate.newcomers = true; t += 3; _ = gate.check(a, "x", "192.168.1.2"); gate.reply(asked[1], true); gate.newcomers = false; XCTAssertEqual(gate.check(a, "x", "192.168.1.2"), .enter, "老设备不受影响")
        gate.newcomers = true; var dropped: [String] = []; gate.forgotten = { dropped.append($0) }; gate.forget(a); XCTAssertEqual(dropped, [a]); t += 3; XCTAssertEqual(why(gate.check(a, "x", "192.168.1.2")), "refused", "它还开着，别马上又弹窗"); t += 600; _ = gate.check(a, "x", "192.168.1.2"); XCTAssertEqual(asked.count, 3)
    }
    func testNamesCannotLie() {
        XCTAssertEqual(Gate.clean("正常 名字"), "正常 名字"); XCTAssertEqual(Gate.clean("a\u{202E}b\u{200B}c\n\"d\\"), "abcd"); XCTAssertEqual(Gate.clean("手机」已允许「“x”『y』"), "手机已允许xy", "引号是我们拿来框名字的"); XCTAssertEqual(Gate.clean(" \u{2028} "), "Unnamed device"); XCTAssertEqual(Gate.clean(String(repeating: "长", count: 99)).count, 40)
        XCTAssertFalse(Gate.good("短")); XCTAssertFalse(Gate.good(String(repeating: "a", count: 65))); XCTAssertFalse(Gate.good(a + " x")); XCTAssertTrue(Gate.good("Ab9._-Ab9._-Ab9._-"))
    }
    func testHostIdStays() { let i = gate.hostId; XCTAssertEqual(i.count, 16); XCTAssertTrue(Gate.good(i)); fresh(); XCTAssertEqual(gate.hostId, i) }

    func testWhoIsTrusted() {
        func trust(_ r: String, _ l: String, tail: Bool = true) -> Trust { Trust.of(remote: IPv4Address(r)!, local: IPv4Address(l)!) { _ in tail } }
        XCTAssertEqual(trust("127.0.0.1", "127.0.0.1"), .direct); XCTAssertEqual(trust("100.101.1.1", "100.102.1.1"), .direct); XCTAssertEqual(trust("100.101.1.1", "100.102.1.1", tail: false), .refuse, "运营商、热点也用这段地址")
        for ip in ["192.168.1.9", "10.3.4.5", "172.16.0.1", "172.31.255.1"] { XCTAssertEqual(trust(ip, "192.168.1.2"), .ask, ip) }; for ip in ["8.8.8.8", "172.32.0.1", "192.169.0.1", "169.254.1.1", "100.63.0.1", "100.128.0.1"] { XCTAssertEqual(trust(ip, "192.168.1.2"), .refuse, ip) }
        XCTAssertEqual(trust("192.168.1.9", "8.8.8.8"), .refuse); XCTAssertEqual(trust("100.101.1.1", "192.168.1.2"), .ask); XCTAssertEqual(trust("192.168.1.9", "100.102.1.1"), .ask); XCTAssertFalse(Trust.isTailscale(IPv4Address("127.0.0.1")!)); XCTAssertFalse(Trust.isTailscale(IPv4Address("100.99.98.97")!)); XCTAssertEqual(Trust.of(nil, nil), .refuse)
    }
}

final class SyncTests: XCTestCase {
    private let suite = "oscsync-sync-tests-\(getpid())"; private var box: UserDefaults!
    override func setUp() { box = UserDefaults(suiteName: suite)!; box.removePersistentDomain(forName: suite) }
    override func tearDown() { box.removePersistentDomain(forName: suite) }
    private func make(pods: [Pod] = [], volume: UnsafeMutablePointer<Double>? = nil) -> HostSync {
        HostSync(.init(outputs: { [.init(raw: "usb", name: "桌面音箱", on: true), .init(raw: "tv", name: "电视", on: false)] }, speaker: { _ in FakeSpeaker { _, _ in } }, volume: { _ in volume?.pointee }, setVolume: { volume?.pointee = $1 }, pods: { _, _ in pods }, scan: {}, own: { throw HostError("不该走到这") }), settings: box, host: { ("abc", "测试") })
    }
    /// 没找到：自己试上几分钟才算了，不是试几次就停。停的是谁的声音说得出来
    func testKeepsTryingForAWhile() {
        let s = make(); s.retryStep = 0.01; s.patience = 0.6; let t = Date(); s.turnOn(); until("在试") { s.status.problem == .noPod && s.status.phase == .connecting }; XCTAssertFalse(s.status.played); until("算了") { !s.wanted }; XCTAssertGreaterThan(Date().timeIntervalSince(t), 0.55); XCTAssertEqual(s.status, .init(phase: .off, message: "No HomePod found", problem: .noPod)); XCTAssertNil(s.state()["ended"], "Mac 自己的声音不会停"); XCTAssertEqual(s.state()["played"] as? Bool, false)
        let n = NetSource(Greeting(rate: 48000, id: "", name: "小林的手机")); s.play(n); until("手机的也算了") { !s.wanted }; XCTAssertFalse(n.alive); XCTAssertEqual(s.state()["ended"] as? String, "小林的手机"); XCTAssertEqual(s.state()["trouble"] as? String, "homepod_missing"); s.turnOff(); XCTAssertNil(s.state()["ended"]); XCTAssertNil(s.state()["trouble"])
    }
    func testTurnOffWhileTrying() { let s = make(); s.turnOn(); s.turnOff(); Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(s.status, .init()); XCTAssertFalse(s.wanted) }
    func testCommands() {
        let v = UnsafeMutablePointer<Double>.allocate(capacity: 1); v.pointee = 20; defer { v.deallocate() }; let pod = Pod(name: "客厅", host: "127.0.0.1", port: 1), pod2 = Pod(name: "卧室", host: "127.0.0.1", port: 1), s = make(pods: [pod, pod2], volume: v)
        for c in ["podvol 45", "speaker 33", "offset -20", "rear 1", "latency 66150", "output \(HostSync.Item(raw: "tv", name: "", on: false).id)", "pod \(HostSync.Item(raw: "卧室", name: "", on: false).id)", " mute 1 ", "scan"] { XCTAssertNil(s.command(c), c) }
        XCTAssertEqual(s.podVolume, 45); XCTAssertEqual(v.pointee, 33); XCTAssertEqual(s.offset, -20); XCTAssertTrue(s.rear); XCTAssertEqual(s.latency, 66150); XCTAssertEqual(s.output, "tv"); XCTAssertEqual(s.podName, "卧室"); XCTAssertEqual(s.outputs.map(\.on), [false, true]); XCTAssertEqual(s.pods.map(\.on), [false, true])
        XCTAssertFalse(s.mute, "没在放：静音静的是设备，这个假设备静不了"); s.retryStep = 30; s.turnOn(); XCTAssertNil(s.command("mute 1")); XCTAssertTrue(s.mute); XCTAssertNil(s.command("speaker 0")); XCTAssertTrue(s.mute); XCTAssertNil(s.command("speaker 5")); XCTAssertFalse(s.mute, "调大会取消静音"); XCTAssertNil(s.command("mute 1")); for c in ["speaker 4", "speaker 4"] { XCTAssertNil(s.command(c)) }; XCTAssertTrue(s.mute, "调小不会"); s.restart(); XCTAssertTrue(s.mute, "重接的，静音留着"); s.turnOff(); XCTAssertFalse(s.mute); s.turnOn(); XCTAssertFalse(s.mute, "新开的从不静音开始"); s.turnOff()
        for (c, e) in [("", "unknown_command"), ("飞", "unknown_command"), ("on now please", "unknown_command"), ("podvol", "bad_value"), ("podvol 101", "bad_value"), ("podvol -1", "bad_value"), ("podvol nan", "bad_value"), ("podvol 0x10", "bad_value"), ("offset 1501", "bad_value"), ("latency 1e300", "bad_value"), ("latency 44100", "bad_value"), ("rear 2", "bad_value"), ("mute 0.5", "bad_value"), ("output zz", "not_found"), ("next", "failed"), ("calibrate", "failed")] { XCTAssertEqual(s.command(c)?.code, e, c) }
        XCTAssertEqual(s.podVolume, 45); XCTAssertEqual(s.latency, 66150); let j = s.state(); XCTAssertEqual(j["podVolume"] as? Double, 45); XCTAssertEqual((j["host"] as? [String: String])?["id"], "abc"); XCTAssertNil(j["media"]); XCTAssertTrue(JSONSerialization.isValidJSONObject(j))
    }
    /// 键盘上的静音键静的是设备：放着的时候算两边都静；没在放的时候，遥控的静音就是静设备
    func testTheMuteKeyCounts() {
        let key = OSAllocatedUnfairLock(initialState: false); var w = HostSync.World(outputs: { [.init(raw: "usb", name: "桌面音箱", on: true)] }, speaker: { _ in FakeSpeaker { _, _ in } }, volume: { _ in 20 }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("x") }); w.muted = { _ in key.withLock { $0 } }; w.setMuted = { _, v in key.withLock { $0 = v } }
        let s = HostSync(w, settings: box); XCTAssertNil(s.command("mute 1")); XCTAssertTrue(key.withLock { $0 }); XCTAssertEqual(s.state()["mute"] as? Bool, true); XCTAssertNil(s.command("mute 0")); XCTAssertFalse(key.withLock { $0 })
        key.withLock { $0 = true }; until("按了静音键，看得出来") { _ = s.state(); return s.mute }; s.retryStep = 30; s.turnOn(); XCTAssertNil(s.command("mute 0")); XCTAssertFalse(key.withLock { $0 }, "放开时设备自己的也放开"); XCTAssertFalse(s.mute); s.turnOff()
    }
    /// 选过「卧室」，局域网里只有「客厅」：说没找到，绝不拿客厅顶上
    func testNeverPlaysInAnotherRoom() {
        let s = make(pods: [Pod(name: "客厅", host: "127.0.0.1", port: 1)]); s.podName = "卧室"; s.retryStep = 0.01; s.patience = 0.3; s.turnOn(); until("算了") { !s.wanted }
        XCTAssertEqual(s.status.problem, .noPod); XCTAssertTrue(s.status.message.contains("卧室")); XCTAssertEqual(s.engine == nil, true)
    }
    /// 好几头同时按：换延迟、开、关、来新设备。停下来以后，还活着的来源只能是正在放的那一个
    func testNobodyIsForgottenWhenEveryoneShouts() {
        let s = make(pods: [Pod(name: "客厅", host: "127.0.0.1", port: 1)]); s.retryStep = 0.01; let all = (0..<60).map { NetSource(Greeting(rate: 48000, id: "", name: "设备 \($0)")) }, g = DispatchGroup()
        for (i, n) in all.enumerated() { DispatchQueue.global().async(group: g) { s.play(n); if i % 3 == 0 { s.latency = HostSync.latencies[i / 3 % 3] }; if i % 7 == 0 { s.turnOff() }; if i % 5 == 0 { n.end("turned_off", "") } } }
        XCTAssertEqual(g.wait(timeout: .now() + 20), .success); s.turnOff(); Thread.sleep(forTimeInterval: 0.3); XCTAssertFalse(s.wanted); XCTAssertEqual(all.filter(\.alive).map(\.name), [], "有人以为自己还连着")
    }
    func testDeadNewcomerDoesNotPushAnyoneOut() { let s = make(pods: [Pod(name: "客厅", host: "127.0.0.1", port: 1)]), a = NetSource(Greeting(rate: 48000, id: "", name: "甲")), b = NetSource(Greeting(rate: 48000, id: "", name: "乙")); s.play(a); b.end("turned_off", ""); s.play(b); XCTAssertTrue(a.alive); XCTAssertEqual(s.status.source, "甲"); s.turnOff() }
    func testSleepAndWake() { let s = make(pods: [Pod(name: "客厅", host: "127.0.0.1", port: 1)]); s.turnOn(); s.slept(); XCTAssertFalse(s.wanted); s.woke(); Thread.sleep(forTimeInterval: 0.2); XCTAssertTrue(s.wanted, "自己的声音醒来接着放"); s.turnOff(); let a = NetSource(Greeting(rate: 48000, id: "", name: "甲")); s.play(a); s.slept(); s.woke(); Thread.sleep(forTimeInterval: 0.2); XCTAssertFalse(s.wanted, "别的设备的，它自己会再连") }
    /// 开盖几秒又合上：没真的接上之前，下次开盖还接着放
    func testNapSurvivesAQuickPeek() { let s = make(); s.retryStep = 30; s.turnOn(); for _ in 0..<3 { s.slept(); XCTAssertFalse(s.wanted); s.woke(); s.slept() }; s.woke(); Thread.sleep(forTimeInterval: 0.2); XCTAssertTrue(s.wanted); s.turnOff(); s.slept(); s.woke(); Thread.sleep(forTimeInterval: 0.2); XCTAssertFalse(s.wanted, "人按过停就不算") }
    /// 再试一次：手机不用断，来源不变；关着就当是开
    func testAgain() { let s = make(pods: [Pod(name: "客厅", host: "127.0.0.1", port: 1)]); s.retryStep = 30; XCTAssertNil(s.command("again")); XCTAssertTrue(s.wanted); s.turnOff(); let a = NetSource(Greeting(rate: 48000, id: "", name: "甲")); s.play(a); XCTAssertNil(s.command("again")); XCTAssertTrue(a.alive); XCTAssertEqual(s.status.source, "甲"); XCTAssertEqual(s.status.phase, .connecting); s.turnOff(); XCTAssertFalse(a.alive) }
    func testSaysWhichPodAndWhichLanguage() { let s = make(pods: [Pod(name: "客厅", host: "127.0.0.1", port: 1)]); XCTAssertEqual(s.state()["pod"] as? String, ""); s.podName = "卧室"; XCTAssertEqual(s.state()["pod"] as? String, "卧室", "不在也说得出名字"); XCTAssertEqual(s.state()["lang"] as? String, "en"); Tongue.use(.chinese); XCTAssertEqual(s.state()["lang"] as? String, "zh"); Tongue.use(.system) }
    /// 没找到就停了，后来它出现了：不再说“没找到”，也不自己响起来
    func testForgivesWhenItTurnsUp() {
        let there = OSAllocatedUnfairLock(initialState: [Pod]()); let s = HostSync(.init(outputs: { [.init(raw: "usb", name: "桌面音箱", on: true)] }, speaker: { _ in FakeSpeaker { _, _ in } }, volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in there.withLock { $0 } }, scan: {}, own: { throw HostError("x") }), settings: box)
        s.retryStep = 0.01; s.patience = 0.1; s.turnOn(); until("放弃") { !s.wanted }; s.podsChanged(); XCTAssertEqual(s.status.problem, .noPod); there.withLock { $0 = [Pod(name: "客厅", host: "127.0.0.1", port: 1)] }; s.podsChanged(); XCTAssertEqual(s.status, .init()); XCTAssertFalse(s.wanted)
    }
    /// 头一回用，系统还在问能不能用本地网络：等着，不说没找到；点了不允许才说
    func testWaitsForTheLocalNetworkQuestion() {
        let asking = OSAllocatedUnfairLock(initialState: true); var w = HostSync.World(outputs: { [] }, speaker: { _ in throw HostError("x") }, volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("x") }); w.barred = { true }; w.asking = { asking.withLock { $0 } }; let s = HostSync(w, settings: box); s.retryStep = 0.01; s.turnOn()
        until("说在等") { s.status.problem == .noNetworkAccess && s.status.phase == .connecting }; Thread.sleep(forTimeInterval: 0.5); XCTAssertTrue(s.wanted); asking.withLock { $0 = false }; until("不让就停") { !s.wanted }; XCTAssertEqual(s.status.problem, .noNetworkAccess)
    }
    func testLocalNetworkQuestionIsAskedOnce() {
        var t = 0.0; func fresh() -> LocalNetwork { LocalNetwork(settings: box, clock: { t }) }; var n = fresh(); XCTAssertFalse(n.barred); n.denied(); XCTAssertTrue(n.asking); XCTAssertTrue(n.barred); t = 29; n.denied(); XCTAssertTrue(n.asking); t = 31; XCTAssertFalse(n.asking, "半分钟还没点，就当不让"); XCTAssertTrue(n.barred); n = fresh(); n.denied(); XCTAssertFalse(n.asking, "问过了，重开以后也不再等")
        box.removeObject(forKey: "networkAsked"); n = fresh(); n.denied(); n.allowed(); XCTAssertFalse(n.barred); n.denied(); XCTAssertFalse(n.asking, "给过又收回去的，马上说")
    }
    func testMissingPodIsNotShownAsInUse() { let s = make(pods: [Pod(name: "客厅", host: "127.0.0.1", port: 1)]); XCTAssertEqual(s.pods.map(\.on), [true]); s.podName = "卧室"; XCTAssertEqual(s.pods.map(\.on), [false], "不然点不动客厅，换不过去") }
    func testAsksForHelpAtOnceWhenRetryingIsPointless() { var w = HostSync.World(outputs: { [] }, speaker: { _ in throw HostError("没有音箱", .noSpeaker) }, volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("x") }); w.barred = { true }; let s = HostSync(w, settings: box); s.retryStep = 30; s.turnOn(); let end = Date().addingTimeInterval(3); while s.wanted, Date() < end { Thread.sleep(forTimeInterval: 0.02) }; XCTAssertEqual(s.status.problem, .noNetworkAccess); XCTAssertFalse(s.wanted) }
    func testOnWhileSomeoneElsePlays() { let s = make(pods: [Pod(name: "客厅", host: "127.0.0.1", port: 1)]), a = NetSource(Greeting(rate: 48000, id: "", name: "甲")); s.play(a); XCTAssertEqual(s.command("on")?.code, "failed"); XCTAssertEqual(s.status.source, "甲"); s.turnOff() }
    func testSettingsSurvive() { let s = make(); s.offset = 123; s.podVolume = 61; s.rear = true; s.latency = 11025; let n = make(); XCTAssertEqual(n.offset, 123); XCTAssertEqual(n.podVolume, 61); XCTAssertTrue(n.rear); XCTAssertEqual(n.latency, 11025) }

    func testLinkedChoiceIsReportedAndSavedWithoutChangingVolume() {
        let s = make()
        XCTAssertEqual(s.state()["linked"] as? Bool, true)
        XCTAssertNil(s.command("link 0")); XCTAssertFalse(s.linked)
        XCTAssertEqual(s.command("link 2")?.code, "bad_value")
        XCTAssertEqual(make().state()["linked"] as? Bool, false)
        XCTAssertNil(s.command("link 1")); XCTAssertTrue(make().linked)
        XCTAssertEqual(s.podVolume, 30); XCTAssertEqual(s.speakerVolume, 100)
    }

    func testDisplayVolumeIsIndependentForEachOutput() {
        let s = make()
        XCTAssertEqual(s.state()["speakerVolume"] as? Int, 100)
        XCTAssertNil(s.command("speaker 23"))
        s.output = "tv"; until("切到另一台显示器") { s.speakerVolume == 100 }
        XCTAssertNil(s.command("speaker 45"))
        s.output = "usb"; until("原音量") { s.speakerVolume == 23 }
        XCTAssertEqual(make().speakerVolume, 23)
    }

    func testGivingUpAfterWakeCancelsFutureResumes() {
        let s = make(); s.retryStep = 0.01; s.patience = 0.1
        s.turnOn(); s.slept(); XCTAssertTrue(s.napping); s.woke()
        until("放弃连接") { s.status.problem == .noPod && !s.wanted }
        XCTAssertFalse(s.napping); s.slept(); s.woke()
        Thread.sleep(forTimeInterval: 0.05); XCTAssertFalse(s.wanted); XCTAssertFalse(s.napping)
    }

    func testMuteCoversTheOutputDuringAReconnect() {
        let muted = OSAllocatedUnfairLock(initialState: false)
        var w = HostSync.World(outputs: { [.init(raw: "usb", name: "测试", on: true)] }, speaker: { _ in throw HostError("") },
                               volume: { _ in 20 }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("") })
        w.muted = { _ in muted.withLock { $0 } }
        w.setMuted = { _, v in muted.withLock { $0 = v } }
        let s = HostSync(w, settings: box)
        s.turnOn(); s.mute = true; s.restart()
        XCTAssertTrue(muted.withLock { $0 }); XCTAssertTrue(s.mute)
        s.slept(); XCTAssertTrue(muted.withLock { $0 })
        s.turnOff(); XCTAssertFalse(muted.withLock { $0 })
    }
}

final class WebTests: XCTestCase {
    private func parse(_ s: String) -> WebAsk.Got { WebAsk.parse(Data(s.utf8)) }
    func testRequests() {
        XCTAssertEqual(parse("POST /api/do HTTP/1.1\r\nHost: a\r\nContent-Length: 2\r\n\r\nonXX"), .ask(WebAsk(method: "POST", path: "/api/do", head: ["host": "a", "content-length": "2"], body: "on"))); XCTAssertEqual(parse("GET / HTTP/1.1\r\nHost: a\r\n"), .more); XCTAssertEqual(parse("POST / HTTP/1.1\r\nContent-Length: 5\r\n\r\nab"), .more)
        for b in ["\r\n\r\n", "GET /\r\n\r\n", "GET / HTTP/1.1\r\nno colon\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: 99999999999999999999\r\n\r\n", "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n", String(repeating: "x", count: 9000)] { XCTAssertEqual(parse(b), .bad, String(b.prefix(40))) }
        if case .ask(let q) = parse("GET / HTTP/1.1\r\nX-Real-IP: 1\r\nx-real-ip: 2\r\n\r\n") { XCTAssertEqual(q.head["x-real-ip"], "1") } else { XCTFail() }
    }
    func testOnlyItsOwnNames() {
        let l = NWEndpoint.hostPort(host: .ipv4(IPv4Address("192.168.1.20")!), port: 8788); func ok(_ h: String) -> Bool { WebRemote.named(h, l, me: "Study-Mac.local") }
        for h in ["192.168.1.20", "192.168.1.20:8788", "localhost:1", "study-mac", "Study-Mac.local:8788", "study-mac.local.", "study-mac.tail1234.ts.net"] { XCTAssertTrue(ok(h), h) }
        for h in ["", ":80", "192.168.1.21", "192.168.1.20.evil.com", "0xC0A80114", "study-mac.evil.com", "evil-study-mac.local", "study-mac.local.evil.com", "a.b.ts.net", "192.168.1.20:80:80", "192.168.1.20:x"] { XCTAssertFalse(ok(h), h) }
    }
    func testLocalEndpointWithAnInterface() throws {
        let host = IPv4Address.loopback.rawValue.map(String.init).joined(separator: ".")
        let scoped = try XCTUnwrap(IPv4Address(host + "%lo0"))
        XCTAssertNotNil(scoped.interface)
        XCTAssertTrue(WebRemote.named(host, .hostPort(host: .ipv4(scoped), port: .any), me: "test"))
    }
}

final class MacHostTests: XCTestCase {
    private func silentHost(_ settings: UserDefaults) -> MacHost {
        MacHost(settings: settings, world: .init(outputs: { [] }, speaker: { _ in throw HostError("") },
            volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {},
            own: { throw HostError("") }), log: { _ in })
    }

    func testWakeDoesNotPublishStaleNameOrRestartAfterQuit() {
        let suite = "oscsync-wake-name-" + UUID().uuidString
        let box = UserDefaults(suiteName: suite)!
        let host = silentHost(box)
        defer { host.quit(); box.removePersistentDomain(forName: suite) }
        XCTAssertFalse(host.wantsGuests)
        host.setOpen(true, port: 0, loopback: true)
        until("loopback ready") { host.isOpen && host.page != nil }
        host.hub.announced("Studio")
        until("announced") { host.announced == "Studio" }
        host.slept()
        XCTAssertNil(host.announced)
        host.hub.announced("Late")
        XCTAssertNil(host.announced)
        host.woke(after: 0.15)
        host.hub.announced("Also late")
        XCTAssertNil(host.announced)
        host.quit()
        let port = host.hub.bound
        Thread.sleep(forTimeInterval: 0.45)
        XCTAssertEqual(host.hub.bound, port)
        XCTAssertFalse(host.isOpen)
        XCTAssertNil(host.page)
        XCTAssertNil(host.announced)
        XCTAssertTrue(host.wantsGuests)
    }

    func testQuitDuringPortConflictPreventsLateRetry() throws {
        let suite = "oscsync-quit-retry-" + UUID().uuidString
        let box = UserDefaults(suiteName: suite)!
        let other = HubServer(Gate(settings: box))
        let host = silentHost(box)
        defer { other.stop(); host.quit(); box.removePersistentDomain(forName: suite) }
        try other.start(port: 0, loopback: true)
        host.retry = 0.25
        host.setOpen(true, port: other.bound, loopback: true)
        until("real port conflict") { !host.trouble.isEmpty && host.page != nil }
        host.quit()
        other.stop()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertFalse(host.isOpen)
        XCTAssertNil(host.page)
        XCTAssertTrue(host.wantsGuests)
    }

    func testWakeReopensBothListeners() throws {
        let suite = "oscsync-wake-\(getpid())", box = UserDefaults(suiteName: suite)!
        let m = MacHost(settings: box, world: .init(outputs: { [] }, speaker: { _ in throw HostError("") }, volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("") }), log: { _ in })
        defer { m.quit(); box.removePersistentDomain(forName: suite) }
        m.setOpen(true, port: 0, loopback: true)
        until("两边都开好") { m.isOpen && m.page != nil }
        let hub = m.hub.bound, web = m.web.bound
        m.setOpen(false, loopback: true); until("关了") { !m.isOpen }
        let count = OSAllocatedUnfairLock(initialState: 0)
        m.onChange = { count.withLock { $0 += 1 } }
        m.setOpen(true, port: hub, web: web, loopback: true)
        until("指定端口开好") { m.isOpen && m.page != nil }
        for _ in 0..<3 {
            let n = count.withLock { $0 }
            m.slept(); m.woke(after: 0)
            until("重开两路") { count.withLock { $0 >= n + 2 } }
            XCTAssertTrue(m.trouble.isEmpty); XCTAssertTrue(m.pageTrouble.isEmpty)
            XCTAssertEqual(m.hub.bound, hub); XCTAssertEqual(m.web.bound, web)
        }
    }

    func testKnownGuestCanEnterWhenAllWaitingSeatsAreTaken() throws {
        let suite = "oscsync-queue-\(getpid())", box = UserDefaults(suiteName: suite)!
        let gate = Gate(settings: box), hub = HubServer(gate), known = UUID().uuidString
        _ = gate.check(known, "已允许", "test", key: gate.newKey())
        hub.alwaysAsk(); hub.state = { ["phase": "off"] }
        try hub.start(port: 0, loopback: true)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: hub.bound)!)
        var links = [HubLink]()
        defer { links.forEach { $0.close() }; hub.stop(wait: 0.1); box.removePersistentDomain(forName: suite) }
        for i in 0...HubServer.askingEach {
            let link = HubLink(), ready = DispatchSemaphore(value: 0), last = i == HubServer.askingEach
            links.append(link)
            link.onLine = { if $0.phase == (last ? .off : .waiting) { ready.signal() } }
            link.open(endpoint, rate: 0, name: "测试", id: last ? known : UUID().uuidString)
            XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
        }
    }

    /// 端口被占着：说出来，过会儿自己再试，不用人去重开
    func testListenerTriesAgain() throws {
        let suite = "oscsync-machost-\(getpid())", box = UserDefaults(suiteName: suite)!; defer { box.removePersistentDomain(forName: suite) }; let other = HubServer(Gate(settings: box)); try other.start(port: 0, loopback: true); let port = other.bound
        let m = MacHost(settings: box, world: .init(outputs: { [] }, speaker: { _ in throw HostError("") }, volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("") })); m.retry = 0.3
        m.setOpen(true, port: port, loopback: true); until("说端口被占") { !m.trouble.isEmpty }; XCTAssertFalse(m.isOpen); other.stop(); until("自己开起来") { m.isOpen && m.trouble.isEmpty }; XCTAssertNotNil(m.page); m.setOpen(false, port: port, loopback: true); until("关了") { !m.isOpen && m.page == nil }; m.quit()
    }
}
