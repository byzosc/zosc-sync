// HomeKit 的 SRP-6a 配对（3072 位、SHA-512，固定口令 3939 的临时配对），只有客户端这一头。
// 流程照 windows/sync/Crypto.cs 移植（来自 AirBridge，Apache-2.0，见 NOTICE）；大数运算是这里自己写的。
import CryptoKit
import Foundation

/// 模 N 的 3072 位运算，蒙哥马利形式。只为 SRP 用，N 是 RFC 5054 的 3072 位素数
struct Field3072 {
    static let limbs = 48
    static let nHex =
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437"
        + "4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05"
        + "98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
        + "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33A"
        + "85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D"
        + "87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF"
    static let nBytes: [UInt8] = stride(from: 0, to: nHex.count, by: 2).map { i in
        let s = nHex.index(nHex.startIndex, offsetBy: i); return UInt8(nHex[s..<nHex.index(s, offsetBy: 2)], radix: 16)!
    }
    static let n = load(nBytes)
    /// -N⁻¹ mod 2⁶⁴
    static let inv: UInt64 = { var x: UInt64 = 1; for _ in 0..<6 { x = x &* (2 &- n[0] &* x) }; return 0 &- x }()
    /// R² mod N，R = 2³⁰⁷²
    static let rr: [UInt64] = { var v = [UInt64](repeating: 0, count: limbs); v[0] = 1; for _ in 0..<(2 * 64 * limbs) { v = add(v, v) }; return v }()

    /// 大端字节 → 小端 64 位字。超过 N 的减一次（N 的高位全是 1，减一次一定够）
    static func load(_ b: [UInt8]) -> [UInt64] {
        precondition(b.count <= limbs * 8)
        var o = [UInt64](repeating: 0, count: limbs)
        for (i, v) in b.reversed().enumerated() { o[i / 8] |= UInt64(v) << (UInt64(i % 8) * 8) }
        return o
    }
    /// 固定 384 字节大端
    static func store(_ v: [UInt64]) -> [UInt8] {
        var o = [UInt8](repeating: 0, count: limbs * 8)
        for i in 0..<o.count { o[o.count - 1 - i] = UInt8(truncatingIfNeeded: v[i / 8] >> (UInt64(i % 8) * 8)) }
        return o
    }

    static func less(_ a: [UInt64], _ b: [UInt64]) -> Bool { for i in stride(from: limbs - 1, through: 0, by: -1) where a[i] != b[i] { return a[i] < b[i] }; return false }
    static func minus(_ a: [UInt64], _ b: [UInt64]) -> (v: [UInt64], borrow: Bool) {
        var o = a, c = false
        for i in 0..<limbs { let (x, p) = a[i].subtractingReportingOverflow(b[i]), (y, q) = x.subtractingReportingOverflow(c ? 1 : 0); o[i] = y; c = p || q }
        return (o, c)
    }
    static func plus(_ a: [UInt64], _ b: [UInt64]) -> (v: [UInt64], carry: Bool) {
        var o = a, c = false
        for i in 0..<limbs { let (x, p) = a[i].addingReportingOverflow(b[i]), (y, q) = x.addingReportingOverflow(c ? 1 : 0); o[i] = y; c = p || q }
        return (o, c)
    }
    static func reduce(_ a: [UInt64]) -> [UInt64] { less(a, n) ? a : minus(a, n).v }
    static func add(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] { let (v, c) = plus(a, b); return c || !less(v, n) ? minus(v, n).v : v }
    static func sub(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] { let (v, c) = minus(a, b); return c ? plus(v, n).v : v }

    /// a·b·R⁻¹ mod N
    static func mont(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        let k = limbs; var t = [UInt64](repeating: 0, count: k + 2)
        a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in n.withUnsafeBufferPointer { n in t.withUnsafeMutableBufferPointer { t in
            for i in 0..<k {
                var c: UInt64 = 0; let bi = b[i]
                for j in 0..<k {
                    let (h, l) = a[j].multipliedFullWidth(by: bi), (x, p) = l.addingReportingOverflow(t[j]), (y, q) = x.addingReportingOverflow(c)
                    t[j] = y; c = h &+ (p ? 1 : 0) &+ (q ? 1 : 0)
                }
                var (s, o) = t[k].addingReportingOverflow(c); t[k] = s; t[k + 1] = o ? 1 : 0
                let m = t[0] &* inv; let (h0, l0) = m.multipliedFullWidth(by: n[0]); c = h0 &+ (l0.addingReportingOverflow(t[0]).overflow ? 1 : 0)
                for j in 1..<k {
                    let (h, l) = m.multipliedFullWidth(by: n[j]), (x, p) = l.addingReportingOverflow(t[j]), (y, q) = x.addingReportingOverflow(c)
                    t[j - 1] = y; c = h &+ (p ? 1 : 0) &+ (q ? 1 : 0)
                }
                (s, o) = t[k].addingReportingOverflow(c); t[k - 1] = s; t[k] = t[k + 1] &+ (o ? 1 : 0)
            }
        } } } }
        let v = Array(t[0..<k]); return t[k] != 0 || !less(v, n) ? minus(v, n).v : v
    }

    static func mul(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] { mont(mont(a, b), rr) }
    /// 底数 ^ 指数（大端字节）
    static func pow(_ base: [UInt64], _ e: [UInt8]) -> [UInt64] {
        var one = [UInt64](repeating: 0, count: limbs); one[0] = 1
        let b = mont(base, rr); var r = mont(one, rr)
        for byte in e { for bit in stride(from: 7, through: 0, by: -1) { r = mont(r, r); if byte >> UInt8(bit) & 1 == 1 { r = mont(r, b) } } }
        return mont(r, one)
    }
}

struct Srp {
    typealias F = Field3072
    private let a: [UInt8], A: [UInt64]
    private(set) var key = Data(), proof = Data()

    static func h(_ parts: [UInt8]...) -> [UInt8] { var s = SHA512(); for p in parts { s.update(data: p) }; return Array(s.finalize()) }
    /// 去掉前面的零，跟对方算哈希时的写法一致
    static func nat(_ v: [UInt64]) -> [UInt8] { let b = F.store(v), z = b.firstIndex { $0 != 0 } ?? b.count - 1; return Array(b[z...]) }
    static let g: [UInt64] = { var v = [UInt64](repeating: 0, count: F.limbs); v[0] = 5; return v }()

    init(secret: [UInt8] = (0..<32).map { _ in UInt8.random(in: 0...255) }) { a = secret; A = F.pow(Self.g, secret) }
    var publicKey: Data { Data(Self.nat(A)) }

    mutating func process(salt: Data, serverKey: Data) throws {
        guard serverKey.count <= 384 else { throw HostError("配对参数不对") }
        let B = F.reduce(F.load([UInt8](serverKey))); guard B.contains(where: { $0 != 0 }) else { throw HostError("配对参数不对") }
        let k = Self.h(F.nBytes, F.store(Self.g)), u = Self.h(F.store(A), F.store(B)), x = Self.h([UInt8](salt), Self.h(Array("Pair-Setup:3939".utf8)))
        // (B - k·g^x) ^ (a + u·x)，指数拆开算，省得再写一套大整数乘法
        let b = F.sub(B, F.mul(F.load(k), F.pow(Self.g, x))), s = F.mul(F.pow(b, a), F.pow(F.pow(b, u), x)), K = Self.h(Self.nat(s))
        let hn = Self.h(F.nBytes), hg = Self.h([5]), nx = zip(hn, hg).map { $0 ^ $1 }
        key = Data(K); proof = Data(Self.h(nx, Self.h(Array("Pair-Setup".utf8)), [UInt8](salt), Self.nat(A), Self.nat(B), K))
    }

    func check(_ m2: Data?) -> Bool {
        let e = Self.h(Self.nat(A), [UInt8](proof), [UInt8](key)); guard let m2, m2.count == e.count else { return false }
        return zip(m2, e).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
