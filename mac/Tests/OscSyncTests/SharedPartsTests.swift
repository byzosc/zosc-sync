import AudioToolbox
import Foundation
import Network
import XCTest
@testable import OscSyncShared

final class PartsTests: XCTestCase {
    func testStateFromNewHost() throws {
        let s = try XCTUnwrap(HostState(line: Data(#"{"phase":"on","message":"","podVolume":30.5,"offset":250,"offsetAuto":262,"rear":true,"latency":22050,"source":"手机","speakerVolume":-1,"mute":false,"speaker":"音箱","level":0.25,"err":-0.3,"media":{"app":"a","title":"t","artist":"r","playing":true},"outputs":[{"id":"1","name":"USB","on":true},{"id":"2","name":"HDMI","on":false}],"pods":[],"pod":"客厅","lang":"zh","host":{"id":"abc","name":"PC"},"acks":3,"error":"没有这个音箱","trouble":"homepod_lost","calibration":"done"}"#.utf8)))
        XCTAssertEqual(s.phase, .on); XCTAssertEqual(s.err, -0.3); XCTAssertEqual(s.trouble, "homepod_lost"); XCTAssertEqual(s.calibration, "done"); XCTAssertEqual(s.podVolume, 30.5); XCTAssertNil(s.speakerVolume); XCTAssertEqual(s.mute, false); XCTAssertTrue(s.rear); XCTAssertEqual(s.offsetAuto, 262); XCTAssertEqual(s.latency, 22050); XCTAssertEqual(s.media?.title, "t"); XCTAssertTrue(s.hasPlayer)
        XCTAssertEqual(s.outputs?.map(\.on), [true, false]); XCTAssertEqual(s.pods, []); XCTAssertEqual(s.pod, "客厅"); XCTAssertEqual(s.lang, "zh"); XCTAssertEqual(s.hostId, "abc"); XCTAssertEqual(s.acks, 3); XCTAssertEqual(s.error, "没有这个音箱"); XCTAssertFalse(s.bye)
    }
    func testStateFromOldHost() throws {
        let s = try XCTUnwrap(HostState(line: Data(#"{"phase":"off","message":"关着","podVolume":30,"speakerVolume":8,"rear":false,"offset":250,"latency":22050,"source":""}"#.utf8)))
        XCTAssertNil(s.mute); XCTAssertNil(s.pod); XCTAssertFalse(s.hasPlayer); XCTAssertNil(s.outputs); XCTAssertNil(s.acks); XCTAssertNil(s.err); XCTAssertEqual(s.speakerVolume, 8); XCTAssertNil(HostState(["phase": "connecting", "err": 0.2, "acks": 1]).err, "没在放就没有“差多少”"); XCTAssertNil(HostState(["phase": "on", "err": 0]).err, "旧主机的 0 是没量到"); XCTAssertEqual(HostState(["phase": "on", "err": 0, "acks": 0]).err, 0); XCTAssertNil(HostState(["phase": "on", "err": NSNull(), "acks": 0]).err)
        var t = HostState(["phase": "off", "trouble": "other"]); t.expect("on"); XCTAssertNil(t.trouble); t.trouble = "late"; t.expect("off"); XCTAssertNil(t.trouble); t.trouble = "homepod_lost"; t.expect("again"); XCTAssertNil(t.trouble); XCTAssertEqual(t.phase, .connecting)
        XCTAssertNil(HostState(line: Data("不是 JSON".utf8))); XCTAssertNil(HostState(line: Data("[1,2]".utf8)))
        XCTAssertTrue(HostState(["media": NSNull()]).hasPlayer); XCTAssertNil(HostState(["media": NSNull()]).media); XCTAssertEqual(HostState(["phase": "以后才有的"]).phase, .off)
    }
    /// 响过没有、停掉的是谁的声音。没响过的不能说「断了」
    func testPlayedAndEnded() {
        var s = HostState(["phase": "off", "trouble": "homepod_refused", "played": true, "ended": "小林的手机", "pods": [["id": "a", "name": "客厅", "on": true], ["id": "b", "name": "卧室", "on": false]]]); XCTAssertEqual(s.played, true); XCTAssertEqual(s.ended, "小林的手机"); XCTAssertEqual(s.trouble, "homepod_refused")
        s.expect("on"); XCTAssertEqual(s.played, false, "重新开的，还没响过"); XCTAssertNil(s.ended); s.played = true; s.expect("again"); XCTAssertEqual(s.played, true, "重接的，响过还是响过"); s.expect("pod a"); XCTAssertEqual(s.played, true, "本来就是它"); s.expect("pod b"); XCTAssertEqual(s.played, false, "换了一只")
        let old = HostState(["phase": "on", "ended": ""]); XCTAssertNil(old.played); XCTAssertNil(old.ended); var o = old; o.expect("on"); o.expect("pod a"); XCTAssertNil(o.played, "旧主机没有的，别凭空变出来")
    }
    /// 音量是不是一起调：主机记着的；旧主机没有这一格，也别凭空变出来
    func testLinkedVolumes() { XCTAssertEqual(HostState(["linked": true]).linked, true); var s = HostState(["linked": false]); s.expect("link 1"); XCTAssertEqual(s.linked, true); s.expect("link 0"); XCTAssertEqual(s.linked, false); s.expect("link"); XCTAssertEqual(s.linked, false); s = HostState([:]); XCTAssertNil(s.linked); s.expect("link 1"); XCTAssertNil(s.linked) }
    /// 改名、重启时同一台会报两条：只留一条，正用着的优先，不然留新冒出来的；没编号的旧主机各算各的
    func testOneEntryPerComputer() {
        func h(_ n: String, _ key: String?, _ port: Int) -> HostFinder.Host { .init(name: n, endpoint: HubLink.address("127.0.0.1:\(port)"), key: key, version: 2) }; let a = h("书房", "k", 1), b = h("书房的电脑", "k", 2), c = h("客厅", "c", 3), x = h("甲", nil, 4), y = h("乙", nil, 5)
        XCTAssertEqual(HostFinder.once([a, c, b], before: [a, c], using: nil), [c, b]); XCTAssertEqual(HostFinder.once([a, c, b], before: [a, c], using: a.endpoint), [a, c]); XCTAssertEqual(HostFinder.once([a, c, b], before: [], using: b.endpoint), [c, b]); XCTAssertEqual(HostFinder.once([a, b], before: [], using: nil), [a]); XCTAssertEqual(HostFinder.once([a, a], before: [], using: nil), [a]); XCTAssertEqual(HostFinder.once([x, y], before: [], using: nil), [x, y])
    }
    func testNonsenseFromHostIsHarmless() {
        let s = HostState(line: Data(#"{"phase":"on","podVolume":1e300,"speakerVolume":250,"offset":-1e99,"latency":1e300,"acks":1e40,"err":1e300,"level":"响","outputs":[1,{"name":"没编号"},{"id":"a"}],"host":"x","media":7}"#.utf8))!
        XCTAssertNil(s.podVolume); XCTAssertEqual(s.speakerVolume, 100); XCTAssertNil(s.offset); XCTAssertNil(s.latency); XCTAssertNil(s.acks); XCTAssertNil(s.err); XCTAssertEqual(s.level, 0); XCTAssertEqual(s.outputs, [.init(id: "a", name: "a", on: false)]); XCTAssertNil(s.hostId); XCTAssertNil(s.media)
        var t = s; for c in ["latency 1e300", "podvol 999", "offset x", "latency"] { t.expect(c) }; XCTAssertNil(t.latency)
    }
    func testExpect() {
        var s = HostState(["phase": "off", "podVolume": 10, "speakerVolume": 5, "mute": true, "outputs": [["id": "1", "on": true], ["id": "2", "on": false]], "media": ["playing": true]])
        for c in ["on", "podvol 44", "speaker 9", "rear 1", "offset -20", "latency 11025", "output 2", "toggle", "output 没有", "乱写", ""] { s.expect(c) }
        XCTAssertEqual(s.phase, .connecting); XCTAssertEqual(s.podVolume, 44); XCTAssertEqual(s.speakerVolume, 9); XCTAssertEqual(s.mute, false, "调音量会取消静音"); XCTAssertTrue(s.rear); XCTAssertEqual(s.offset, -20); XCTAssertEqual(s.latency, 11025)
        XCTAssertEqual(s.outputs?.map(\.on), [false, true]); XCTAssertEqual(s.media?.playing, false)
        s = HostState(["phase": "on", "err": 0.2, "speakerVolume": 40, "mute": true, "pod": "客厅", "pods": [["id": "a", "name": "客厅", "on": true], ["id": "b", "name": "卧室", "on": false]]])
        s.expect("speaker 20"); XCTAssertEqual(s.mute, true, "调小不取消静音"); s.expect("speaker 21"); XCTAssertEqual(s.mute, false); s.expect("pod b"); XCTAssertEqual(s.pod, "卧室"); s.expect("again"); XCTAssertEqual(s.phase, .connecting); XCTAssertNil(s.err)
    }

    func testGreetingNeverOver200Bytes() {
        let id = String(repeating: "a", count: 64)
        for n in ["Mac", "", "  \n", String(repeating: "👨‍👩‍👧‍👦", count: 30), String(repeating: "书", count: 200), "换行\n不行\r也不行"] {
            let d = HubLink.greeting(rate: 192_000, id: id, name: n); XCTAssertLessThanOrEqual(d.count, 200); XCTAssertEqual(d.filter { $0 == 10 }.count, 1); XCTAssertEqual(d.last, 10); let s = String(data: d, encoding: .utf8); XCTAssertNotNil(s, "不能把一个字截成两半"); XCTAssertFalse(s!.contains("\r")); XCTAssertEqual(s!.split(separator: " ").count >= 5, true)
        }
    }
    func testAddresses() {
        func text(_ s: String) -> String { if case .hostPort(let h, let p) = HubLink.address(s) { return "\(h) \(p)" }; return "" }
        XCTAssertEqual(text("192.168.1.5"), "192.168.1.5 8791"); XCTAssertEqual(text(" 192.168.1.5:9000 "), "192.168.1.5 9000"); XCTAssertEqual(text("my-pc.local"), "my-pc.local 8791"); XCTAssertEqual(text("my-pc:"), "my-pc 8791"); XCTAssertEqual(text("my-pc:99999"), "my-pc 8791"); XCTAssertEqual(text("fd7a:115c:a1e0::1"), "fd7a:115c:a1e0::1 8791")
    }
    func testDeviceIdIsStablePerStore() {
        let a = UserDefaults(suiteName: "oscsync-id-a")!, b = UserDefaults(suiteName: "oscsync-id-b")!; defer { a.removePersistentDomain(forName: "oscsync-id-a"); b.removePersistentDomain(forName: "oscsync-id-b") }
        HubLink.store = a; let x = HubLink.deviceID; XCTAssertEqual(x, HubLink.deviceID); XCTAssertEqual(x.count, 32); HubLink.store = b; XCTAssertNotEqual(x, HubLink.deviceID); HubLink.store = a; XCTAssertEqual(x, HubLink.deviceID)
    }

    func testTroubleAlwaysHasWords() {
        let all: [Trouble] = [.offline, .denied, .searching, .notFound(host: nil), .notFound(host: "甲"), .connecting(host: "甲"), .notRunning(host: "甲"), .unreachable(host: "甲"), .waiting(say: "", code: "1234"), .notAllowed(say: ""), .notAllowed(say: "", why: .refused), .notAllowed(say: "", why: .expired), .notAllowed(say: "", why: .many), .notAllowed(say: "", why: .closed), .ended(why: .replaced, say: ""), .ended(why: .failed, say: ""), .ended(why: .turnedOff, say: ""), .hostTooOld(host: "甲"), .appTooOld, .lost(host: "甲")]
        for t in all { XCTAssertFalse(t.text.isEmpty); if t.remedy == nil { XCTAssertTrue(t.passing || t == .waiting(say: "", code: "1234"), "\(t) 没有按钮，也不会自己好") } else { XCTAssertFalse(t.remedy!.label.isEmpty) } }
        XCTAssertTrue(Trouble.waiting(say: "", code: "1234").text.contains("1234")); XCTAssertEqual(Set([Trouble.Hold.queue, .locked, .fullScreen].map { Trouble.waiting(say: "", code: nil, why: $0).text } + [Trouble.waiting(say: "", code: nil).text]).count, 4)
    }

    // MARK: 声音格式

    private func buffers(_ parts: [[Float]], channels: UInt32, _ f: (UnsafeMutableAudioBufferListPointer) -> Void) {
        let l = AudioBufferList.allocate(maximumBuffers: parts.count); defer { free(l.unsafeMutablePointer) }; var keep: [UnsafeMutablePointer<Float>] = []; defer { keep.forEach { $0.deallocate() } }
        for (i, p) in parts.enumerated() { let m = UnsafeMutablePointer<Float>.allocate(capacity: max(1, p.count)); for (j, v) in p.enumerated() { m[j] = v }; keep.append(m); l[i] = AudioBuffer(mNumberChannels: channels, mDataByteSize: UInt32(p.count * 4), mData: m) }
        f(l)
    }
    private func ints(_ d: Data) -> [Int16] { d.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) } }
    func testSplitInterleavedMonoAndSurround() {
        buffers([[1, 0.5], [-1, -0.5]], channels: 1) { let r = Stereo($0, split: true)!.pcm16(); XCTAssertEqual(ints(r.data), [32767, -32767, 16383, -16383]); XCTAssertEqual(r.peak, 1) }
        buffers([[0.5, -0.5, 0.25, -0.25]], channels: 2) { XCTAssertEqual(ints(Stereo($0, split: false)!.pcm16().data), [16383, -16383, 8191, -8191]) }
        buffers([[0.5, 0.25]], channels: 1) { XCTAssertEqual(ints(Stereo($0, split: false)!.pcm16().data), [16383, 16383, 8191, 8191]) }
        buffers([[0.5, 0.25, 9, 9, 9, 9]], channels: 6) { XCTAssertEqual(ints(Stereo($0, split: false)!.pcm16().data), [16383, 8191]) }
    }
    func testTailTakesTheTapNotTheMicrophone() {
        buffers([[0.9, 0.9], [0.5, 0.5], [0.25, 0.25]], channels: 1) { XCTAssertEqual(ints(Stereo($0, split: true, tail: true)!.pcm16().data), [16383, 8191, 16383, 8191]) }
        buffers([[0.9, 0.9], [0.5, 0.25]], channels: 2) { XCTAssertEqual(ints(Stereo($0, split: false, tail: true)!.pcm16().data), [16383, 8191]) }
    }
    func testBadSamplesAreHarmless() {
        buffers([[.nan, .infinity, 7, -7]], channels: 2) { let r = Stereo($0, split: false)!.pcm16(); XCTAssertEqual(ints(r.data), [0, 0, 32767, -32767]) }
        buffers([[]], channels: 2) { XCTAssertNil(Stereo($0, split: false)) }
    }
}
