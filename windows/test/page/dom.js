// 一个小的假浏览器，时钟是假的，刚够跑 remote.html 的脚本：一分钟的断网，零点几秒就跑完。用法见 page.js。
'use strict';
const vm = require('vm'), fs = require('fs');

class Clock {
  constructor() { this.now = 1766545200000; this.q = []; this.n = 0; }
  set(f, ms, args) { const t = { id: ++this.n, at: this.now + Math.max(0, ms || 0), f, args: args || [] }; this.q.push(t); return t.id; }
  clear(id) { this.q = this.q.filter(t => t.id !== id); }
  async flush() { for (let i = 0; i < 6; i++) await new Promise(r => setImmediate(r)); }
  async run(ms) {
    const end = this.now + ms; await this.flush();
    for (;;) {
      let best = null; for (const t of this.q) if (t.at <= end && (!best || t.at < best.at || t.at === best.at && t.id < best.id)) best = t;
      if (!best) break; this.q.splice(this.q.indexOf(best), 1); this.now = Math.max(this.now, best.at); best.f(...best.args); await this.flush();
    }
    this.now = end; await this.flush();
  }
}

class Ev { constructor(type, o = {}) { Object.assign(this, { type, bubbles: true, defaultPrevented: false, button: 0, pointerId: 1, isPrimary: true, clientX: 0, clientY: 0 }, o); } preventDefault() { this.defaultPrevented = true; } stopPropagation() { this.stopped = true; } }

class Target {
  constructor() { this.l = {}; }
  addEventListener(t, f, o) { const k = o && o.capture ? '!' + t : t; (this.l[k] = this.l[k] || []).push(f); }
  removeEventListener(t, f) { this.l[t] = (this.l[t] || []).filter(x => x !== f); }
  fire(e) { for (const f of (this.l[e.type] || []).slice()) f.call(this, e); const h = this['on' + e.type]; if (typeof h === 'function') h.call(this, e); }
}
class Node extends Target {
  constructor(d) { super(); this.ownerDocument = d; this.parentNode = null; this.childNodes = []; }
  get children() { return this.childNodes.filter(c => c instanceof Element); }
  get childElementCount() { return this.children.length; }
  get firstChild() { return this.childNodes[0] || null; } get lastChild() { return this.childNodes[this.childNodes.length - 1] || null; }
  append(...xs) { for (let x of xs) { if (typeof x === 'string') x = new Text(this.ownerDocument, x); if (x.parentNode) x.remove(); x.parentNode = this; this.childNodes.push(x); } }
  prepend(x) { const l = this.childNodes; this.append(x); l.unshift(l.pop()); }
  replaceChildren(...xs) { for (const c of this.childNodes) c.parentNode = null; this.childNodes = []; this.append(...xs); this.ownerDocument.note(this); }
  remove() { if (!this.parentNode) return; const p = this.parentNode; p.childNodes.splice(p.childNodes.indexOf(this), 1); this.parentNode = null; }
  get textContent() { return this.childNodes.map(c => c.textContent).join(''); }
  set textContent(v) { this.childNodes = []; v = String(v == null ? '' : v); if (v) this.append(new Text(this.ownerDocument, v)); this.ownerDocument.note(this); }
  dispatchEvent(e) { e.target = e.target || this; for (const f of this.ownerDocument.win.l['!' + e.type] || []) f.call(this.ownerDocument.win, e); for (let n = this; n; n = n.parentNode) { e.currentTarget = n; n.fire(e); if (!e.bubbles || e.stopped) return !e.defaultPrevented; } this.ownerDocument.win.fire(e); return !e.defaultPrevented; }
}
class Text extends Node { constructor(d, s) { super(d); this.data = s; } get textContent() { return this.data; } set textContent(v) { this.data = v; } }
class Style {
  constructor(el) { this.m = {}; const me = this; return new Proxy(this, { get(t, k) { if (k in t) return t[k]; return t.m[k] === undefined ? '' : t.m[k]; }, set(t, k, v) { if (k === 'm') { t.m = v; return true; } t.m[k] = String(v); return true; } }); }
  setProperty(k, v) { this.m[k] = String(v); } getPropertyValue(k) { return this.m[k] || ''; }
}
class Element extends Node {
  constructor(d, tag) { super(d); this.tagName = tag.toUpperCase(); this.attrs = {}; this.style = new Style(this); this._disabled = false; const me = this;
    this.dataset = new Proxy({}, { get(t, k) { return typeof k === 'string' ? me.attrs['data-' + k.replace(/[A-Z]/g, c => '-' + c.toLowerCase())] : undefined; }, set(t, k, v) { me.attrs['data-' + k.replace(/[A-Z]/g, c => '-' + c.toLowerCase())] = String(v); return true; }, deleteProperty(t, k) { delete me.attrs['data-' + k]; return true; } });
    this.classList = { contains: c => me.cls().includes(c), add: c => { if (!me.cls().includes(c)) me.attrs.class = [...me.cls(), c].join(' '); }, remove: c => { me.attrs.class = me.cls().filter(x => x !== c).join(' '); }, toggle: (c, on) => { const want = on === undefined ? !me.cls().includes(c) : !!on; want ? me.classList.add(c) : me.classList.remove(c); return want; } };
  }
  cls() { return (this.attrs.class || '').split(/\s+/).filter(Boolean); }
  get id() { return this.attrs.id || ''; } set id(v) { this.attrs.id = v; }
  get className() { return this.attrs.class || ''; } set className(v) { this.attrs.class = v; }
  get hidden() { return 'hidden' in this.attrs; } set hidden(v) { if (v) this.attrs.hidden = ''; else delete this.attrs.hidden; this.ownerDocument.note(this); }
  get disabled() { return 'disabled' in this.attrs; } set disabled(v) { if (v) this.attrs.disabled = ''; else delete this.attrs.disabled; }
  get content() { return this.attrs.content; } set content(v) { this.attrs.content = v; }
  get inert() { return 'inert' in this.attrs; } set inert(v) { if (v) this.attrs.inert = ''; else delete this.attrs.inert; }
  closest(s) { for (let n = this; n instanceof Element; n = n.parentNode) if (n.match(s)) return n; return null; } removeAttribute(k) { delete this.attrs[k]; }
  setAttribute(k, v) { this.attrs[k] = String(v); } toggleAttribute(k, on) { if (on) this.attrs[k] = ''; else delete this.attrs[k]; } getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; }
  set innerHTML(h) { this.childNodes = []; parse(this.ownerDocument, h, this); this.ownerDocument.note(this); }
  match(s) { // one compound selector
    const re = /([a-zA-Z][\w-]*)|#([\w-]+)|\.([\w-]+)|\[([\w-]+)(?:=([\w-]+))?\]/g; let m, ok = true; while ((m = re.exec(s))) { if (m[1]) ok = ok && this.tagName.toLowerCase() === m[1].toLowerCase(); if (m[2]) ok = ok && this.id === m[2]; if (m[3]) ok = ok && this.classList.contains(m[3]); if (m[4]) ok = ok && m[4] in this.attrs && (m[5] === undefined || this.attrs[m[4]] === m[5]); } return ok;
  }
  *walk() { for (const c of this.children) { yield c; yield* c.walk(); } }
  querySelectorAll(s) { return [...this.walk()].filter(e => e.match(s)); } querySelector(s) { return this.querySelectorAll(s)[0] || null; }
  get offsetWidth() { return this.shown() ? 350 : 0; }
  shown() { for (let n = this; n; n = n.parentNode) { if (n.hidden) return false; if (n.id === 'controls' && n.parentNode && n.parentNode.classList && n.parentNode.classList.contains('blank')) return false; if (n.id === 'actions' && n.parentNode && n.parentNode.classList && !n.parentNode.classList.contains('blank')) return false; } return true; }
  getBoundingClientRect() { if (this.cls().includes('osc-icon')) return { x: 94, y: 24, left: 94, top: 24, right: 110, bottom: 40, width: 16, height: 16 }; const w = this.shown() ? 350 : 0; return { x: 0, y: 0, left: 0, top: 0, right: w, bottom: w ? 64 : 0, width: w, height: w ? 64 : 0 }; }
  setPointerCapture() { } focus(o) { if (this.shown()) this.ownerDocument.activeElement = this; else this.ownerDocument.lostFocus = this; }
  click() { if (this.disabled || this.closest('[inert]')) return; this.dispatchEvent(new Ev('click', { detail: 1 })); }
  animate(frames, opt) {
    const w = this.ownerDocument.win; if (!w.LINEAR && /^\s*linear\(/.test(opt.easing || '')) throw new TypeError(`Failed to execute 'animate' on 'Element': '${opt.easing.slice(0, 20)}…' is not a valid value for easing`);
    w.anims.push({ at: w.clock.now, el: this.id || this.className, frames, opt }); return { finished: new Promise(r => w.clock.set(r, opt.duration)) };
  }
}
const VOID = /^(meta|link|br|img|input|hr|path)$/i;
function parse(d, h, into) {
  const re = /<!--[\s\S]*?-->|<\/([a-zA-Z][\w-]*)\s*>|<([a-zA-Z][\w-]*)((?:\s+[^\s=>\/]+(?:="[^"]*")?)*)\s*(\/?)>|([^<]+)/g; let m, at = into;
  while ((m = re.exec(h))) { if (m[1]) { let n = at; while (n && n !== into && n.tagName.toLowerCase() !== m[1].toLowerCase()) n = n.parentNode; if (n && n !== into) at = n.parentNode; }
    else if (m[2]) { const e = new Element(d, m[2]); (m[3] || '').replace(/([^\s=]+)(?:="([^"]*)")?/g, (_, k, v) => { e.attrs[k] = v === undefined ? '' : v; }); at.append(e); if (!m[4] && !VOID.test(m[2])) at = e; }
    else if (m[5] && m[5].trim()) at.append(new Text(d, m[5])); }
}

/// opt: { fine, short, calm, linear, lang, ua, fetch(url, init, clock) -> Promise<{status, json}>, storage, hash }
function open(opt = {}) {
  const html = fs.readFileSync(opt.page, 'utf8'), clock = opt.clock || new Clock(), win = new Target(); win.clock = clock; win.anims = []; win.LINEAR = opt.linear !== false; win.errors = [];
  const doc = new Node(null); doc.ownerDocument = doc; doc.win = win; doc.note = () => { }; doc.hidden = !!opt.hidden; doc.activeElement = null; doc.title = '';
  const root = new Element(doc, 'html'), head = new Element(doc, 'head'), body = new Element(doc, 'body'); body.attrs.class = 'osc'; doc.append(root); root.append(head, body); const theme = new Element(doc, 'meta'); theme.attrs.name = 'theme-color'; head.append(theme);
  parse(doc, html.slice(html.indexOf('<body class="osc">') + 18, html.indexOf('<script>')), body);
  Object.assign(doc, { documentElement: root, body, getElementById: id => { for (const e of root.walk()) if (e.id === id) return e; return null; }, createElement: t => new Element(doc, t), createElementNS: (n, t) => new Element(doc, t), createTextNode: s => new Text(doc, s), createRange: () => ({ selectNodeContents() { }, getBoundingClientRect: () => ({ left: 20, right: 100, height: 20, width: 80 }) }), querySelectorAll: s => root.querySelectorAll(s), querySelector: s => root.querySelector(s) });
  const css = html.slice(html.indexOf('<style>'), html.indexOf('</style>')), tok = {}; for (const m of css.matchAll(/(--osc-[\w-]+):\s*([^;]+);/g)) if (!(m[1] in tok)) tok[m[1]] = m[2];
  const mq = {}; const media = q => mq[q] = mq[q] || Object.assign(new Target(), { matches: /reduced-motion/.test(q) ? !!opt.calm : /pointer: fine/.test(q) ? !!opt.fine : /max-height/.test(q) ? !!opt.short : false });
  const hist = { stack: [{ state: opt.histState === undefined ? null : opt.histState }], i: 0, left: false, get state() { return this.stack[this.i].state; }, pushState(s) { this.stack.length = this.i + 1; this.stack.push({ state: s }); this.i++; }, replaceState(s) { this.stack[this.i] = { state: s }; }, back() { clock.set(() => { if (this.i === 0) { this.left = true; return; } this.i--; win.fire(new Ev('popstate', { state: this.state })); }, 5); }, forward() { clock.set(() => { if (this.i < this.stack.length - 1) { this.i++; win.fire(new Ev('popstate', { state: this.state })); } }, 5); } };
  const store = opt.storage || {}; const g = {
    window: null, document: doc, navigator: { language: opt.lang || 'zh-CN', userAgent: opt.ua || 'Mozilla/5.0 (Linux; Android 10; K) Chrome/120', maxTouchPoints: 5, vibrate: n => { win.buzz = (win.buzz || 0) + 1; }, userActivation: { hasBeenActive: true } },
    location: { hash: opt.hash || '', pathname: '/', reload() { win.reloaded = (win.reloaded || 0) + 1; } }, history: hist, localStorage: { getItem: k => k in store ? store[k] : null, setItem: (k, v) => { store[k] = String(v); } }, crypto: require('crypto').webcrypto, matchMedia: media,
    getComputedStyle: el => ({ backgroundColor: 'rgb(240, 241, 239)', getPropertyValue: k => { for (let n = el; n && n.style; n = n.parentNode) if (n.style.getPropertyValue(k)) return n.style.getPropertyValue(k); return tok[k] || ''; } }),
    addEventListener: (t, f) => win.addEventListener(t, f), scrollTo() { }, innerHeight: 844, requestAnimationFrame: f => { const go = () => { if (doc.hidden) { clock.set(go, 50); return; } f(clock.now); }; return clock.set(go, 1000 / 60); },
    setTimeout: (f, ms, ...a) => clock.set(f, ms, a), clearTimeout: id => clock.clear(id), setInterval: (f, ms) => { const go = () => { clock.set(go, ms); try { f(); } catch (e) { win.errors.push(e); } }; clock.set(go, ms); }, AbortController, console, Promise, Math, JSON, Uint8Array, Array, Object, String, Number, encodeURIComponent, decodeURIComponent, parseFloat, parseInt, Error, TypeError, RegExp, Map, Set, Symbol, Proxy, isNaN
  };
  class FakeDate extends Date { constructor(...a) { a.length ? super(...a) : super(clock.now); } static now() { return clock.now; } } g.Date = FakeDate;
  g.fetch = (url, init) => { const t0 = clock.now; return new Promise((res, rej) => { if (init.signal) init.signal.addEventListener('abort', () => rej(Object.assign(new Error('aborted'), { name: 'AbortError' }))); Promise.resolve().then(() => opt.fetch(url, init, clock)).then(r => res({ status: r.status, json: async () => r.json }), rej); }); };
  g.window = g; const ctx = vm.createContext(g); const src = html.slice(html.indexOf('<script>') + 8, html.indexOf('</script>'));
  process.removeAllListeners('unhandledRejection'); process.on('unhandledRejection', e => { win.errors.push(e); }); g.console = Object.assign({}, console, { error: e => { win.errors.push(e); } });
  vm.runInContext(src, ctx, { filename: 'remote.js' });
  const $ = id => doc.getElementById(id);
  return { clock, win, doc, $, hist, ctx, media, ev: s => vm.runInContext(s, ctx), Ev, bars: () => doc.querySelectorAll('.osc-bar'),
    show() { const h = !$('home').hidden, p = !$('page').hidden; const b = i => { const e = this.bars()[i]; return `[${e.querySelector('.name').textContent}|${e.dataset.state || ''}${e.classList.contains('out') ? 'OUT' : ''}|值${e.style.getPropertyValue('--value')}|右「${e.querySelector('output').textContent}」${e.querySelector('output').children.length ? '图标' : ''}]`; };
      return `${h ? '主屏' : ''}${p ? '页:' + $('pageName').textContent : ''}${$('home').classList.contains('blank') ? '(整屏)' : ''} 「${$('title').textContent}」/「${$('note').hidden ? '' : $('note').textContent}」${$('code').hidden ? '' : ' 码' + $('code').textContent} 盘=${this.ev('disc.state')}${this.ev('disc.done') ? '✓' : ''} 按钮=${$('home').classList.contains('blank') ? [$('first'), $('second')].filter(x => !x.hidden).map(x => x.textContent).join('｜') : $('go').textContent + ($('go').disabled ? '(禁)' : '')} ${b(0)}${b(1)}${$('toast').hidden ? '' : ' 提示:' + $('toast').textContent}`; } };
}
module.exports = { open, Clock, Ev };
