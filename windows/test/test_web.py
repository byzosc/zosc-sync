"""网页遥控：页面、接口、谁能进、别的网站借不了。"""
import json, socket, threading, time, urllib.parse
from host import *

ME = {'X-OscSync-Id': 'browser-0123456789abcdef', 'X-OscSync-Name': urllib.parse.quote('yes 手机 浏览器')}
def raw(h, text):
    c = socket.create_connection(('127.0.0.1', h.web), 5); c.sendall(text.encode() if isinstance(text, str) else text); c.settimeout(8); d = b''
    try:
        while x := c.recv(65536): d += x
    except OSError: pass
    return d.decode('utf8', 'replace')

def own():
    h = Host()
    try:
        code, hd, t = h.http('GET', '/'); check('页面打得开', code == 200 and hd['Content-Type'].startswith('text/html') and '<title>ZoscSync</title>' in t); check('页面不许被嵌进别的网页', "frame-ancestors 'none'" in hd['Content-Security-Policy'] and hd['X-Frame-Options'] == 'DENY'); check('图标', raw(h, f'GET /icon.png HTTP/1.1\r\nHost: 127.0.0.1:{h.web}\r\n\r\n').startswith('HTTP/1.1 200'))
        code, _, t = h.http('GET', '/api/state', head=ME); j = json.loads(t); check('查状态', code == 200 and j['media']['title'] and len(j['outputs']) == 2, t)
        code, _, t = h.http('POST', '/api/do', 'next', ME); check('切歌', json.loads(t)['media']['title'] == '海边\\的风' and 'error' not in json.loads(t), t); code, _, t = h.http('POST', '/api/do', 'speaker 33', ME); check('音量', json.loads(t)['speakerVolume'] == 33)
        o = [x['id'] for x in j['outputs'] if not x['on']][0]; code, _, t = h.http('POST', '/api/do', 'output ' + o, ME); check('选音箱', [x['id'] for x in json.loads(t)['outputs'] if x['on']] == [o])
        code, _, t = h.http('POST', '/api/do', 'speaker 999', ME); check('不对的命令说原因', json.loads(t).get('error') and json.loads(t)['speakerVolume'] == 33, t)
        n = len(h.lines); check('没带暗号的不做', h.http('POST', '/api/do', 'next')[0] == 400 and h.http('GET', '/api/state')[0] == 400 and h.http('POST', '/api/do', 'next', {'X-OscSync-Id': 'short'})[0] == 400 and len(h.lines) == n)
        check('用 GET 发命令不做', h.http('GET', '/api/do', head=ME)[0] == 404)
        for host, ok in (('evil.example', 0), ('127.0.0.1.evil.example', 0), (f'{socket.gethostname()}.evil.example', 0), (f'{socket.gethostname()}.a.b.ts.net', 0), ('192.168.1.1', 0), ('', 0), ('localhost', 1), (socket.gethostname(), 1), (f'{socket.gethostname().upper()}.local', 1), (f'{socket.gethostname()}.tail1234.ts.net', 1), (f'127.0.0.1:{h.web}', 1)):
            d = raw(h, f'GET /api/state HTTP/1.1\r\nHost: {host}\r\nX-OscSync-Id: {ME["X-OscSync-Id"]}\r\n\r\n'); check(f'用「{host}」打开{"行" if ok else "不行"}', d.startswith('HTTP/1.1 200' if ok else 'HTTP/1.1 421'), d[:60])
        d = raw(h, f'OPTIONS /api/do HTTP/1.1\r\nHost: localhost\r\nOrigin: http://evil.example\r\nAccess-Control-Request-Headers: x-oscsync-id\r\n\r\n'); check('别的网站来问能不能发，不给许可', 'access-control' not in d.lower() and not d.startswith('HTTP/1.1 200'), d[:80])
        for bad in ('GET / HTTP/1.1\r\n' + 'A: b\r\n' * 3000 + '\r\n', 'POST /api/do HTTP/1.1\r\nHost: localhost\r\nContent-Length: 99999\r\n\r\n', 'POST /api/do HTTP/1.1\r\nHost: localhost\r\nContent-Length: -5\r\n\r\n', 'x\r\n\r\n', b'\x16\x03\x01\x02\x00\x01\x00'):
            t = time.time(); d = raw(h, bad); check(f'乱来的请求断掉 {bad[:20]!r}', d == '' and time.time() - t < 7, d[:60])
        code, _, t = h.http('GET', '/api/state', head=ME); check('乱来之后还好好的', code == 200)
        code, _, t = h.http('GET', '/api/state', head=dict(ME, **{'X-Forwarded-For': '203.0.113.9', 'X-OscSync-Id': 'proxied-0123456789', 'X-OscSync-Name': 'someone'})); check('从转发程序过来的，本机地址也要点允许；日志里是真来源', code == 202 and h.wait('有新设备想连：someone').endswith('经转发 203.0.113.9'), t)
    finally: h.stop()

def lan():
    h = Host('lan')
    try:
        code, _, t = h.http('GET', '/api/state', head=ME); j = json.loads(t); check('第一次来：等着，有号码', code == 202 and set(j) == {'phase', 'message', 'code'} and h.wait('问 yes 手机 浏览器').endswith(j['code']), t); check('等的时候命令不做', h.http('POST', '/api/do', 'next', ME)[0] == 202 and not any(l.startswith('命令') for l in h.lines))
        time.sleep(1); check('点了允许就能用', h.http('GET', '/api/state', head=ME)[0] == 200); check('网页允许过，协议那边也认', Client(h, id=ME['X-OscSync-Id'], name='x').line()['phase'] == 'off')
        h.tell('key'); k = h.wait('钥匙 ').split()[1]; code, _, t = h.http('GET', '/api/state', head={'X-OscSync-Id': 'scanner-0123456789ab', 'X-OscSync-Name': 'Scanner', 'X-OscSync-Key': k}); check('扫码的直接进', code == 200 and not any('问 Scanner' in l for l in h.lines), t)
        check('钥匙只能用一次', h.http('GET', '/api/state', head={'X-OscSync-Id': 'scanner-2-0123456789', 'X-OscSync-Name': 'Scanner2', 'X-OscSync-Key': k})[0] == 202)
        n = len(h.lines); h.tell('key'); time.sleep(.3); k = [l for l in h.lines[n:] if l.startswith('钥匙 ')][0].split()[1]; h.http('GET', '/api/state', head=dict(ME, **{'X-OscSync-Key': k})); check('允许过的手机扫了，钥匙也作废', h.http('GET', '/api/state', head={'X-OscSync-Id': 'thief-0123456789abcd', 'X-OscSync-Name': 'Thief', 'X-OscSync-Key': k})[0] != 200)
        h.tell('forget ' + ME['X-OscSync-Id']); time.sleep(.3); check('收回后不能用', h.http('GET', '/api/state', head=ME)[0] != 200)
    finally: h.stop()

def deny():
    h = Host('lan')
    try:
        no = dict(ME, **{'X-OscSync-Id': 'nope-0123456789abcdef', 'X-OscSync-Name': 'no thanks'}); h.http('GET', '/api/state', head=no); time.sleep(1); code, _, t = h.http('GET', '/api/state', head=no); check('点了不允许：403，说原因', code == 403 and json.loads(t)['error'] and json.loads(t)['errorCode'] == 'refused', t)
        h.tell('key'); k = h.wait('钥匙 ').split()[1]; check('猜的钥匙不行', h.http('GET', '/api/state', head=dict(no, **{'X-OscSync-Key': 'a' * 16}))[0] == 403); check('拒绝过也能靠扫码进来', h.http('GET', '/api/state', head=dict(no, **{'X-OscSync-Key': k}))[0] == 200)
    finally: h.stop()

def safe(f):
    def g():
        try: f()
        except Exception: import traceback; check(f.__name__ + ' 跑完', False, traceback.format_exc())
    return g
t = [threading.Thread(target=safe(f)) for f in (own, lan, deny)]; [x.start() for x in t]; [x.join() for x in t]; finish()
