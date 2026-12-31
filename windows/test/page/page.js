// 网页遥控自己的逻辑：点、拖、滚轮、断网、排队、该说什么。node page.js <拼好的网页>；test_page.py 会从假主机那里拿网页来跑它。
'use strict';
const fs = require('fs'), { open, Clock, Ev } = require('./dom'), PAGE = process.argv[2], ONLY = process.argv.slice(3);

/// 内存里的假电脑：字段跟真的一样，能调快慢、能断、能拒绝
class Pc {
  constructor(clock, s = {}) {
    this.clock = clock; this.t0 = clock.now; this.log = []; this.up = this.down = 20; this.mode = 'ok'; this.gate = null;
    this.s = Object.assign({ phase: 'off', message: '', podVolume: 30, offset: 250, offsetAuto: 250, rear: false, latency: 22050, source: '', speakerVolume: 30, mute: false, speaker: 'Desk', level: 0.3, err: null, played: true, media: { app: 'x', title: '歌', artist: '人', playing: true }, outputs: [{ id: 'a1', name: 'Desk', on: true }, { id: 'a2', name: 'TV', on: false }], pods: [{ id: 'p1', name: '客厅', on: true }], pod: '客厅', host: { id: 'h', name: '书房' }, lang: 'zh' }, s);
  }
  wait(ms) { return new Promise(r => this.clock.set(r, ms)); }
  do(cmd) {
    const [k, a] = cmd.split(' '), s = this.s; this.log.push(cmd); const f = this.fail && this.fail(cmd); if (f) return f;
    if (k === 'speaker') { if (+a > s.speakerVolume) s.mute = false; s.speakerVolume = +a; } else if (k === 'podvol') s.podVolume = +a; else if (k === 'mute') s.mute = a === '1'; else if (k === 'offset') s.offset = +a; else if (k === 'link') s.linked = a === '1'; else if (k === 'rear') s.rear = a === '1';
    else if (k === 'on' || k === 'again') { s.phase = 'connecting'; delete s.trouble; delete s.ended; } else if (k === 'off') { s.phase = 'off'; s.err = null; s.source = ''; delete s.trouble; delete s.ended; } else if (k === 'play') s.media.playing = true; else if (k === 'pause') s.media.playing = false;
    else if (k === 'targets') s.targets = { speaker: a === '1', pod: cmd.split(' ')[2] === '1' };
    else if (k === 'output') s.outputs.forEach(o => { o.on = o.id === a; }); else if (k === 'pod') s.pods.forEach(o => { o.on = o.id === a; });
    return null;
  }
  async fetch(url, init) {
    const cmd = init.method === 'POST' ? init.body : null, never = () => new Promise(() => { }), of = v => typeof v === 'function' ? v(cmd) : v;
    if (this.mode === 'dead') return never(); if (this.mode === 'refuse') { await this.wait(5); throw new TypeError('Failed to fetch'); }
    await this.wait(of(this.up)); if (this.mode === 'dead') return never();
    const g = this.gate && this.gate(init); if (g) { await this.wait(of(this.down)); return g; }
    const err = cmd == null ? null : this.do(cmd), j = JSON.parse(JSON.stringify(this.s)); if (err) Object.assign(j, err); await this.wait(of(this.down)); return this.mode === 'dead' ? never() : { status: 200, json: j };
  }
}

let good = 0; const bad = []; const check = (name, ok, got) => { if (ok) good++; else { bad.push(name); console.log('错', name, got === undefined ? '' : got); } };
const ON = { phase: 'on', err: 0.2 };
async function boot(state, opt) {
  const clock = new Clock(), pc = new Pc(clock, state), p = open(Object.assign({ page: PAGE, clock, fetch: (u, i) => pc.fetch(u, i) }, opt)); await clock.run(4000);
  const $ = p.$, bar = i => p.bars()[i], grip = i => bar(i).querySelector('.grip');
  return Object.assign(p, { pc, bar, grip, run: ms => clock.run(ms), blank: () => $('home').classList.contains('blank'), title: () => $('title').textContent, note: () => $('note').hidden ? '' : $('note').textContent, right: i => bar(i).classList.contains('out') || bar(i).dataset.state === 'wait' ? '' : bar(i).querySelector('output').textContent, name: i => bar(i).querySelector('.name').textContent, lit: i => +bar(i).style.getPropertyValue('--lit'),
    at: i => +bar(i).style.getPropertyValue('--value'), ptr: (i, t, x, o) => grip(i).dispatchEvent(new Ev(t, Object.assign({ clientX: x }, o))), key: (i, k, o) => grip(i).dispatchEvent(new Ev('keydown', Object.assign({ key: k }, o))), roll: (i, d, o) => bar(i).dispatchEvent(new Ev('wheel', Object.assign({ deltaY: d }, o))),
    hide: v => { p.doc.hidden = v; p.doc.dispatchEvent(new Ev('visibilitychange')); }, shown: id => !$(id).hidden, buttons: () => [$('first'), $('second')].filter(b => !b.hidden).map(b => b.textContent),
    /// 每 0.1 秒看一眼，第一次成立是第几秒
    async when(f, sec) { for (let i = 0; i <= sec * 10; i++) { if (f()) return i / 10; await clock.run(100); } return null; } });
}

const T = {
  async targets() {
    const both = { speaker: true, pod: true };
    const p = await boot({ targets: both, linked: true });
    const enabled = key => p.$(key).getAttribute('aria-checked') === 'true';
    check('播放前能选主输出', p.shown('targets') && enabled('useSpeaker') && enabled('usePod'));
    p.$('useSpeaker').click(); p.$('go').click(); await p.run(200);
    check('主机确认前不启动，选择不改音量', p.pc.log.join() === 'targets 0 1' && !enabled('useSpeaker') && enabled('usePod') && p.pc.s.speakerVolume === 30 && !p.pc.s.mute, p.pc.log);
    p.$('go').click(); await p.run(200); Object.assign(p.pc.s, ON, { err: null }); await p.run(2000);
    check('只开 HomePod 不显示双路对齐', p.title() === '只用 HomePod' && p.pc.log.join() === 'targets 0 1,on', p.title());
    p.key(0, 'ArrowRight'); p.key(1, 'ArrowRight'); await p.run(700);
    check('未选的电脑不响应按键和联动', p.pc.s.speakerVolume === 30 && p.pc.s.podVolume === 32, p.pc.log);
    p.key(1, 'Enter'); await p.run(400); check('单路不能校准', p.$('calibrate').disabled);
    p.$('back').click(); await p.run(450); p.$('usePod').click(); await p.run(200);
    check('全不选，仍能操作且不退回电脑', p.title() === '未选择音箱' && !enabled('usePod') && !enabled('useSpeaker') && p.pc.s.phase === 'on' && p.pc.log.includes('targets 0 0'), p.show());
    p.$('useSpeaker').click(); await p.run(200); check('从静音切到电脑', p.title() === '只用电脑音箱' && p.pc.log.includes('targets 1 0'));
    p.pc.fail = () => ({ error: '拒绝', errorCode: 'not_allowed' }); p.$('usePod').click(); await p.run(200);
    check('拒绝后不谎报勾选', !enabled('usePod') && enabled('useSpeaker') && p.$('toast').textContent === '拒绝');
    p.pc.fail = null; p.pc.s.targets = both; await p.run(2000);
    check('同步其他遥控的选择', enabled('usePod') && enabled('useSpeaker'));
    p.pc.s.calibration = 'running'; await p.run(2000);
    check('校准期间不能改变路由', p.$('useSpeaker').disabled && p.$('usePod').disabled);
    p.pc.mode = 'dead'; await p.run(6500); check('掉线不保留可操作的开关', !p.shown('targets'));
    const onlyMac = await boot({ ...ON, targets: { speaker: false, pod: false }, activeReceivers: 1 });
    check('仅额外音箱播放时不说未选择音箱', onlyMac.title() === '已选音箱', onlyMac.show());
    const problem = await boot({ phase: 'off', trouble: 'homepod_lost', targets: { speaker: false, pod: true } });
    check('选中的 HomePod 掉线时不误称电脑还在响', problem.shown('targets') && !problem.note().includes('电脑音箱还在响') && !problem.buttons().includes('先只用电脑音箱'), problem.show());
    const q = await boot({ ...ON, targets: { speaker: true, pod: false }, pods: [] }, { lang: 'en-US' });
    check('没有 HomePod 也能单独播放', q.title() === 'Computer only' && q.$('useSpeaker').getAttribute('aria-checked') === 'true', q.show());
    for (const targets of [undefined, null, { speaker: '1', pod: true }, { pod: false }]) {
      const r = await boot({ ...ON, targets });
      check('旧主机或不完整字段不显示选项', !r.shown('targets') && r.title() === '两个音箱，齐了' && !r.pc.log.length);
    }
  },
  async tap() {
    const p = await boot(ON); p.ptr(1, 'pointerdown', 200); await p.run(60); p.ptr(1, 'pointerup', 200); check('松手那一刻还没翻页：安卓补来的 click 不会落到下一页的「自动对齐」上', !p.$('home').hidden);
    p.grip(1).dispatchEvent(new Ev('click', { detail: 1, clientX: 300 })); check('点在名字以外：不翻页，边线宽一下，告诉人能拖', !p.$('home').hidden && p.bar(1).classList.contains('hint')); await p.run(400); check('宽一下就回去', !p.bar(1).classList.contains('hint')); p.grip(1).dispatchEvent(new Ev('click', { detail: 1, clientX: 60 })); check('点名字才打开', p.$('home').hidden && p.$('pageName').textContent === '客厅'); await p.run(300); check('点一下不发命令', p.pc.log.length === 0, p.pc.log);
    const q = await boot(ON); q.ptr(1, 'pointerdown', 100); q.ptr(1, 'pointermove', 110); q.ptr(1, 'pointermove', 145); await q.run(200); q.ptr(1, 'pointerup', 145); q.grip(1).dispatchEvent(new Ev('click', { detail: 1 })); check('拖完补来的 click 不翻页', !q.$('home').hidden && q.pc.s.podVolume === 40, q.pc.s.podVolume);
    q.grip(1).dispatchEvent(new Ev('click', { detail: 0 })); check('读屏点的照样打开', q.$('home').hidden);
  },
  async fingers() {
    const p = await boot(ON), two = { pointerId: 2, isPrimary: false }; p.ptr(1, 'pointerdown', 150); p.ptr(1, 'pointerdown', 230, two); for (let i = 1; i <= 25; i++) { p.ptr(1, 'pointermove', 150 - i); p.ptr(1, 'pointermove', 230 + i * 2, two); await p.run(16); } p.ptr(1, 'pointerup', 280, two); p.ptr(1, 'pointerup', 125); await p.run(1500);
    check('两根手指：只跟第一根', p.pc.s.podVolume === 25, p.pc.log);
  },
  async wheel() {
    const p = await boot(ON, { fine: true }); for (let i = 0; i < 36; i++) { p.roll(1, -3); await p.run(16); } await p.run(1500); check('触摸板轻轻划 0.6 秒：只动一格', p.pc.s.podVolume === 32, p.pc.log);
    p.roll(1, -100); await p.run(600); check('鼠标滚轮一格 2', p.pc.s.podVolume === 34, p.pc.s.podVolume); p.roll(1, 66.7); await p.run(600); p.roll(1, 3, { deltaMode: 1 }); await p.run(600); check('缩放过的屏幕、按行算的浏览器，也是一格 2', p.pc.s.podVolume === 30, p.pc.s.podVolume);
    for (let i = 0; i < 30; i++) { p.roll(0, -100); await p.run(30); } await p.run(1000); check('电脑音箱：一口气只到 40', p.pc.s.speakerVolume === 40, p.pc.s.speakerVolume); p.roll(0, -100); await p.run(1000); check('歇一下再滚才过得去', p.pc.s.speakerVolume === 42, p.pc.s.speakerVolume);
    const n = p.pc.log.length; p.roll(1, -100, { ctrlKey: true }); await p.run(500); check('双指放大页面不动音量', p.pc.log.length === n); p.$('go').dispatchEvent(new Ev('wheel', { deltaY: 100 })); await p.run(100); p.roll(1, 100); await p.run(100); p.roll(1, 100); await p.run(1000); check('滚页面时路过音箱条，不动它', p.pc.log.length === n, p.pc.log.slice(n));
  },
  async keys() {
    const p = await boot(ON); for (let i = 0; i < 12; i++) { p.key(0, 'ArrowUp'); await p.run(30); } await p.run(1000); check('按键一口气也只到 40', p.pc.s.speakerVolume === 40, p.pc.s.speakerVolume); const n = p.pc.log.length, e = new Ev('keydown', { key: 'ArrowLeft', altKey: true }); p.grip(0).dispatchEvent(e); await p.run(500); check('Alt+← 是浏览器的后退，不拦', !e.defaultPrevented && p.pc.log.length === n);
    p.key(1, 'Enter'); await p.run(300); const g = p.$('offset').querySelector('.grip'); check('微调滑条有名字', g.getAttribute('aria-label') === '早晚', g.attrs); check('焦点放到返回键上', p.doc.activeElement === p.$('back'));
  },
  async gone() {
    for (const [name, press] of [['没按什么', 0], ['一直在按「停下」', 1]]) {
      const p = await boot(ON); p.pc.mode = 'dead'; await p.run(300); const t = { press: 0 }; const poke = () => { p.$('go').click(); if (press && t.press++ < 12) p.clock.set(poke, 4000); }; if (press) poke();
      const soon = await p.when(() => p.title() === '断了，正在接回来', 30), all = await p.when(() => p.blank(), 30); check(`电脑关机、${name}：6 秒内说断了，再 10 秒整屏说`, soon !== null && soon <= 6 && all !== null && all <= 10.7, [soon, all]);
      await p.run(500); const buzz = p.win.buzz; p.$('first').click(); await p.run(100); check('按「现在再试」：按钮转起来，话不变', p.$('first').textContent === '正在连…' && /断开了/.test(p.title()), p.title()); let lied = false; for (let i = 0; i < 80; i++) { await p.run(100); lied = lied || !p.blank(); } check('没连上：不会又变回「齐了」，也不震', !lied && p.win.buzz === buzz && p.$('first').textContent === '现在再试', [lied, p.$('first').textContent]);
      p.pc.mode = 'ok'; check('电脑回来了：自己接上', (await p.when(() => !p.blank(), 6)) !== null);
    }
    const q = await boot(ON); q.pc.mode = 'dead'; await q.run(1500); q.pc.mode = 'ok'; await q.run(3000); check('丢了一次查询不算断', q.title() === '两个音箱，齐了', q.title());
  },
  async phone() {
    const p = await boot(Object.assign({}, ON, { source: '小林的手机' })); Object.assign(p.pc.s, { phase: 'connecting', trouble: 'homepod_lost', err: null }); await p.run(5000); check('掉线头 10 秒：主界面留着，说得出是谁没回应', !p.blank() && p.title() === '断了，正在接回来' && p.note() === '「客厅」没回应', p.show()); await p.run(8000);
    check('手机当声源：再试一次、停下', p.blank() && p.buttons().join() === '再试一次,停下', p.buttons()); p.$('first').click(); await p.run(500); check('再试一次不把手机踢下线', p.pc.log.join() === 'again' && p.pc.s.source === '小林的手机', p.pc.log);
    const q = await boot({ trouble: 'homepod_lost', ended: '小林的手机' }); check('放弃了：不说会自己跟上，说清楚手机的声音停了，只能知道了', q.title() === '「客厅」没有回来' && /「小林的手机」的声音停了/.test(q.note()) && !/自己/.test(q.note()) && q.buttons().join() === '好', q.show()); q.$('first').click(); await q.run(600); check('按「好」：回到关着，不去放电脑的声音', q.pc.log.join() === 'off' && q.title() === '关着', [q.pc.log, q.title()]);
  },
  async speaker() {
    const p = await boot({ trouble: 'speaker_missing', message: 'x', speakerVolume: -1, outputs: [] }); check('电脑没有音箱：再试一次、停下', p.buttons().join() === '再试一次,停下', p.buttons());
    const q = await boot({ trouble: 'speaker_lost', message: 'x' }); check('音箱拔了、还有别的：换一个、再试一次', q.buttons().join() === '换一个音箱,再试一次', q.buttons()); q.$('first').click(); await q.run(300); check('换一个：打开电脑音箱那一页', q.$('home').hidden && q.$('pageName').textContent === '电脑音箱');
    q.pc.mode = 'refuse'; await q.run(20000); check('选的时候断了：不停在一页旧东西上', !q.$('home').hidden && /断开了/.test(q.title()), q.show());
    const r = await boot({ pods: [{ id: 'p2', name: '卧室', on: false }] }); check('选的那个不在、有别的：写别的名字，没有数字', r.name(1) === '卧室' && r.right(1) === '' && r.bar(1).classList.contains('out'), [r.name(1), r.right(1)]); r.grip(1).dispatchEvent(new Ev('click', { detail: 1 })); await r.run(300); check('点一下就用它', r.pc.log.join() === 'pod p2' && !r.$('home').hidden, r.pc.log);
    const s = await boot({ pods: [{ id: 'p2', name: '卧室', on: false }], trouble: 'homepod_missing', message: 'x' }); check('没找到客厅、有卧室：说清楚是客厅，让换一个', s.title() === '没找到「客厅」' && s.buttons()[0] === '换一个音箱', [s.title(), s.buttons()]); s.$('first').click(); await s.run(200); check('换一个：打开另一个音箱那一页', s.$('home').hidden && s.$('pods').textContent.includes('卧室'));
    const t = await boot({ pods: [], pod: '' }); check('一个都没找到：不写数字', t.name(1) === '没找到别的音箱' && t.right(1) === '', [t.name(1), t.right(1)]);
  },
  async stop() {
    const p = await boot({}); p.pc.s.source = ''; p.$('go').click(); await p.run(150); check('按「一起响」：马上变成「停下」，按得动', p.$('go').textContent === '停下' && !p.$('go').disabled && p.title() === '正在对齐' && p.note() === '大概几秒', p.show()); p.$('go').click(); await p.run(700); check('手快点了两下，别又停掉', p.pc.log.join() === 'on', p.pc.log); p.$('go').click(); await p.run(300); check('正在连的时候能停', p.pc.log.join() === 'on,off' && p.title() === '关着', [p.pc.log, p.title()]);
    const q = await boot({ phase: 'connecting' }); await q.run(12500); check('15 秒还没连好：说有点慢', q.note() === '有点慢，再等等' && q.name(1) === '客厅' && q.right(1) === '', q.show());
    const r = await boot({ phase: 'connecting', trouble: 'homepod_missing', played: false }); check('打开以后还没响过：说在找，不说断了', r.title() === '正在找「客厅」' && !r.blank(), r.show());
  },
  async step() {
    const p = await boot(ON); check('打开就是齐的：圆盘直接站在齐的样子，不从头演，不震', p.title() === '两个音箱，齐了' && p.note() === '差 0.2 毫秒' && !p.win.buzz && p.lit(0) === 1 && p.lit(1) === 1, [p.show(), p.win.buzz, p.lit(0)]);
    p.pc.s.err = 1.6; await p.run(2500); check('偏了两秒：不算散', p.title() === '两个音箱，齐了' && p.note() === '差 1.6 毫秒', p.show()); p.pc.s.err = 0.1; await p.run(1500); p.pc.s.err = 0.7; await p.run(5500); check('连着三秒都偏过半毫秒：散了，颜色也退', p.title() === '正在对齐' && p.lit(0) === 0 && p.note() === '大概几秒', [p.show(), p.lit(0)]); p.pc.s.err = null; await p.run(1000); p.pc.s.err = 0.3; await p.run(3500); check('又齐了：合上的那一下震一次', p.title() === '两个音箱，齐了' && p.win.buzz === 1, [p.show(), p.win.buzz]);
    p.pc.s.level = 0; await p.run(7000); check('连着几秒没声音：说放首歌就能听到', p.note() === '放首歌就能听到', p.note()); p.pc.s.level = 0.3; p.pc.s.mute = true; await p.run(1500); check('静音：说清楚，两片没颜色，数字还在', p.title() === '都静音了' && p.note() === '把电脑音箱往上拖就有声' && p.lit(0) === 0 && p.ev('disc.done') && p.right(0) === '30', [p.show(), p.lit(0)]); p.pc.s.mute = false; await p.run(1500); check('解开：颜色回来', p.lit(0) === 1 && p.lit(1) === 1, p.lit(0));
    const q = await boot({}); q.hide(true); Object.assign(q.pc.s, ON); await q.run(60000); q.hide(false); await q.run(300); check('放回口袋里的时候别人打开了：拿出来一看就是齐的', q.title() === '两个音箱，齐了' && !q.win.buzz, [q.show(), q.win.buzz]);
  },
  async linked() {
    const on = Object.assign({ linked: true }, ON), p = await boot(on), vol = q => [q.pc.s.speakerVolume, q.pc.s.podVolume].join(), key = p.doc.querySelector('.osc-clasp'); check('锁着：两条贴在一起，圆键按下', 'data-linked' in p.$('bars').attrs && key.getAttribute('aria-pressed') === 'true' && key.getAttribute('aria-label') === '音量一起调');
    p.ptr(1, 'pointerdown', 100); check('按住一条，两条都像被按住', p.bar(0).classList.contains('held') && p.bar(1).classList.contains('held')); p.ptr(1, 'pointermove', 110); p.ptr(1, 'pointermove', 127.5); await p.run(400); check('拖一条，两条一起动', vol(p) === '35,35', p.pc.log); p.ptr(1, 'pointermove', 250); await p.run(400); check('电脑音箱到 40 停，另一条也停，整块往外让一点', vol(p) === '40,40' && /px/.test(p.$('bars').style.translate) && !p.bar(1).style.translate && p.win.buzz === 1, [vol(p), p.$('bars').style.translate, p.bar(1).style.translate, p.win.buzz]); p.ptr(1, 'pointerup', 250); await p.run(1500); check('松手：都不按着了，也回到原处', !p.bar(0).classList.contains('held') && !p.bar(1).classList.contains('held') && !p.$('bars').style.translate);
    p.ptr(1, 'pointerdown', 100); p.ptr(1, 'pointermove', 110); p.ptr(1, 'pointermove', 145); await p.run(400); p.ptr(1, 'pointerup', 145); await p.run(1500); check('再拖就过得去', vol(p) === '50,50', vol(p));
    const q = await boot(Object.assign({}, on, { speakerVolume: 10, podVolume: 50 })); q.ptr(1, 'pointerdown', 200); q.ptr(1, 'pointermove', 190); q.ptr(1, 'pointermove', 85); await q.run(400); check('小的那条到 0 等着', vol(q) === '0,20', vol(q)); q.ptr(1, 'pointerup', 85); await q.run(2500); q.key(1, 'PageUp'); await q.run(100); q.key(1, 'PageUp'); await q.run(100); q.key(1, 'PageUp'); await q.run(1500); check('松手再调上来：照原来的差跟上，不多跟', vol(q) === '10,50', vol(q)); q.pc.s.speakerVolume = 30; await q.run(3000); q.key(1, 'PageDown'); await q.run(1500); check('别人改过一条：从新的差算起', vol(q) === '20,40', vol(q));
    const old = await boot(Object.assign({}, on, { speakerVolume: 20 })); old.pc.down = c => c == null ? 900 : 20; await old.run(1500); old.ptr(1, 'pointerdown', 100); old.ptr(1, 'pointermove', 110); let least = 100; for (let i = 1; i <= 35; i++) { old.ptr(1, 'pointermove', 110 + i); await old.run(30); least = Math.min(least, old.at(0) - 20 - i / 3.5); } old.ptr(1, 'pointerup', 145); for (let i = 0; i < 20; i++) { await old.run(100); least = Math.min(least, old.at(0) - 30); } check('跟着动的那条，不被慢了的旧音量拽回去', least > -1.2 && vol(old) === '30,40', [least, vol(old)]);
    key.click(); await p.run(400); check('松开锁链：发给主机，圆盘下面说一声', p.pc.log.slice(-1)[0] === 'link 0' && !('data-linked' in p.$('bars').attrs) && p.note() === '各调各的', [p.pc.log.slice(-1), p.note()]); await p.run(2500); check('说两秒就回去', p.note() === '差 0.2 毫秒', p.note()); p.key(0, 'PageDown'); await p.run(1000); check('松开以后各调各的', vol(p) === '40,50', vol(p));
    const m = await boot(Object.assign({}, on, { mute: true })); m.key(1, 'PageDown'); await m.run(1000); check('静着音：只动手上那条', vol(m) === '30,20', vol(m)); const w = await boot({ linked: true, phase: 'connecting' }); w.key(0, 'PageDown'); await w.run(1000); check('另一个还没接上：不跟着动', vol(w) === '20,30', vol(w)); const d = await boot({ linked: true, phase: 'connecting', trouble: 'homepod_lost' }); check('掉线了：圆键按不动', d.doc.querySelector('.osc-clasp').disabled); const n = await boot(Object.assign({}, on, { linked: false })); check('主机说没锁：打开就是分开的', !('data-linked' in n.$('bars').attrs));
    const g = await boot({}); check('关着的时候是「一起响」，没有图标', g.$('go').textContent === '一起响' && !g.$('go').querySelector('svg')); g.$('go').click(); await g.run(200); check('停下：最显眼的那种，带方块', g.$('go').querySelector('svg') && !g.$('go').classList.contains('quiet'), g.$('go').className); g.pc.s.phase = 'on'; g.pc.s.err = 0.2; await g.run(2000); g.key(1, 'Enter'); await g.run(200); check('放什么：下面跟一句解释', g.$('roleNote').textContent === '和电脑音箱放一样的声音'); g.$('rear').children[1].click(); await g.run(600); check('放在身后：解释跟着换', /摆在你背后/.test(g.$('roleNote').textContent) && g.pc.log.includes('rear 1'), g.$('roleNote').textContent);
  },
  async order() {
    const p = await boot(ON); p.key(0, 'Enter'); await p.run(300); p.pc.up = c => c === 'mute 1' ? 1000 : 20; p.$('mute').click(); await p.run(200); p.$('mute').click(); await p.run(3000); check('两下按得快、第一下在路上慢了：还是按的顺序', p.pc.log.join() === 'mute 1,mute 0' && p.pc.s.mute === false, p.pc.log);
    const q = await boot(ON); q.key(0, 'Enter'); await q.run(300); q.pc.down = c => c == null ? 900 : 20; await q.run(1200); q.$('mute').click(); let flips = 0, was = 'true'; for (let i = 0; i < 40; i++) { await q.run(100); const v = q.$('mute').getAttribute('aria-checked'); if (v !== was) { flips++; was = v; } } check('慢了的旧状态不让开关跳回去', !flips, flips);
    const r = await boot(ON); r.pc.mode = 'refuse'; r.$('next').click(); r.$('next').click(); await r.run(100); r.pc.mode = 'ok'; await r.run(3000); check('没发出去的切歌不补做，说一声', r.pc.log.length === 0 && r.$('toast').textContent === '没发出去', r.pc.log);
  },
  async last() {
    const p = await boot(ON); p.ptr(1, 'pointerdown', 100); p.ptr(1, 'pointermove', 110); p.ptr(1, 'pointermove', 145); await p.run(200); p.pc.mode = 'refuse'; p.ptr(1, 'pointermove', 180); await p.run(30); p.ptr(1, 'pointerup', 180); await p.run(200); p.pc.mode = 'ok'; let least = 100; for (let i = 0; i < 40; i++) { await p.run(100); least = Math.min(least, p.at(1)); } check('松手时断了 0.2 秒：最后那个音量照样送到，条不弹回', p.pc.s.podVolume === 50 && least === 50, [p.pc.log, least]);
  },
  async allow() {
    const no = code => () => ({ status: 403, json: { error: 'x', errorCode: code } }); let p = await boot({}); const ask = () => ({ status: 202, json: { phase: 'waiting', message: 'x', code: '1234' } }); p.pc.gate = ask; await p.run(1500); check('等允许：号码在屏幕上，不许诺只问一次', p.$('code').textContent === '1234' && !/只问/.test(p.note()), p.note());
    for (const [why, want] of [['queue', '电脑正在问别的设备'], ['locked', '电脑锁着'], ['full_screen', '电脑正在全屏放东西'], ['new', '电脑还没开始问']]) { p.pc.gate = () => ({ status: 202, json: { phase: 'waiting', message: 'x', reason: why } }); await p.run(1200); check('还没问到这台，说是为什么：' + why, p.title() === want && p.$('code').hidden, p.title()); } p.pc.gate = ask; await p.run(1200);
    p.hide(true); await p.run(20000); p.pc.gate = null; p.hide(false); check('锁屏走过去点了允许，解锁就能用', (await p.when(() => !p.blank(), 1)) !== null);
    let gateShown = false; for (const [code, want] of [['refused', '电脑没有允许'], ['expired', '没有人点「允许」'], ['many', '电脑先不问新设备了'], ['closed', '电脑不接受新设备'], ['later', '电脑没有允许']]) { p.pc.gate = no(code); if (gateShown) p.$('first').click(); gateShown = true; await p.run(1500); check('不让进，说是哪一种：' + code, p.title() === want, p.title()); }
    p.pc.gate = no('expired'); p.$('first').click(); await p.run(1200); p.hide(true); await p.run(5000); p.pc.gate = ask; p.hide(false); await p.run(1500); check('没人点过期了，回到这一页自动再问', p.$('code').textContent === '1234' && p.title() === '去电脑上点「允许」', p.title());
  },
  async words() {
    const p = await boot(Object.assign({ calibration: 'failed', message: '没校准成：没有麦克风' }, ON), { lang: 'en-US' }); p.key(1, 'Enter'); await p.run(300); check('英文页面也说没对齐成，不冒中文', /microphone/.test(p.$('calNote').textContent) && !/[一-鿿]/.test(p.$('calNote').textContent), p.$('calNote').textContent); p.pc.s.calibration = 'done'; await p.run(1500); check('英文：对齐好了', p.$('calNote').textContent === 'In step again', p.$('calNote').textContent);
    p.pc.fail = c => c === 'calibrate' ? { error: '先取消静音再校准', errorCode: 'failed' } : null; p.$('calibrate').click(); await p.run(300); check('英文提示不冒中文', p.$('toast').textContent === 'That did not work', p.$('toast').textContent); p.pc.s.lang = 'en'; p.pc.fail = () => ({ error: 'Unmute it first', errorCode: 'failed' }); await p.run(5000); p.$('calibrate').click(); await p.run(300); check('主机也说英文：照它的话说', p.$('toast').textContent === 'Unmute it first', p.$('toast').textContent);
    const e = await boot({}, { lang: 'zh-CN', storage: { lang: 'en' } }); check('设置里选了英文，中文浏览器也是英文', e.title() === 'Off' && e.doc.documentElement.lang === 'en'); const store = {}, z = await boot({}, { storage: store }); z.$('open').click(); await z.run(200); z.$('tongue').value = 'en'; z.$('tongue').onchange(); check('选 English：记住，重开页面', store.lang === 'en' && z.win.reloaded === 1, store);
    const q = await boot(Object.assign({ calibration: 'done', message: '校准好了：刚才差 3 毫秒，已经对齐' }, ON)); q.key(1, 'Enter'); await q.run(300); check('中文照主机说的写', /已经对齐/.test(q.$('calNote').textContent), q.$('calNote').textContent);
    const n = q.win.anims.length; for (let i = 0; i < 8; i++) { q.pc.s.err = i % 2 ? 0.1 : 0.3; await q.run(1000); } check('差几毫秒的数在跳，那行字不一闪一闪', !q.win.anims.slice(n).some(a => a.el === 'note'));
    const bad = '<img src=x onerror=alert(1)>', r = await boot(Object.assign({ source: bad, media: { app: bad, title: bad, artist: bad, playing: true }, outputs: [{ id: 'a1', name: bad, on: true }], pods: [{ id: 'p1', name: bad, on: true }], host: { id: 'h', name: bad } }, ON)); r.key(1, 'Enter'); await r.run(500); check('名字里的网页代码只当文字', !r.doc.querySelector('img') && r.$('outputs').textContent.includes('<img'));
  },
  /// 几千种样子，窗口（Face.cs、Words.cs）算的和网页算的，一个字都不能差。说「这台电脑」的地方，网页在别的设备上看，说「电脑」
  async same() {
    if (!process.env.FACES) return; const lines = fs.readFileSync(process.env.FACES, 'utf8').trim().split('\n').map(l => JSON.parse(l)), tr = v => typeof v === 'string' ? v.replace(/这台电脑/g, '电脑').replace(/this computer/g, 'the computer') : Array.isArray(v) ? v.map(tr) : v, page = {}; for (const lang of ['zh', 'en']) page[lang] = await boot({}, { lang: lang === 'zh' ? 'zh-CN' : 'en-US' });
    let words = 0; const off = []; for (const { lang, words: w } of lines.slice(0, 2)) { const T = page[lang].ev('T'); for (const k of Object.keys(w)) { const mine = T[k[0].toLowerCase() + k.slice(1)]; if (typeof mine !== 'string' && !Array.isArray(mine)) continue; words++; if (JSON.stringify(mine) !== JSON.stringify(tr(w[k]))) off.push([lang, k, w[k], mine]); } } check(`窗口和网页说一样的话（${words} 句）`, words > 80 && !off.length, off);
    const wrong = {}; let n = 0; for (const { s, t, f } of lines.slice(2)) {
      const g = page[s.lang].ev('face')(s, t), side = x => x === '' ? g.sync ? 'sync' : 'rest' : x, mine = { main: g.main, disc: g.disc, title: g.title, note: g.note, go: g.main ? g.go : '', first: g.first, second: g.second, quiet: g.quiet, pickPod: g.pickPod, spare: g.spare ? g.spare.id : null, pc: side(g.pc), pod: side(g.pod), podName: g.podName, podNote: g.podNote, song: g.song, artist: g.artist, playing: g.playing };
      n++; for (const k of Object.keys(f)) if (JSON.stringify(tr(f[k])) !== JSON.stringify(mine[k])) (wrong[k] = wrong[k] || []).push(`${s.phase} ${s.trouble || ''} played=${s.played} source=${s.source} ended=${s.ended || ''} ${JSON.stringify(t)} 窗口=${JSON.stringify(f[k])} 网页=${JSON.stringify(mine[k])}`);
    }
    check(`几千种样子算得一样（${n} 种）`, n > 5000 && !Object.keys(wrong).length, Object.entries(wrong).map(([k, l]) => `${k} 差 ${l.length} 次，头一个：${l[0]}`));
  },
  async tongues() {
    const keys = (o, at = '') => Object.entries(o).flatMap(([k, v]) => v && typeof v === 'object' && !Array.isArray(v) ? keys(v, at + k + '.') : [at + k]).sort(), T2 = []; for (const lang of ['zh-CN', 'en-US']) T2.push((await boot({}, { lang })).ev('T'));
    const [zh, en] = T2.map(t => keys(t)); check('两种话的条目一样', zh.join() === en.join(), [zh.filter(k => !en.includes(k)), en.filter(k => !zh.includes(k))]); const all = o => typeof o === 'string' ? [o] : typeof o === 'function' ? [].concat(o('X', 5)).flat() : Object.values(o).flatMap(all);
    for (const [lang, label] of [['en', 'Language'], ['zh', '语言'], ['ja', '言語'], ['es', 'Idioma'], ['fr', 'Langue']]) {
      const p = await boot({}, { storage: { lang } });
      const select = p.$('tongue');
      check('单语标题 ' + lang, p.ev('T').language === label);
      const pairOff = Object.assign({}, p.pc.s, { targets: { speaker: false, pod: false }, activeReceivers: 0 });
      const hint = p.ev('face')(pairOff, {}).note[0];
      const expected = { zh: '点按音箱即可开启', en: 'Tap a speaker to enable it', ja: 'スピーカーをタップしてオンにします',
        es: 'Toca un altavoz para activarlo', fr: 'Touchez une enceinte pour l’activer' };
      check('两路关闭时说明怎样重新打开 ' + lang, hint === expected[lang], hint);
      check('当前语言不可重复选 ' + lang, [...select.children].filter(x => x.disabled && x.value === lang).length === 1);
      select.onchange();
      check('重复选择不重载 ' + lang, !p.win.reloaded);
    }
    const mixed = all(Object.assign({}, T2[1], { language: '', languages: [] })).filter(t => /[\u4e00-\u9fff]/.test(t)); check('英文里没有中文', !mixed.length, mixed);
  },
  async pages() {
    const p = await boot(ON); p.$('open').click(); await p.run(300); p.$('back').click(); p.$('back').click(); await p.run(300); check('返回连点两下不离开网站', !p.hist.left && !p.$('home').hidden);
    p.key(1, 'Enter'); await p.run(300); p.pc.mode = 'refuse'; await p.run(4000); check('详情页里断了：说一声，东西都按不动', p.$('pageName').textContent === '断了，正在接回来' && p.$('pods').closest('.group').inert, p.$('pageName').textContent); await p.run(12000); check('10 秒还没好：回去整屏说', !p.$('home').hidden && p.blank());
    const q = await boot(ON); q.pc.s.outputs = 5; q.key(0, 'Enter'); await q.run(2000); q.pc.s.outputs = []; q.pc.s.podVolume = 77; await q.run(3000); check('主机说了怪话，画错一次，之后照样更新', q.at(1) === 77, [q.at(1), q.win.errors.length]);
    const r = await boot({ phase: 'connecting' }); r.pc.mode = 'refuse'; await r.run(15000); r.$('first').click(); await r.run(600); check('正在再试：按钮里有小圆盘', r.$('first').querySelector('svg') && r.$('first').textContent === '正在连…', r.show()); r.pc.mode = 'ok'; await r.run(4000); check('断过又回来：照样能停', !r.blank() && r.$('go').textContent === '停下' && !r.$('go').disabled, r.show());
    const s = await boot(ON); s.pc.gate = () => ({ status: 500, json: { error: 'x' } }); await s.run(4000); check('电脑那头出了错：不说成「没有允许」', s.title() === '断了，正在接回来' && s.note() === '「书房」没回应', s.show());
  }
};
(async () => { for (const k of Object.keys(T)) if (!ONLY.length || ONLY.includes(k)) try { await T[k](); } catch (e) { check(k + ' 跑完', false, e.stack); } console.log(`对 ${good} 条，错 ${bad.length} 条`); process.exit(bad.length ? 1 : 0); })();
