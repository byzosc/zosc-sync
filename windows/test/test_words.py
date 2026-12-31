"""Check source pairs and localized replies, including language changes on an open connection."""
import glob, os, re, sys
from host import *

SYNC = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'sync'); HAN = re.compile('[\u4e00-\u9fff]'); read = lambda f: open(os.path.join(SYNC, f), encoding='utf8').read()
bare = []; pairs = 0
for f in sorted(glob.glob(os.path.join(glob.escape(SYNC), '*.cs'))):
    n = os.path.basename(f)
    if n in ('App.cs', 'WindowTest.cs', 'Words.cs', 'Qr.cs'): continue # 只给写程序的人看的
    for i, line in enumerate(open(f, encoding='utf8'), 1):
        code = re.sub(r'\s//.*', '', line) if '://' not in line else line
        for m in re.finditer(r'(new \w*Exception|new Snag|new Fault|\bBad|\.Close|\bFail|\bNo|\bOk|\bNeed|TurnOff|\bsay = |\bwhy = |Message = )\(?[^;"]*(?:"[^"]*"[^;"]*)*?"[^"]*[\u4e00-\u9fff]', code):
            if 'Words.W(' not in m[0] and 'Words.Format(' not in m[0] and 'Fake' not in line and 'Store.Log' not in m[0]: bare.append(f'{n}:{i} {m[0][-50:]}')
        for zh, en in re.findall(r'Words\.(?:W|Format)\("((?:[^"\\]|\\.)*)"(?: \+ [^",]+ \+ "(?:[^"\\]|\\.)*")*, "((?:[^"\\]|\\.)*)"', code):
            pairs += 1
            if HAN.search(en) or not HAN.search(zh): bare.append(f'{n}:{i} 英文里有中文，或者写反了：{en}')
check(f'主机说的话都有英文（{pairs} 句）', pairs > 50 and not bare, bare)

h = Host()
try:
    c = Client(h); j = c.line(); check('状态里写着说的是哪种话', j['lang'] == 'zh'); h.tell('lang en'); time.sleep(.3); seen = []
    for cmd in ('hello', 'speaker', 'speaker x', 'speaker 101', 'podvol -1', 'rear 2', 'mute 3', 'offset 9999', 'latency 1', 'output nope', 'calibrate', 'on', 'calibrate', 'off'): j = c.do(cmd); seen += [j.get('error', ''), j['message']]
    check('换成英文以后，错误和说明不冒中文', j['lang'] == 'en' and sum(bool(x) for x in seen) >= 11 and not any(HAN.search(x) for x in seen), seen)
    for lang, sample in [('ja', '不明なコマンド'), ('es', 'Comando desconocido'), ('fr', 'Commande inconnue')]:
        h.tell('lang ' + lang); time.sleep(.3)
        j = c.do('hello')
        check('切换语言 ' + lang, j['lang'] == lang and j.get('error') == sample, j.get('error'))
finally: h.stop()
h = Host('lan')
try:
    h.tell('lang en'); time.sleep(.3); c = Client(h, id='aaaaaaaaaaaaaaaa', name='first'); j = c.line(); d = Client(h, id='bbbbbbbbbbbbbbbb', name='second'); k = d.line(); check('等允许的话也是英文，号码还认得出', not HAN.search(j['message'] + k['message']) and j['code'] in j['message'], (j, k)); h.tell('newcomers 0'); j = c.line()
    while j and not j.get('bye'): j = c.line()
    check('不让进的话也是英文', j and not HAN.search(j['message']), j)
finally: h.stop()
finish()
