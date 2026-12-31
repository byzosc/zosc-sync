"""假 HomePod，能反复连、能装死、能掐断；还有假的声源和遥控。都只在本机，不出声。需要 cryptography 和 numpy。"""
import hashlib, json, os, plistlib, random, re, socket, struct, threading, time
import numpy as np
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

SRP = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'Sources/OscSyncHost/Srp.swift'), encoding='utf8').read()
N = int(''.join(re.findall(r'"([0-9A-F]{40,})"', SRP)), 16); g = 5; NTP = 2208988800
H = lambda *p: hashlib.sha512(b''.join(p)).digest()
nat = lambda x: x.to_bytes((x.bit_length() + 7) // 8 or 1, 'big'); pad = lambda x: x.to_bytes(384, 'big'); num = lambda b: int.from_bytes(b, 'big')
kdf = lambda s, i, k: HKDF(hashes.SHA512(), 32, s, i).derive(k)
nonce = lambda c: b'\0' * 4 + struct.pack('<Q', c)

def tlv(items):
    o = b''
    for t, v in items:
        while True:
            o += bytes([t, min(255, len(v))]) + v[:255]; v = v[255:]
            if not v: break
    return o
def untlv(d):
    o = {}; i = 0
    while i + 2 <= len(d): o[d[i]] = o.get(d[i], b'') + d[i + 2:i + 2 + d[i + 1]]; i += 2 + d[i + 1]
    return o

class Pipe:
    """RTSP 连接，配对之后按块加密"""
    def __init__(s, c): s.c = c; s.buf = b''; s.key = None; s.ri = s.wo = 0
    def full(s, n):
        d = b''
        while len(d) < n:
            x = s.c.recv(n - len(d))
            if not x: raise EOFError
            d += x
        return d
    def more(s):
        if s.key: l = s.full(2); s.buf += ChaCha20Poly1305(s.key[0]).decrypt(nonce(s.ri), s.full(struct.unpack('<H', l)[0] + 16), l); s.ri += 1
        else:
            x = s.c.recv(65536)
            if not x: raise EOFError
            s.buf += x
    def request(s):
        while b'\r\n\r\n' not in s.buf: s.more()
        h, s.buf = s.buf.split(b'\r\n\r\n', 1); L = h.decode().split('\r\n'); hd = {k.lower(): v.strip() for k, v in (x.split(':', 1) for x in L[1:])}
        n = int(hd.get('content-length', 0))
        while len(s.buf) < n: s.more()
        b, s.buf = s.buf[:n], s.buf[n:]; return L[0], hd, b
    def reply(s, hd, body=b'', proto='RTSP/1.0'):
        d = f"{proto} 200 OK\r\nCSeq: {hd.get('cseq', 0)}\r\nContent-Length: {len(body)}\r\n\r\n".encode() + body
        if not s.key: s.c.sendall(d); return
        for i in range(0, len(d), 1024): p = d[i:i + 1024]; l = struct.pack('<H', len(p)); s.c.sendall(l + ChaCha20Poly1305(s.key[1]).encrypt(nonce(s.wo), p, l)); s.wo += 1

def udp():
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 20); u.bind(('127.0.0.1', 0)); return u

class Session:
    def __init__(s, c): s.pipe = Pipe(c); s.packets = []; s.syncs = []; s.volumes = []; s.beats = 0; s.torn = False; s.ended = None; s.shk = None; s.clock = []; s.dead = False; s.began = time.time()
    def volume(s): return s.volumes[-1][1] if s.volumes else None
    def base(s):
        """rtp 号 0 对应的墙上时刻。同步包说的是同一条直线，差出去就是错"""
        z = [b - NTP + c / 2**32 - a / 44100 for a, b, c, d in (struct.unpack('>IIII', p[4:20]) for p in s.syncs)]; assert max(z) - min(z) < 1e-4, '同步包前后对不上'; return z[0]
    def latency(s): return {(d - a) & 0xffffffff for a, b, c, d in (struct.unpack('>IIII', p[4:20]) for p in s.syncs)}
    def audio(s, since=0.0):
        """解开收到的声音 → (每个采样该响的墙上时刻, 左右两列)。顺便查包头、序号、时间戳一个不漏"""
        t0 = s.base(); key = ChaCha20Poly1305(s.shk); out = []; last = None; first = None
        for p in list(s.packets):
            sq, ts = struct.unpack('>HI', p[2:8])
            if last is not None: assert (sq - last[0]) & 0xffff == 1 and (ts - last[1]) & 0xffffffff == 352, f'第 {len(out)} 包断了'
            last = (sq, ts)
            if t0 + ts / 44100 < since: continue
            b = np.frombuffer(key.decrypt(b'\0' * 4 + p[-8:], p[12:-8], p[4:12]), np.uint8); bits = np.unpackbits(b); assert len(bits) >= 55 + 352 * 32 + 3 and bits[0:3].tolist() == [0, 0, 1] and bits[19] == 1 and bits[22] == 1, '帧头不对'
            w = bits[55:55 + 352 * 32].reshape(-1, 16) @ (1 << np.arange(15, -1, -1)); out.append(w.astype(np.uint16).view(np.int16).reshape(-1, 2)); first = ts if first is None else first
        assert out, '这段时间没声音包'; x = np.concatenate(out) / 32768; return t0 + (first + np.arange(len(x))) / 44100, x

class FakePod:
    def __init__(s):
        s.srv = socket.create_server(('127.0.0.1', 0)); s.port = s.srv.getsockname()[1]; s.sessions = []; s.refuse = False; s.slow = 0; threading.Thread(target=s.accept, daemon=True).start()
    def accept(s):
        while True:
            c, _ = s.srv.accept()
            if s.refuse: c.close(); continue
            x = Session(c); s.sessions.append(x); threading.Thread(target=s.serve, args=(x,), daemon=True).start()
    def kill(s):
        """拔网线那种断：连接直接重置"""
        c = s.sessions[-1].pipe.c; c.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack('ii', 1, 0)); c.shutdown(socket.SHUT_RD); c.close()
    def play_dead(s): s.sessions[-1].dead = True

    def serve(s, x):
        p = x.pipe; data, ctrl, tim = udp(), udp(), udp(); evs = socket.create_server(('127.0.0.1', 0)); salt = os.urandom(16)
        v = pow(g, num(H(salt, H(b'Pair-Setup:3939'))), N); b = num(os.urandom(32)); B = (num(H(pad(N), pad(g))) * v + pow(g, b, N)) % N
        def audio():
            while x.ended is None:
                try: d = data.recv(4096)
                except OSError: return
                if not x.dead: x.packets.append(d)
        def control():
            while x.ended is None:
                try: d = ctrl.recv(4096)
                except OSError: return
                if d[1] & 0x7f == 0x54: x.syncs.append(d)
        def timing(port):
            q = 0
            while x.ended is None:
                tim.settimeout(1); a = time.time(); tag = struct.pack('>II', q, 7); q += 1
                try: tim.sendto(bytes([0x80, 0xd2, 0, 7]) + b'\0' * 20 + tag, ('127.0.0.1', port)); r = tim.recv(64); z = time.time(); t = struct.unpack('>II', r[24:32]); assert r[8:16] == tag; x.clock.append((t[0] + t[1] / 2**32 - NTP - (a + z) / 2, z - a))
                except OSError: pass
                time.sleep(.5)
        try:
            while True:
                line, hd, body = p.request(); m, uri = line.split(' ')[:2]
                while x.dead: time.sleep(.2)
                if uri == '/info': time.sleep(s.slow)
                if uri == '/pair-setup':
                    t = untlv(body)
                    if t[6] == b'\1': p.reply(hd, tlv([(6, b'\2'), (2, salt), (3, nat(B))]), 'HTTP/1.1'); continue
                    A = num(t[3]); u = num(H(pad(A), pad(B))); K = H(nat(pow(A * pow(v, u, N), b, N))); M = H(bytes(i ^ j for i, j in zip(H(nat(N)), H(nat(g)))), H(b'Pair-Setup'), salt, nat(A), nat(B), K); assert M == t[4], 'SRP 证明不对'
                    p.reply(hd, tlv([(6, b'\4'), (4, H(nat(A), M, K))]), 'HTTP/1.1'); p.key = (kdf(b'Control-Salt', b'Control-Write-Encryption-Key', K), kdf(b'Control-Salt', b'Control-Read-Encryption-Key', K)); x.shk = K[:32]; continue
                if m == 'SETUP':
                    d = plistlib.loads(body)
                    if 'streams' in d:
                        x.stream = d['streams'][0]; assert x.stream['shk'] == x.shk
                        for f in (audio, control): threading.Thread(target=f, daemon=True).start()
                        p.reply(hd, plistlib.dumps({'streams': [{'type': 96, 'dataPort': data.getsockname()[1], 'controlPort': ctrl.getsockname()[1]}]}, fmt=plistlib.FMT_BINARY)); continue
                    threading.Thread(target=timing, args=(d['timingPort'],), daemon=True).start()
                    threading.Thread(target=lambda: evs.accept()[0].recv(1), daemon=True).start()
                    p.reply(hd, plistlib.dumps({'eventPort': evs.getsockname()[1], 'timingPort': tim.getsockname()[1]}, fmt=plistlib.FMT_BINARY)); continue
                if m == 'SET_PARAMETER': x.volumes.append((time.time(), float(body.decode().split(':')[1])))
                if uri == '/feedback': x.beats += 1
                if m == 'TEARDOWN': x.torn = True
                p.reply(hd)
        except (EOFError, OSError): pass
        finally: x.ended = time.time()

class Client:
    """声源或遥控。sound：给时刻数组、返回左右两列的函数；rate=0 就是遥控"""
    def __init__(s, port, rate=0, name='测试手机', sound=None, id=None, hello=None, jitter=0.06):
        s.rate = rate; s.id = id or os.urandom(16).hex(); s.lines = []; s.closed = None; s.sound = sound; s.stopped = False; s.lock = threading.Lock(); s.jitter = jitter
        s.c = socket.create_connection(('127.0.0.1', port), 3); s.c.settimeout(None); s.c.sendall((hello or f'OSCSYNC 2 {rate} {s.id} {name}\n').encode()); threading.Thread(target=s.read, daemon=True).start()
        if sound: threading.Thread(target=s.pump, daemon=True).start()
    def read(s):
        b = b''
        try:
            while True:
                d = s.c.recv(65536)
                if not d: s.closed = 'eof'; return
                b += d
                while b'\n' in b: l, b = b.split(b'\n', 1); s.lines.append((time.time(), json.loads(l)))
        except OSError as e: s.closed = type(e).__name__
    def packet(s, t, d):
        with s.lock: s.c.sendall(bytes([t]) + struct.pack('<I', len(d)) + d)
    def pump(s):
        n = 0; k = s.rate // 100; s.t0 = time.time(); r = random.Random(1)
        try:
            while not s.stopped:
                x = s.sound((n + np.arange(k)) / s.rate); s.packet(1, (np.clip(x, -1, 1) * 32767).astype('<i2').tobytes()); n += k
                w = s.t0 + n / s.rate - time.time() + r.random() * s.jitter # 网上来的声音一阵一阵的
                if w > 0: time.sleep(w)
        except OSError: pass
    def command(s, c): s.packet(2, c.encode())
    @property
    def state(s): return s.lines[-1][1] if s.lines else {}
    def close(s):
        s.stopped = True; time.sleep(.02)
        try: s.c.shutdown(socket.SHUT_RDWR)
        except OSError: pass
        s.c.close()

def noise(seed, seconds=60, rate=48000):
    """左右两路各自的 3kHz 以下噪声：拿来比对，错一点点都看得出"""
    n = seconds * rate; r = np.random.default_rng(seed); f = np.fft.rfftfreq(n, 1 / rate); o = []
    for _ in range(2): X = np.fft.rfft(r.standard_normal(n)); X[(f > 3000) | (f < 100)] = 0; x = np.fft.irfft(X, n); o.append(0.25 * x / np.abs(x).max())
    T = np.stack(o, 1); return lambda t: T[(np.round(t * rate).astype(np.int64)) % n]

def recording(path):
    """假音箱放出来的 → (每个采样响的墙上时刻, 左右两列)"""
    b = open(path, 'rb').read(); i = 0; ts = []; xs = []; blocks = []
    while i + 16 <= len(b):
        us, n = struct.unpack('<qq', b[i:i + 16]); i += 16
        if i + n * 4 > len(b): break
        blocks.append((us / 1e6, np.frombuffer(b, '<f4', n, i).reshape(-1, 2))); i += n * 4
    for k, (t, x) in enumerate(blocks):
        nxt = blocks[k + 1][0] if k + 1 < len(blocks) else t + len(x) / 48000
        step = (nxt - t) / len(x) if 0 < nxt - t < 0.05 else 1 / 48000; ts.append(t + np.arange(len(x)) * step); xs.append(x)
    return np.concatenate(ts), np.concatenate(xs)

def gap(pod, spk, at, offset, seconds=0.6, most=0.12, ch=0):
    """at 这个时刻起的一小段：音箱比「HomePod 该响的时刻 + offset」晚了多少毫秒（负的是早了），和两边有多像（1 = 一模一样）"""
    r = 44100; g = at + np.arange(int(seconds * r)) / r; wide = at - most + np.arange(int((seconds + 2 * most) * r)) / r
    assert pod[0][0] <= g[0] and pod[0][-1] >= g[-1], 'HomePod 那边没有这一段'; assert spk[0][0] <= wide[0] + offset and spk[0][-1] >= wide[-1] + offset, '音箱那边没有这一段'
    a = np.interp(g, pod[0], pod[1][:, ch]); b = np.interp(wide + offset, spk[0], spk[1][:, ch]); assert np.abs(a).max() > 0.01 and np.abs(b).max() > 0.01, '这一段是静音'
    m = 1 << int(np.ceil(np.log2(len(a) + len(b)))); c = np.fft.irfft(np.fft.rfft(b, m) * np.conj(np.fft.rfft(a, m)), m)[:len(b) - len(a) + 1]; e = np.sqrt(np.convolve(b * b, np.ones(len(a)), 'valid') * (a * a).sum()) + 1e-12; q = c / e
    k = int(np.argmax(q)); d = 0.0
    if 0 < k < len(q) - 1: y0, y1, y2 = q[k - 1:k + 2]; d = 0.5 * (y0 - y2) / (y0 - 2 * y1 + y2)
    return ((k + d) / r - most) * 1000, float(q[k])

def same(x, sound, ch, seconds=60, r=44100):
    """x 是不是 sound 第 ch 路里的一段：返回最像的程度，和放得快了多少（0.001 = 快千分之一）"""
    whole = sound(np.arange(seconds * r) / r)[:, ch]; fft = lambda v, m: np.fft.rfft(v, m); pow2 = lambda n: 1 << int(np.ceil(np.log2(n)))
    m = pow2(len(whole) + len(x)); at = int(np.argmax(np.abs(np.fft.irfft(fft(whole, m) * np.conj(fft(x, m)), m)[:len(whole) - len(x)]))); a = max(0, at - 200); piece = whole[a:at + len(x) + 200]; m = pow2(len(piece) + len(x)); P = fft(piece, m)
    n = np.arange(len(x)); mid = len(x) / 2; power = np.sqrt(np.convolve(piece * piece, np.ones(len(x)), 'valid')) if len(x) < 2000 else np.sqrt(np.diff(np.concatenate([[0], np.cumsum(piece * piece)])[[0, -1]])[0] * len(x) / len(piece)); best = (0.0, 0.0)
    for f in np.arange(-15, 16) / 10000:
        y = np.interp(mid + (n - mid) / (1 + f), n, x); q = np.abs(np.fft.irfft(P * np.conj(fft(y, m)), m)[:len(piece) - len(x) + 1]).max() / (np.sqrt((y * y).sum()) * power + 1e-12); best = max(best, (float(q), float(f)))
    return best
