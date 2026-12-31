// The disc: one slice per speaker. Out of time the slices slip sideways, in sync they are one disc.
// This file is the reference. SyncDisc.kt, SyncDisc.swift and SyncDisc.cs do the same sums, checked against kit/vectors.txt.
// Needs osc-tokens.js first.
'use strict';

/// One step of a damped spring, exact for any dt (seconds), so a slow screen ends up in the same place as a fast one
function oscSpring(x, v, to, dt, response, damping) {
  const w = 2 * Math.PI / response, d = x - to;
  if (damping < 1) {
    const q = w * Math.sqrt(1 - damping * damping), e = Math.exp(-damping * w * dt), c = Math.cos(q * dt), s = Math.sin(q * dt), b = (v + damping * w * d) / q;
    return [to + e * (d * c + b * s), e * ((b * q - damping * w * d) * c - (d * q + damping * w * b) * s)];
  }
  const b = v + w * d, e = Math.exp(-w * dt);
  return [to + (d + b * dt) * e, (b - w * (d + b * dt)) * e];
}

class SyncDisc {
  /// n: how many speakers. still: the reader asked for less motion
  constructor(n = 2, still = false) {
    this.still = still; this.time = 0; this.state = 'off'; this.since = 0;
    this.done = false;        // in sync: at least two are together
    this.pull = -1;           // when the slices started falling into step, -1 = not yet
    this.lead = null;         // the slice the others follow
    this.side = -1;           // where it stands before they do: -1 left, 1 right
    this.slices = []; for (let i = 0; i < n; i++) this.slices.push(this._slice(this._rest(i, n), 1, i ? 0 : 1));
    this.gap = OSC.slip.gapApart; this.gapV = 0; this.rows = 0; this.rowsV = 0; this.pan = 0; this.panV = 0;
    this.scale = 1; this.hit = 0; this.hitFrom = 0; this.hitTo = 0; this.hitAt = -1e9; this.breath = 0;
    this.level = 0;           // how loud it is right now, 0 to 1. Leave it at 0 when unknown
    this.onlock = null;       // called once, on the very frame the last slice meets the first one
    this.onjoin = null;       // called with i when a single slice has caught up with a disc that was in sync already
  }
  _rest(i, n) { const r = OSC.slip.rest[Math.min(n, OSC.slip.rest.length) - 1]; return r[i % r.length]; }
  /// x: sideways, share: of the height, alpha: 0 while it is not there yet, solid: 0 = only an outline, alarm: 1 = the color of failure, tone: 1 = the color of sync, bar: how far its bar is pushed, in px
  _slice(x, share, solid = 1) { return { x, v: 0, share, shareV: 0, alpha: share, solid, alarm: 0, tone: 0, bar: 0, off: 0, offV: 0, gone: false, bad: false, quiet: false, held: false, met: false }; }
  get live() { return this.slices.filter(s => !s.gone); }
  get good() { return this.slices.filter(s => !s.gone && !s.bad); }
  /// The color of the brightest slice, for a place that has room for one color only
  get tone() { return this.slices.reduce((a, s) => Math.max(a, s.tone), 0); }

  /// off: only the first one plays. seek: looking for the other side. knock: waiting for Allow. drift: connecting. lock: in sync.
  /// fault, i, j…: these are lost (none given: all of them). The others stay as they are: in sync if they were.
  /// Say what is, as often as you like. After fault 1 2, fault 2 means that 1 is back, and lock that both are
  set(state, ...lost) {
    const live = this.live, old = this.state;
    if (state === 'fault') {
      const all = !lost.length || lost.includes(-1); let news = state !== old;
      live.forEach((s, i) => { const bad = all || lost.includes(i); if (bad !== s.bad) { s.bad = bad; s.held = s.met = false; news = true; } });
      if (!news) return;
      if (old === 'lock' && this.pull < 0) this.pull = this.time; // it was about to happen: the ones that are there do it now
      if (state !== old) { this._apart(); this.since = this.time; this.state = state; }
      this.done = this.done && this.good.length > 1;
    } else if (state === old) return;
    else if (state === 'lock' && old === 'fault' && this.pull >= 0) { this.state = state; if (!this.done) this.pull = this.time; for (const s of live) if (s.bad) s.bad = s.held = s.met = false; }
    else {
      if (state !== 'drift' && state !== 'lock') this._apart();
      if (live.length) this.side = live[0].x + live[0].v * 0.12 > 0 ? 1 : -1; // the way it is going anyhow
      this.state = state; this.since = this.time; this.pull = -1; this.done = false; this.lead = null; for (const s of live) s.bad = s.held = s.met = false;
    }
    if (this.still) this._settle();
  }
  /// The same, but it stands there at once: for a page that opens while everything has been in sync for long. Nothing moves, nobody is told
  place(state, ...lost) { const a = this.onlock, b = this.onjoin; this.onlock = this.onjoin = null; this.set(state, ...lost); this._settle(); for (const s of this.slices) s.tone = this._color(s); this.onlock = a; this.onjoin = b; }
  /// A speaker joins at place i among those that are there: it comes in from the right, late, and falls into step.
  /// In sync, call it when the host says that the new one is in step; until then only its bar is there, and says so
  add(i = this.live.length) { const l = this.live, at = i < l.length ? this.slices.indexOf(l[Math.max(0, i)]) : this.slices.length; this.slices.splice(at, 0, this._slice(OSC.slip.enterFrom, 0)); if (this.still) this._settle(); }
  /// Speaker i leaves: its slice slides out to the right, the others close up. With nobody left to be in sync with, the disc is off
  remove(i) {
    const s = this.live[i]; if (!s) return; s.gone = true; const good = this.good.length, bad = this.live.length > good;
    if (good < 2) this.done = false;
    if (!bad && good < 2 && (this.state === 'fault' || this.state === 'lock' || this.state === 'drift')) this.set('off');
    else if (!bad && this.state === 'fault') this.set(this.pull >= 0 ? 'lock' : 'drift');
    if (this.still) this._settle();
  }
  /// As many speakers as this: more come in at the end, the last ones leave
  resize(n) { while (this.live.length < n) this.add(); while (this.live.length > n) this.remove(this.live.length - 1); }
  /// Speaker i is muted: its slice stays in its place, but without color, like its bar
  mute(i, on = true) { const s = this.live[i]; if (s) s.quiet = on; }
  /// Next song (1) gives way to the left, previous (-1) to the right, with the words. In sync everything moves at once
  nudge(dir) { if (!this.still) this.panV -= dir * OSC.slip.nudge; }

  /// Leaving the swing: every bar goes on from where it is, as fast as it was
  _apart() { for (const s of this.slices) { s.offV += (s.v * this.rows + s.x * this.rowsV) * OSC.slip.row; s.off = s.bar; } this.rows = this.rowsV = 0; }
  _target(s, i, n) {
    const t = this.time - this.since, S = OSC.slip, rest = this._rest(i, n), last = n > 1 && i === n - 1;
    switch (this.state) {
      case 'seek': return last ? S.seekSwing * Math.cos(2 * Math.PI * t / S.seekPeriod) : rest;
      case 'knock': { const p = t % S.knockPeriod; return last && S.knockAt.some(a => p >= a && p < a + S.knockFor) ? S.knockTo : rest; }
      case 'drift': return S.driftSwing * Math.sign(rest) * Math.cos(2 * Math.PI * t / S.period[i % S.period.length]);
      case 'lock': return n < 2 ? 0 : S.driftSwing * this.side * (i ? -S.wind[(i - 1) % S.wind.length] : 1); // before they fall into step: the first on one side, the others on the other
      case 'fault': return S.fault * ((s.bad ? 1 : 0) - (n - this.good.length) / n); // the picture as a whole stays in the middle
      default: return rest;
    }
  }
  /// Not playing along, not found yet, or lost: only its outline
  _solid(s, i, n) { return s.bad || this.state === 'off' && i > 0 || this.state === 'seek' && n > 1 && i === n - 1 ? 0 : 1; }
  _color(s) { return this.done && !s.bad && !s.gone && !s.quiet && (s.met || s === this.lead) ? 1 : 0; }
  _swell(to) { this.hitFrom = this.hit; this.hitTo = to; this.hitAt = this.time; }

  /// No swinging, no springs: everything goes where it would come to rest
  _settle() {
    const l = this.slices = this.live, n = l.length, was = this.done, lock = this.state === 'lock', came = []; if (lock && this.pull < 0) this.pull = this.time;
    const pulled = this.pull >= 0; if (!pulled || !this.lead || this.lead.gone || this.lead.bad) this.lead = pulled && this.good[0] || null; this.done = pulled && this.good.length > 1;
    l.forEach((s, i) => { if (was && this.done && !s.bad && !s.met && s !== this.lead) came.push(i); s.held = s.met = pulled && !s.bad; s.x = lock ? 0 : this.state === 'fault' ? this._target(s, i, n) : this._rest(i, n); s.v = s.shareV = s.off = s.offV = s.bar = 0; s.share = s.alpha = 1; s.solid = this._solid(s, i, n); s.alarm = s.bad ? 1 : 0; });
    this.gap = this.done ? OSC.slip.gapLocked : OSC.slip.gapApart; this.gapV = this.rows = this.rowsV = this.pan = this.panV = this.hit = this.breath = 0; this.hitAt = -1e9; this.scale = 1;
    if (this.done && !was) { if (this.onlock) this.onlock(); } else if (this.onjoin) for (const i of came) this.onjoin(i);
  }

  /// Move on by ms. Call once per frame
  step(ms) {
    ms = Math.min(ms, 64); this.time += ms;
    const dt = ms / 1000, S = OSC.slip, P = OSC.spring, Q = OSC.duration.quick, go = (a, b, over) => a + Math.max(-ms / over, Math.min(ms / over, b - a));
    const light = () => { for (const s of this.slices) { const c = this._color(s); s.tone = go(s.tone, c, c && !this.still ? S.lightUp : Q); } }; if (this.still) return light();
    const live = this.live, n = live.length, t = this.time - this.since, soft = this.state === 'knock' ? P.touch : P.follow, lock = this.state === 'lock';

    // The first slice leads. It swings out to one side, the others to the other, then they fall into step with it one by one
    if (this.lead && (this.lead.gone || this.lead.bad)) this.lead = null;
    if (lock && this.pull < 0 && (n < 2 || t >= S.windUp)) this.pull = this.time;
    const pulled = this.pull >= 0; if (pulled && !this.lead) this.lead = live.find(s => s.met && !s.bad) || live.find(s => !s.bad) || null;
    const first = pulled ? this.lead : null, x0 = first ? first.x : 0, v0 = first ? first.v : 0; let waiting = 0;
    if (first) [first.x, first.v] = oscSpring(first.x, first.v, lock ? 0 : this._target(first, live.indexOf(first), n), dt, ...(lock ? P.settle : P.follow));
    for (const s of this.slices) {
      const i = live.indexOf(s);
      if (s.gone) { [s.x, s.v] = oscSpring(s.x, s.v, S.enterFrom, dt, ...P.follow); s.alpha = go(s.alpha, 0, Q); }
      else {
        if (s !== first) {
          if (first && !s.held && !s.bad && this.time - this.pull >= (this.done ? 0 : i - 1) * S.stagger) s.held = true;
          if (s.held) {
            const r0 = s.x - x0, [r, rv] = oscSpring(r0, s.v - v0, 0, dt, ...P.lock); s.x = first.x + r; s.v = first.v + rv;
            if (!s.met) { if (r0 * r > 0 && Math.abs(r) > S.met) waiting++; else { s.met = true; if (this.done) { this._swell(S.hitJoin); if (this.onjoin) this.onjoin(i); } } }
          } else {
            if (!s.bad) waiting++; const late = this.state === 'off' && t < i * S.stagger;
            [s.x, s.v] = oscSpring(s.x, s.v, late ? s.x : this._target(s, i, n), dt, ...soft);
          }
        }
        s.alpha = go(s.alpha, 1, Q); s.solid = go(s.solid, this._solid(s, i, n), Q);
      }
      [s.share, s.shareV] = oscSpring(s.share, s.shareV, s.gone ? 0 : 1, dt, ...P.follow); s.alarm = go(s.alarm, s.bad ? 1 : 0, Q);
    }
    if (pulled && !this.done && !waiting && this.good.length > 1) { this.done = true; this._swell(1); if (this.onlock) this.onlock(); }
    this.slices = this.slices.filter(s => !(s.gone && s.share < 0.01)); light();
    [this.gap, this.gapV] = oscSpring(this.gap, this.gapV, this.done ? S.gapLocked : S.gapApart, dt, ...P.lock);
    // Bars and slices move as one while they swing
    if (lock || this.state === 'drift') [this.rows, this.rowsV] = oscSpring(this.rows, this.rowsV, 1, dt, ...P.follow);
    for (const s of this.slices) { [s.off, s.offV] = oscSpring(s.off, s.offV, 0, dt, ...P.follow); s.bar = s.x * this.rows * S.row + s.off; }
    [this.pan, this.panV] = oscSpring(this.pan, this.panV, 0, dt, ...P.touch);
    const loud = this._loud; this.breath = go(this.breath, loud, loud > this.breath ? S.breathUp : S.breathDown);
    const h = this.time - this.hitAt, out = u => 1 - Math.pow(1 - u, 3); this.hit = h < S.hitUp ? this.hitFrom + (this.hitTo - this.hitFrom) * out(h / S.hitUp) : h < S.hitUp + S.hitDown ? this.hitTo * (1 - out((h - S.hitUp) / S.hitDown)) : 0;
    this.scale = 1 + (S.hitScale - 1) * this.hit + S.breath * this.breath;
  }
  get _loud() { return this.slices.some(s => this._color(s)) ? this.level : 0; }

  /// How far bar i in the list is pushed sideways, in px
  row(i) { const s = this.live[i]; return s ? s.bar : 0; }
  /// How far bar i has taken on the color of sync, 0 to 1. Mix the bar's colors with it and it lights up in the same frame as its slice
  lit(i) { const s = this.live[i]; return s ? s.tone : 0; }

  /// Nothing moves and nothing will until someone calls set, add, remove, mute, nudge or changes level: stop drawing
  get asleep() {
    const near = (a, b) => Math.abs(a - b) < 5e-4, S = OSC.slip, l = this.live, n = l.length, lock = this.state === 'lock';
    if (!this.slices.every(s => near(s.tone, this._color(s)))) return false; if (this.still) return true;
    if (n > 1 && (this.state === 'seek' || this.state === 'knock' || this.state === 'drift') || (lock || this.pull >= 0) && !this.done && this.good.length > 1) return false;
    return this.slices.length === n && near(this.breath, this._loud) && this.hit === 0 && this.time - this.hitAt > S.hitUp + S.hitDown && near(this.pan, 0) && near(this.panV, 0) && near(this.gap, this.done ? S.gapLocked : S.gapApart) && near(this.gapV, 0) && near(this.rowsV, 0)
      && l.every((s, i) => near(s.v, 0) && near(s.x, lock ? 0 : this._target(s, i, n)) && near(s.share, 1) && near(s.shareV, 0) && near(s.alpha, 1) && near(s.solid, this._solid(s, i, n)) && near(s.alarm, s.bad ? 1 : 0) && near(s.off, 0) && near(s.offV, 0));
  }

  /// The cut between two slices in px. Never thinner than a visible line while they are apart; in sync it is a hair, and in a tiny disc gone
  cut(d) { const S = OSC.slip, apart = Math.max(0, Math.min(1, (this.gap - S.gapLocked) / (S.gapApart - S.gapLocked))); return Math.max(S.gapMin * apart, this.gap * d, 0); }

  /// The slices as SVG paths around (0, 0) for a disc of diameter d. d: filled, line: its outline, drawn inside the edge with a stroke of the given width
  paths(d) {
    const R = d / 2, l = this.slices, sum = l.reduce((a, s) => a + s.share, 0) || 1, g = this.cut(d) / 2, w = Math.max(OSC.slip.outlineMin, OSC.slip.outline * d), f = v => +v.toFixed(3); let y = -R;
    const shape = (dx, r, y0, y1) => { const at = y => Math.sqrt(Math.max(0, r * r - y * y)), x0 = at(y0), x1 = at(y1), q = f(r); return y1 <= y0 ? '' : `M${f(dx - x0)} ${f(y0)}L${f(dx + x0)} ${f(y0)}A${q} ${q} 0 0 1 ${f(dx + x1)} ${f(y1)}L${f(dx - x1)} ${f(y1)}A${q} ${q} 0 0 1 ${f(dx - x0)} ${f(y0)}Z`; };
    return l.map((s, i) => { const y0 = i ? y + g : y; y += 2 * R * s.share / sum; const y1 = i < l.length - 1 ? y - g : y, dx = (s.x + this.pan) * d; return { d: shape(dx, R, y0, y1), line: s.solid < 1 ? shape(dx, R - w / 2, y0 + w / 2, y1 - w / 2) : '', width: w, alpha: s.alpha, solid: s.solid, alarm: s.alarm, tone: s.tone }; });
  }
}
if (typeof module !== 'undefined') module.exports = { SyncDisc, oscSpring };
