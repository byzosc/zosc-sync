// 这台 Mac 当主机：把找 HomePod、认人、收声音、引擎拼在一起
import CoreAudio
import Foundation
import os
import OscSyncShared

public final class MacHost {
    public let gate: Gate, sync: HostSync, hub: HubServer, web: WebRemote, net: LocalNetwork
    private let finder: PodFinder?, box: UserDefaults, log: (String) -> Void
    private struct Face {
        var announced: String?, trouble = "", barred = false, open = false, web: UInt16?, webTrouble = ""
        var naps = 0, sleeping = false, finished = false
    }
    private let face = OSAllocatedUnfairLock(initialState: Face()), hands = DispatchQueue(label: "oscsync.machost", qos: .userInitiated)
    private var port = HubServer.port, webPort = WebRemote.port, loopback = false, tries = 0, webTries = 0, plugged: AudioObjectPropertyListenerBlock?
    /// 在局域网里报到用的名字；nil = 没在报到
    public var announced: String? { face.withLock { $0.announced } }
    /// 开主机时出的毛病，没有就是空的。barred：是系统没给「本地网络」
    public var trouble: String { face.withLock { $0.trouble } }
    public var barred: Bool { face.withLock { $0.barred } }
    /// 网页遥控的网址，用到时现算：换了网、醒来晚一点才拿到地址，都跟得上。没开起来、不在家里的网上是 nil
    public var page: String? { let (p, own) = face.withLock { ($0.web, loopback) }; guard let p else { return nil }; return own ? "http://127.0.0.1:\(p)" : WebRemote.address(port: p) }
    /// 网页遥控没开起来是为什么；没有就是空的
    public var pageTrouble: String { face.withLock { $0.webTrouble } }
    public var isOpen: Bool { face.withLock { $0.open } }
    /// 开关、报到、毛病有变化，在任意线程上
    public var onChange: () -> Void = {}

    /// world 不给就是真的 Mac
    public init(settings: UserDefaults = .standard, world: HostSync.World? = nil, log: @escaping (String) -> Void = MacHost.record) {
        box = settings; self.log = log; let g = Gate(settings: settings); gate = g; let n = LocalNetwork(settings: settings); net = n; finder = world == nil ? PodFinder(n) : nil
        sync = HostSync(world ?? .mac(finder!), settings: settings, host: { (g.hostId, Host.current().localizedName ?? "Mac") }); hub = HubServer(g); web = WebRemote(gate: g, state: { [sync] in
            var state = sync.state()
            state["receivers"] = nil; state["canRoute"] = nil
            return state
        }, command: { [sync] in sync.command($0) }, log: log)
        gate.log = log; sync.log = log; hub.log = log
        hub.group = sync.group
        sync.group.refreshPanels = { [weak hub] in hub?.refreshPanels() }
        hub.departed = { [sync] in sync.departed($0) }
        hub.reportTo = { [sync] in sync.state(for: $0) }
        hub.arrived = { [sync] in sync.play($0) }; hub.command = { [sync] in sync.command($0) }; hub.state = { [sync] in sync.state() }
        hub.announced = { [weak self] name in
            guard let self, self.wantsGuests else { return }
            let changed = self.face.withLock { state in
                guard !state.sleeping, !state.finished, state.announced != name else { return false }
                state.announced = name
                return true
            }
            guard changed else { return }
            if name != nil { self.net.allowed() }
            self.onChange()
        }
        hub.denied = { [net] in net.denied() }
        hub.broken = { [weak self] w in guard let self else { return }; self.log("监听坏了：\(w)"); self.set { $0.open = false; $0.announced = nil }; self.hands.asyncAfter(deadline: .now() + self.retry) { if self.wantsGuests, !self.isOpen { self.reopen() } } }
        finder?.changed = { [weak self] _ in self?.sync.podsChanged() }
        if world == nil {
            var a = Device.address(kAudioHardwarePropertyDevices); let b: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.sync.devicesChanged() }; plugged = b; AudioObjectAddPropertyListenerBlock(Device.system, &a, .global(qos: .userInitiated), b)
        }
    }
    deinit { if let b = plugged { var a = Device.address(kAudioHardwarePropertyDevices); AudioObjectRemovePropertyListenerBlock(Device.system, &a, .global(qos: .userInitiated), b) } }
    private func set(_ f: @escaping (inout Face) -> Void) { face.withLock { f(&$0) }; onChange() }
    /// 记到系统的日志里，出了事查得到：log show --predicate 'subsystem == "com.zosc.oscsync"' --info
    public static let record: (String) -> Void = { let l = Logger(subsystem: "com.zosc.oscsync", category: "host"); return { s in l.info("\(s, privacy: .private)") } }()

    /// 上次开着没有。默认关：不点就不监听
    public var wantsGuests: Bool { box.bool(forKey: "host.open") }
    private var mayServe: Bool { wantsGuests && face.withLock { !$0.finished && !$0.sleeping } }
    /// 让不让别的设备把声音放到这台 Mac。loopback：只给本机连，测试用
    public func setOpen(_ on: Bool, port: UInt16 = HubServer.port, web: UInt16? = nil, loopback: Bool = false) {
        guard face.withLock({ !$0.finished }) else { return }
        box.set(on, forKey: "host.open")
        hands.async {
            guard self.face.withLock({ !$0.finished }) else { return }
            self.port = port
            self.webPort = web ?? (loopback ? 0 : WebRemote.port)
            self.face.withLock { _ in self.loopback = loopback }
            if on {
                if !self.isOpen { self.reopen() }
            } else {
                self.hub.stop()
                self.web.stop()
                self.set { $0 = .init(naps: $0.naps, sleeping: $0.sleeping, finished: $0.finished) }
            }
        }
    }
    private func reopen() {
        guard mayServe else { return }
        face.withLock { $0.announced = nil }
        do { try hub.start(port: port, loopback: loopback); finder?.start(); tries = 0; set { $0.open = true; $0.trouble = ""; $0.barred = false } } catch {
            // 刚醒网还没起来、端口暂时被占、没给「本地网络」：过会儿再试，越等越久
            let t = error.localizedDescription, no = (error as? HostError)?.kind == .noNetworkAccess; set { $0.open = false; $0.trouble = t; $0.barred = no }; tries += 1; let n = tries; hands.asyncAfter(deadline: .now() + wait(n)) { if self.wantsGuests, !self.isOpen, self.tries == n { self.reopen() } }
        }
        serve()
    }
    /// 网页那个单独开、单独再试：它开不了不碍事，手机 App 照样连；反过来也一样
    private func serve() {
        guard mayServe else { return }
        do { try web.start(port: webPort, loopback: loopback); webTries = 0; let b = web.bound; set { $0.web = b; $0.webTrouble = "" } } catch {
            log("网页遥控没开起来：\(error.localizedDescription)"); set { $0.web = nil; $0.webTrouble = W("Another program is using the port of the web remote (\(String(self.webPort)))") }; webTries += 1; let n = webTries; hands.asyncAfter(deadline: .now() + wait(n)) { if self.wantsGuests, self.face.withLock({ $0.web == nil }), self.webTries == n { self.serve() } }
        }
    }
    private func wait(_ n: Int) -> Double { retry * pow(2, Double(min(n, 5) - 1)) }
    /// 没开起来，过几秒再试第一次
    var retry = 3.0
    /// 找 HomePod：平时开着就行；again 是人按了“再找一次”，真的重找
    public func look(again: Bool = false) { again ? finder?.again() : finder?.start() }

    /// 合盖、开盖。睡一觉回来，监听和找 HomePod 的都重开一次，不指望它们自己醒。都不占着主线程等
    public func slept() {
        let changed = face.withLock { state in
            state.naps += 1
            state.sleeping = true
            defer { state.announced = nil }
            return state.announced != nil
        }
        if changed { onChange() }
        hub.sleep(); sync.leaveSpeaker(); sync.slept()
    }
    /// after：刚醒网还没起来，等几秒。这中间又合上了就算了，下次开盖再说
    public func woke(after seconds: Double = 1) {
        let n = face.withLock { state -> Int in
            state.naps += 1
            state.announced = nil
            return state.naps
        }
        hub.wake()
        hands.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            let current = self.face.withLock { state in
                guard !state.finished, state.naps == n else { return false }
                state.sleeping = false
                return true
            }
            guard current else { return }
            if self.wantsGuests { self.reopen() }
            if self.isOpen || self.sync.napping { self.finder?.again() }
            self.sync.woke()
        }
    }
    /// 退出：等那句再见发出去，不然手机会一直重连
    public func quit() {
        // 退出不改变下次启动的共享选择。先禁止重试，等已开始的启动结束再关闭。
        let first = face.withLock { state in
            guard !state.finished else { return false }
            state.finished = true
            return true
        }
        guard first else { return }
        sync.leaveSpeaker(); sync.turnOff()
        hands.sync {
            web.stop(); hub.stop(wait: 0.3)
            face.withLock { $0 = .init(finished: true) }
        }
    }
}
