#!/usr/bin/env python3
"""假 HomePod：在本机走完整的 AirPlay 2 流程，核对电脑版发送端的配对、加密、对时、时间戳和声音内容。
用法：python3 fake_homepod.py <sync.exe 的运行命令…>    退出码 0 = 全对"""
import hashlib, hmac, math, os, plistlib, re, socket, struct, subprocess, sys, threading, time
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives import hashes

src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'android/app/src/main/java/com/zosc/oscsync/airplay/AirplayCrypto.kt'), encoding='utf8').read()
N = int(''.join(re.findall(r'"([0-9A-F]{40,})"', src)), 16); g = 5
H = lambda *p: hashlib.sha512(b''.join(p)).digest()
nat = lambda x: x.to_bytes((x.bit_length() + 7) // 8 or 1, 'big'); pad = lambda x: x.to_bytes(384, 'big'); I = lambda b: int.from_bytes(b, 'big')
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

class Conn:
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
    def req(s):
        while b'\r\n\r\n' not in s.buf: s.more()
        h, s.buf = s.buf.split(b'\r\n\r\n', 1); L = h.decode().split('\r\n'); hd = {k.lower(): v.strip() for k, v in (x.split(':', 1) for x in L[1:])}
        n = int(hd.get('content-length', 0))
        while len(s.buf) < n: s.more()
        b, s.buf = s.buf[:n], s.buf[n:]; return L[0], hd, b
    def send(s, d):
        if not s.key: s.c.sendall(d); return
        for i in range(0, len(d), 1024): p = d[i:i + 1024]; l = struct.pack('<H', len(p)); s.c.sendall(l + ChaCha20Poly1305(s.key[1]).encrypt(nonce(s.wo), p, l)); s.wo += 1
    def reply(s, hd, body=b'', proto='RTSP/1.0'): s.send(f"{proto} 200 OK\r\nCSeq: {hd.get('cseq', 0)}\r\nContent-Length: {len(body)}\r\n\r\n".encode() + body)

udp = lambda: (lambda u: (u.bind(('127.0.0.1', 0)), u)[1])(socket.socket(socket.AF_INET, socket.SOCK_DGRAM))
srv = socket.create_server(('127.0.0.1', 0)); evs = socket.create_server(('127.0.0.1', 0)); data, ctrl, tim = udp(), udp(), udp()
got = {'audio': [], 'sync': [], 'vol': [], 'feedback': 0, 'teardown': False, 'ntp': [], 'resent': 0, 'event': None}; shk = [None]

def audio():
    while True:
        p, _ = data.recvfrom(4096); got['audio'].append((time.time(), p))
def control(port):
    asked = False
    while True:
        p, a = ctrl.recvfrom(4096)
        if p[1] & 0x7f == 0x54: got['sync'].append((time.time(), p))
        if p[1] & 0x7f == 0x56: got['resent'] += 1; got['resent_ok'] = any(q == p[4:] for _, q in got['audio'])
        if len(got['audio']) > 60 and not asked: asked = True; sq = struct.unpack('>H', got['audio'][40][1][2:4])[0]; ctrl.sendto(struct.pack('>BBHHH', 0x80, 0xd5, 0, sq, 2), ('127.0.0.1', port))

def clock(port, i):
    """问一次时刻，跟真 HomePod 一样扣掉来回路上的一半。机器忙的时候路上会耽误，所以问好几次，信来回最快的那次。返回（来回多久，差多少秒，对得上号）"""
    q = bytes([0x80, 0xd2, 0, 7]) + b'\0' * 20 + struct.pack('>II', 123, 456 + i); t0 = time.time(); tim.sendto(q, ('127.0.0.1', port)); tim.settimeout(3); r = tim.recv(64); t3 = time.time(); t = struct.unpack('>II', r[24:32]); return t3 - t0, t[0] + t[1] / 2**32 - 2208988800 - (t0 + t3) / 2, r[8:16] == q[24:32]
def serve():
    c, _ = srv.accept(); s = Conn(c); evk = None
    salt = os.urandom(16); x = I(H(salt, H(b'Pair-Setup:3939'))); v = pow(g, x, N); b = I(os.urandom(32)); B = (I(H(pad(N), pad(g))) * v + pow(g, b, N)) % N
    try:
        while True:
            line, hd, body = s.req(); m, uri = line.split(' ')[:2]
            if uri == '/pair-setup':
                t = untlv(body)
                if t[6] == b'\1': assert t[0x13] == b'\x10'; s.reply(hd, tlv([(6, b'\2'), (2, salt), (3, nat(B))]), 'HTTP/1.1'); continue
                A = I(t[3]); u = I(H(pad(A), pad(B))); K = H(nat(pow(A * pow(v, u, N), b, N)))
                M = H(bytes(p ^ q for p, q in zip(H(nat(N)), H(nat(g)))), H(b'Pair-Setup'), salt, nat(A), nat(B), K); assert M == t[4], 'SRP 证明不对'
                s.reply(hd, tlv([(6, b'\4'), (4, H(nat(A), M, K))]), 'HTTP/1.1')
                s.key = (kdf(b'Control-Salt', b'Control-Write-Encryption-Key', K), kdf(b'Control-Salt', b'Control-Read-Encryption-Key', K)); evk = (kdf(b'Events-Salt', b'Events-Read-Encryption-Key', K), kdf(b'Events-Salt', b'Events-Write-Encryption-Key', K)); got['K'] = K; continue
            if m == 'SETUP':
                d = plistlib.loads(body)
                if 'streams' in d:
                    st = d['streams'][0]; shk[0] = st['shk']; got['stream'] = {k: w for k, w in st.items() if k != 'shk'}; assert shk[0] == got['K'][:32]
                    threading.Thread(target=control, args=(st['controlPort'],), daemon=True).start()
                    s.reply(hd, plistlib.dumps({'streams': [{'type': 96, 'dataPort': data.getsockname()[1], 'controlPort': ctrl.getsockname()[1]}]}, fmt=plistlib.FMT_BINARY)); continue
                got['session'] = d; got['ntp'] = min(clock(d['timingPort'], i) for i in range(6))
                def ev():
                    e = got['evconn'] = Conn(evs.accept()[0]); e.key = evk; e.send(b'POST /command RTSP/1.0\r\nCSeq: 7\r\nContent-Length: 3\r\n\r\nabc'); got['event'] = e.req()[0:2]
                threading.Thread(target=ev, daemon=True).start()
                s.reply(hd, plistlib.dumps({'eventPort': evs.getsockname()[1], 'timingPort': tim.getsockname()[1]}, fmt=plistlib.FMT_BINARY)); continue
            if m == 'SET_PARAMETER': got['vol'].append(body.decode())
            if uri == '/feedback': got['feedback'] += 1
            if m == 'TEARDOWN': got['teardown'] = True
            s.reply(hd)
    except (EOFError, ConnectionError): pass

threading.Thread(target=audio, daemon=True).start(); threading.Thread(target=serve, daemon=True).start()
r = subprocess.run(sys.argv[1:] + ['send', '127.0.0.1', str(srv.getsockname()[1]), '5', '40'], capture_output=True, text=True, timeout=40); print(r.stdout.strip(), r.stderr.strip()[:500]); time.sleep(.3)

pcm = []; rtp0 = None; bad = 0
for k, (_, p) in enumerate(got['audio']):
    sq, ts = struct.unpack('>HI', p[2:8]); body = ChaCha20Poly1305(shk[0]).decrypt(b'\0' * 4 + p[-8:], p[12:-8], p[4:12]); bits = int.from_bytes(body, 'big'); tot = len(body) * 8
    f = lambda off, n: (bits >> (tot - off - n)) & ((1 << n) - 1)
    bad += (f(0, 3), f(19, 1), f(22, 1), f(23, 32)) != (1, 1, 1, 352); rtp0 = ts if rtp0 is None else rtp0; bad += ts != (rtp0 + k * 352) & 0xffffffff
    pcm += [(v - 65536 if v > 32767 else v) for v in (f(55 + i * 16, 16) for i in range(704))]
err = max(abs(pcm[i * 2] - int(6000 * math.sin(2 * math.pi * 440 * i / 44100))) for i in range(len(pcm) // 2))
# 同步包：rtp 号 - 延迟 ↔ 时刻；换算出第 0 个采样的时刻，应该一直不变
z = [struct.unpack('>IIII', p[4:20]) for _, p in got['sync']]; t0 = [b + c / 2**32 - a / 44100 for a, b, c, d in z]; lat = {(d - a) & 0xffffffff for a, b, c, d in z}
checks = {
    '程序退出正常': r.returncode == 0, '声音包数': 620 <= len(got['audio']) <= 630, '包头和时间戳': bad == 0, '声音内容一字不差': err <= 1, '第一包带标记': got['audio'][0][1][1] == 0xE0,
    '延迟 22050': lat == {22050} and rtp0 == 22050, '同步时刻稳定（微秒）': (max(t0) - min(t0)) * 1e6 < 40, '对时误差小于 5 毫秒': abs(got['ntp'][1]) < .005 and got['ntp'][2],
    '音量': got['vol'] == ['volume: -18.000000'], '心跳': got['feedback'] >= 2, '重发对得上': got['resent'] == 2 and got.get('resent_ok'), '事件通道回了 200': bool(got['event']) and '200' in got['event'][0] and got['event'][1].get('cseq') == '7', '收尾 TEARDOWN': got['teardown']}
for k, v in checks.items(): print('对' if v else '错', k)
if not all(checks.values()): print({k: v for k, v in got.items() if k not in ('audio', 'sync', 'K', 'evconn')}, len(got['audio']), bad, err, lat, rtp0); sys.exit(1)
