// 普通套接字。发声音要卡准时刻、要自己管 UDP，所以这里不用 Network 框架。
import Darwin
import Foundation

public enum Clock {
    /// 纳秒，跟声卡时间戳（mHostTime）是同一只钟
    public static func nanos() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) }
    private static let base: (UInt64, UInt64) = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return (UInt64(t.numer), UInt64(t.denom)) }()
    public static func nanos(host: UInt64) -> Int64 { let (n, d) = base; return Int64(host / d * n + host % d * n / d) }
    /// 44.1k 下第 n 个采样是多少纳秒。先除后乘：先乘的话连放 58 小时就溢出
    static func nanos(frames n: Int64) -> Int64 { n / 44100 * 1_000_000_000 + n % 44100 * 1_000_000_000 / 44100 }
    static func wait(until ns: Int64) { let (n, d) = base, v = UInt64(max(0, ns)); mach_wait_until(v / n * d + v % n * d / n) }
    /// 从 1900 年起的微秒
    static func wallMicros() -> Int64 { var t = timespec(); clock_gettime(CLOCK_REALTIME, &t); return (Int64(t.tv_sec) + 2_208_988_800) * 1_000_000 + Int64(t.tv_nsec) / 1000 }
}

/// 一个描述符。最后一个用它的线程放手时才真的关，免得号码被别人捡走
final class Sock {
    let fd: Int32
    private init(_ fd: Int32) { self.fd = fd; var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4) }
    deinit { Darwin.close(fd) }

    static func why() -> String { String(cString: strerror(errno)) }

    static func address(_ host: String, _ port: Int) throws -> sockaddr_in {
        var hint = addrinfo(), res: UnsafeMutablePointer<addrinfo>?; hint.ai_family = AF_INET; hint.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, nil, &hint, &res) == 0, let r = res else { throw HostError("找不到 \(host)") }; defer { freeaddrinfo(r) }
        var a = r.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }; a.sin_port = in_port_t(truncatingIfNeeded: port).bigEndian; return a
    }

    static func tcp(_ to: sockaddr_in, seconds: Double) throws -> Sock {
        let s = Sock(socket(AF_INET, SOCK_STREAM, 0)); guard s.fd >= 0 else { throw HostError(why()) }
        var on: Int32 = 1; setsockopt(s.fd, IPPROTO_TCP, TCP_NODELAY, &on, 4); let fl = fcntl(s.fd, F_GETFL); _ = fcntl(s.fd, F_SETFL, fl | O_NONBLOCK); var a = to
        if with(&a, { connect(s.fd, $0, $1) }) != 0 {
            guard errno == EINPROGRESS else { throw HostError(why()) }
            var p = pollfd(fd: s.fd, events: Int16(POLLOUT), revents: 0); guard poll(&p, 1, Int32(seconds * 1000)) == 1 else { throw HostError("没回应") }
            var e: Int32 = 0, n = socklen_t(4); getsockopt(s.fd, SOL_SOCKET, SO_ERROR, &e, &n); if e != 0 { throw HostError(String(cString: strerror(e))) }
        }
        _ = fcntl(s.fd, F_SETFL, fl); var t = timeval(tv_sec: 5, tv_usec: 0); setsockopt(s.fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size)); return s
    }

    /// 只绑在连 HomePod 的那个网口上，不对外敞着
    static func udp(on ip: in_addr) throws -> Sock {
        let s = Sock(socket(AF_INET, SOCK_DGRAM, 0)); guard s.fd >= 0 else { throw HostError(why()) }
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_addr = ip
        guard with(&a, { bind(s.fd, $0, $1) }) == 0 else { throw HostError("开不了端口：\(why())") }
        var rb: Int32 = 256 * 1024, sb: Int32 = 512 * 1024, t = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(s.fd, SOL_SOCKET, SO_RCVBUF, &rb, 4); setsockopt(s.fd, SOL_SOCKET, SO_SNDBUF, &sb, 4); setsockopt(s.fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size)); return s
    }

    static func with<T>(_ a: inout sockaddr_in, _ f: (UnsafeMutablePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }

    var local: sockaddr_in { var a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size); withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &n) } }; return a }
    var port: Int { Int(local.sin_port.bigEndian) }
    static func text(_ ip: in_addr) -> String { var i = ip, b = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN)); inet_ntop(AF_INET, &i, &b, socklen_t(b.count)); return String(cString: b) }

    /// 叫醒卡在读上的线程；描述符留到大家都放手
    func shut() { shutdown(fd, SHUT_RDWR) }

    func write(_ d: Data) throws {
        try d.withUnsafeBytes { p in
            var o = 0
            while o < p.count { let n = Darwin.send(fd, p.baseAddress! + o, p.count - o, 0); if n < 0 { if errno == EINTR { continue }; throw HostError(errno == EAGAIN ? "发不过去" : Self.why()) }; o += n }
        }
    }

    /// 读到多少算多少；seconds 内什么都没有返回 nil，对方关了抛错
    func read(seconds: Double) throws -> Data? {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0); let r = poll(&p, 1, Int32(max(0, seconds) * 1000)); if r == 0 || (r < 0 && errno == EINTR) { return nil }
        var b = [UInt8](repeating: 0, count: 16384); let n = recv(fd, &b, b.count, 0)
        if n == 0 { throw HostError("断开了") }; if n < 0 { if errno == EINTR || errno == EAGAIN { return nil }; throw HostError(Self.why()) }
        return Data(b[0..<n])
    }

    func receive() -> ([UInt8], sockaddr_in)? {
        var b = [UInt8](repeating: 0, count: 2048), a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size); let cap = b.count
        let r = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &b, cap, 0, $0, &n) } }
        return r > 0 ? (Array(b[0..<r]), a) : nil
    }

    @discardableResult func send(_ d: [UInt8], to: sockaddr_in) -> Bool { var a = to; return Self.with(&a) { sendto(fd, d, d.count, 0, $0, $1) } == d.count }
}

/// 起一条线程
@discardableResult func spawn(_ name: String, _ q: QualityOfService = .userInteractive, _ f: @escaping () -> Void) -> Thread { let t = Thread(block: f); t.name = "oscsync." + name; t.qualityOfService = q; t.start(); return t }
