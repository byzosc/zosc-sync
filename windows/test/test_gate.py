"""谁能连：把本机当成局域网里的陌生设备，看点允许、拒绝、排队、收回。每段各起一个假主机，一起跑。"""
import json, re, threading, time
from host import *

def until(c, f, sec=9):
    end = time.time() + sec
    while time.time() < end:
        j = c.line(sec)
        if j is None: return None
        if f(j): return j

def allow():
    h = Host('lan')
    try:
        a = Client(h, id='phone-aaaaaaaaaaaaaaaa', name='yes phone'); j = a.line(); code = re.search(r'号码 (\d{4})', j['message']); check('先等着，给号码，别的什么都不说', j['phase'] == 'waiting' and code and j['code'] == code[1] and set(j) == {'phase', 'message', 'code'}, j)
        check('弹窗里是同一个号码', code and h.wait('问 yes phone').endswith(code[1])); a.packet(2, b'next'); a.sent += 1
        check('点了允许就进来', (until(a, lambda j: j['phase'] != 'waiting') or {}).get('phase') == 'off'); check('没允许时发的命令，允许后才做', a.do('podvol 50')['podVolume'] == 50 and h.wait('命令 next')); a.close()
        n = len([l for l in h.lines if l.startswith('问 ')]); a = Client(h, id='phone-aaaaaaaaaaaaaaaa', name='yes phone'); check('记住了，不再问', a.line()['phase'] == 'off' and len([l for l in h.lines if l.startswith('问 ')]) == n)
        h.tell('forget phone-aaaaaaaaaaaaaaaa'); check('收回允许，连着的马上断', (until(a, lambda j: j.get('bye')) or {}).get('bye') is True); a = Client(h, id='phone-aaaaaaaaaaaaaaaa', name='yes phone'); j = a.line(); check('收回后它马上再来，不弹窗，直接说不行', j.get('reason') == 'not_allowed', j); a.close()
    finally: h.stop()

def deny():
    h = Host('lan')
    try:
        a = Client(h, id='tv-aaaaaaaaaaaaaaaa', name='no tv'); a.packet(2, b'podvol 99'); j = until(a, lambda j: j.get('bye')); check('点不允许：说一声就断', j and j['phase'] == 'off' and j['reason'] == 'not_allowed', j)
        a = Client(h, id='tv-bbbbbbbbbbbbbbbb', name='yes other id'); check('同一个地址换个暗号也不再弹窗', a.line().get('bye') is True and not any('yes other id' in l for l in h.lines)); check('说得出是点了不允许', j.get('errorCode') == 'refused', j); check('没允许的命令一条没做', not any(l.startswith('命令') for l in h.lines))
        c = h.dial('OSCSYNC 1 48000 old yes\n'); c.settimeout(5); check('第一版没有暗号，局域网不收', json.loads(c.makefile('rb').readline()).get('reason') == 'too_old')
        check('旧 HTTP 接口局域网不给', h.http('GET', '/state', head={'X-OscSync': '1'})[0] == 403)
    finally: h.stop()

def crowd():
    h = Host('lan')
    try:
        a = Client(h, id='aaaaaaaaaaaaaaaa', name='first'); a.line(); b = Client(h, id='bbbbbbbbbbbbbbbb', name='second'); j = b.line(); check('一次只问一台，第二台排队', '另一台' in j['message'] and 'code' not in j and not any('second' in l for l in h.lines)); a.close(); time.sleep(1.2); h.tell('skip 7')
        check('第一台没在等了，让给排队的', 'second' in h.wait('问 second', 6)); check('排队的拿到号码', (until(b, lambda j: 'code' in j) or {}).get('code'))
        b.close(); time.sleep(1.2); l = [h.dial(b'') for _ in range(24)]; time.sleep(.5); shut = 0
        for c in l:
            c.setblocking(False)
            try: shut += c.recv(1) == b''
            except BlockingIOError: pass
            except ConnectionError: shut += 1
        check('没允许过的，一个地址最多同时连 8 条', shut == 16, shut); [c.close() for c in l]
    finally: h.stop()

def closed():
    h = Host('lan')
    try:
        h.tell('newcomers 0'); time.sleep(.5); a = Client(h, id='aaaaaaaaaaaaaaaa', name='yes phone'); j = a.line(); check('关了「有新设备来时问我」就直接拒绝', j.get('bye') is True and j.get('errorCode') == 'closed' and not any(l.startswith('问 ') for l in h.lines), j)
    finally: h.stop()

def storm():
    """换着地址、换着名字来刷弹窗：十分钟里白弹三次就不再弹；扫码那条路还通"""
    h = Host('lan')
    try:
        for i in range(1, 7):
            a = Client(h, id=f'storm-{i}-0123456789abc', name=f'no {i}', frm=f'127.0.0.{10 + i}'); j = until(a, lambda j: j.get('bye'), 12); a.close()
            if i > 3: check(f'第 {i} 台：不弹窗，直接拒绝', j and '二维码' in j['message'] and j['errorCode'] == 'many', j)
        check('一共只弹了三次', len([l for l in h.lines if l.startswith('问 ')]) == 3, h.lines); h.tell('key'); h.wait('钥匙 '); a = Client(h, id='real-0123456789abcdef', name='yes phone', frm='127.0.0.99'); check('打开二维码以后又可以弹了', a.line()['phase'] == 'waiting' and h.wait('问 yes phone')); a.close()
    finally: h.stop()

def walk():
    """手机点完就锁屏、人往电脑走：窗留着，点了允许，手机醒来直接进"""
    h = Host('lan')
    try:
        a = Client(h, id='walk-0123456789abcdef', name='pocket'); a.line(); a.close(); time.sleep(1.2); h.tell('skip 30'); h.tell('answer yes'); time.sleep(.3); a = Client(h, id='walk-0123456789abcdef', name='pocket'); check('锁了半分钟屏，点了允许，回来直接进', a.line()['phase'] == 'off'); a.close()
        a = Client(h, id='gone-0123456789abcdef', name='left', frm='127.0.0.12'); until(a, lambda j: 'code' in j); a.close(); time.sleep(1.2); h.tell('skip 50'); h.tell('answer yes'); time.sleep(.3); n = len(h.lines); a = Client(h, id='gone-0123456789abcdef', name='left', frm='127.0.0.12'); j = until(a, lambda j: 'code' in j or j['phase'] == 'off', 6); time.sleep(.3); check('走了快一分钟：窗收了，再点不算；它回来重新问', j and j.get('code') and any('问 left' in l for l in h.lines[n:]), j)
        h.tell('skip 95'); j = until(a, lambda j: j.get('bye')); check('一直没人点：说得出是没人点', j and j['errorCode'] == 'expired', j); a.close(); h.tell('skip 6'); time.sleep(.3); a = Client(h, id='gone-0123456789abcdef', name='left', frm='127.0.0.12'); check('没人点的，过几秒可以再问', a.line()['phase'] == 'waiting'); a.close()
    finally: h.stop()

def twice():
    """刚点完允许，下一台要隔几秒才弹，免得双击把它也放进来"""
    h = Host('lan')
    try:
        b = None; a = Client(h, id='aaaaaaaaaaaaaaaa', name='yes a', frm='127.0.0.11'); a.line(); b = Client(h, id='bbbbbbbbbbbbbbbb', name='second', frm='127.0.0.12'); check('排队的没有号码', 'code' not in b.line()); until(a, lambda j: j['phase'] == 'off'); t = time.time(); h.wait('问 second', 8); check('第一台允许以后，第二台隔了几秒才弹', 1.4 <= time.time() - t < 6, time.time() - t); a.close(); b.close()
    finally: h.stop()

def full():
    """十五个地址各占八条不说话的连接，新来的照样进得来"""
    h = Host('lan')
    try:
        ok = Client(h, id='cccccccccccccccc', name='yes c', frm='127.0.0.50'); until(ok, lambda j: j['phase'] == 'off'); ok.close(); l = [h.dial(b'', f'127.0.0.{100 + i}') for i in range(15) for _ in range(8)]; time.sleep(.3); good = 0
        for i in range(6): c = Client(h, id='cccccccccccccccc', name='yes c', frm='127.0.0.50'); j = c.line(); good += bool(j) and j.get('phase') == 'off'; c.close()
        check('允许过的手机连六次成六次', good == 6, good); [c.close() for c in l]
    finally: h.stop()

def safe(f):
    def g():
        try: f()
        except Exception as e: import traceback; check(f.__name__ + ' 跑完', False, traceback.format_exc())
    return g
t = [threading.Thread(target=safe(f)) for f in (allow, deny, crowd, closed, storm, walk, twice, full)]; [x.start() for x in t]; [x.join() for x in t]; finish()
