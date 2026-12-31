// Puts SyncDisc on the page. discView(svgElement, disc, diameter) and barView(barElement, disc, i) return functions that draw the current moment.
// runDisc(disc, ...draw) moves it with the screen, sleeps when nothing moves and wakes when the disc is told something.
'use strict';
function discView(svg, disc, d) {
  const NS = 'http://www.w3.org/2000/svg', mix = (a, b, t) => t <= 0 ? a : t >= 1 ? b : `color-mix(in srgb, ${b} ${(t * 100).toFixed(1)}%, ${a})`;
  svg.setAttribute('viewBox', `${-d / 2} ${-d / 2} ${d} ${d}`); svg.setAttribute('width', d); svg.setAttribute('height', d); svg.classList.add('osc-disc'); svg.setAttribute('aria-hidden', 'true');
  return () => {
    const p = disc.paths(d); while (svg.childElementCount < p.length * 2) svg.append(document.createElementNS(NS, 'path')); while (svg.childElementCount > p.length * 2) svg.lastChild.remove();
    p.forEach((s, i) => {
      const color = mix(mix('var(--osc-rest)', 'var(--osc-sync)', s.tone), 'var(--osc-alert)', s.alarm), a = svg.children[i * 2], b = svg.children[i * 2 + 1];
      a.setAttribute('d', s.d); a.style.fill = color; a.style.opacity = s.alpha * s.solid; b.setAttribute('d', s.line); b.style.fill = 'none'; b.style.stroke = color; b.style.strokeWidth = s.width; b.style.opacity = s.line ? s.alpha : 0;
    });
    svg.style.transform = disc.scale === 1 ? '' : `scale(${disc.scale.toFixed(4)})`;
  };
}
/// Keeps a bar in step with slice i of the disc: how far it is pushed, and its color. i may be a function when speakers come and go
function barView(bar, disc, i) {
  bar.classList.add('live'); let x, t;
  return () => { const k = typeof i === 'function' ? i() : i, r = Math.abs(disc.row(k)) < 0.01 ? 0 : disc.row(k), l = disc.lit(k); if (r !== x) { x = r; bar.style.transform = r ? `translateX(${r.toFixed(2)}px)` : ''; } if (l !== t) { t = l; bar.style.setProperty('--lit', l.toFixed(3)); } };
}
/// Call after a bar has changed its volume or its words: opens the edge where it passes behind the name, and hides the limit where the edge touches it
function edgeBehind(bar) {
  const w = bar.querySelector('.who'), r = bar.getBoundingClientRect(), x = r.width * parseFloat(getComputedStyle(bar).getPropertyValue('--value')) / 100; let hit = false, high = 0;
  for (const s of w.children) { const g = document.createRange(); g.selectNodeContents(s); const q = g.getBoundingClientRect(); high += q.height; if (x > q.left - r.left - 6 && x < q.right - r.left + 6) hit = true; }
  bar.style.setProperty('--words', `${high / 2 + 1}px`); bar.classList.toggle('behind', hit);
  const l = bar.querySelector('.limit'); bar.classList.toggle('near', !!l && Math.abs(r.width * parseFloat(l.style.getPropertyValue('--limit')) / 100 - x) < 5);
}
function runDisc(disc, ...draw) {
  let last = 0, on = false; const all = () => draw.forEach(f => f());
  const tick = now => { disc.step(last ? now - last : 1000 / 60); last = now; all(); if (disc.asleep || document.hidden) { on = false; last = 0; } else requestAnimationFrame(tick); };
  disc.wake = () => { if (!on) { on = true; requestAnimationFrame(tick); } };
  for (const f of ['set', 'place', 'add', 'remove', 'resize', 'mute', 'nudge']) { const was = disc[f]; disc[f] = (...a) => { was.apply(disc, a); disc.wake(); }; }
  let level = disc.level; Object.defineProperty(disc, 'level', { get: () => level, set: v => { level = v; disc.wake(); } });
  document.addEventListener('visibilitychange', () => { if (!document.hidden) disc.wake(); }); all(); disc.wake();
}
/// The key for a seam, as HTML: <div class="osc-bars" data-linked>bar, oscSeam(...), bar</div>. To open or close it change aria-pressed on every key and data-linked on the whole
const oscSeam = (linked, label) => { const [, a, b] = OSC_ICONS.unlink[1].split('M'), line = (c, d) => `<path class="${c}" d="${d}" fill="none" stroke="currentColor" stroke-width="1.75"/>`; return `<div class="osc-seam"><button class="osc-clasp" aria-pressed="${!!linked}" aria-label="${label}" title="${label}"><svg class="osc-icon" viewBox="0 0 24 24" aria-hidden="true">${line('up', 'M' + a)}${line('down', 'M' + b)}${line('pin', 'M12 7.8V16.2')}</svg></button></div>`; };
/// Several volumes that move together, all by the same amount, so the difference one has set stays. One that is quieter goes down to nothing and waits there; when the others come back up it follows at its old distance.
/// They all stop where the first of them has to: at 100, or at the limit of the computer's speakers. Leave out what is muted or lost. The same in every language, see kit/test/together.txt
class Together {
  /// volumes, and how far each may go right now: its limit while it is below it, otherwise 100
  constructor(volumes, tops) { this.want = [...volumes]; this.tops = tops || volumes.map(() => 100); }
  /// Someone changed only this one
  set(i, v) { this.want[i] = v; }
  /// A finger takes hold of this one: it starts from what it shows
  grab(i) { this.want[i] = Math.max(0, this.want[i]); }
  /// That finger wants it here. Gives back what each of them shows now
  move(i, to) { const room = Math.min(...this.want.map((w, j) => this.tops[j] - w)), d = Math.max(-this.want[i], Math.min(room, to - this.want[i])); this.want = this.want.map(w => w + d); return this.shown; }
  get shown() { return this.want.map(w => Math.round(Math.max(0, w))); }
}
