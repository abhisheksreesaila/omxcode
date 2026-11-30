// mojoui widgets (goal 34, mojoui/webcomponent.mojo): JavaScript widgets inside a Mojo screen.
//
// A bundle registers its widget once:
//   mojoui.defineWidget({ tag: 'mx-counter', events: ['click'], commands: { read(el, args) { return {...}; } },
//     mount(el, props, emit) { ... },  update(el, props) { ... },  destroy(el) { ... },
//     describe(el) { return { text: 'one line', value: ... }; },             // what it shows, as JSON (agents read it)
//     description: 'What it is, for agents',
//     fields: { count: { type: 'integer', set(el, value) { ... } } } })    // what an agent may set (JSON types only)
// Agents (goal 34b, docs/agent.md) see every widget: its description, describe()'s JSON and its fields go to the host
// (on the web only while an agent is attached); a set arrives as the built-in command "mojoui.set" {field, value}, which
// runs only a declared field's set() with a value of its declared JSON type; the widget reports the change itself, by
// emitting its own event.
// Widgets wear the app's theme (goal 34b M1b): the page carries the Look's tokens as CSS variables (--o-card, --o-ink,
// --o-font, --o-radius-card…) for a widget's sheet, and the runtime calls the widget's theme(el, tokens) with the same
// tokens as JSON data ({dark, palette, font, corners}) when it mounts and whenever the app's theme changes (light/dark
// live): the widget restyles itself in place, it is never mounted again.
// The screen holds a WebComponent view per widget: <div data-kind=webcomponent data-widget (its tag) data-widget-id data-props>.
// The host puts one element of that tag in it and keeps it for as long as the screen shows that key (tag + id): a
// rebuild of the whole page moves the live element into the new screen (Element.moveBefore where the browser has it:
// focus, selection and scroll stay), a props change calls update(), never mount() again. emit(name, payload) posts the
// event to the app (/w/<sid>), in order; a command from the app (#mojoui-cmds) calls the widget's command and posts its
// answer (/reply/<sid>). Everything that crosses is JSON text: props are parsed with JSON.parse, payloads and replies are
// JSON.stringify'd; nothing is eval'd or written as HTML (docs/js.md: security).
//
// On GTK (goal 34 M3) each widget has a WebKitGTK view of its own, with this same file and the same bundles: there is no
// htmx and no page around it. The host calls mojoui.native.receive(json) (props, the theme, commands: JSON text handed
// in as a function argument, never as code), and everything this side sends goes to the host's script message handler
// (window.webkit.messageHandlers.mojoui) as JSON text: events, replies, the widget's height, its one-line description.
(() => {
  const mojoui = window.mojoui = window.mojoui || {};
  const specs = new Map();  // tag → the widget's spec
  const mounts = mojoui.mounts = {};  // tag → how many times mount() ran (checks read it: a kept widget mounts once)
  const TAG = /^[a-z][a-z0-9._]*-[a-z0-9._-]*$/;
  const NAME = /^[A-Za-z][A-Za-z0-9_.:-]{0,63}$/;
  const TYPES = new Set(['string', 'number', 'integer', 'boolean', 'array', 'object']);
  const MAX_FACTS = 256 * 1024;  // (the web host's limit for what crosses: MAX_WIDGET_BYTES)
  const typeOf = v => v === null ? 'null' : Array.isArray(v) ? 'array' : Number.isInteger(v) ? 'integer' : typeof v;
  const fits = (type, v) => typeOf(v) === type || (type === 'number' && typeOf(v) === 'integer');
  let tokens = null, tokensText = '';  // the Look's tokens (data), as the host last handed them
  Object.defineProperty(mojoui, 'tokens', { get: () => tokens });
  function themeOne(el, spec) {
    if (!tokens || !spec || typeof spec.theme !== 'function' || !el.mojouiMounted || el.mojouiTokens === tokensText) return;
    el.mojouiTokens = tokensText;
    try { spec.theme(el, tokens); } catch (e) { console.error(`mojoui: ${spec.tag}.theme failed`, e); }
  }
  function takeTokens(text) {  // new tokens (JSON text): every mounted widget restyles once
    if (typeof text !== 'string' || text === tokensText) return;
    const t = parse(text, null);
    if (!t || typeof t !== 'object' || Array.isArray(t)) return;
    tokens = t;
    tokensText = text;
    for (const w of wrappers()) themeOne(w.firstElementChild, specs.get(w.dataset.widget));
    tell();
  }
  function pageTokens() {  // (the web) the skin's data-tokens, swapped in with the theme
    const k = document.getElementById('mojoui-skin-classes');
    if (k && k.dataset.tokens) takeTokens(k.dataset.tokens);
  }
  const keyOf = w => w.dataset.widget + '#' + w.dataset.widgetId;
  const parse = (text, fallback) => { try { return JSON.parse(text); } catch (e) { return fallback; } };
  const wrappers = () => document.querySelectorAll('#mojoui-root [data-kind=webcomponent][data-widget]');
  const keep = () => {  // where live widgets wait while the page around them is swapped
    let k = document.getElementById('mojoui-keep');
    if (!k) { k = document.createElement('div'); k.id = 'mojoui-keep'; k.hidden = true; (document.body || document.documentElement).append(k); }  // (GTK's page: scanned before its body exists)
    return k;
  };
  const move = (parent, el) => {
    if (parent.moveBefore && el.isConnected && parent.isConnected) { try { parent.moveBefore(el, null); return; } catch (e) { /* (falls back) */ } }
    parent.append(el);
  };

  // ---- events and replies to the app: one at a time, in order ----
  const queue = [];
  let sending = false;
  const native = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mojoui;  // (GTK's WebKitGTK host)
  async function flush() {
    if (sending) return;
    sending = true;
    try {
      while (queue.length) {
        const { path, values } = queue.shift();
        if (native) { native.postMessage(JSON.stringify(Object.assign({ path }, values))); continue; }
        const root = document.getElementById('mojoui-root');
        if (!root || !root.dataset.sid) break;
        try { await htmx.ajax('POST', `/${path}/${root.dataset.sid}`, { values, swap: 'none', source: window.mojouiLane('widgets') }); }
        catch (e) { console.warn('mojoui: widget event not sent', e); }
      }
    } finally { sending = false; }
  }
  mojoui.widgetQueue = queue;  // (checks wait for it to empty)
  mojoui.widgetBusy = () => sending || queue.length > 0;

  function emitter(el, spec) {
    return (name, payload, options) => {
      if (!NAME.test(String(name)) || (spec.events && !spec.events.includes(name))) { console.warn(`mojoui: ${spec.tag} has no event ${name}`); return; }
      const w = el.closest('[data-kind=webcomponent]');
      if (!w) return;
      const data = JSON.stringify(payload === undefined ? null : payload);
      const values = { tag: w.dataset.widget, id: w.dataset.widgetId, name, data };
      const last = queue[queue.length - 1];
      if (options && options.latest && last && last.path === 'w' && last.values.tag === values.tag && last.values.id === values.id && last.values.name === name) {
        last.values = values;  // (latest: an unsent event of the same name is replaced, e.g. a whole text)
      } else queue.push({ path: 'w', values });
      flush();
      tell();
    };
  }

  // ---- a widget's uncaught error, to the app's log with its original file and line (goal 34b M1c) ----
  // Debug builds name a source map at each bundle's end (scripts/web_assets.py, MOJOUI_DEBUG=1); the page reads it from
  // its own origin (the dev server, GTK's debug views) and turns the bundle's line and column into the source's
  // (widgets/counter.js:12). Release builds have no maps: the bundle's own position is logged.
  let hot = false;
  const replaced = new Set();  // (dev) the tags whose code a reload replaced
  const maps = new Map();  // bundle URL → Promise of its decoded map, or null
  const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  function vlq(text) {
    const out = [];
    let shift = 0, value = 0;
    for (const ch of text) {
      const d = B64.indexOf(ch);
      if (d < 0) return out;
      value += (d & 31) << shift;
      if (d & 32) shift += 5;
      else { out.push(value & 1 ? -(value >>> 1) : value >>> 1); value = 0; shift = 0; }
    }
    return out;
  }
  function decode(mappings) {  // → per generated line: [[column, source, line, column] …], all 0-based
    const lines = [];
    let src = 0, line = 0, col = 0;
    for (const l of String(mappings || '').split(';')) {
      const segs = [];
      let gen = 0;
      for (const seg of l.split(',')) {
        if (!seg) continue;
        const v = vlq(seg);
        gen += v[0];
        if (v.length >= 4) { src += v[1]; line += v[2]; col += v[3]; segs.push([gen, src, line, col]); }
      }
      lines.push(segs);
    }
    return lines;
  }
  function mapOf(url) {
    if (!maps.has(url)) maps.set(url, (async () => {
      const u = new URL(url, location.href);
      if (u.protocol !== location.protocol || u.host !== location.host || !u.pathname.startsWith('/assets/')) return null;  // (our bundles only)
      const text = await (await fetch(u.href)).text();
      const m = /[#@] sourceMappingURL=([\w.-]+\.map)/.exec(text.slice(-200));
      if (!m) return null;
      const r = await fetch(new URL(m[1], u.href).href);
      if (!r.ok) return null;
      const j = await r.json();
      return { sources: Array.isArray(j.sources) ? j.sources : [], lines: decode(j.mappings) };
    })().catch(() => null));
    return maps.get(url);
  }
  async function original(url, line, column) {
    const plain = { source: url ? String(url).split('/').pop() : '', line, column };
    const m = url ? await mapOf(url) : null;
    if (!m) return plain;
    let best = null;
    for (const s of m.lines[line - 1] || []) { if (s[0] <= column - 1) best = s; else break; }
    return best ? { source: String(m.sources[best[1]] || plain.source), line: best[2] + 1, column: best[3] + 1 } : plain;
  }
  const FRAME = /((?:https?|mojoui):\/\/[^\s()]+):(\d+):(\d+)\)?\s*$/;
  async function report(message, url, line, column, widget) {
    try {
      const at = await original(url, Number(line) || 0, Number(column) || 0);
      const one = native && wrappers()[0];
      queue.push({ path: 'jslog', values: { message: String(message).slice(0, 500), source: at.source, line: at.line, column: at.column,
                                            widget: widget || (one ? keyOf(one) : '') } });
      flush();
    } catch (e) { /* (the report itself failed: nothing to tell) */ }
  }
  function reportCaught(e, widget) {  // an error the runtime caught (a widget's mount, update or theme): its first frame
    const f = String((e && e.stack) || '').split('\n').map(l => FRAME.exec(l)).find(Boolean);
    report((e && e.message) || e, f && f[1], f ? f[2] : 0, f ? f[3] : 0, widget);
  }
  addEventListener('error', e => { if (e.message) report(e.message, e.filename, e.lineno, e.colno); });
  addEventListener('unhandledrejection', e => reportCaught(e.reason));

  // ---- (dev) scripts/dev.sh rebuilt a bundle: load the new code, mount its widgets again with Mojo's props ----
  async function devLoop() {
    const root = document.getElementById('mojoui-root');
    if (native || !root || root.dataset.dev !== '1' || devLoop.running) return;
    devLoop.running = true;
    let seen = -1;
    for (;;) {
      let v = seen;
      try { v = Number(await (await fetch(`/dev/wait/${seen}`, { cache: 'no-store' })).text()); }
      catch (e) { await new Promise(ok => setTimeout(ok, 1000)); continue; }
      if (seen >= 0 && v > seen) { try { await devReload(); } catch (e) { console.warn('mojoui: dev reload failed', e); } }
      seen = v;
    }
  }
  async function devReload() {
    const list = await (await fetch('/dev/assets', { cache: 'no-store' })).json();
    const have = new Set([...document.querySelectorAll('script[src*="/assets/"], link[href*="/assets/"]')].map(e => (e.src || e.href).split('/').pop()));
    const fresh = list.filter(a => !have.has(a.file));
    for (const a of fresh.filter(a => a.name.endsWith('.css'))) {  // a sheet: the new one in, the old one out once it applies
      const stem = a.name.replace(/\.css$/, '.');
      const old = [...document.querySelectorAll('link[href*="/assets/"]')].find(l => l.href.split('/').pop().startsWith(stem));
      const l = document.createElement('link');
      l.rel = 'stylesheet'; l.href = '/assets/' + a.file; l.integrity = a.integrity;
      l.onload = () => { if (old) old.remove(); };
      if (old) old.after(l); else document.head.append(l);
    }
    hot = true;
    replaced.clear();
    try {
      await Promise.all(fresh.filter(a => a.name.endsWith('.js')).map(a => new Promise(ok => {
        const sc = document.createElement('script');
        sc.src = '/assets/' + a.file; sc.integrity = a.integrity; sc.onload = sc.onerror = ok;
        document.body.append(sc);
      })));
    } finally { hot = false; }
    for (const w of wrappers()) {  // widgets whose code changed: torn down, then mounted afresh from the wrapper's props (Mojo's)
      const el = w.firstElementChild;
      if (!el || !replaced.has(w.dataset.widget)) continue;
      const spec = el.mojouiSpec;
      el.mojouiMounted = false;
      try { if (spec && spec.destroy) spec.destroy(el); } catch (e) { console.error(`mojoui: ${w.dataset.widget}.destroy failed`, e); }
      el.remove();
    }
    adopt();
    tell();
  }
  document.addEventListener('DOMContentLoaded', devLoop);

  // ---- defineWidget: the widget as a custom element ----
  mojoui.defineWidget = spec => {
    if (!spec || typeof spec.tag !== 'string' || !TAG.test(spec.tag)) throw new Error('defineWidget: give a tag with a hyphen (mx-name)');
    if (typeof spec.mount !== 'function') throw new Error(`defineWidget(${spec.tag}): mount(el, props, emit) is required`);
    const fields = spec.fields || {};
    if (typeof fields !== 'object' || Array.isArray(fields)) throw new Error(`defineWidget(${spec.tag}): fields is an object {name: {type, set(el, value)}}`);
    for (const [name, f] of Object.entries(fields)) {
      if (!NAME.test(name) || !f || !TYPES.has(f.type) || typeof f.set !== 'function')
        throw new Error(`defineWidget(${spec.tag}): field ${name} needs a word for a name, a JSON type (${[...TYPES].join(', ')}) and set(el, value)`);
    }
    if (specs.has(spec.tag)) {  // (its bundle loaded twice; or, while the dev server reloads it, its new code: kept for the next mount)
      if (hot) { specs.set(spec.tag, spec); replaced.add(spec.tag); }
      return;
    }
    specs.set(spec.tag, spec);
    class Widget extends HTMLElement {  // (its spec is looked up at each mount: a dev reload swaps it, the element class stays)
      connectedCallback() {
        if (this.mojouiMounted) return;  // (moved without moveBefore: it stays as it is)
        const spec = specs.get(this.localName);
        const w = this.parentElement && this.parentElement.closest('[data-kind=webcomponent]');
        if (!w || w.dataset.widget !== spec.tag) return;
        this.mojouiMounted = true;
        this.mojouiSpec = spec;
        this.mojouiProps = w.dataset.props;
        mounts[spec.tag] = (mounts[spec.tag] || 0) + 1;
        try { spec.mount(this, parse(w.dataset.props, {}), emitter(this, spec)); }
        catch (e) { console.error(`mojoui: ${spec.tag}.mount failed`, e); reportCaught(e, spec.tag); }
        if (spec.focusable && !this.hasAttribute('tabindex')) {  // (a widget with nothing focusable inside takes Tab itself)
          this.tabIndex = 0;
          if (!this.hasAttribute('aria-label') && typeof spec.description === 'string') this.setAttribute('aria-label', spec.description.slice(0, 200));
        }
        if (!native) pageTokens();
        themeOne(this, spec);
        tell();
      }
      connectedMoveCallback() { /* moved by the host (moveBefore): kept as it is */ }
      disconnectedCallback() {
        setTimeout(() => {  // (gone for good only if nothing put it back by the next turn)
          if (this.isConnected || !this.mojouiMounted) return;
          this.mojouiMounted = false;
          const spec = this.mojouiSpec;
          try { if (spec && spec.destroy) spec.destroy(this); } catch (e) { console.error(`mojoui: ${spec.tag}.destroy failed`, e); }
        }, 0);
      }
    }
    customElements.define(spec.tag, Widget);
    adopt();
  };

  function said(w) {  // what describe() says: {text, value, …} as plain JSON data; null: no describe, or not mounted
    const el = w.firstElementChild, spec = specs.get(w.dataset.widget);
    if (!el || !spec || !el.mojouiMounted || typeof spec.describe !== 'function') return null;
    try {
      const d = spec.describe(el);
      const obj = d !== null && typeof d === 'object' && !Array.isArray(d) ? d : { text: String(d) };
      return JSON.parse(JSON.stringify(obj));  // (data only: no functions, no elements, no cycles)
    } catch (e) { return { text: 'describe failed' }; }
  }
  mojoui.describe = w => {  // one line about the widget (scripts/drive.py's WIDGET: line, GTK's report)
    const el = w.firstElementChild, spec = specs.get(w.dataset.widget);
    if (!el || !spec) return 'not defined';
    if (!el.mojouiMounted) return 'not mounted';
    if (!spec.describe) return 'no description';
    const d = said(w);
    return d && typeof d.text === 'string' ? d.text : JSON.stringify(d);
  };
  mojoui.facts = w => {  // what an agent sees of a widget: {tag, id, defined, mounted, description, said, fields: {name: type}}
    const spec = specs.get(w.dataset.widget), el = w.firstElementChild;
    const fields = {};
    for (const [name, f] of Object.entries((spec && spec.fields) || {})) fields[name] = f.type;
    return { tag: w.dataset.widget, id: Number(w.dataset.widgetId), defined: !!spec, mounted: !!(el && el.mojouiMounted),
             description: spec && typeof spec.description === 'string' ? spec.description.slice(0, 500) : '',
             said: said(w), fields };
  };

  // Every WebComponent view gets its live element: the one it had, the one parked for its key, or a new one (mounted
  // when connected, or when its bundle defines the tag). New props go to update().
  function adopt() {
    const parked = keep();
    for (const w of wrappers()) {
      const tag = w.dataset.widget, key = keyOf(w);
      if (!TAG.test(tag)) continue;
      let el = w.firstElementChild && w.firstElementChild.localName === tag ? w.firstElementChild : null;
      if (!el) {
        el = [...parked.children].find(c => c.mojouiKey === key) || null;
        if (el) move(w, el);
        else { el = document.createElement(tag); el.mojouiKey = key; w.append(el); }
      }
      el.mojouiKey = key;
      const spec = specs.get(tag);
      if (el.mojouiMounted && spec && el.mojouiProps !== w.dataset.props) {
        el.mojouiProps = w.dataset.props;
        try { if (spec.update) spec.update(el, parse(w.dataset.props, {})); } catch (e) { console.error(`mojoui: ${tag}.update failed`, e); }
        tell();
      }
    }
  }

  let focus = null;  // what had the keyboard inside a widget the page moved
  function park(target) {
    const list = target.matches && target.matches('[data-kind=webcomponent]') ? [target] : [];
    if (target.querySelectorAll) list.push(...target.querySelectorAll('[data-kind=webcomponent]'));
    for (const w of list) {
      const el = w.firstElementChild;
      if (!el || !el.mojouiKey) continue;
      if (el.contains(document.activeElement)) {  // (its keyboard focus and its text selection go back after the swap)
        const sel = document.getSelection();
        const range = sel && sel.rangeCount && el.contains(sel.anchorNode) && el.contains(sel.focusNode)
          ? [sel.anchorNode, sel.anchorOffset, sel.focusNode, sel.focusOffset] : null;
        focus = { el, active: document.activeElement, range };
      }
      move(keep(), el);
    }
  }
  function restore() {  // in the same task as the swap: before the browser reports a selection change to the widget
    adopt();
    if (!focus) return;
    const { el, active, range } = focus;
    focus = null;
    if (!el.isConnected || !active.isConnected || el.parentElement === keep()) return;
    if (!el.contains(document.activeElement)) active.focus({ preventScroll: true });
    if (range && range.every((n, k) => k % 2 || el.contains(n))) {
      try { document.getSelection().setBaseAndExtent(range[0], range[1], range[2], range[3]); } catch (e) { /* (the widget changed its DOM meanwhile) */ }
    }
  }
  function settle() {
    pageTokens();
    restore();
    for (const el of [...keep().children]) el.remove();  // (its key left the screen: disconnected, destroyed)
    runCommands();
  }

  document.addEventListener('htmx:oobBeforeSwap', e => {
    const d = e.detail, t = d && d.target;
    if (!t || !d.fragment) return;
    const fresh = d.fragment.querySelector && d.fragment.querySelector('[data-kind=webcomponent]');
    if (t.matches && t.matches('[data-kind=webcomponent]') && fresh && keyOf(fresh) === keyOf(t) && d.fragment.childElementCount === 1 && fresh === d.fragment.firstElementChild) {
      // the widget's own patch (new props): its view changes in place, the element stays where it is
      for (const a of [...t.attributes]) if (!fresh.hasAttribute(a.name)) t.removeAttribute(a.name);
      for (const a of [...fresh.attributes]) if (t.getAttribute(a.name) !== a.value) t.setAttribute(a.name, a.value);
      d.shouldSwap = false;
    } else {
      park(t);
    }
    setTimeout(settle, 0);  // (after every swap of this answer: they run back to back)
  });
  document.addEventListener('htmx:oobAfterSwap', () => { restore(); pageTokens(); });
  document.addEventListener('htmx:afterSettle', settle);
  document.addEventListener('DOMContentLoaded', settle);

  // ---- commands from the app: #mojoui-cmds holds the newest (seq numbers only grow within a page) ----
  let lastSeq = 0, lastSystem = 0;
  function runCommands() {
    const box = document.getElementById('mojoui-cmds');
    runList(box ? parse(box.dataset.cmds || '[]', []) : []);
  }
  function runList(list) {
    if (!Array.isArray(list)) return;
    for (const c of list) {
      if (c && c.system) {  // (goal 89: a system ask the page answers itself, numbered apart from the widgets' commands)
        if (Number(c.sseq) > lastSystem) { lastSystem = Number(c.sseq); system(c); }
        continue;
      }
      if (!c || !(Number(c.seq) > lastSeq)) continue;
      lastSeq = Number(c.seq);
      run(c);
    }
  }
  // sys.locate on the web: the browser's own navigator.geolocation (its permission prompt), answered to /answer as
  // "lat,lon,accuracy" (number 1) or why not (number 0), once. (goal 89, mojoui.location)
  function system(c) {
    const answer = (text, number) => { if (c.msg) { queue.push({ path: 'answer', values: { msg: c.msg, text, number } }); flush(); } };
    if (c.system === 'open_url') {  // (goal 92) a link out: a new tab for a page, the system's handler for tel: (a link clicked, as a person would)
      if (c.dry) { answer('opened (dry run)', 1); return; }  // (MOJOUI_ASK_DRY=1: a check opens nothing)
      const a = document.createElement('a'); a.href = c.url; a.target = '_blank'; a.rel = 'noopener'; document.body.appendChild(a); a.click(); a.remove();
      answer('handed to the browser', 1); return;  // (a page can't tell whether a pop-up blocker stopped the tab: it says only what it did)
    }
    if (c.system === 'copy') {  // (goal 92) navigator.clipboard: the browser may refuse without a recent tap, and says why
      if (!navigator.clipboard) { answer('this browser has no clipboard here', 0); return; }
      navigator.clipboard.writeText(c.text || '').then(() => answer('copied', 1), e => answer('the browser refused: ' + String((e && e.message) || e), 0));
      return;
    }
    if (c.system === 'notify') { answer('not kept on the web: the phone app schedules reminders', 0); return; }  // (goal 92)
    if (c.system !== 'locate') return;
    if (!navigator.geolocation) { answer('this browser has no geolocation', 0); return; }
    navigator.geolocation.getCurrentPosition(
      p => answer(`${p.coords.latitude.toFixed(6)},${p.coords.longitude.toFixed(6)},${(p.coords.accuracy || 0).toFixed(1)}`, 1),
      e => answer(e && e.code === 1 ? 'location permission denied' : String((e && e.message) || 'no location fix'), 0),
      { enableHighAccuracy: true, timeout: 20000, maximumAge: 60000 });
  }
  async function run(c) {
    let data = null, error = '';
    try {
      const w = [...wrappers()].find(x => x.dataset.widget === c.tag && x.dataset.widgetId === String(c.widget));
      const el = w && w.firstElementChild, spec = specs.get(c.tag);
      if (!el || !spec || !el.mojouiMounted) throw new Error(`no widget ${c.tag}#${c.widget} on the page`);
      if (c.name === 'mojoui.set') {  // (an agent's set: a declared field, a value of its JSON type, nothing else)
        const a = c.args && typeof c.args === 'object' ? c.args : {};
        const f = spec.fields && typeof a.field === 'string' && Object.prototype.hasOwnProperty.call(spec.fields, a.field) ? spec.fields[a.field] : null;
        if (!f) throw new Error(`${c.tag} has no settable field ${String(a.field).slice(0, 64)}`);
        if (!fits(f.type, a.value)) throw new Error(`${c.tag}.${a.field} takes ${f.type}, not ${typeOf(a.value)}`);
        await f.set(el, a.value);
        data = { set: a.field };
      } else {
        const fn = spec.commands && Object.prototype.hasOwnProperty.call(spec.commands, c.name) ? spec.commands[c.name] : null;
        if (typeof fn !== 'function') throw new Error(`${c.tag} has no command ${c.name}`);
        data = await fn(el, c.args);
      }
      if (data === undefined) data = null;
    } catch (e) {
      error = String((e && e.message) || e || 'failed').slice(0, 500);
      if (c.name === 'mojoui.set') console.warn('mojoui: set refused: ' + error);
    }
    let text = 'null';
    try { text = JSON.stringify(data); if (text === undefined) text = 'null'; } catch (e) { error = error || "the reply isn't JSON"; }
    queue.push({ path: 'reply', values: { seq: c.seq, data: text, error } });
    flush();
    tell();
  }

  // ---- GTK: one widget in a WebKitGTK view of its own (the host's page: an empty #mojoui-root) ----
  // ---- what the widgets say about themselves, for the host: GTK always (its report), the web while an agent is attached ----
  let telling = false;
  const told = new Map();  // key → what the host last heard
  const agentAttached = () => { const r = document.getElementById('mojoui-root'); return !!(r && r.dataset.agent === '1'); };
  function tell() {
    if (telling || (!native && !agentAttached())) return;
    telling = true;
    setTimeout(() => {
      telling = false;
      for (const w of wrappers()) {
        let facts = JSON.stringify(mojoui.facts(w));
        if (facts.length > MAX_FACTS) facts = JSON.stringify(Object.assign(mojoui.facts(w), { said: { text: 'too big to describe' } }));
        const key = keyOf(w), line = mojoui.describe(w), mounted = mounts[w.dataset.widget] || 0;
        const now = JSON.stringify([line, mounted, facts]);
        if (told.get(key) === now) continue;
        told.set(key, now);
        if (native) queue.push({ path: 'describe', values: { text: line, mounts: mounted, facts } });
        else queue.push({ path: 'describe', values: { tag: w.dataset.widget, id: w.dataset.widgetId, data: facts } });
      }
      flush();
    }, 30);
  }
  mojoui.tell = tell;  // (a widget whose state changes without an event may call it; every emit, mount, update and command does)
  document.addEventListener('htmx:afterSettle', () => tell());
  document.addEventListener('DOMContentLoaded', () => tell());
  if (native) {
    let height = -1;
    const sizes = new ResizeObserver(() => {  // the view is as tall as its widget, as the web's box is
      const w = wrappers()[0];
      const h = w ? Math.ceil(w.getBoundingClientRect().height) : 0;
      if (h !== height) { height = h; queue.push({ path: 'size', values: { height: h } }); flush(); }
    });
    document.addEventListener('securitypolicyviolation', e => { queue.push({ path: 'csp', values: { directive: String(e.effectiveDirective || '') } }); flush(); });
    // Tab order across the window (goal 34b M1b): the host hands this page Tab and Shift+Tab while its view has the
    // keyboard ({tab: 'forward' | 'back'}). The widget sees it first, as a keydown it may take (a code editor indenting);
    // otherwise the keyboard goes to the page's next stop, or, past its last (before its first), back to the host, which
    // moves it on through the window. The host's {focus: 'first' | 'last'} puts it on this page's first or last stop when
    // Tab brings it in.
    const STOPS = 'a[href], button:not([disabled]), input:not([disabled]):not([type=hidden]), select:not([disabled]), textarea:not([disabled]),'
      + ' [tabindex]:not([tabindex="-1"]), [contenteditable=""], [contenteditable="true"]';
    const stops = () => [...document.querySelectorAll('#mojoui-root ' + STOPS.split(', ').join(', #mojoui-root '))]
      .filter(e => e.getClientRects().length > 0);
    function tab(back) {
      const a = document.activeElement && document.activeElement !== document.body ? document.activeElement : null;
      const ev = new KeyboardEvent('keydown', { key: 'Tab', code: 'Tab', shiftKey: back, bubbles: true, cancelable: true });
      if (a && !a.dispatchEvent(ev)) return;  // (the widget took it)
      const list = stops(), i = a ? list.findIndex(s => s === a || s.contains(a)) : -1;
      const j = i < 0 ? (back ? list.length - 1 : 0) : i + (back ? -1 : 1);
      if (j >= 0 && j < list.length) { list[j].focus({ preventScroll: false }); return; }
      queue.push({ path: 'tab', values: { forward: !back } });
      flush();
    }
    mojoui.native = {
      receive(text) {  // the host's message: {theme: {classes, css}}, {widget: {tag, id, props (JSON text)}}, {commands: [...]}
        const m = parse(String(text), null);
        if (!m || typeof m !== 'object') return false;
        if (m.theme && typeof m.theme === 'object') {
          document.body.className = String(m.theme.classes || '');
          let st = document.getElementById('mojoui-theme');
          if (!st) { st = document.createElement('style'); st.id = 'mojoui-theme'; document.head.prepend(st); }
          st.textContent = String(m.theme.css || '');  // (CSS text, as the web's theme <style>: style-src allows it, script-src doesn't)
          if (m.theme.tokens && typeof m.theme.tokens === 'object') takeTokens(JSON.stringify(m.theme.tokens));
        }
        if (m.widget && typeof m.widget === 'object' && TAG.test(String(m.widget.tag))) {
          const root = document.getElementById('mojoui-root');
          let w = wrappers()[0];
          if (!w) {
            w = document.createElement('div');
            w.dataset.kind = 'webcomponent';
            w.dataset.widget = String(m.widget.tag);
            w.dataset.widgetId = String(m.widget.id);
            w.dataset.props = String(m.widget.props);
            root.append(w);
            sizes.observe(w);
          } else if (w.dataset.widget !== String(m.widget.tag) || w.dataset.widgetId !== String(m.widget.id)) {
            return false;  // (a view holds one widget for good: its key never changes)
          } else w.dataset.props = String(m.widget.props);
          adopt();
        }
        if (Array.isArray(m.commands)) runList(m.commands);
        if (m.tab === 'forward' || m.tab === 'back') tab(m.tab === 'back');
        if (m.focus === 'first' || m.focus === 'last') {
          const list = stops(), el = m.focus === 'last' ? list[list.length - 1] : list[0];
          if (el) el.focus({ preventScroll: true });
        }
        return true;
      },
    };
  }
})();
