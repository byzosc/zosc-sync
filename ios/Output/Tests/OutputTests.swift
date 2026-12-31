import CoreAudio
import OutputDriver
import XCTest

/// The sound card, asked the way iOS asks it. All of this runs in the simulator; being chosen in the real list of speakers needs an iPhone.
final class DriverTests: XCTestCase {
    static let driver = OutputDriverMake("4B1D" as CFString, "Study" as CFString, 45600)
    var d: AudioServerPlugInDriverRef { Self.driver }
    var face: AudioServerPlugInDriverInterface { d.pointee!.pointee }

    func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: scope, mElement: 0) }
    func get<T>(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, as _: T.Type) throws -> T {
        var a = address(s, scope), room = UInt32(0), got = UInt32(0); XCTAssertEqual(face.GetPropertyDataSize(d, o, 0, &a, 0, nil, &room), noErr); XCTAssertEqual(Int(room), MemoryLayout<T>.size)
        let p = UnsafeMutablePointer<T>.allocate(capacity: 1); defer { p.deallocate() }; XCTAssertEqual(face.GetPropertyData(d, o, 0, &a, 0, nil, room, &got, p), noErr); XCTAssertEqual(got, room); return p.pointee
    }

    /// The header's conditions, without which iOS refuses the card
    func testIsWhatIOSAsksFor() throws {
        XCTAssertEqual(try get(1, kAudioPlugInPropertyDeviceList, as: UInt32.self), 2)
        XCTAssertEqual(try get(2, kAudioDevicePropertyTransportType, as: UInt32.self), kAudioDeviceTransportTypeRemoteStreaming)
        XCTAssertEqual(try get(2, kAudioDevicePropertyDeviceUID, as: Unmanaged<CFString>.self).takeRetainedValue() as String, "4B1D"); XCTAssertEqual(try get(2, kAudioObjectPropertyName, as: Unmanaged<CFString>.self).takeRetainedValue() as String, "Study")
        XCTAssertGreaterThanOrEqual(try get(2, kAudioDevicePropertyZeroTimeStampPeriod, as: UInt32.self), 10923); XCTAssertEqual(try get(2, kAudioDevicePropertyLatency, as: UInt32.self), 45600)
        XCTAssertEqual(try get(2, kAudioDevicePropertyDeviceCanBeDefaultDevice, as: UInt32.self), 0); XCTAssertEqual(try get(2, kAudioDevicePropertyStreams, as: UInt32.self), 3)
        let f = try get(3, kAudioStreamPropertyVirtualFormat, as: AudioStreamBasicDescription.self); XCTAssertEqual(f.mSampleRate, 48000); XCTAssertEqual(f.mBytesPerFrame, 8); XCTAssertEqual(f.mChannelsPerFrame, 2)
        var a = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput), n = UInt32(9); XCTAssertEqual(face.GetPropertyDataSize(d, 2, 0, &a, 0, nil, &n), noErr); XCTAssertEqual(n, 0, "nothing to record from")
    }

    /// Whatever it says it has, it can also hand over, and not into too small a space
    func testNeverContradictsItself() {
        let all = (0..<4).flatMap { _ in ["bcls", "clas", "stdv", "lnam", "lmak", "ownd", "dev#", "uidd", "uid ", "muid", "tran", "akin", "clkd", "livn", "goin", "dflt", "sflt", "ltnc", "stm#", "saft", "nsrt", "nsr#", "hidn", "ring", "dch2", "slay", "srnd", "ctrl", "sact", "sdir", "term", "schn", "sfmt", "pft ", "sfma", "pfta", "zzzz"] }.map { $0.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        var known = 0; let room = UnsafeMutableRawPointer.allocate(byteCount: 512, alignment: 16); defer { room.deallocate() }
        for o in [UInt32(1), 2, 3, 4] { for s in Set(all) { for scope in [kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput] {
            var a = address(s, scope), size = UInt32(0), got = UInt32(0); let has = face.HasProperty(d, o, 0, &a) != 0, e = face.GetPropertyDataSize(d, o, 0, &a, 0, nil, &size); XCTAssertEqual(has, e == noErr)
            if !has { XCTAssertNotEqual(face.GetPropertyData(d, o, 0, &a, 0, nil, 512, &got, room), noErr); continue }; known += 1
            XCTAssertEqual(face.GetPropertyData(d, o, 0, &a, 0, nil, size, &got, room), noErr); XCTAssertEqual(got, size); if size > 0 { XCTAssertNotEqual(face.GetPropertyData(d, o, 0, &a, 0, nil, size - 1, &got, room), noErr) }
        } } }
        XCTAssertGreaterThan(known, 90)
    }

    func write(_ first: Int, _ n: Int) { var b = (0..<n * 2).map { Float(first * 2 + $0) }, c = AudioServerPlugInIOCycleInfo(); XCTAssertEqual(face.DoIOOperation(d, 2, 3, 0, kAudioServerPlugInIOOperationWriteMix.rawValue, UInt32(n), &c, &b, nil), noErr) }
    func read(_ n: Int) -> [Float] { var b = [Float](repeating: -1, count: n * 2); let got = Int(OutputDriverRead(&b, UInt32(n))); return Array(b.prefix(got * 2)) }

    /// In order, nothing twice, across the end of the ring, and when nobody reads the new sound is dropped rather than the old one torn
    func testSoundComesOutAsItWentIn() {
        while !read(4096).isEmpty {}; var at = 0
        for k in 0..<200 { let n = 512 + k % 7; write(at, n); let got = read(4096); XCTAssertEqual(got, (0..<n * 2).map { Float(at * 2 + $0) }); at += n }
        let lost = OutputDriverLost(); for k in 0..<100 { write(k * 512, 512) }; XCTAssertEqual(OutputDriverLost() - lost, UInt64(100 * 512 - 32768))
        var got: [Float] = []; while case let x = read(4096), !x.isEmpty { got += x }; XCTAssertEqual(got, (0..<32768 * 2).map { Float($0) })
    }

    /// One writer and one reader at the same time, for real
    func testTwoThreads() {
        while !read(4096).isEmpty {}; let total = 400_000, done = expectation(description: "written"), lost = OutputDriverLost()
        Thread { var at = 0; while at < total { self.write(at, 480); at += 480; usleep(200) }; done.fulfill() }.start()
        var next: Float = 0, wrong = 0, seen = 0; let end = Date().addingTimeInterval(20)
        while seen < total, Date() < end { for v in read(1024) { if v != next { wrong += 1 }; next = v + 1; seen += 1 }; seen = Int(next) / 2; usleep(100) }
        wait(for: [done], timeout: 5); XCTAssertEqual(wrong, 0); XCTAssertEqual(OutputDriverLost(), lost)
    }

    func testClockGoesForwardAndStartsAnewOnlyOnce() {
        func now() -> (Double, UInt64, UInt64) { var s = 0.0, h = UInt64(0), seed = UInt64(0); XCTAssertEqual(face.GetZeroTimeStamp(d, 2, 0, &s, &h, &seed), noErr); return (s, h, seed) }
        XCTAssertEqual(face.StartIO(d, 2, 1), noErr); XCTAssertTrue(OutputDriverRunning()); let a = now(); XCTAssertEqual(face.StartIO(d, 2, 2), noErr); usleep(800_000); let b = now()
        XCTAssertEqual(a.2, b.2, "a second listener must not reset the clock"); XCTAssertEqual(b.0.truncatingRemainder(dividingBy: 16384), 0); XCTAssertGreaterThanOrEqual(b.0 - a.0, 2 * 16384)
        var t = mach_timebase_info_data_t(); mach_timebase_info(&t); let sec = Double(b.1 - a.1) * Double(t.numer) / Double(t.denom) / 1e9; XCTAssertEqual((b.0 - a.0) / sec, 48000, accuracy: 5)
        XCTAssertEqual(face.StopIO(d, 2, 1), noErr); XCTAssertTrue(OutputDriverRunning()); XCTAssertEqual(face.StopIO(d, 2, 2), noErr); XCTAssertFalse(OutputDriverRunning()); XCTAssertEqual(face.StopIO(d, 2, 2), noErr)
        XCTAssertEqual(face.StartIO(d, 2, 1), noErr); XCTAssertNotEqual(now().2, b.2); XCTAssertEqual(face.StopIO(d, 2, 1), noErr)
    }
}

final class MasterVolumeTests: XCTestCase {
    func testKeepsTheBalance() {
        var v = MasterVolume(); v.take(speaker: 20, pod: 40); XCTAssertEqual(v.level, 0.4); XCTAssertEqual(v.set(0.2), ["speaker 10", "podvol 20"]); XCTAssertEqual(v.set(0), ["speaker 0", "podvol 0"]); XCTAssertEqual(v.set(0.4), ["speaker 20", "podvol 40"], "silence does not forget the balance"); XCTAssertEqual(v.set(0.4), [])
    }
    func testDoesNotBlastTheComputer() { var v = MasterVolume(); v.take(speaker: 30, pod: 30); XCTAssertEqual(v.set(1), ["speaker 40", "podvol 100"]); v.take(speaker: 70, pod: 70); XCTAssertEqual(v.set(0.8), ["podvol 80"], "already loud: stays, but gets no louder") }
}

@MainActor
final class SoundStreamTests: XCTestCase {
    func testSoundAndVolumeReachTheComputer() async throws {
        let host = FakeHost(); defer { host.stop() }; try host.start(name: nil); var n = 0; let lock = NSLock()
        let c = ComputerSearch.Found(id: ComputerSearch.id("x"), key: "x", name: "Study", host: "127.0.0.1", port: host.port, laptop: false)
        let s = SoundStream(to: c, name: "Test Phone") { out, room in let k = lock.withLock { () -> Int in let k = min(Int(room), 480); n += 1; return n % 2 == 0 ? 0 : k }; for i in 0..<k * 2 { out[i] = i % 2 == 0 ? 0.5 : -0.5 }; return UInt32(k) }
        s.start(); func until(_ ok: () -> Bool) async { for _ in 0..<250 { if ok() { return }; try? await Task.sleep(for: .milliseconds(20)) }; XCTFail("never happened") }
        await until { host.soundBytes > 100_000 }; let d = host.lastSound.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }; XCTAssertEqual(d[0], 16383); XCTAssertEqual(d[1], -16383); XCTAssertEqual(host.clients.first?.rate, 48000)
        await until { s.volume.level == 0.3 }; s.set(volume: 0.1); await until { host.now.pod == 10 && host.now.speaker == 8 }; s.toggleMute(); await until { host.now.muted }; s.stop(); await until { host.connections == 0 }
    }
    func testIdsAreStable() { XCTAssertEqual(ComputerSearch.id("abc"), ComputerSearch.id("abc")); XCTAssertNotEqual(ComputerSearch.id("abc"), ComputerSearch.id("abd")) }
}
