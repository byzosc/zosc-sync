"""测试共用：起一个假主机，按 docs/protocol.md 跟它说话。"""
import json, os, queue, re, socket, struct, subprocess, sys, tempfile, threading, time, urllib.error, urllib.request

ID = 'test-device-0123456789'

class Host:
    def __init__(s, *extra, program=None):
        command = program if program is not None else sys.argv[1:] + ['hub', '0', '0', *extra]
        s.home = tempfile.mkdtemp(); s.p = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding='utf8', env=dict(os.environ, HOME=s.home, XDG_CONFIG_HOME=s.home)); s.lines = []; s.q = queue.Queue()
        threading.Thread(target=s._read, daemon=True).start(); m = re.search(r'端口 (\d+) (\d+)', s.wait('端口 ', 20)); s.hub, s.web = int(m[1]), int(m[2])
    def _read(s):
        for l in s.p.stdout: s.lines.append(l.rstrip()); s.q.put(l)
    def wait(s, text, sec=5):
        end = time.time() + sec
        while time.time() < end:
            for l in list(s.lines):
                if text in l: return l
            time.sleep(.02)
        raise AssertionError(f'没等到「{text}」，只有 {s.lines[-15:]}')
    def stop(s): s.p.kill(); s.p.wait(); import shutil; shutil.rmtree(s.home, ignore_errors=True)
    def tell(s, text): s.p.stdin.write(text + '\n'); s.p.stdin.flush()
    def dial(s, hello, frm=None): c = socket.create_connection(('127.0.0.1', s.hub), 5, (frm, 0) if frm else None); c.sendall(hello.encode() if isinstance(hello, str) else hello); return c
    def http(s, method, path, body=None, head={}):
        r = urllib.request.Request(f'http://127.0.0.1:{s.web}{path}', data=body.encode() if body is not None else (b'' if method == 'POST' else None), method=method, headers=head)
        try:
            with urllib.request.urlopen(r, timeout=8) as a: return a.status, dict(a.headers), a.read().decode()
        except urllib.error.HTTPError as e: return e.code, dict(e.headers), e.read().decode()

class Client:
    def __init__(s, host, rate=0, id=ID, name='测试 遥控', frm=None):
        s.c = host.dial(f'OSCSYNC 2 {rate} {id} {name}\n', frm); s.f = s.c.makefile('rb'); s.sent = 0
    def line(s, sec=5):
        s.c.settimeout(sec); l = s.f.readline(); return json.loads(l) if l else None
    def packet(s, t, d): s.c.sendall(struct.pack('<BI', t, len(d)) + d)
    def do(s, cmd):
        """发一条命令，等主机说做完了，返回那时的状态"""
        s.packet(2, cmd.encode()); s.sent += 1
        while True:
            j = s.line()
            assert j is not None, '断了'
            if j.get('acks', 0) >= s.sent: return j
    def close(s): s.f.close(); s.c.close()

bad = []; done = []
def check(name, ok, got=''):
    done.append(name)
    if not ok: bad.append(name); print('错', name, got)
def finish(): print(f'对 {len(done) - len(bad)} 条，错 {len(bad)} 条'); sys.exit(1 if bad else 0)
