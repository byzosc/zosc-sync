// AirPlay 2 的打包：TLV8、加密分块、RTSP 回应、不压缩的 ALAC 帧。照 windows/sync 移植（来自 AirBridge，Apache-2.0，见 NOTICE）
import CryptoKit
import Foundation

public struct HostError: LocalizedError {
    /// 界面照着决定给什么按钮
    public enum Kind: Equatable {
        case other, noPod, podLost, podClosed, noSpeaker, speakerLost, noNetworkAccess, capture, microphone, late
        /// 报给别的设备的短码，见 docs/protocol.md 的 trouble
        public var code: String {
            switch self { case .noPod: return "homepod_missing"; case .podLost: return "homepod_lost"; case .podClosed: return "homepod_refused"; case .noSpeaker: return "speaker_missing"; case .speakerLost: return "speaker_lost"; case .capture: return "no_capture"; case .late: return "late"; case .other, .noNetworkAccess, .microphone: return "other" }
        }
        /// 还没放上过就这样：再试也没用，得人动手。放上过的，多半一会儿就好（HomePod 重启、换音箱），照样再试
        public var hopeless: Bool { switch self { case .podClosed, .noNetworkAccess, .noSpeaker, .capture: return true; default: return false } }
    }
    public let text: String, kind: Kind
    public var errorDescription: String? { text }
    public init(_ t: String, _ k: Kind = .other) { text = t; kind = k }
}

enum Tlv {
    static func encode(_ items: [(UInt8, Data)]) -> Data {
        var o = Data()
        for (t, v) in items { var rest = v[...]; repeat { let p = rest.prefix(255); o.append(t); o.append(UInt8(p.count)); o.append(p); rest = rest.dropFirst(p.count) } while !rest.isEmpty }
        return o
    }
    static func decode(_ d: Data) -> [UInt8: Data] {
        let b = [UInt8](d); var o: [UInt8: Data] = [:], i = 0
        while i + 2 <= b.count { let n = Int(b[i + 1]); if i + 2 + n > b.count { break }; o[b[i], default: Data()].append(contentsOf: b[(i + 2)..<(i + 2 + n)]); i += 2 + n }
        return o
    }
}

enum Kdf {
    static func hkdf(_ salt: String, _ info: String, _ key: Data) -> SymmetricKey {
        HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: Data(salt.utf8), info: Data(info.utf8), outputByteCount: 32)
    }
}

/// ChaCha20-Poly1305，随机数是 4 个零字节 + 8 字节小端计数
struct Aead {
    let key: SymmetricKey
    private(set) var count: UInt64 = 0
    init(_ k: SymmetricKey) { key = k }

    static func nonce(_ n: UInt64) -> ChaChaPoly.Nonce { var b = [UInt8](repeating: 0, count: 12); for i in 0..<8 { b[4 + i] = UInt8(truncatingIfNeeded: n >> (UInt64(i) * 8)) }; return try! ChaChaPoly.Nonce(data: b) }

    /// 密文 + 16 字节校验，和这次用的计数
    mutating func seal<D: DataProtocol, A: DataProtocol>(_ d: D, _ aad: A) throws -> (Data, UInt64) {
        let n = count; count += 1; let b = try ChaChaPoly.seal(d, using: key, nonce: Self.nonce(n), authenticating: aad); return (Data(b.ciphertext) + b.tag, n) // 切出来的 Data 下标不从 0 起，重新归一下
    }
    mutating func open<A: DataProtocol>(_ d: Data, _ aad: A) throws -> Data {
        guard d.count >= 16 else { throw HostError("解密失败") }
        let b = try ChaChaPoly.SealedBox(nonce: Self.nonce(count), ciphertext: d.dropLast(16), tag: d.suffix(16)); count += 1
        return try ChaChaPoly.open(b, using: key, authenticating: aad)
    }
}

/// 加密通道：每块最多 1024 字节，前面 2 字节长度（也参与校验）
struct Sealer {
    var aead: Aead
    init(_ k: SymmetricKey) { aead = Aead(k) }
    mutating func pack(_ d: Data) throws -> Data {
        var o = Data(), rest = d[...]
        while !rest.isEmpty { let p = rest.prefix(1024), l = [UInt8(p.count & 255), UInt8(p.count >> 8)]; o.append(contentsOf: l); o.append(try aead.seal(p, l).0); rest = rest.dropFirst(p.count) }
        return o
    }
}

/// 收进来的字节 → 解密 → 一条条回应。半截的留着等下一次，不会丢
struct RtspReader {
    struct Message { var code = 0, seq = -1, body = Data() }
    private var raw = Data(), plain = Data()
    var opener: Aead?

    mutating func feed(_ d: Data) throws {
        defer { if plain.count > 1 << 20 { plain = Data() } }
        guard opener != nil else { plain.append(d); if plain.count > 1 << 20 { throw HostError(W("HomePod sent a reply ZoscSync doesn’t understand")) }; return }
        raw.append(d)
        while raw.count >= 2 {
            let b = raw.startIndex, n = Int(raw[b]) | Int(raw[b + 1]) << 8; if raw.count < 2 + n + 16 { break }
            guard let p = try? opener!.open(Data(raw[(b + 2)..<(b + 18 + n)]), Data(raw[b..<(b + 2)])) else { throw HostError("控制通道解密失败") }
            plain.append(p); raw = Data(raw[(b + 18 + n)...])
        }
        if plain.count > 1 << 20 { throw HostError(W("HomePod sent a reply ZoscSync doesn’t understand")) }
    }

    mutating func next() -> Message? {
        guard let h = plain.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: plain[plain.startIndex..<h.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"); var m = Message(), n = 0
        let first = lines[0].split(separator: " "); if first.count > 1 { m.code = Int(first[1]) ?? 0 }
        for l in lines.dropFirst() {
            guard let c = l.firstIndex(of: ":") else { continue }; let v = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
            switch l[..<c].lowercased() { case "content-length": n = max(0, Int(v) ?? 0); case "cseq": m.seq = Int(v) ?? -1; default: break }
        }
        guard plain.count - plain.distance(from: plain.startIndex, to: h.upperBound) >= n else { return nil }
        let end = h.upperBound + n; m.body = Data(plain[h.upperBound..<end]); plain = Data(plain[end...]); return m
    }
}

enum Alac {
    static let frames = 352
    /// 一帧不压缩的 ALAC：55 位的头，352 个立体声 16 位采样，3 位的尾
    static func raw(_ pcm: UnsafePointer<Int16>) -> [UInt8] {
        var o = [UInt8](); o.reserveCapacity((55 + frames * 32 + 3 + 7) / 8); var acc: UInt64 = 0, have = 0
        func put(_ v: UInt64, _ n: Int) { acc = acc << UInt64(n) | v; have += n; while have >= 8 { have -= 8; o.append(UInt8(truncatingIfNeeded: acc >> UInt64(have))) } }
        put(1, 3); put(0, 16); put(1, 1); put(0, 2); put(1, 1); put(UInt64(frames), 32)
        for i in 0..<(frames * 2) { put(UInt64(UInt16(bitPattern: pcm[i])), 16) }
        put(7, 3); if have > 0 { put(0, 8 - have) }
        return o
    }
}
