// Spotlight (mojoui.overlays): one stop of a walkthrough. The screen is dark but for the views its options name, its card
// sits beside them, and labelled connectors join them. The dark is one SVG that outlives the app's swaps (so the light
// glides from stop to stop): a path with a hole for each lit view. A hole isn't painted, so it takes no clicks: what's lit
// works as ever, what's dark can't be clicked.
(() => {
  const NS = 'http://www.w3.org/2000/svg', GAP = 16, PAD = 4, EDGE = 12, GLIDE = 460;
  const calm = matchMedia('(prefers-reduced-motion: reduce)');
  const make = (name, attrs, parent) => { const e = document.createElementNS(NS, name); for (const k in attrs) e.setAttribute(k, attrs[k]); if (parent) parent.appendChild(e); return e; };
  let veil = null, dark = null, rings = null, wires = null;
  let key = '', held = false, from = [], now = [], began = 0, frame = 0, seen = null, last = '', still = 0, lights = [];

  const stop = () => { const all = document.querySelectorAll('.spotlight'); return all[all.length - 1] || null; };
  const named = el => { const out = { lit: [], keep: [], wire: [] };
    for (const o of JSON.parse(el.dataset.spot || '[]')) { const at = o.indexOf(':'); (out[o.slice(0, at)] || []).push(o.slice(at + 1)); } return out; };
  // the view with a tag: the first that takes room (a tab not shown has its tools in the page too)
  const view = tag => [...document.querySelectorAll(`[data-tag="${CSS.escape(tag)}"]`)].find(e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0; }) || null;
  const phone = () => innerWidth < 720;
  const scroller = e => { for (let p = e.parentElement; p && p !== document.body; p = p.parentElement) {
    if (/(auto|scroll)/.test(getComputedStyle(p).overflowY)) return p; } return null; };

  // where a view shows (what its scrolling parents and the window leave of it), and the room around the card and the kept views
  const shown = (e, floor) => {
    const r = e.getBoundingClientRect(); let l = r.left - PAD, t = r.top - PAD, R = r.right + PAD, b = r.bottom + PAD;
    for (let p = scroller(e); p; p = scroller(p)) { const c = p.getBoundingClientRect(); l = Math.max(l, c.left); t = Math.max(t, c.top); R = Math.min(R, c.right); b = Math.min(b, c.bottom); }
    l = Math.max(l, 2); t = Math.max(t, 2); R = Math.min(R, innerWidth - 2); b = Math.min(b, floor);
    return R - l > 4 && b - t > 4 ? { l, t, r: R, b } : null;
  };
  const meet = (a, b) => Math.max(0, Math.min(a.r, b.r) - Math.max(a.l, b.l)) * Math.max(0, Math.min(a.b, b.b) - Math.max(a.t, b.t));
  const point = r => ({ l: (r.l + r.r) / 2, r: (r.l + r.r) / 2, t: (r.t + r.b) / 2, b: (r.t + r.b) / 2 });
  const mix = (a, b, k) => ({ l: a.l + (b.l - a.l) * k, t: a.t + (b.t - a.t) * k, r: a.r + (b.r - a.r) * k, b: a.b + (b.b - a.b) * k });
  const box = r => { const w = r.r - r.l, h = r.b - r.t; if (w < 1 || h < 1) return ''; const c = Math.min(16, w / 2, h / 2);
    return `M${r.l + c} ${r.t}H${r.r - c}a${c} ${c} 0 0 1 ${c} ${c}V${r.b - c}a${c} ${c} 0 0 1 ${-c} ${c}H${r.l + c}a${c} ${c} 0 0 1 ${-c} ${-c}V${r.t + c}a${c} ${c} 0 0 1 ${c} ${-c}Z`; };

  // The card: beside the light where it covers none of it, else where it covers least; on a phone along the bottom edge.
  const put = (el, lit, top) => {
    const root = document.documentElement.style, w = el.offsetWidth, h = el.offsetHeight;
    let x = (innerWidth - w) / 2, y = Math.max(top, (innerHeight - h) / 2 - 20);
    if (phone()) { x = (innerWidth - w) / 2; y = lit.length ? innerHeight - h - 8 : y; }
    else if (lit.length) {
      const u = { l: Math.min(...lit.map(r => r.l)), t: Math.min(...lit.map(r => r.t)), r: Math.max(...lit.map(r => r.r)), b: Math.max(...lit.map(r => r.b)) };
      const ys = [u.t, (u.t + u.b - h) / 2, u.b - h], xs = [(u.l + u.r - w) / 2, u.l, u.r - w], tries = [];
      for (const v of ys) tries.push([u.r + GAP, v]);
      for (const v of ys) tries.push([u.l - GAP - w, v]);
      for (const v of xs) tries.push([v, u.b + GAP]);
      for (const v of xs) tries.push([v, u.t - GAP - h]);
      for (const a of [EDGE, innerWidth - w - EDGE]) for (const b of [innerHeight - h - EDGE, top]) tries.push([a, b]);
      let best = Infinity;
      tries.forEach(([a, b], k) => {
        a = Math.min(Math.max(a, EDGE), innerWidth - w - EDGE); b = Math.min(Math.max(b, top), innerHeight - h - EDGE);
        const mine = { l: a - 4, t: b - 4, r: a + w + 4, b: b + h + 4 }, cost = lit.reduce((s, r) => s + meet(mine, r) / ((r.r - r.l) * (r.b - r.t)), 0) * 1000 + k;  // (a share of each lit view: rather a corner of the big one)
        if (cost < best) { best = cost; x = a; y = b; }
      });
    }
    root.setProperty('--spot-x', Math.round(x) + 'px'); root.setProperty('--spot-y', Math.round(y) + 'px');  // (kept on the page: a swapped-in card is where the last one was)
  };

  const join = (a, b, words, strength) => {  // a connector between two lit views, its words on a pill over the gap
    const w = words.length * 7 + 22, across = a.r <= b.l + 12 || b.r <= a.l + 12;
    let p, q;
    if (across) { const [m, n] = a.r <= b.l + 12 ? [a, b] : [b, a], y = (Math.max(m.t, n.t) + Math.min(m.b, n.b)) / 2; p = [m.r - w / 2 - 14, y]; q = [n.l + w / 2 + 14, y]; }
    else { const [m, n] = a.t <= b.t ? [a, b] : [b, a], x = (Math.max(m.l, n.l) + Math.min(m.r, n.r)) / 2; p = [x, m.b - 26]; q = [x, n.t + 26]; }
    const g = make('g', { opacity: strength }, wires), cx = (p[0] + q[0]) / 2, cy = (p[1] + q[1]) / 2;
    make('line', { x1: p[0], y1: p[1], x2: q[0], y2: q[1] }, g);
    for (const e of [p, q]) make('circle', { cx: e[0], cy: e[1], r: 4.5 }, g);
    make('rect', { x: cx - w / 2, y: cy - 13, width: w, height: 26, rx: 13 }, g);
    make('text', { x: cx, y: cy + 4.5 }, g).textContent = words;
  };

  const draw = t => {
    frame = 0;
    const el = stop();
    if (!el) { if (veil) { veil.remove(); veil = null; } key = last = ''; from = now = lights = []; seen && seen.disconnect(); return; }
    if (!veil) { veil = make('svg', { id: 'mojoui-veil', 'aria-hidden': 'true' }); dark = make('path', { class: 'dark', 'fill-rule': 'evenodd' }, veil); rings = make('path', { class: 'ring' }, veil); wires = make('g', { class: 'wires' }, veil); document.body.appendChild(veil); }
    const names = named(el), mine = el.dataset.title + el.dataset.spot, fresh = mine !== key;
    const keep = names.keep.map(view).filter(Boolean).map(e => { const r = e.getBoundingClientRect(); return { l: r.left, t: r.top, r: r.right, b: r.bottom }; });
    const top = Math.max(EDGE, ...keep.filter(r => r.t < 8 && r.b < innerHeight / 3).map(r => r.b + EDGE));
    const els = names.lit.map(view);
    if (fresh) {
      key = mine; from = now; began = t;
      seen && seen.disconnect(); seen = new ResizeObserver(wake); seen.observe(el); els.forEach(e => e && seen.observe(e));
      el.classList.add('arriving');
      const first = els.find(Boolean), s = first && scroller(first);  // brought into view: on a phone to the top, over the card
      if (first && s) {
        const r = first.getBoundingClientRect(), c = s.getBoundingClientRect();
        if (phone()) s.scrollTop += r.top - Math.max(top, c.top + 8);
        else if (r.top < c.top - 1 || (r.bottom > c.bottom + 1 && r.height < c.height)) s.scrollTop += r.top - c.top - Math.max(8, (c.height - r.height) / 2);
      }
      const a = document.activeElement;
      held = !a || a === document.body || !!a.closest('.spotlight, #mojoui-root') && !a.matches('input, textarea, [contenteditable]');
    }
    // the keyboard is on the card's main button, so Enter goes on (not from under someone typing). A swap that drops it, or a
    // canvas the arriving screen gave it to, hands it back; a person who clicks or tabs elsewhere keeps it there.
    const at = document.activeElement, away = at && at !== document.body && !at.closest('.spotlight');
    if (held && away && t > began + 1500) held = false;
    if (held && (fresh || !at || at === document.body || away)) { const b = el.querySelector('button.prominent') || el.querySelector('button'); if (b) b.focus({ preventScroll: true }); }
    const floor = phone() && els.some(Boolean) ? innerHeight - el.offsetHeight - 16 : innerHeight - 2;
    const rects = els.map(e => e && shown(e, floor)), lit = rects.filter(Boolean);
    lights = [...lit, ...keep];
    // nothing moved since the last picture (a playing video's readouts swap ten times a second): nothing to draw, and after
    // a few such frames the loop rests
    const where = JSON.stringify([innerWidth, innerHeight, el.offsetWidth, el.offsetHeight, rects, keep]), gliding = t - began < GLIDE + 100;
    still = fresh || gliding || where !== last ? 0 : still + 1;
    if (still) { if (still < 3) frame = requestAnimationFrame(draw); return; }
    put(el, lit, top);
    const p = calm.matches ? 1 : Math.min(1, (t - began) / GLIDE), k = 1 - Math.pow(1 - p, 4);
    last = p >= 1 ? where : '';  // (only a finished picture can rest: a late frame still ends the glide)
    const n = Math.max(lit.length, p < 1 ? from.length : 0);
    now = []; for (let i = 0; i < n; i++) { const b = lit[i] || point(from[i]), a = from[i] || (from[0] && lit.length === 1 ? from[0] : point(b)); now.push(mix(a, b, k)); }
    dark.setAttribute('d', `M0 0H${innerWidth}V${innerHeight}H0Z` + keep.map(r => `M${r.l} ${r.t}H${r.r}V${r.b}H${r.l}Z`).join('') + now.map(box).join(''));
    rings.setAttribute('d', now.map(box).join(''));
    wires.replaceChildren();
    if (p > .5) for (const w of names.wire) { const m = /^(.*?)>(.*?):(.*)$/.exec(w); if (!m) continue;
      const a = rects[names.lit.indexOf(m[1])], b = rects[names.lit.indexOf(m[2])]; if (a && b) join(a, b, m[3], (p - .5) * 2); }
    if (p >= 1) now = now.slice(0, lit.length);
    frame = requestAnimationFrame(draw);
  };
  // (drawn while something may be moving, then at rest: a still stop costs nothing)
  function wake() { still = 0; if (!frame && (veil || stop())) frame = requestAnimationFrame(draw); }
  for (const e of ['htmx:oobAfterSwap', 'htmx:afterSettle']) document.addEventListener(e, wake);
  document.addEventListener('pointerdown', e => { if (!e.target.closest || !e.target.closest('.spotlight')) held = false; }, true);
  // the keyboard stays in the light too: Tab into the dark comes back to the card (a menu or dialog a lit view opened is fine)
  const dim = e => { const r = e.getBoundingClientRect(), mine = { l: r.left, t: r.top, r: r.right, b: r.bottom };
    return !e.closest('.spotlight, .menu.open, .menu.context, .popover, .dialog-layer, dialog, [data-tag=cell-editor]') && !lights.some(l => meet(mine, l) > 0); };
  const FOCUSABLE = 'button, [href], input, select, textarea, [tabindex]:not([tabindex="-1"])';
  document.addEventListener('keydown', e => {  // Tab steps through what's lit and the card, round and round
    if (!veil || e.key !== 'Tab' || e.altKey || e.ctrlKey || e.metaKey) return;
    held = false;
    const all = [...document.querySelectorAll(FOCUSABLE)].filter(x => !x.disabled && x.getClientRects().length && !dim(x));
    if (!all.length) return;
    const i = all.indexOf(document.activeElement), n = all.length;
    all[i < 0 ? (e.shiftKey ? n - 1 : 0) : (i + (e.shiftKey ? n - 1 : 1)) % n].focus({ preventScroll: false });
    e.preventDefault();
  }, true);
  document.addEventListener('focusin', e => { if (!veil || e.target === document.body) return;
    if (held) wake(); else if (dim(e.target)) { const el = stop(), b = el && (el.querySelector('button.prominent') || el.querySelector('button')); if (b) b.focus({ preventScroll: true }); } });
  addEventListener('load', wake); addEventListener('resize', wake); document.addEventListener('scroll', wake, true);
  window.mojouiSpotlight = { wake, at: () => ({ key, holes: now.map(r => ({ ...r })) }) };
})();
