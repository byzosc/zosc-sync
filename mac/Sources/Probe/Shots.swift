// 把面板画成图：窗口建在内存里，从不显示，也不进程序坞、不抢前台
import AppKit
import OscSyncHost
import OscSyncPanel
import OscSyncShared
import SwiftUI

private final class NoTap: SoundTap { var onRate: (Int) -> Void = { _ in }; var beat: Int64 { Clock.nanos() }; func begin(mute: Bool, _ got: @escaping (Stereo) -> Void) throws -> Int { 48000 }; func stop() {} }
private final class NoFinder: HostSearch { var onFound: ([HostFinder.Host]) -> Void = { _ in }, onStatus: (HostFinder.Status) -> Void = { _ in }; func start() {}; func stop() {} }

@MainActor func shots(_ dir: String) {
    NSApplication.shared.setActivationPolicy(.prohibited); try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let suite = "oscsync-shots-\(getpid())", box = UserDefaults(suiteName: suite)!; defer { box.removePersistentDomain(forName: suite) }
    let m = Model(settings: box, mac: MacHost(settings: box, world: .init(outputs: { [] }, speaker: { _ in throw HostError("") }, volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("") })), source: MacSource(keeper: HostKeeper(rate: 48000, name: "", finder: NoFinder()), tap: NoTap()), finder: NoFinder(), login: .init(isOn: { true }, set: { _ in }))
    func host(_ n: String) -> HostFinder.Host { .init(name: n, endpoint: .hostPort(host: .ipv4(.loopback), port: .any), key: n, version: 2, os: "windows") }
    // 英文的图里名字也用英文的，断行才看得准
    let en = Tongue.code == "en"; func n(_ zh: String, _ e: String) -> String { en ? e : zh }
    let study = n("书房电脑", "Study PC"), room = n("客厅", "Living room"), phone = n("小林的手机", "Lin’s phone"), pc = [host(study), host(n("客厅 Mac mini", "Living room Mac mini"))]
    let pods: [[String: Any]] = [["id": "1", "name": room, "on": true], ["id": "2", "name": n("卧室", "Bedroom"), "on": false]], gone: [[String: Any]] = [["id": "2", "name": n("卧室", "Bedroom"), "on": false]]
    func state(_ more: [String: Any]) -> HostState { HostState(more.merging(["phase": "on", "latency": 22050, "acks": 0, "linked": true, "pod": room, "pods": pods]) { a, _ in a }) }
    let desk = n("桌面音箱", "Desk speakers"), far: [String: Any] = ["podVolume": 58, "speakerVolume": 32, "offset": 250, "err": 0.3, "speaker": desk]
    let outs: [[String: Any]] = [["id": "1", "name": n("MacBook Air 扬声器", "MacBook Air Speakers"), "on": true], ["id": "2", "name": n("USB 音箱", "USB Audio"), "on": false]], own: [String: Any] = ["podVolume": 34, "speakerVolume": 62, "offset": 235, "offsetAuto": 250, "err": -0.1, "mute": false, "outputs": outs]
    let idle = HostState(["podVolume": 58, "speakerVolume": 32, "speaker": desk, "latency": 22050, "pod": room, "pods": pods]), new = HostState(["podVolume": 30, "latency": 22050]), v = Gate.Visitor(id: "", name: phone, from: "", code: "4821"), url = "ZoscSync", good = Told(inStep: true), soon = Told(inStep: false), late = Told(inStep: false, bad: 11, loose: 16)
    typealias Shot = (name: String, page: Panel.Page, pose: () -> Void)
    /// 往书房电脑传；放到这台 Mac。more：主机状态里要改的
    func there(_ more: [String: Any] = [:], _ t: Told, silent: Bool = false, live: Bool = true, hint: String = "") -> () -> Void { { let s = state(far.merging(more) { $1 }); m.pose(on: true, hosts: pc, face: .of(s, t, here: false, silent: silent, pod: room), state: s, live: live, hint: hint) } }
    func here(_ more: [String: Any] = [:], _ t: Told, on: Bool = true, silent: Bool = false, visitor: Gate.Visitor? = nil) -> () -> Void { { let s = state(own.merging(more) { $1 }); m.pose(on: on, place: .here, hosts: pc, face: .of(s, t, here: true, silent: silent, pod: s.pod ?? ""), state: s, visitor: visitor, open: true, guests: W("Choose “\(n("书房的 Mac", "Study Mac"))” on the other device"), live: on && s.phase == .on, builtIn: true, page: url) } }
    func stuck(_ t: Trouble, lostFor: Double = 0, on: Bool = false) -> () -> Void { { m.pose(on: on, hosts: pc, face: .of(t, lostFor: lostFor, host: study, on: on), state: idle, live: false) } }
    let computer: [String: Any] = ["id": "9200ba01", "name": study, "volume": 46, "on": true]
    let extra: [String: Any] = ["id": "9200ba02", "name": n("卧室", "Bedroom"), "volume": 24, "on": true]
    let trio: [String: Any] = ["targets": ["speaker": true, "pod": true], "receivers": [computer], "canRoute": true]
    let all: [Shot] = [
        ("mixer-3", .main, here(trio, good)),
        ("mixer-sound", .pod, here(["rear": true], good)),
        ("mixer-settings", .settings, here(trio, good)),
        ("mixer-sound-off", .pod, { m.pose(hosts: pc, face: .off, state: idle) }),
        ("mixer-4", .main, here(trio.merging(["receivers": [computer, extra]]) { $1 }, good)),
        ("mixer-1", .main, here(["pods": [], "pod": "", "phase": "off"], good, on: false)),
        ("00-头一次打开", .main, { m.pose(face: .off, fresh: true) }),
        ("01-关着", .main, { m.pose(hosts: pc, face: .off, state: idle) }),
        ("01-关着，没连过", .main, { m.pose(face: .off, state: new) }),
        ("02-齐了", .main, there(["linked": true], good)),
        ("02-长名字", .main, {
            let s = state(far), long = host(String(repeating: study + " ", count: 6))
            m.pose(on: true, hosts: [long], face: .of(s, good, here: false), state: s, live: true)
        }),
        ("02-联动提示", .main, there(["linked": true], good, hint: W("Drag one and they all move"))),
        ("02-音量限制", .main, there(["speakerVolume": 40], good, hint: W("Stopped at 40. Drag again to go louder"))),
        ("02-各调各的", .main, there(["linked": false], good)),
        ("02-齐了，没在放歌", .main, there([:], good, silent: true)),
        ("02-静音", .main, there(["mute": true], good)),
        ("03-正在对齐", .main, there(["err": NSNull()], soon)),
        ("03-有点慢", .main, there(["err": 0.9], Told(inStep: false, loose: 16))),
        ("04-在找", .main, { m.pose(on: true, face: .of(.searching), state: new) }),
        ("05-等允许", .main, stuck(.waiting(say: "", code: "4821"), on: true)),
        ("05-排着队", .main, stuck(.waiting(say: "", code: nil, why: .queue), on: true)),
        ("05-电脑锁着", .main, stuck(.waiting(say: "", code: nil, why: .locked), on: true)),
        ("05-电脑在放片", .main, stuck(.waiting(say: "", code: nil, why: .fullScreen), on: true)),
        ("06-没找到", .main, { m.pose(on: true, face: .of(.notFound(host: nil)), state: new) }),
        ("07-刚断", .main, stuck(.lost(host: study), lostFor: 1, on: true)),
        ("07-断了十秒", .main, stuck(.lost(host: study), lostFor: 11, on: true)),
        ("07-那头的 HomePod 刚掉", .main, there(["phase": "connecting", "trouble": "homepod_lost", "played": true, "pods": gone], Told(inStep: false, bad: 1))),
        ("07-那头的 HomePod 掉了十秒", .main, there(["phase": "connecting", "trouble": "homepod_lost", "played": true, "pods": gone], late)),
        ("07-那头不试了", .main, there(["phase": "off", "trouble": "homepod_lost", "played": true, "pods": []], late)),
        ("08-系统在问本地网络", .main, { m.pose(on: true, face: .asking, state: new) }),
        ("08-没给本地网络", .main, { m.pose(face: .of(.denied, on: false), state: new) }),
        ("09-没给录声音", .main, { m.pose(on: true, hosts: pc, face: .deaf, state: idle, live: true) }),
        ("09-在问录声音", .main, { m.pose(on: true, hosts: pc, face: .askingForSound, state: idle, live: true) }),
        ("10-主机太旧", .main, stuck(.hostTooOld(host: study))),
        ("10-点了不允许", .main, stuck(.notAllowed(say: "", why: .refused))),
        ("10-没人点", .main, stuck(.notAllowed(say: "", why: .expired))),
        ("10-不问了", .main, stuck(.notAllowed(say: "", why: .many))),
        ("10-不收新设备", .main, stuck(.notAllowed(say: "", why: .closed))),
        ("10-被顶替", .main, stuck(.ended(why: .replaced, say: ""))),
        ("11-这台 Mac 当主机", .main, here([:], good)),
        ("11-正在接", .main, here(["phase": "connecting"], soon)),
        ("11-放手机的声音", .main, here(["source": phone], good)),
        ("11-头一次找 HomePod", .main, here(["phase": "connecting", "trouble": "homepod_missing", "played": false, "pods": []], Told(inStep: false, bad: 1))),
        ("11-HomePod 没回应过", .main, here(["phase": "connecting", "trouble": "homepod_lost", "played": false], Told(inStep: false, bad: 1))),
        ("11-HomePod 刚掉", .main, here(["phase": "connecting", "trouble": "homepod_lost", "played": true, "pods": gone], Told(inStep: false, bad: 1))),
        ("11-HomePod 掉了十秒", .main, here(["phase": "connecting", "trouble": "homepod_lost", "played": true, "pods": gone], late)),
        ("11-音箱刚拔", .main, here(["phase": "connecting", "trouble": "speaker_lost", "played": true], Told(inStep: false, bad: 1))),
        ("12-没找到 HomePod", .main, here(["phase": "off", "trouble": "homepod_missing", "played": false, "pod": "", "pods": []], late, on: false)),
        ("12-没找到客厅", .main, here(["phase": "off", "trouble": "homepod_missing", "played": false, "pods": gone], late, on: false)),
        ("12-客厅没回来，手机的声音停了", .main, here(["phase": "off", "trouble": "homepod_lost", "played": true, "ended": phone, "pods": []], late, on: false)),
        ("12-HomePod 不让连", .main, here(["phase": "off", "trouble": "homepod_refused", "played": false], late, on: false)),
        ("13-有设备想连", .main, here([:], good, visitor: v)),
        ("14-设置", .settings, here([:], good)),
        ("14-用手机遥控", .scan, { here([:], good)(); m.pose(on: true, place: .here, hosts: pc, face: m.face, state: m.state, open: true, live: true, builtIn: true, page: url, invitation: Model.invitation(url)) }),
        ("14-扫码进来了", .scan, { here([:], good)(); m.pose(on: true, place: .here, hosts: pc, face: m.face, state: m.state, open: true, live: true, builtIn: true, page: url, joined: .init(id: "", name: phone, from: study)) }),
        ("14-点开 HomePod", .pod, here([:], good)),
        ("14-放在身后", .pod, here(["rear": true], good)),
        ("14-还没连上", .pod, { m.pose(hosts: pc, face: .off, state: idle) }),
        ("14-点开音箱", .computer, here([:], good)),
    ]
    // 几个进程分着画，每个只画一种深浅，快一倍
    let only = CommandLine.arguments.contains("light") ? "浅" : CommandLine.arguments.contains("dark") ? "深" : ""
    for (look, name) in [(NSAppearance.Name.darkAqua, "深"), (.aqua, "浅")] where only.isEmpty || only == name {
        let mixerOnly = CommandLine.arguments.contains("mixer")
        for s in all where !mixerOnly || s.name.hasPrefix("mixer-") { s.pose(); let d = SyncDisc(2); draw(Panel(m, page: s.page, disc: d) {}, look, "\(dir)/\(s.name)-\(name).png") { for _ in 0..<220 { d.step(16) } } }
        if mixerOnly { continue }
        for (k, c) in [("", AskCard(v, ready: true) { _ in }), ("，只遥控", AskCard(.init(id: "", name: phone, from: "", code: "4821", sound: false), ready: true) { _ in }), ("，走了", AskCard(v, gone: .left) { _ in }), ("，没人点", AskCard(v, gone: .late) { _ in })] { draw(c.frame(width: Osc.Size.panel).background(Osc.Paint.card), look, "\(dir)/15-弹出的小窗\(k)-\(name).png") }
        draw(HStack(spacing: Osc.Space.s24) { Image(nsImage: Glyph.image(inSync: false)); Image(nsImage: Glyph.image(inSync: true)) }.foregroundStyle(Osc.Paint.ink).padding(Osc.Space.s16).background(Osc.Paint.ground), look, "\(dir)/16-菜单栏图标-\(name).png")
    }
    print("OK \(dir)")
}

/// settle：圆盘平时跟着屏幕刷新走，屏幕睡着就不动；这里直接替它走三秒半，站稳了再拍
@MainActor private func draw(_ v: some View, _ look: NSAppearance.Name, _ file: String, settle: () -> Void = {}) {
    let h = NSHostingView(rootView: v), w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true); w.appearance = NSAppearance(named: look); w.contentView = h
    func lay() { w.setContentSize(h.fittingSize); h.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.15)) }
    lay(); settle(); lay(); lay()
    let scale = 2, b = h.bounds; guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(b.width) * scale, pixelsHigh: Int(b.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    r.size = b.size; h.cacheDisplay(in: b, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
}
