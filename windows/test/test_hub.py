"""协议：打招呼、命令、状态、旧手机版的 HTTP 接口。"""
import json, math, socket, struct, threading, time
from host import *

# 没声音可传的声源：长度 0 的声音包报平安；什么都不发，10 秒左右断开。要等十几秒，跟下面的一起跑
def quiet():
    q = Host()
    try:
        a = Client(q, 48000, name='Quiet'); t = time.time(); alive = True
        while time.time() - t < 12.5: a.packet(1, b''); alive = alive and a.line() is not None; time.sleep(.4)
        check('一直发空包的声源 10 秒后还在', alive and a.do('podvol 34')['source'] == 'Quiet'); a.close()
    finally: q.stop()
def silent():
    q = Host()
    try:
        a = Client(q, 48000, name='Silent'); a.c.settimeout(1); t = time.time(); gone = False
        while time.time() - t < 14 and not gone:
            try: gone = a.f.readline() == b''
            except OSError: gone = True
        check('什么都不发的声源 10 秒左右断开', gone and time.time() - t > 8, time.time() - t); a.close()
    finally: q.stop()
side = [threading.Thread(target=f) for f in (quiet, silent)]; [x.start() for x in side]

h = Host()
try:
    c = Client(h); s = c.line(); check('第一行就是完整状态', all(k in s for k in ('phase', 'message', 'podVolume', 'speakerVolume', 'mute', 'rear', 'offset', 'latency', 'source', 'media', 'outputs', 'pods', 'acks', 'host')) and len(s['host']['id']) == 16 and s['host']['name'], s)
    check('歌名里的引号和尖括号原样', s['media'] == {'app': 'fake', 'title': 'Night "Drive"', 'artist': 'Nobody', 'playing': False}, s['media'])
    s = c.do('next'); check('下一曲', s['media']['title'] == '海边\\的风' and 'error' not in s, s); s = c.do('prev'); check('上一曲', s['media']['title'] == 'Night "Drive"', s)
    s = c.do('play'); check('播放', s['media']['playing']); s = c.do('play'); check('再点播放还在放', s['media']['playing']); s = c.do('pause'); check('暂停', not s['media']['playing']); s = c.do('toggle'); check('切换', s['media']['playing'])
    s = c.do('speaker 55'); check('音箱音量', s['speakerVolume'] == 55, s); s = c.do('mute 1'); check('静音，音量还报真的', s['mute'] and s['speakerVolume'] == 55, s); s = c.do('speaker 50'); check('静着音往下调，还是静的', s['mute'] and s['speakerVolume'] == 50, s); s = c.do('speaker 60'); check('往上调就解开', not s['mute'] and s['speakerVolume'] == 60, s); s = c.do('speaker 20')
    s = c.do('podvol 12'); check('HomePod 音量', s['podVolume'] == 12); s = c.do('offset -35.5'); check('偏移带小数和负号', s['offset'] == -35.5); s = c.do('latency 11025'); check('延迟', s['latency'] == 11025); s = c.do('link 0'); check('松开锁链，主机记着', s['linked'] is False); s = c.do('link 1'); check('锁上', s['linked'] is True and 'error' in c.do('link 2')); s = c.do('rear 1'); check('后环绕', s['rear'] is True)
    o = [x for x in s['outputs'] if not x['on']][0]; s = c.do('output ' + o['id']); check('换音箱', [x['id'] for x in s['outputs'] if x['on']] == [o['id']] and s['speaker'] == o['name'], s['outputs'])
    o = [x for x in s['pods'] if not x['on']][0]; s = c.do('pod ' + o['id']); check('换 HomePod', [x['id'] for x in s['pods'] if x['on']] == [o['id']], s['pods'])
    s = c.do('on'); check('开；刚开的时候误差还没数，报 null 不报 0', s['phase'] == 'on' and s['err'] is None, s); time.sleep(2.2); s = c.do('podvol 12'); check('过一会儿有误差了', isinstance(s['err'], float) and 0 < s['err'] < 3, s['err']); s = c.do('off'); check('关', s['phase'] == 'off')
    still = lambda s: {k: v for k, v in s.items() if k not in ('acks', 'error', 'errorCode', 'level', 'err')}; before = still(s)
    for code, l in (('bad_value', ('podvol abc', 'podvol 101', 'podvol -1', 'podvol', 'speaker 1e3', 'speaker NaN', 'mute 2', 'offset 9999', 'latency 1', 'output')), ('not_found', ('output deadbeef', 'pod x')), ('unknown_command', ('next 1', 'format c:', '', 'on off on', 'NEXT'))):
        for w in l: s = c.do(w); check(f'「{w}」不做、说原因、什么都没变', s.get('error') and s.get('errorCode') == code and still(s) == before, s)
    s = c.do('podvol 30'); check('下一条做成了就没有 error', 'error' not in s and 'errorCode' not in s)

    # 一行里粘着好几个包、拆成一个字节一个字节发
    n = b''.join(struct.pack('<BI', 2, len(x)) + x for x in (b'speaker 1', b'speaker 2', b'speaker 3')); [c.c.sendall(n[i:i + 1]) for i in range(len(n))]; c.sent += 3; s = c.do('podvol 31'); check('粘包、拆包都对', s['speakerVolume'] == 3, s)
    c.packet(9, b'xx'); check('不认识的包类型跳过去', c.do('podvol 32')['podVolume'] == 32)

    # 声源
    src = Client(h, 48000, name='Phone A'); h.wait('接入 Phone A 48000'); pcm = b''.join(struct.pack('<hh', v, v) for v in (int(6000 * math.sin(2 * math.pi * 1000 * i / 48000)) for i in range(48000)))
    for i in range(0, len(pcm), 7680): src.packet(1, pcm[i:i + 7680]); time.sleep(.035)
    h.wait('收到 48000', 3); h.wait('音高约 998Hz', 3); check('声音收全、音高对', True); check('遥控看得到声源名字', c.do('podvol 33')['source'] == 'Phone A'); check('声源也能发命令', src.do('speaker 9')['speakerVolume'] == 9)
    b = Client(h, 44100, name='Phone B'); h.wait('接入 Phone B'); last = None
    stop = time.time() + 6
    try: # 被顶掉的还在不停发声音，再见也要收得到
        while time.time() < stop:
            src.packet(1, pcm[:7680]); src.packet(1, pcm[:7680]); j = src.line()
            if j is None: break
            last = j
    except OSError as e: print('提前断了', e)
    check('后来的顶掉前面的，说清楚、不让重连', last.get('bye') is True and last['reason'] == 'replaced' and 'Phone B' in last['message'], last); b.close(); c.close()

    # 不对的招呼：不理，也不留着连接
    for w in (b'GET / HTTP/1.1\r\n\r\n', b'OSCSYNC 2 0 short x\n', b'OSCSYNC 2 0 has=equal=sign=in=id x\n', b'OSCSYNC 2 0 abcdefghijklmnop\rrestore x\n', b'OSCSYNC 2 -5 abcdefghijklmnop x\n', b'OSCSYNC 2 999999 abcdefghijklmnop x\n', b'OSCSYNC 1 0 x\n', b'OSCSYNC 3 0 abcdefghijklmnop x\n', b'\xff\xfe\n', b'x' * 300 + b'\n'):
        d = h.dial(w); d.settimeout(3)
        try: got = d.recv(100)
        except ConnectionError: got = b''
        check(f'不理 {w[:30]}', got == b'', got); d.close()
    d = h.dial(b''); t = time.time(); d.settimeout(9)
    try:
        for i in range(8): d.sendall(b'O'); time.sleep(1)
        got = d.recv(10)
    except OSError: got = b''
    check('慢慢磨的 5 秒就断', got == b'' and time.time() - t < 8.5, time.time() - t)
    big = Client(h); big.line(); big.c.sendall(struct.pack('<BI', 1, 70000) + b'x' * 100)
    try:
        while big.line() is not None: pass
        ended = True
    except ConnectionError: ended = True
    except TimeoutError: ended = False
    check('超长的包直接断', ended)
    v1 = h.dial('OSCSYNC 1 48000 old phone\n'); h.wait('接入 old phone 48000'); check('第一版招呼本机照样能用', json.loads(v1.makefile('rb').readline())['source'] == 'old phone'); v1.close()

    # 旧手机版（1.5）的 HTTP
    X = {'X-OscSync': '1'}; code, _, t = h.http('GET', '/state', head=X); j = json.loads(t); check('旧接口 /state', code == 200 and set(j) == {'device', 'volume', 'mute', 'media', 'sync'} and j['sync']['phase'] == 'off' and isinstance(j['media']['detached'], bool), t)
    code, _, t = h.http('POST', '/volume?v=44', head=X); check('旧接口 音量', json.loads(t)['volume'] == 44); code, _, t = h.http('POST', '/mute?m=1', head=X); check('旧接口 静音', json.loads(t)['mute'] is True)
    a = json.loads(t)['media']['title']; code, _, t = h.http('POST', '/media/next', head=X); check('旧接口 切歌', json.loads(t)['media']['title'] != a); code, _, t = h.http('POST', '/sync/offset/-40', head=X); check('旧接口 同步设置', json.loads(t)['sync']['offset'] == -40, t)
    check('没带头的不理', h.http('GET', '/state')[0] == 403 and h.http('POST', '/media/next')[0] == 403); check('不认识的路径', h.http('POST', '/sync/format/1', head=X)[0] == 404 and h.http('GET', '/media/next', head=X)[0] == 404 and h.http('POST', '/volume?v=44%0a', head=X)[0] == 404); check('音量超范围跟以前一样 404', h.http('POST', '/volume?v=444', head=X)[0] == 404); code, _, t = h.http('POST', '/sync/offset/1510', head=X); check('旧手机版偏移加过头，夹到 1500', code == 200 and json.loads(t)['sync']['offset'] == 1500, t)
finally: h.stop()
[x.join() for x in side]; finish()
