#!/usr/bin/env python3
"""整台主机静音走一遍：假声源 → 主机 → 假 HomePod + 假音箱，再把两边放出来的声音拿来比，看真实差多少毫秒。
用法：python3 host_flow.py <oscsync-probe 的路径> [场景名…]    各场景同时跑；退出码 0 = 全对"""
import json, os, socket, subprocess, sys, tempfile, threading, time, traceback
import numpy as np
from pod import Client, FakePod, gap, noise, recording, same

PROBE = os.path.abspath(sys.argv[1])

def until(what, ok, seconds=12):
    end = time.time() + seconds
    while time.time() < end:
        v = ok()
        if v: return v
        time.sleep(.02)
    raise AssertionError('没等到：' + what)

class Host:
    def __init__(s, *more):
        s.pod = FakePod(); s.file = tempfile.mktemp(prefix='oscsync-', suffix='.rec'); s.out = []
        s.p = subprocess.Popen([PROBE, 'host', '0', str(s.pod.port), s.file, *map(str, more)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
        threading.Thread(target=lambda: [s.out.append(l.rstrip()) for l in s.p.stdout], daemon=True).start(); s.port, s.web = map(int, until('主机开好', lambda: [l for l in s.out if l.startswith('好了 ')])[0].split()[1:3])
    def tell(s, l): s.p.stdin.write(l + '\n'); s.p.stdin.flush()
    def playing(s, n=1): return until(f'第 {n} 次接上 HomePod', lambda: len(s.pod.sessions) >= n and len(s.pod.sessions[n - 1].syncs) > 1 and s.pod.sessions[n - 1])
    def close(s):
        try: s.tell('quit'); s.p.wait(6)
        except Exception: s.p.kill()
        assert s.p.returncode == 0, f'主机退出码 {s.p.returncode}：{s.out[-3:]}'
        if os.path.exists(s.file): os.remove(s.file)

def aligned(h, x, at, offset, what, limit=0.5, like=0.97, ch=0):
    d, q = gap(x.audio(at - 1), recording(h.file), at, offset, ch=ch); assert abs(d) < limit and q > like, f'{what}：差 {d:.3f} 毫秒，相似 {q:.3f}'; return f'{what} 差 {d:+.3f} 毫秒'

def together(ppm):
    """两边对得齐；音箱的钟快或慢都跟得上；offset、静音、后环绕、音量马上生效"""
    h = Host(ppm); say = []; s = noise(1); c = Client(h.port, 48000, '客厅手机', s); x = h.playing(); assert x.volume() == -21, x.volumes; until('还没量准的时候不说差多少', lambda: any(l['phase'] == 'on' and l['err'] is None for _, l in c.lines))
    until('状态说在放', lambda: c.state.get('phase') == 'on'); assert c.state['source'] == '客厅手机' and c.state['speaker'] == '假音箱' and c.state['host']['name'] == '测试 Mac' and c.state['pod'] == '假 HomePod' and c.state['lang'] in ('zh', 'en'), c.state
    time.sleep(6); now = time.time(); time.sleep(1.2); t = now - 1; say += [aligned(h, x, t, .25, '左', ch=0), aligned(h, x, t, .25, '右', ch=1)]; assert abs(c.state['err']) < .5 and c.state['jumps'] == 0, c.state
    _, part = x.audio(t); part = part[:22050, 0].copy()
    c.command('offset 100'); until('改了 offset', lambda: c.state['offset'] == 100 and c.state['acks'] == 1); time.sleep(3.2); now = time.time(); time.sleep(1); say.append(aligned(h, x, now - .9, .1, 'offset 100'))
    c.command('podvol 50'); until('HomePod 收到音量', lambda: x.volume() == -15)
    c.command('mute 1'); until('HomePod 静音', lambda: x.volume() == -144); time.sleep(.5); a = time.time(); time.sleep(.4); rt, rx = recording(h.file); assert np.abs(rx[(rt > a) & (rt < a + .3)]).max() == 0, '音箱没静音'
    c.command('mute 0'); until('放开', lambda: x.volume() == -15)
    c.command('podvol 300'); until('超范围的不理', lambda: c.state.get('errorCode') == 'bad_value'); assert c.state['podVolume'] == 50
    c.command('rear 1'); until('后环绕', lambda: c.state['rear'] and 'error' not in c.state); time.sleep(.5); a = time.time(); time.sleep(1.2); _, px = x.audio(a); assert np.allclose(px[2000:20000, 0], px[2000:20000, 1]) and np.abs(px[2000:20000]).max() > .01, '后环绕应该两声道一样'
    assert max(abs(o) for o, r in x.clock if r < .005) < .005, '对时差太多'; c.close(); until('声源走了就收尾', lambda: x.torn); r = Client(h.port); until('关了', lambda: r.state.get('phase') == 'off'); r.close(); h.close(); 
    # 放出来的就是送进去的那段声音：左右没反；来源一阵一阵的，快慢最多微调千分之一
    q, fast = same(part, s, 0); other, _ = same(part, s, 1); assert q > .97 and other < .3 and abs(fast) <= .0012, f'内容不对：同一路 {q:.3f}，另一路 {other:.3f}，快慢 {fast * 100:+.2f}%'; return say + [f'内容像 {q:.3f}，快慢 {fast * 100:+.2f}%']

def latencies():
    """三档延迟都对得齐，换档会重新接"""
    h = Host(); c = Client(h.port, 44100, sound=noise(2, rate=44100)); say = []; h.playing()
    for i, l in enumerate((11025, 66150, 22050)):
        c.command(f'latency {l}'); x = h.playing(i + 2); assert x.latency() == {l}, x.latency(); time.sleep(3.5 + l / 44100); now = time.time(); time.sleep(1); say.append(aligned(h, x, now - .9, .25, f'延迟 {l}', 1))
    assert c.closed is None, '换档不该断开声源'; c.close(); h.close(); return say

def podlost():
    """HomePod 连接断掉：自己重连，重新对齐，声源不用动"""
    h = Host(); c = Client(h.port, 48000, sound=noise(3)); h.playing(); time.sleep(1); h.pod.kill(); until('状态说在重连', lambda: c.state.get('phase') == 'connecting' and c.state.get('trouble') == 'homepod_lost' and c.state['message']); x = h.playing(2)
    until('又放上了', lambda: c.state['phase'] == 'on'); time.sleep(4.5); now = time.time(); time.sleep(1); r = [aligned(h, x, now - .9, .25, '重连后')]; assert c.closed is None; c.close(); h.close(); return r

def poddead():
    """HomePod 一声不吭（断电）：十几秒内发现，再连"""
    h = Host(); c = Client(h.port, 48000, sound=noise(4)); h.playing(); time.sleep(.5); h.pod.play_dead(); t = time.time(); until('发现没反应', lambda: c.state.get('phase') == 'connecting', 25); d = time.time() - t; h.playing(2); c.close(); h.close(); return [f'{d:.0f} 秒发现']

def nopod():
    """一直连不上 HomePod：说人话，试够了就停（真的是五分钟，这里三秒），并告诉声源别再连。没响过就不能说断了"""
    h = Host('fast'); h.pod.refuse = True; c = Client(h.port, 48000, sound=noise(5)); until('放弃', lambda: c.state.get('bye'), 30); assert c.state['reason'] == 'failed' and c.state['message'], c.state; assert any(l.get('trouble') == 'homepod_lost' and l['played'] is False for _, l in c.lines), '没报短码'; r = Client(h.port); until('停的是谁的声音', lambda: r.state.get('ended')); assert r.state['phase'] == 'off' and r.state['trouble'] == 'homepod_lost', r.state; r.close(); h.close(); return [c.state['message']]

def takeover():
    """后来的顶掉先来的；先来的一边传一边也要收得到那句再见"""
    h = Host(); a = Client(h.port, 48000, '甲', noise(6), jitter=0); h.playing(); r = Client(h.port); until('遥控看得到', lambda: r.state.get('source') == '甲'); b = Client(h.port, 44100, '乙', noise(7, rate=44100)); until('甲收到再见', lambda: a.state.get('bye'))
    assert a.state['reason'] == 'replaced' and '乙' in a.state['message'], a.state; x = h.playing(2); until('在放乙', lambda: r.state['source'] == '乙' and r.state['phase'] == 'on'); r.command('on'); until('别人在放，开自己的声音要说不行', lambda: r.state.get('errorCode') == 'failed'); assert r.state['source'] == '乙'; time.sleep(4); now = time.time(); time.sleep(1); say = [aligned(h, x, now - .9, .25, '乙')]
    r.command('off'); until('乙收到再见', lambda: b.state.get('bye')); assert b.state['reason'] == 'turned_off'; until('停了', lambda: r.state['phase'] == 'off'); assert x.torn; r.close(); h.close(); return say

def own():
    """Mac 自己的声音"""
    h = Host(); r = Client(h.port); until('有状态', lambda: r.state); r.command('on'); x = h.playing(); until('在放', lambda: r.state['phase'] == 'on'); assert r.state['source'] == ''; time.sleep(2.5); t = time.time(); time.sleep(.8); _, px = x.audio(t - .5); f = np.abs(np.fft.rfft(px[:22050, 0] * np.hanning(22050))); assert abs(np.argmax(f) * 2 - 440) <= 2, '音高不对'
    r.command('off'); until('停', lambda: x.torn and r.state['phase'] == 'off'); r.command('play'); until('管不了播放器', lambda: r.state.get('errorCode') == 'failed'); assert r.state['acks'] == 3 and 'media' not in r.state; r.close(); h.close(); return []

def output():
    """换音箱、音箱被拔：马上换过去接着放"""
    h = Host(); c = Client(h.port, 48000, sound=noise(8)); h.playing(); until('两个音箱', lambda: len(c.state.get('outputs', [])) == 2); tv = [o for o in c.state['outputs'] if o['name'] == '电视'][0]; assert not tv['on']; c.command('output ' + tv['id']); until('换到电视', lambda: [o['name'] for o in c.state['outputs'] if o['on']] == ['电视']); assert '音箱 tv' in h.out
    until('又放上了', lambda: c.state['phase'] == 'on'); time.sleep(1); assert c.state['speaker'] == '电视' or until('名字也换了', lambda: c.state['speaker']); h.tell('swap'); until('换了一个', lambda: h.out.count('音箱 tv') == 2); x = h.pod.sessions[-1]; time.sleep(4); now = time.time(); time.sleep(1); r = [aligned(h, x, now - .9, .25, '音箱被拔又接上')]; assert len(h.pod.sessions) == 1 and c.state['phase'] == 'on', 'HomePod 那边不该断'; c.command('output 没有的'); until('没有这个', lambda: c.state.get('errorCode') == 'not_found'); assert c.closed is None; c.close(); h.close(); return r

def allow():
    """局域网设备第一次来：点允许才放行，以后直接进；不允许、收回、旧版本各有说法"""
    h = Host('ask'); a = Client(h.port); until('等着', lambda: a.state.get('phase') == 'waiting' and a.state.get('code')); q = until('问了', lambda: [l for l in h.out if l.startswith('问 ')])[0]; assert q.endswith(a.state['code']) and a.state['code'] in a.state['message'], q
    b = Client(h.port, 48000, sound=noise(9)); until('第二台排队', lambda: b.state.get('phase') == 'waiting'); assert 'code' not in b.state; b.close(); h.tell('yes'); until('放行', lambda: a.state.get('phase') == 'off' and 'bye' not in a.state); a.close()
    a2 = Client(h.port, id=a.id); until('下次直接进', lambda: a2.state.get('phase') == 'off' and not a2.state.get('bye')); assert all(l['phase'] != 'waiting' for _, l in a2.lines); h.tell('forget'); until('收回就断', lambda: a2.state.get('bye')); assert (a2.state['reason'], a2.state['errorCode']) == ('not_allowed', 'refused')
    a3 = Client(h.port, id=a.id); until('刚收回的，不马上又问', lambda: a3.state.get('bye')); assert a3.state['errorCode'] == 'refused'
    v1 = Client(h.port, hello='OSCSYNC 1 48000 旧手机\n'); until('旧版本', lambda: v1.state.get('bye')); assert v1.state['reason'] == 'too_old'
    d = Client(h.port); until('又问', lambda: d.state.get('code')); h.tell('no'); until('不允许', lambda: d.state.get('bye')); assert (d.state['reason'], d.state['errorCode']) == ('not_allowed', 'refused'); e = Client(h.port); until('一分钟内不再问', lambda: e.state.get('bye')); assert len([l for l in h.out if l.startswith('问 ')]) == 2, h.out; assert not h.pod.sessions; h.close(); return []

def leaves():
    """等着点允许的走了（手机锁了屏）：窗替它留一会儿，这期间点了算数，它回来直接进；一直不回来，窗自己收"""
    h = Host('ask', 'hasty'); gone = lambda: sum(l.startswith('不问了') for l in h.out); a = Client(h.port); until('问了', lambda: a.state.get('code')); a.close(); time.sleep(1.5); assert not gone(), '窗收早了'; h.tell('yes'); until('点了', gone); a = Client(h.port, id=a.id); until('回来直接进', lambda: a.state.get('phase') == 'off' and not a.state.get('bye')); assert all(l['phase'] != 'waiting' for _, l in a.lines); a.close()
    b = Client(h.port); until('又来一台', lambda: b.state.get('code')); b.close(); t = time.time(); until('窗收了', lambda: gone() == 2, 10); d = time.time() - t; h.close(); return [f'{d:.0f} 秒收掉（真的是 45 秒）']

def again():
    """再试一次：手机不用断，马上重接 HomePod，来源不变；关着就当是开"""
    h = Host(); c = Client(h.port, 48000, '客厅手机', noise(12)); r = Client(h.port); h.playing(); until('在放', lambda: r.state.get('phase') == 'on'); r.command('again'); x = h.playing(2); until('又放上', lambda: r.state['phase'] == 'on' and r.state['acks'] == 1); assert r.state['source'] == '客厅手机' and c.closed is None and h.pod.sessions[0].torn; time.sleep(4); now = time.time(); time.sleep(1); say = [aligned(h, x, now - .9, .25, '重接后')]
    c.close(); until('关了', lambda: r.state['phase'] == 'off'); r.command('again'); h.playing(3); until('放自己的', lambda: r.state['phase'] == 'on' and r.state['source'] == ''); r.close(); h.close(); return say

def settings():
    """正在接 HomePod 的那几秒里调的音量、静音，接上以后要算数"""
    h = Host(); h.pod.slow = 2; c = Client(h.port, 48000, sound=noise(10)); until('在接', lambda: c.state.get('phase') == 'connecting'); c.command('podvol 10'); c.command('mute 1'); x = h.playing(); until('按静音接上', lambda: x.volume() == -144); c.command('mute 0'); until('放开是新的音量', lambda: x.volume() == -27); c.close(); h.close(); return []

def halfway():
    """连到一半按停：马上停，HomePod 不会过一会儿又被抢一下"""
    h = Host(); h.pod.slow = 3; r = Client(h.port); until('有状态', lambda: r.state); r.command('on'); until('在接', lambda: r.state['phase'] == 'connecting' and h.pod.sessions); t = time.time(); r.command('off'); until('停了', lambda: r.state['phase'] == 'off'); d = time.time() - t; assert d < 1.5, d; time.sleep(3.5); assert not any(s.volumes for s in h.pod.sessions) and len(h.pod.sessions) == 1; r.close(); h.close(); return [f'{d:.1f} 秒停下']

def align():
    """自动对齐：假麦克风里 HomePod 真的晚 312 毫秒，默认按 250 算；有回声、有底噪也要量得准"""
    h = Host(); c = Client(h.port, 48000, sound=noise(11)); r = Client(h.port); until('有状态', lambda: r.state); r.command('calibrate'); until('没在放稳就说不行', lambda: r.state.get('acks') == 1); h.playing(); until('在放', lambda: c.state['phase'] == 'on'); time.sleep(1.5)
    r.command('calibrate'); until('正在听', lambda: r.state.get('calibration') == 'running'); until('对好了', lambda: r.state.get('calibration') in ('done', 'failed'), 25); assert r.state['calibration'] == 'done', r.state; v = r.state['offset']; assert abs(v - 312) < 1, v; time.sleep(2.5); a = time.time(); time.sleep(1); d = gap(h.pod.sessions[-1].audio(a - 1), recording(h.file), a, v / 1000)[0]; assert abs(d) < .5, f'对完又接着放，两边差 {d:.2f}'; c.close(); r.close(); h.close(); return [f'量出 {v:.1f}（真的是 312）']

def stop_align():
    """用模拟输入对齐到一半停下，上一轮结束后不能覆盖下一轮。"""
    h = Host()
    r = Client(h.port)
    try:
        until('遥控已连', lambda: r.state)
        r.command('on')
        h.playing()
        until('正在放', lambda: r.state['phase'] == 'on')
        r.command('calibrate')
        until('正在模拟采集', lambda: '模拟采集' in h.out)
        r.command('off')
        until('停了', lambda: r.state['phase'] == 'off' and 'calibration' not in r.state)
        r.command('offset 210')
        r.command('on')
        h.playing(2)
        until('下一轮开好', lambda: r.state['phase'] == 'on' and r.state['offset'] == 210)
        time.sleep(4)
        assert 'calibration' not in r.state and r.state['offset'] == 210
    finally:
        r.close()
        h.close()

def muted_drop():
    """播放本机模拟声音时静音，断线期间先静掉模拟设备，接好后再放开。"""
    h = Host()
    r = Client(h.port)
    try:
        until('遥控已连', lambda: r.state)
        r.command('on')
        h.playing()
        until('正在放', lambda: r.state['phase'] == 'on')
        r.command('mute 1')
        until('两边静音', lambda: r.state['mute'] and h.pod.sessions[0].volume() == -144)
        h.pod.kill()
        until('先静设备', lambda: '设备静音' in h.out)
        x = h.playing(2)
        until('再放开设备', lambda: '设备放开' in h.out and r.state['phase'] == 'on')
        assert h.out.index('设备静音') < h.out.index('设备放开')
        assert r.state['mute'] and x.volume() == -144
    finally:
        r.close()
        h.close()

def targets():
    """逐个勾选。验证实际模拟输出，不能只看回执或音量。"""
    h = Host()
    r = Client(h.port)
    c = None

    def command(text, error=None):
        n = r.state['acks'] + 1
        r.command(text)
        until('回执 ' + text, lambda: r.state.get('acks') == n)
        assert r.state.get('errorCode') == error, text

    def choose(speaker, pod):
        command(f'targets {int(speaker)} {int(pod)}')
        assert r.state['targets'] == dict(speaker=speaker, pod=pod)
        if not (speaker and pod):
            assert r.state['err'] is None

    try:
        until('关着也报选择', lambda: r.state.get('targets') == dict(speaker=True, pod=True))
        command('targets 0 2', 'bad_value')
        choose(False, True)
        assert r.state['phase'] == 'off'
        c = Client(h.port, 48000, 'Probe', noise(19), jitter=0)
        x = h.playing()
        until('假音箱不参与', lambda: r.state['phase'] == 'on')
        assert np.max(np.abs(x.audio()[1])) > .01
        assert os.path.getsize(h.file) == 0
        assert not any(line.startswith('音箱 ') for line in h.out)
        command('calibrate', 'not_allowed')
        choose(False, True)
        assert len(h.pod.sessions) == 1
        choose(False, False)
        until('全关仍保持会话', lambda: r.state['phase'] == 'on')
        time.sleep(.25)
        old = len(x.packets)
        time.sleep(.25)
        assert len(x.packets) == old and os.path.getsize(h.file) == 0
        choose(True, False)
        until('电脑单放', lambda: r.state['phase'] == 'on' and os.path.getsize(h.file) > 0)
        time.sleep(1.2)
        assert np.max(np.abs(recording(h.file)[1])) > .01
        assert len(h.pod.sessions) == 1 and len(x.packets) == old
        choose(False, True)
        size = os.path.getsize(h.file)
        y = h.playing(2)
        assert np.max(np.abs(y.audio()[1])) > .01
        assert os.path.getsize(h.file) == size, '回执之后，未选电脑音箱仍有写入'
        assert r.state['source'] == 'Probe' and c.closed is None
        assert r.state['speakerVolume'] == 20 and r.state['podVolume'] == 30
        choose(True, True)
        h.playing(3)
        until('两路都开', lambda: r.state['phase'] == 'on' and os.path.getsize(h.file) > size)
        command('calibrate')
        command('targets 0 0', 'not_allowed')
        assert r.state['targets'] == dict(speaker=True, pod=True)
        command('off')
    finally:
        if c:
            c.close()
        r.close()
        h.close()

def link():
    """遥控改联动状态，另一边也要看到。主机只记选择，不再调第二遍。"""
    h = Host()
    a, b = Client(h.port), Client(h.port)
    try:
        until('初始联动', lambda: a.state.get('linked') and b.state.get('linked'))
        a.command('link 0')
        until('对方也解开', lambda: not b.state['linked'])
        b.command('link 1')
        until('一起调', lambda: a.state['linked'] and a.state['acks'] == 1)
        a.command('speaker 35')
        a.command('podvol 14')
        until('音量跟手', lambda: b.state['speakerVolume'] == 35 and b.state['podVolume'] == 14)
        assert b.state['linked']
    finally:
        a.close()
        b.close()
        h.close()

def web():
    """网页遥控：能查能调；别的网站借不了浏览器，也冒充不了这台 Mac；经转发来的一样要点允许"""
    def ask(path, body=None, port=None, raw=None, **head):
        c = socket.create_connection(('127.0.0.1', port or h.web), 3); c.settimeout(5); hd = {'Host': f'127.0.0.1:{port or h.web}', 'X-OscSync-Id': 'b' * 20, 'X-OscSync-Name': '%E6%B5%8F%E8%A7%88%E5%99%A8'}; hd.update({k.replace('_', '-'): v for k, v in head.items()}); b = (body or '').encode()
        c.sendall(raw or (f"{'GET' if body is None else 'POST'} {path} HTTP/1.1\r\n" + ''.join(f'{k}: {v}\r\n' for k, v in hd.items() if v is not None) + (f'Content-Length: {len(b)}\r\n' if body is not None else '') + '\r\n').encode() + b); d = b''
        try:
            while True:
                x = c.recv(65536)
                if not x: break
                d += x
        except OSError: pass
        if not d: return 0, '', b''
        a, _, z = d.partition(b'\r\n\r\n'); return int(a.split()[1]), a.decode(), z
    h = Host(); code, _, b = ask('/api/state'); j = json.loads(b); assert code == 200 and j['phase'] == 'off' and j['outputs'] and j['host']['name'] == '测试 Mac', j; code, _, b = ask('/api/do', 'podvol 44'); assert code == 200 and json.loads(b)['podVolume'] == 44; code, _, b = ask('/api/do', 'podvol 444'); assert json.loads(b)['errorCode'] == 'bad_value'
    assert ask('/api/state', X_OscSync_Id=None)[0] == 400; assert ask('/api/state', Host='evil.example')[0] == 421; assert ask('/api/state', Host='127.0.0.2')[0] == 421; assert ask('/api/state', Host=f'localhost:{h.web}')[0] == 200; assert ask('/etc/passwd')[0] == 404; assert ask('/api/do')[0] == 405
    assert ask('/api/state', X_Forwarded_For='127.0.0.1')[0] == 202, '经转发来的要点允许'; assert ask('/api/do', 'x' * 2000)[0] == 0; assert ask('', raw=b'\xff\xfe\r\n\r\n')[0] == 0; assert ask('', raw=b'GET / HTTP/1.1\r\n' + b'A: ' + b'x' * 9000 + b'\r\n\r\n')[0] == 0
    code, a, b = ask('/'); say = '有页面' if code == 200 else '这一版没带页面'
    if code == 200: assert "script-src 'sha256-" in a and b'{design' not in b and len(b) > 40000, a
    h.close(); h = Host('ask'); code, _, b = ask('/api/state'); assert code == 202 and json.loads(b)['code'], b; h.tell('yes'); until('点了允许就进', lambda: ask('/api/state')[0] == 200); h.tell('forget'); time.sleep(.3); code, _, b = ask('/api/state'); assert code == 403 and json.loads(b)['errorCode'] == 'refused', b
    h.tell('key'); k = until('有钥匙', lambda: [l for l in h.out if l.startswith('钥匙 ')])[0].split()[1]; assert ask('/api/state', X_OscSync_Id='c' * 20, X_OscSync_Key=k)[0] == 200, '扫码的直接进'; assert ask('/api/state', X_OscSync_Id='c' * 20)[0] == 200, '以后也不用再扫'; assert ask('/api/state', X_OscSync_Id='d' * 20, X_OscSync_Key=k)[0] == 202, '一把钥匙只能用一次'
    until('轮到它', lambda: 'code' in json.loads(ask('/api/state', X_OscSync_Id='d' * 20)[2])); h.tell('no'); time.sleep(.3); code, _, b = ask('/api/state', X_OscSync_Id='d' * 20); assert code == 403 and json.loads(b)['errorCode'] == 'refused', b; h.close(); return [say]

def rubbish():
    """乱来的连接：该断的断，主机照样好好的"""
    h = Host()
    for m in ('GET / HTTP/1.1\r\n\r\n', 'OSCSYNC 2 7 ' + 'a' * 32 + ' x\n', 'OSCSYNC 2 48000 短 x\n', 'x' * 500, 'OSCSYNC 2 -1 ' + 'a' * 32 + ' x\n', '\n'): c = Client(h.port, hello=m); until('断开 ' + m[:12].strip(), lambda: c.closed, 3); assert not c.lines
    c = Client(h.port, 48000); c.c.sendall(b'\1\xff\xff\xff\x7f' + b'x' * 100); until('包太大就断', lambda: c.closed, 3); c = Client(h.port); c.packet(2, b'\xff\xfe' * 300); c.packet(2, b''); c.packet(9, b'???'); c.packet(1, b'1234'); c.command('latency 1e300'); c.command('offset nan'); until('都回了', lambda: c.state.get('acks') == 4, 3); assert c.state['latency'] == 22050 and c.state['offset'] == 250
    slow = Client(h.port, hello='OSC'); until('不打招呼的断掉', lambda: slow.closed, 8); z = Client(h.port, 48000, '哑巴'); until('十秒不传声音的断掉', lambda: z.closed, 14); many = [Client(h.port) for _ in range(20)]; time.sleep(.8); n = sum(m.closed is None for m in many); assert 14 <= n <= 16, n
    for m in many: m.close()
    time.sleep(.5); r = Client(h.port); until('还活着', lambda: r.state.get('phase') == 'off'); h.close(); return []

ALL = {'快钟': lambda: together(200), '慢钟': lambda: together(-200), '三档延迟': latencies, 'HomePod 断线': podlost, 'HomePod 断电': poddead, '没有 HomePod': nopod, '再试一次': again, '顶替': takeover, '自己的声音': own, '换音箱': output, '点允许': allow, '等的人走了': leaves, '接的时候改设置': settings, '连到一半停': halfway, '自动对齐': align, '网页遥控': web, '乱来的': rubbish}
ALL.update({'对齐到一半停': stop_align, '静音掉线': muted_drop, '音量联动': link, '可选输出': targets})

def run(n, f):
    t = time.time()
    try: r = f(); done[n] = True; print(f'对 {n}（{time.time() - t:.0f} 秒）' + '；'.join(r or []), flush=True)
    except BaseException as e: done[n] = False; print(f'错 {n}：{e if isinstance(e, AssertionError) else traceback.format_exc()}', flush=True)
done = {}; ts = [threading.Thread(target=run, args=(n, f)) for n, f in ALL.items() if len(sys.argv) < 3 or n in sys.argv[2:]]
for t in ts: t.start()
for t in ts: t.join()
os._exit(0 if done and all(done.values()) else 1)
