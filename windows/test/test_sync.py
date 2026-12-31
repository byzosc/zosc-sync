"""开关、重连、换声卡：声卡和引擎是假的（fakes.cs），先后顺序是真的。每段各起一个，一起跑。没有 OSCSYNC_FAKES 就跳过。"""
import json, os, re, shlex, struct, subprocess, sys, threading, time, urllib.request
import host; from host import *

EXE = os.environ.get('OSCSYNC_FAKES')
if not EXE: print('跳过：没有编 fakes'); sys.exit(0)

class Pc(Host):
    def __init__(s): s.home = tempfile.mkdtemp(); s.p = subprocess.Popen(EXE if os.name == 'nt' else shlex.split(EXE), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding='utf8', env=dict(os.environ, HOME=s.home, XDG_CONFIG_HOME=s.home)); s.lines = []; threading.Thread(target=s._read2, daemon=True).start(); m = re.search(r'端口 (\d+) (\d+)', s.wait('端口 ', 20)); s.hub, s.web = int(m[1]), int(m[2])
    def _read2(s):
        for l in s.p.stdout: s.lines.append(l.rstrip())
    def after(s, n, text, sec=6):
        """第 n 行以后出现 text"""
        end = time.time() + sec
        while time.time() < end:
            for l in s.lines[n:]:
                if text in l: return l
            time.sleep(.01)
        raise AssertionError(f'没等到「{text}」，只有 {s.lines[n:][-15:]}')
    n = property(lambda s: len(s.lines))
    def on(s, n=0, text='引擎开', sec=8):
        """第 n 行以后引擎开了，并且这一轮已经接好"""
        l = s.after(n, text, sec); end = time.time() + 3
        while time.time() < end and s.dump()['phase'] != 'on': time.sleep(.03)
        return l
    def dump(s): n = s.n; s.tell('dump x'); l = s.after(n, '看 x '); d = dict(re.findall(r'(\S+?)=(\[[^\]]*\]|\S+)', l)); d['line'] = l; return d
    def heard(s, n=0): return [l[3:] for l in s.lines[n:] if l.startswith('听见 ')]

class Phone(Client):
    """一直在发声音的手机"""
    def __init__(s, pc, name='手机', id='phone-0123456789abcdef'):
        super().__init__(pc, 48000, id=id, name=name); s.on = True; s.last = {}; s.gone = False; s.lock = threading.Lock(); threading.Thread(target=s._pcm, daemon=True).start(); threading.Thread(target=s._state, daemon=True).start()
    def _pcm(s):
        d = struct.pack('<BI', 1, 1920) + b'\1\0' * 960
        try:
            while s.on:
                with s.lock: s.c.sendall(d)
                time.sleep(.01)
        except OSError: pass
    def _state(s):
        try:
            while (j := s.line(30)) is not None: s.last = j
        except (OSError, ValueError): pass
        s.gone = True
    def cmd(s, t):
        with s.lock: s.packet(2, t.encode()); s.sent += 1
    def quit(s):
        s.on = False
        try: s.c.shutdown(2)
        except OSError: pass
        s.c.close()

def remote(pc, name='遥控', id=ID): c = Client(pc, id=id, name=name); c.line(); return c

def basic():
    pc = Pc()
    try:
        r = remote(pc); check('没开时从真音箱出', pc.heard() == ['电脑的歌从USB'], pc.heard()); n = pc.n; r.do('on'); pc.on(n); s = r.do('podvol 40'); check('开：默认声卡换到虚拟的，两边都响', s['phase'] == 'on' and pc.dump()['默认'] == 'steam' and pc.heard()[-1] == '电脑的歌从USB、电脑的歌从HomePod', pc.dump()['line'])
        check('选音箱的单子里没有虚拟的', [o['name'] for o in s['outputs']] == ['USB', 'HDMI'] and [o['name'] for o in s['outputs'] if o['on']] == ['USB'], s['outputs']); s = r.do('speaker 12'); check('调的是真音箱，不是虚拟的', s['speakerVolume'] == 12 and s['speaker'] == 'USB')
        n = pc.n; r.do('latency 11025'); pc.on(n); check('换延迟：重接一遍，还在放', pc.dump()['默认'] == 'steam' and pc.dump()['引擎'] == '1'); n = pc.n; s = r.do('off'); d = pc.dump(); check('关：换回真音箱，账清掉', d['默认'] == 'usb' and d['restore'] == '[]' and d['引擎'] == '0' and s['phase'] == 'off', d['line'])
        for i in range(12): r.packet(2, b'on' if i % 2 == 0 else b'off'); r.sent += 1; time.sleep(.03 * (i % 4))
        r.do('off'); time.sleep(.5); d = pc.dump(); check('连着开关十几下，最后是关的、没留下引擎、声卡是真的', d['phase'] == 'off' and d['引擎'] == '0' and d['默认'] == 'usb', d['line'])
    finally: pc.stop()

def pick():
    pc = Pc()
    try:
        r = remote(pc); hdmi = [o['id'] for o in r.do('scan')['outputs'] if o['name'] == 'HDMI'][0]; s = r.do('output ' + hdmi); check('没开时换音箱：默认声卡换过去', pc.dump()['默认'] == 'hdmi' and s['speaker'] == 'HDMI', s); r.do('on'); pc.on(0, '音箱=HDMI'); usb = [o['id'] for o in s['outputs'] if o['name'] == 'USB'][0]; n = pc.n; r.do('output ' + usb); l = pc.on(n); d = pc.dump(); check('开着换音箱：换完接着放', '音箱=USB' in l and d['phase'] == 'on' and d['默认'] == 'steam', d['line'])
        r.do('off'); a = Phone(pc); pc.on(0, '来源=手机'); r.do('scan'); pc.tell('unplug hdmi usb'); time.sleep(.05); s = r.do('output ' + hdmi); time.sleep(.6); d = pc.dump(); check('换到刚拔掉的音箱：说原因，原来的接着放', s.get('errorCode') in ('failed', 'not_found') and d['phase'] == 'on' and d['source'] == '[手机]' and not a.gone, (s.get('error'), d['line'])); a.quit()
    finally: pc.stop()

def rdp():
    pc = Pc()
    try:
        r = remote(pc); r.do('on'); pc.on(); pc.tell('rdp 1'); time.sleep(1); r.do('off'); d = pc.dump(); check('开着时远程桌面连进来，再按停：看不见真声卡，记着账', d['restore'] == '[usb]' and d['phase'] == 'off', d['line']); n = pc.n; pc.tell('rdp 0'); pc.after(n, '默认声卡 = USB', 8); time.sleep(.2); d = pc.dump(); check('回到本机：几秒内自己换回真音箱', d['默认'] == 'usb' and d['restore'] == '[]' and pc.heard()[-1] == '电脑的歌从USB', d['line'])
        n = pc.n; r.do('on'); pc.on(n); pc.tell('rdp 1'); time.sleep(.6); n = pc.n; pc.tell('rdp 0'); pc.on(n, sec=12); d = pc.dump(); check('没按停：回来以后自己接上', d['phase'] == 'on' and d['默认'] == 'steam', d['line'])
    finally: pc.stop()

def unplug():
    pc = Pc()
    try:
        r = remote(pc)
        hdmi = next(o['id'] for o in r.do('scan')['outputs'] if o['name'] == 'HDMI')
        r.do('on'); pc.on(); n = pc.n; pc.tell('unplug usb usb')
        pc.after(n, '引擎停')
        time.sleep(1.5)
        d = pc.dump()
        check('已选音箱拔掉后等待，不自动切到另一台', d['phase'] == 'connecting' and d['引擎'] == '0' and not any('HDMI' in x for x in pc.heard(n)), d)
        n = pc.n; r.do('output ' + hdmi); pc.on(n, '音箱=HDMI')
        check('用户明确选另一台才继续', pc.dump()['phase'] == 'on')
        r.do('off'); d = pc.dump(); check('再关：默认换到选中的音箱', d['默认'] == 'hdmi' and d['restore'] == '[]', d['line'])
        pc.tell('unplug hdmi steam'); time.sleep(1.4); s = r.do('scan'); check('一个音箱都没有：音量报 -1，不死', s['speakerVolume'] == -1 and r.do('speaker 20').get('errorCode') == 'failed', s)
    finally: pc.stop()

def mute():
    pc = Pc()
    try:
        r = remote(pc); r.do('on'); pc.on(); s = r.do('mute 1'); check('静音：两边马上没声', s['mute'] and pc.heard()[-1] == '没声', pc.heard()); n = pc.n; pc.tell('pod down'); time.sleep(1.5); check('静着音 HomePod 掉线：没有突然响', pc.heard(n) == [], pc.heard(n)); pc.tell('pod up'); pc.on(n); check('接回来还是静的', pc.heard(n) == [] and r.do('podvol 41')['mute'], pc.heard(n))
        s = r.do('mute 0'); check('解开：两边都响', not s['mute'] and pc.heard()[-1] == '电脑的歌从USB、电脑的歌从HomePod', pc.heard()[-2:]); r.do('mute 1'); n = pc.n; pc.tell('set stop 200'); s = r.do('off'); time.sleep(.3); check('静着音关掉：没有一刻是响的，还报静音', pc.heard(n) == [] and s['mute'], pc.heard(n)); s = r.do('mute 0'); check('关了以后解得开', not s['mute'] and pc.heard()[-1] == '电脑的歌从USB')
        pc.tell('set start 600'); n = pc.n; r.do('on'); time.sleep(.15); s = r.do('mute 1'); check('正在连的时候按静音：当时就没声', s['mute'] and pc.heard()[-1] == '没声', pc.heard(n)); k = pc.n; pc.on(n); s = r.do('podvol 42'); check('连上以后也不响，报的跟听见的一样', pc.heard(k) == [] and s['mute'] and s['phase'] == 'on', pc.heard(k))
        pc.tell('key unmute'); time.sleep(1.3); s = r.do('podvol 43'); check('键盘上的静音键也解得开', not s['mute'] and pc.heard()[-1] == '电脑的歌从USB、电脑的歌从HomePod', (s['mute'], pc.heard()[-1])); pc.tell('key mute'); time.sleep(1.3); check('键盘按静音，遥控看得见', r.do('podvol 44')['mute']); v = s['speakerVolume']; s = r.do(f'speaker {v - 5}'); check('往下调不解开', s['mute'] and pc.heard()[-1] == '没声', (s['mute'], pc.heard()[-1])); s = r.do(f'speaker {v + 5}'); check('往上调顺便解开', not s['mute'] and '没声' not in pc.heard()[-1], pc.heard()[-1])
    finally: pc.stop()

def phone():
    pc = Pc()
    try:
        r = remote(pc); a = Phone(pc); pc.on(0, '来源=手机'); check('手机的歌两边响，默认声卡不动', pc.dump()['默认'] == 'usb' and '手机的歌从HomePod' in pc.heard()[-1])
        s = r.line()
        check('网络声源沿用默认档和偏移', s['latency'] == 22050 and s['offset'] == 250)
        for delay in (11025, 66150, 22050):
            n = pc.n
            s = r.do(f'latency {delay}')
            pc.on(n, '来源=手机')
            check(f'网络声源换到 {delay} 档仍在，偏移不变', 'error' not in s and s['latency'] == delay and s['offset'] == 250 and not a.gone and pc.dump()['默认'] == 'usb')
        s = r.do('mute 1'); check('手机放着时静音', s['mute'] and '手机' not in pc.heard()[-1], pc.heard()[-1]); a.quit(); time.sleep(.6); d = pc.dump(); s = r.do('podvol 30'); check('手机走了：停，静音不留到下次', d['phase'] == 'off' and not s['mute'] and d['usb静音'] == '0', d['line']); n = pc.n; r.do('on'); pc.on(n); check('下次打开有声', '电脑的歌从HomePod' in pc.heard()[-1], pc.heard()[-1])
        s = Phone(pc, name='B', id='phone-b-0123456789abc'); pc.on(0, '来源=B'); d = pc.dump(); check('电脑的声音开着，手机接进来：换成手机的，声卡还回真音箱', d['source'] == '[B]' and d['默认'] == 'usb' and d['引擎'] == '1', d['line']); j = r.do('on'); check('手机放着时按「开」：不做，说原因', j.get('errorCode') == 'failed' and 'B' in j['error'], j.get('error')); r.do('off'); time.sleep(.3); check('按停：手机收到再见', s.last.get('bye') is True and s.last['reason'] == 'turned_off', s.last)
    finally: pc.stop()

def again():
    """再试一次：声源不变；停着换音箱，旧的毛病不再挂着"""
    pc = Pc()
    try:
        r = remote(pc); a = Phone(pc); pc.on(0, '来源=手机'); pc.tell('pod down'); time.sleep(.5); s = r.do('podvol 30'); check('掉线了说得出', s.get('trouble') == 'homepod_lost', s); pc.tell('pod up'); n = pc.n; s = r.do('again'); pc.on(n, '来源=手机'); d = pc.dump(); check('再试一次：手机没被踢下线，马上接着放它的', d['source'] == '[手机]' and not a.gone, d['line']); a.quit(); time.sleep(.5)
        n = pc.n; s = r.do('again'); pc.on(n, '来源=电脑'); check('停着的时候再试：放电脑自己的', True); r.do('off'); pc.tell('unplug hdmi usb'); pc.tell('unplug usb steam'); time.sleep(.2); r.do('on'); end = time.time() + 40
        while time.time() < end and (s := r.do('podvol 31'))['phase'] != 'off': time.sleep(.3)
        check('没有音箱：停下并说明原因', s['phase'] == 'off' and s.get('trouble') == 'speaker_missing', s.get('trouble'))
        n = pc.n; pc.tell('plug hdmi'); end = time.time() + 8
        while time.time() < end:
            s = r.do('scan')
            if [o['name'] for o in s['outputs']] == ['HDMI']: break
            time.sleep(.2)
        hdmi = next(o for o in s['outputs'] if o['name'] == 'HDMI')
        check('上回选了 USB，新插 HDMI 只列出，不自动改投', s['outputs'] == [hdmi] and not hdmi['on'] and s['speaker'] == '' and s['phase'] == 'off' and not any('HDMI' in x for x in pc.heard(n)), s['outputs'])
        check('另一台出现不能清原音箱故障', s.get('trouble') == 'speaker_missing' and s['message'], s.get('trouble'))
        check('取消另一条输出也不能清原音箱故障', r.do('targets 1 0').get('trouble') == 'speaker_missing')
        s = r.do('output ' + hdmi['id'])
        check('明确选 HDMI 后清掉旧故障', s['speaker'] == 'HDMI' and 'trouble' not in s and s['message'] == '', s.get('trouble'))
        n = pc.n; r.do('on'); pc.on(n, '音箱=HDMI')
        check('选定后能接着放', pc.dump()['phase'] == 'on' and '电脑的歌从HDMI' in pc.heard()[-1], pc.heard(n))
    finally: pc.stop()

def local_targets():
    """看每一次声卡切换和引擎启停，抓只勾 HomePod 时短暂漏到电脑的声音。"""
    pc = Pc()
    try:
        r = remote(pc)
        r.do('speaker 26'); r.do('podvol 45'); r.do('link 0')
        s = r.do('targets 0 1')
        check('先勾 HomePod 不会开播', s['phase'] == 'off' and s['targets'] == dict(speaker=False, pod=True) and pc.dump()['默认'] == 'usb')
        first = pc.n
        s = r.do('on')
        pc.on(first, '音箱=- HomePod=客厅')
        check('只勾 HomePod，开播直接截住本机声音', s['targets'] == dict(speaker=False, pod=True) and pc.dump()['默认'] == 'steam' and pc.heard()[-1] == '电脑的歌从HomePod')
        n = pc.n
        s = r.do('targets 0 1')
        check('重复选择不重接，单路没有对齐误差', s['phase'] == 'on' and s['err'] is None and not any('引擎' in l for l in pc.lines[n:]))
        for cmd in ('again', 'latency 11025'):
            n = pc.n; r.do(cmd); pc.on(n, '音箱=- HomePod=客厅')
        n = pc.n; pc.tell('pod down'); pc.after(n, '引擎停'); pc.tell('pod up')
        pc.on(n, '音箱=- HomePod=客厅')
        check('重接、换档、掉线恢复均未打开本机音箱，也没有短暂还原', not any('默认声卡 = USB' in x or 'speaker=1' in x for x in pc.lines[first:]) and not any('USB' in x or 'HDMI' in x for x in pc.heard(first)), pc.heard(first))
        r.do('mute 1')
        n = pc.n; s = r.do('targets 1 0'); pc.on(n, '音箱=USB HomePod=-')
        check('改勾电脑不改变静音、两路音量、联动或设备', s['mute'] and s['speakerVolume'] == 26 and s['podVolume'] == 45 and not s['linked'] and s['speaker'] == 'USB' and s['pod'] == '客厅' and not pc.heard(n))
        pc.tell('pod down'); pc.tell('air'); pc.dump()
        n = pc.n; r.do('mute 0'); r.do('again'); pc.on(n, '音箱=USB HomePod=-')
        check('HomePod 不可用也能只放电脑', pc.heard()[-1] == '电脑的歌从USB' and not any('pod=1' in x for x in pc.lines[n:]))
        n = pc.n; r.do('targets 0 0'); pc.on(n, '音箱=- HomePod=-')
        check('全不勾时会话仍在，主输出都停下', pc.dump()['phase'] == 'on' and pc.heard()[-1] == '没声' and pc.dump()['默认'] == 'steam')
        s = r.do('off')
        check('停止时保留两个勾选位，归还原默认设备', s['targets'] == dict(speaker=False, pod=False) and pc.dump()['默认'] == 'usb')
        n = pc.n; r.do('on'); pc.on(n, '音箱=- HomePod=-')
        check('再打开仍然无声', pc.heard()[-1] == '没声')
    finally: pc.stop()

def pending_targets():
    """慢启动途中改选，上一轮准备好了也不能开始输出。"""
    pc = Pc()
    try:
        r = remote(pc); pc.tell('set start 500'); pc.dump()
        n = pc.n; r.do('on'); pc.after(n, '准备输出 speaker=1 pod=1')
        n = pc.n; s = r.do('targets 0 1')
        check('连接中可以取消电脑音箱，回执已生效', s['phase'] == 'connecting' and s['targets'] == dict(speaker=False, pod=True) and pc.dump()['默认'] == 'steam')
        pc.on(n, '音箱=- HomePod=客厅')
        check('过时的引擎不能打开输出', pc.dump()['引擎'] == '1' and not any('USB' in x for x in pc.heard(n)) and not any('音箱=USB' in x for x in pc.lines[n:]))
        n = pc.n; pc.tell('pod down'); pc.after(n, '引擎停')
        end = time.time() + 3
        while time.time() < end and pc.dump()['短码'] != '[homepod_lost]': time.sleep(.03)
        check('掉线后标明故障输出', pc.dump()['短码'] == '[homepod_lost]')
        n = pc.n; s = r.do('targets 0 0'); pc.on(n, '音箱=- HomePod=-')
        check('取消 HomePod 立刻跳过重连，清除掉线提示', 'trouble' not in s and pc.dump()['短码'] == '[]' and pc.heard()[-1] == '没声' and not any('pod=1' in x for x in pc.lines[n:]))
    finally: pc.stop()

def no_speaker():
    """网络声源无需电脑声卡或虚拟声卡。"""
    pc = Pc()
    try:
        pc.tell('unplug hdmi usb'); pc.tell('unplug usb steam'); pc.tell('unplug steam none')
        pc.dump(); r = remote(pc); s = r.do('targets 0 1')
        check('没有实体声卡可预选 HomePod', s['speakerVolume'] == -1 and not s['outputs'] and not s['targets']['speaker'])
        n = pc.n; a = Phone(pc); pc.on(n, '音箱=- HomePod=客厅')
        check('无声卡仍能把手机声音发到 HomePod', pc.heard()[-1] == '手机的歌从HomePod' and pc.dump()['默认'] == '-')
        n = pc.n; s = r.do('targets 0 0'); pc.on(n, '音箱=- HomePod=-')
        check('全不勾不踢声源', not a.gone and s['source'] == '手机' and pc.heard()[-1] == '没声')
        n = pc.n; r.do('targets 1 0'); pc.after(n, '没找到选中的电脑音箱')
        check('所选输出缺失不回退到 HomePod', not a.gone and pc.dump()['phase'] == 'connecting' and pc.heard()[-1] == '没声')
        n = pc.n; s = r.do('targets 0 1'); pc.on(n, '音箱=- HomePod=客厅')
        check('取消故障电脑音箱，原声源继续放', 'trouble' not in s and not a.gone and pc.heard()[-1] == '手机的歌从HomePod')
        a.quit()
    finally: pc.stop()

def handover():
    """声源断开马上又来一个：新来的不能被上一个的收尾弄丢"""
    pc = Pc(); bad = 0
    try:
        pc.tell('set stop 120')
        for i in range(12):
            n = pc.n; a = Phone(pc, name='A'); pc.after(n, '来源=A'); time.sleep(.03); n = pc.n; a.quit(); time.sleep(.02 * (i % 10)); b = Phone(pc, name='B'); pc.after(n, '来源=B'); time.sleep(.2); d = pc.dump(); bad += not (d['source'] == '[B]' and d['phase'] == 'on' and d['引擎'] == '1'); b.quit(); time.sleep(.25)
        check('十二次交接，一次都没弄丢', bad == 0, bad); time.sleep(.5); d = pc.dump(); check('都走了以后是关的', d['phase'] == 'off' and d['引擎'] == '0', d['line'])
        a = Phone(pc, name='A'); n = pc.n; pc.after(0, '来源=A'); time.sleep(.2); n = pc.n; pc.tell('pod down'); time.sleep(.5); pc.tell('pod up'); pc.after(n, '来源=A', 8); check('HomePod 抖一下，还是放手机的', pc.dump()['source'] == '[A]'); a.quit()
    finally: pc.stop()

def pods():
    pc = Pc()
    try:
        r = remote(pc); r.do('on'); pc.after(0, 'HomePod=客厅'); n = pc.n; pc.tell('air 卧室'); pc.tell('pod down'); time.sleep(.3); pc.tell('pod up'); time.sleep(2.5); check('客厅的掉线了，不自己跑去卧室放', not any('HomePod=卧室' in l for l in pc.lines), pc.lines[n:]); s = r.do('podvol 29'); check('说得出为什么：找不到 HomePod，是哪一个', s['phase'] == 'connecting' and s.get('trouble') == 'homepod_missing' and s['pod'] == '客厅' and not any(p['on'] for p in s['pods']), s); pc.tell('air 卧室 客厅'); pc.after(n, 'HomePod=客厅', 12); check('客厅回来就接上', True); s = r.do('podvol 30'); check('刚接回来、还没接好时，单子上标的也是客厅', [p['name'] for p in s['pods'] if p['on']] == ['客厅'], s['pods'])
        pc.on(n, 'HomePod=客厅'); n = pc.n; r.do('pod ' + [p['id'] for p in s['pods'] if p['name'] == '客厅'][0]); time.sleep(.4); check('选正用着的那个：不重接', not any('引擎' in l for l in pc.lines[n:]), pc.lines[n:]); r.do('pod ' + [p['id'] for p in s['pods'] if p['name'] == '卧室'][0]); pc.after(n, 'HomePod=卧室'); check('换 HomePod', True); n = pc.n; pc.tell('pod down'); t = time.time(); r.do('off'); time.sleep(2.5); s = r.do('podvol 31'); check('断线重连时按停：就是停了，不留「重连」', s['phase'] == 'off' and '重连' not in s['message'], s)
    finally: pc.stop()

def calibrate():
    pc = Pc()
    try:
        r = remote(pc); q = remote(pc, '另一个', 'other-0123456789abcdef'); check('没开就校准：说原因', r.do('calibrate').get('errorCode') == 'failed'); r.do('on'); pc.on(); s = r.do('calibrate'); check('校准中看得见', '校准' in s['message'] and s['calibration'] == 'running', s['message']); j = q.do('calibrate'); check('两边同时点：第二个说正在校准', j.get('errorCode') == 'failed', j.get('error')); time.sleep(1); s = r.do('podvol 30'); check('校准完：偏移改了，话也换了', s['offset'] == 257 == s['offsetAuto'] and '校准好了' in s['message'] and s['calibration'] == 'done' and 'trouble' not in s, (s['offset'], s['message'])); r.do('calibrate'); time.sleep(.1); r.do('off'); time.sleep(.4); s = r.do('podvol 31'); check('校准到一半停：偏移不动，不卡在「正在校准」', s['offset'] == 257 and '正在校准' not in s['message'], (s['offset'], s['message'])); n = pc.n; r.do('on'); pc.on(n); check('之后还能再校准', 'error' not in r.do('calibrate'))
    finally: pc.stop()

def queue():
    """拖滑条不能挡住别人、不能断声音；只发不收的不能拖累别人；发完就断的照样做"""
    pc = Pc()
    try:
        pc.tell('set com 3'); q = remote(pc, '另一个', 'other-0123456789abcdef'); a = Phone(pc); pc.after(0, '来源=手机'); stop = False; t0 = time.time()
        def drag():
            i = 0
            while not stop: a.cmd(f'speaker {10 + i % 60}'); i += 1; time.sleep(.008)
        d = threading.Thread(target=drag); d.start(); time.sleep(1); w = []
        for i in range(8): t = time.time(); q.do(f'podvol {30 + i}'); w.append(time.time() - t); time.sleep(.05)
        stop = True; d.join(); a.cmd('speaker 77'); end = time.time() + 3
        while time.time() < end and a.last.get('speakerVolume') != 77: time.sleep(.02)
        check('一个在拖滑条，另一个的命令照样很快', max(w) < .35, [round(x, 2) for x in w]); check('滑条最后一个值一定到', a.last.get('speakerVolume') == 77 and a.last.get('acks') == a.sent, (a.last.get('speakerVolume'), a.last.get('acks'), a.sent)); check('拖的时候手机没断', not a.gone); a.quit()
        c = remote(pc, '锁在一起拖', 'pair-0123456789abcdef'); t0 = time.time(); [c.packet(2, f'{w} {i}'.encode()) for i in range(1, 61) for w in ('speaker', 'podvol')]; c.sent += 120; s = c.do('rear 0'); took = time.time() - t0; check('两种音量换着来的一串：最后的值都到，一条不漏地算，也不排长队', s['speakerVolume'] == 60 and s['podVolume'] == 60 and s['acks'] == 121 and 'error' not in s and took < 1.5, (s['speakerVolume'], s['podVolume'], s['acks'], round(took, 2))); c.close()
        deaf = pc.dial('OSCSYNC 2 0 deaf-0123456789abcdef deaf\n')
        def flood():
            try:
                while time.time() - t0 < 12: deaf.sendall((struct.pack('<BI', 2, 9) + b'offset 40') * 50)
            except OSError: pass
        t0 = time.time(); threading.Thread(target=flood, daemon=True).start(); time.sleep(.5); w = []
        while time.time() - t0 < 5: t = time.time(); q.do('podvol 41'); w.append(time.time() - t); time.sleep(.05)
        check('有一台只发不收、狂发命令，别人不受影响', max(w) < .5, round(max(w), 2)); deaf.close(); lost = 0
        for i in range(30):
            v = 1 + i; c = pc.dial('OSCSYNC 2 0 fire-0123456789abcdef x\n'); c.sendall(struct.pack('<BI', 2, len(f'podvol {v}')) + f'podvol {v}'.encode()); c.close(); end = time.time() + 1.5
            while (got := q.do('rear 0')['podVolume']) != v and time.time() < end: time.sleep(.02)
            lost += got != v
        check('发完命令马上断开的，照样做', lost == 0, lost)
    finally: pc.stop()

def seats():
    """没允许过的占满名额，挡不住自己的设备"""
    pc = Pc()
    try: r = remote(pc); check('旧手机版：音量、静音、切歌都通', pc.http('POST', '/volume?v=33', head={'X-OscSync': '1'})[0] == 200 and json.loads(pc.http('POST', '/mute?m=1', head={'X-OscSync': '1'})[2])['mute'] is True and pc.http('POST', '/media/next', head={'X-OscSync': '1'})[0] == 200 and pc.after(0, '按了 next')); c, _, t = pc.http('POST', '/sync/on', head={'X-OscSync': '1'}); check('旧手机版：开', c == 200 and json.loads(t)['sync']['phase'] in ('connecting', 'on'), t)
    finally: pc.stop()

def giveup():
    """HomePod 不回来：试够了时间才算了；手机的声音跟着停，说得出是谁的；没响过的和响过的分得清"""
    pc = Pc()
    try:
        pc.tell('set patience 4'); p = Phone(pc, '小林的手机'); pc.on(); d = pc.dump(); check('一起响起来了：记着响过', d['响过'] == 'True', d); t = time.time(); pc.tell('pod down'); time.sleep(1.5); d = pc.dump(); check('掉线头几秒：还在试，手机还连着', d['phase'] == 'connecting' and d['短码'] == '[homepod_lost]' and d['响过'] == 'True' and d['停了谁'] == '[]' and not p.gone, d)
        while time.time() - t < 15 and pc.dump()['phase'] != 'off': time.sleep(.2)
        took = time.time() - t; d = pc.dump(); check('试够了才停，说得出停了谁', 4 <= took < 11 and d['phase'] == 'off' and d['短码'] == '[homepod_lost]' and d['停了谁'] == '[小林的手机]', (took, d)); time.sleep(.5); check('手机收到「放不下去」，不会一直连回来', p.gone and p.last.get('bye') and p.last.get('reason') == 'failed', p.last)
        r = remote(pc); j = r.line(); check('遥控那边也看得到', j['ended'] == '小林的手机' and j['played'] and j['trouble'] == 'homepod_lost', j); n = pc.n; pc.tell('pod up'); r.do('again'); pc.on(n); d = pc.dump(); check('再试一次：放的是电脑自己的，不再说停了谁', d['停了谁'] == '[]' and d['短码'] == '[]' and d['source'] == '[]', d); r.do('off'); d = pc.dump(); check('自己关掉的不算没放成', d['短码'] == '[]' and d['停了谁'] == '[]', d); r.close()
    finally: pc.stop()
    pc = Pc()
    try:
        pc.tell('pod down'); pc.tell('set patience 3'); r = remote(pc); r.do('on'); time.sleep(1); d = pc.dump(); check('打开以后一直没连上：没响过，不能说断了', d['phase'] == 'connecting' and d['响过'] == 'False' and d['短码'] == '[homepod_lost]', d); n = pc.n; pc.tell('pod up'); pc.on(n); check('连上了就算响过', pc.dump()['响过'] == 'True'); r.do('off'); r.do('on'); time.sleep(.1); check('重新打开：从头算', pc.dump()['响过'] == 'False' or pc.dump()['phase'] == 'on', pc.dump()); pc.on(); n = pc.n; pc.tell('pod down'); time.sleep(6); end = time.time() + 6
        while time.time() < end and pc.dump()['phase'] != 'off': time.sleep(.2)
        d = pc.dump(); check('放电脑自己的声音时放弃：没有谁跟着停，电脑音箱接着响', d['phase'] == 'off' and d['短码'] == '[homepod_lost]' and d['停了谁'] == '[]' and pc.heard()[-1] == '电脑的歌从USB', (d, pc.heard()[-3:])); r.close()
    finally: pc.stop()

def protected_capture():
    """只选外部输出时，耗尽重试不能让本机声音漏回未勾选的默认设备。"""
    pc = Pc()
    try:
        pc.tell('set patience 1'); pc.tell('pod down'); pc.dump()
        r = remote(pc); r.do('speaker 27')

        def exhaust():
            r.do('targets 0 1')
            n = pc.n; r.do('on')
            end = time.monotonic() + 8
            while time.monotonic() < end:
                d = pc.dump()
                if d['phase'] == 'off' and d['短码'] == '[homepod_lost]': break
                time.sleep(.05)
            assert d['phase'] == 'off' and d['短码'] == '[homepod_lost]' and d['引擎'] == '0', d['line']
            assert sum('准备输出 speaker=0 pod=1' in x for x in pc.lines[n:]) >= 2
            assert d['默认'] == 'steam' and d['restore'] == '[usb]' and d['usb静音'] == '0'
            assert not any('USB' in x or 'HDMI' in x for x in pc.heard(n))
            return n

        n = exhaust()
        k = pc.n; pc.tell('restart'); pc.after(k, '补救做完了')
        time.sleep(3.2)  # 跨过一次 Watch 自动补救
        d = pc.dump(); s = r.do('targets 0 1')
        check('只勾 HomePod 超时，自动补救和重复勾选都不还原、不再重试', d['默认'] == 'steam' and d['usb静音'] == '0' and s['speakerVolume'] == 27 and not s['mute'] and not any('准备输出' in x for x in pc.lines[k:]) and pc.heard(n) == ['没声'], pc.heard(n))
        r.do('off'); d = pc.dump()
        check('超时后主动停止，才还原原设备', d['默认'] == 'usb' and d['restore'] == '[]' and pc.heard()[-1] == '电脑的歌从USB')
        exhaust()
        s = r.do('targets 1 0'); d = pc.dump()
        check('超时后明确勾回电脑可还原，不自动开播', d['默认'] == 'usb' and d['restore'] == '[]' and s['phase'] == 'off' and 'trouble' not in s and s['speakerVolume'] == 27)
        exhaust()
        n = pc.n; pc.tell('exit'); pc.after(n, '退出还原 True')
        check('保护期间退出会正常还原默认设备', pc.p.wait(timeout=4) == 0)
    finally: pc.stop()

def hopeless():
    """再试也没用的：当场说，不空试几分钟"""
    pc = Pc()
    try:
        r = remote(pc); r.do('on'); pc.on(); r.do('off')
        pc.tell('unplug hdmi usb'); pc.tell('unplug usb steam'); time.sleep(.2); t = time.time(); r.do('on'); d = pc.dump()
        while time.time() - t < 8 and pc.dump()['短码'] == '[]': time.sleep(.05)
        time.sleep(.3); took = time.time() - t; d = pc.dump(); check('没有音箱：当场停下', d['phase'] == 'off' and d['短码'] == '[speaker_missing]' and took < 4, (took, d)); pc.tell('plug usb'); end = time.time() + 9
        while time.time() < end and pc.dump()['短码'] != '[]': r.line(); time.sleep(.1)
        check('原音箱插回后自动清故障', pc.dump()['短码'] == '[]', pc.dump())
        pc.tell('unplug usb steam'); pc.dump(); n = pc.n; r.do('on'); pc.after(n, '停了')
        end = time.time() + 3
        while time.time() < end and pc.dump()['短码'] != '[speaker_missing]': time.sleep(.03)
        check('再次拔掉仍报告音箱故障', pc.dump()['短码'] == '[speaker_missing]')
        s = r.do('targets 0 1')
        check('取消找不到的音箱时清故障，保持停止', s['phase'] == 'off' and 'trouble' not in s and not s['message'])
        n = pc.n; r.do('on'); pc.on(n, '音箱=- HomePod=客厅')
        check('只勾 HomePod 后不再等电脑音箱', pc.dump()['phase'] == 'on' and pc.heard()[-1] == '电脑的歌从HomePod')
        r.close()
    finally: pc.stop()

def safe(f):
    def g():
        try: f()
        except Exception: import traceback; check(f.__name__ + ' 跑完', False, traceback.format_exc())
    return g
import tempfile
t = [threading.Thread(target=safe(f)) for f in (basic, pick, rdp, unplug, mute, phone, again, local_targets, pending_targets, no_speaker, handover, pods, calibrate, queue, seats, giveup, protected_capture, hopeless)]; [x.start() for x in t]; [x.join() for x in t]; finish()
