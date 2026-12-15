// web-harness.mjs -- the browser host's page half, asserted under Node on the BUILT wasm of both OS tags.
//
//   node tools/web-harness.mjs [dir-with-web_demo_*.wasm]      (default: zig-out/web; `zig build web-test` runs it)
//
// It drives prism_web.js's DOM-free core and `pumpFrame` against a recording canvas-context stub with a
// manual frame pump, and reads the tree back through the module's own semantic bytes. TAP on stdout; exit
// nonzero on any `not ok` or when no assertion ran (the gate also requires the plan line).
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { WASI } from "node:wasi";
import { fileURLToPath } from "node:url";
import path from "node:path";
import {
  instantiate, pumpFrame, translateKey, chordWire, isText, MODS, ABI_VERSION, CLIPBOARD,
  FRAME, KEY, POINTER, POINTER_KIND, POINTER_BUTTON, BUTTONS, WHEEL_UNIT, KEY_ACTION, TRANSLATED, mount,
  VERB, ACT, isApplePlatform, createMirror, decodeMirror, rangeAttrs, readSystemColors, parseCssColor,
} from "../src/backends/web/prism_web.js";

process.removeAllListeners("warning"); // node:wasi's ExperimentalWarning is noise in TAP

const here = path.dirname(fileURLToPath(import.meta.url));
const wasmDir = process.argv[2] ?? path.join(here, "..", "zig-out", "web");
const TAGS = ["freestanding", "wasi"];

// ── the page-side doubles ──────────────────────────────────────────────────────────────────────────

/** ImageData as the canvas would take it: a copy of the bytes at the moment of the call. Throws if the view is detached. */
class RecordedImage {
  constructor(data, width, height) {
    this.data = data.slice();
    this.width = width;
    this.height = height;
  }
}

function recordingCtx() {
  const calls = [];
  return { calls, putImageData(img, x, y, dx, dy, dw, dh) { calls.push({ img, x, y, dx, dy, dw, dh }); } };
}

async function boot(tag, { onlog } = {}) {
  const bytes = await readFile(path.join(wasmDir, `web_demo_${tag}.wasm`));
  const logs = [];
  const opts = { onlog: (level, msg) => { logs.push([level, msg]); if (onlog) onlog(level, msg); } };
  if (tag === "wasi") {
    const wasi = new WASI({ version: "preview1" });
    opts.imports = { wasi_snapshot_preview1: wasi.wasiImport };
    opts.start = (instance) => wasi.initialize(instance);
  }
  const app = await instantiate(bytes, opts);
  const ctx = recordingCtx();
  const keys = app.keyMap();
  const h = {
    app, ctx, logs, keys,
    pump: (now) => pumpFrame(app, ctx, now, RecordedImage),
    tap(code, mods = 0) { // a full press: edge down, the translated key it owes, edge up
      const down = app.key(keys.get(code), KEY_ACTION.DOWN, mods);
      if (down & KEY.TRANSLATED) app.translated(translateKey({ key: code, shiftKey: !!(mods & 1) }, keys));
      app.key(keys.get(code), KEY_ACTION.UP, mods);
    },
    tabTo(n) { for (let i = 0; i < n; i += 1) h.tap("Tab"); },
    held: () => counters(app).held,
    clicks: () => counters(app).clicks,
    paused: () => counters(app).paused,
    center() { const a = app.focusRect(); return [a.x + (a.w >> 1), a.y + (a.h >> 1)]; },
    click(x, y) { app.pointer(POINTER_KIND.DOWN, x, y, 0, BUTTONS.PRIMARY); app.pointer(POINTER_KIND.UP, x, y); },
    slider: () => counters(app).slider,
    scroll: () => counters(app).scroll,
  };
  return h;
}

/** The events a real browser bubbles (`focus` and `blur` do not; `focusin` and `focusout` do). */
const BUBBLES = new Set(["keydown", "keyup", "click", "input", "focusin", "focusout"]);

/** A minimal DOM element: listeners, bubbling, child bookkeeping and focus through a shared document, no layout. */
class FakeEl {
  constructor(doc, tag) {
    this.doc = doc;
    this.tagName = tag;
    this.listeners = new Map();
    this.listenerOpts = new Map();
    this.style = {};
    this.attrs = {};
    this.children = [];
    this.parentNode = null;
    this.tabIndex = -1;
    this.value = "";
    this.width = 320;
    this.height = 240;
    this._text = "";
    this.ops = 0; // appendChild / insertBefore calls on this element: what a diff moved
    this.writes = 0; // attribute and text writes: what a diff rewrote
  }
  get textContent() { return this._text; }
  set textContent(v) { // as in a browser: the children go, the text stays
    for (const c of [...this.children]) { c.parentNode = null; }
    this.writes += 1;
    this.children = [];
    this._text = String(v);
  }
  setAttribute(k, v) { this.writes += 1; this.attrs[k] = String(v); }
  getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; }
  removeAttribute(k) { this.writes += 1; delete this.attrs[k]; }
  detach() {
    if (this.parentNode) this.parentNode.children = this.parentNode.children.filter((c) => c !== this);
    this.parentNode = null;
  }
  /** A browser blurs a focused element that is moved or removed, with no relatedTarget. */
  dropFocus() {
    const a = this.doc.activeElement;
    for (let n = a; n; n = n.parentNode) if (n === this) { a.blurQuiet(); return; }
  }
  blurQuiet() {
    this.doc.activeElement = this.doc.body;
    this.fire("blur", { relatedTarget: null });
    this.fire("focusout", { relatedTarget: null });
  }
  appendChild(c) { return this.insertBefore(c, null); }
  insertBefore(c, ref) {
    this.ops += 1;
    c.dropFocus();
    c.detach();
    c.parentNode = this;
    const i = ref ? this.children.indexOf(ref) : -1;
    if (i < 0) this.children.push(c);
    else this.children.splice(i, 0, c);
    return c;
  }
  remove() { this.dropFocus(); this.detach(); }
  addEventListener(type, fn, opts) {
    if (!this.listeners.has(type)) this.listeners.set(type, new Set());
    this.listeners.get(type).add(fn);
    if (opts) { if (!this.listenerOpts.has(type)) this.listenerOpts.set(type, []); this.listenerOpts.get(type).push(opts); }
  }
  removeEventListener(type, fn) { this.listeners.get(type)?.delete(fn); }
  getBoundingClientRect() { return { left: 0, top: 0, width: this.width, height: this.height }; }
  getContext() { return this.ctx; }
  setPointerCapture() {}
  releasePointerCapture() {}
  focus() {
    const prev = this.doc.activeElement;
    if (prev === this) return;
    this.doc.activeElement = this;
    if (prev) { prev.fire("blur", { relatedTarget: this }); prev.fire("focusout", { relatedTarget: this }); }
    this.fire("focus", { relatedTarget: prev });
    this.fire("focusin", { relatedTarget: prev });
  }
  blur() {
    if (this.doc.activeElement !== this) return;
    this.blurQuiet();
  }
  /** Dispatch a synthetic event, bubbling where a browser does; returns it (with `defaultPrevented`). */
  fire(type, props = {}) {
    const ev = {
      type, target: this, currentTarget: this, defaultPrevented: false, isComposing: false, repeat: false,
      preventDefault() { this.defaultPrevented = true; }, ...props,
    };
    for (let t = this; t; t = BUBBLES.has(type) ? t.parentNode : null) {
      ev.currentTarget = t;
      for (const fn of [...(t.listeners.get(type) ?? [])]) fn(ev);
    }
    return ev;
  }
}

/** The CSS system colours a light page computes, as `getComputedStyle(...).color` strings. */
const LIGHT_KEYWORDS = {
  Canvas: "rgb(255, 255, 255)", CanvasText: "rgb(0, 0, 0)", Highlight: "rgb(0, 117, 255)", LinkText: "rgb(0, 0, 238)",
  ButtonBorder: "rgb(118, 118, 118)", ButtonFace: "rgb(239, 239, 239)", GrayText: "rgb(109, 109, 109)", ButtonText: "rgb(0, 0, 0)",
};
const DARK_KEYWORDS = {
  Canvas: "rgb(18, 18, 18)", CanvasText: "rgb(255, 255, 255)", Highlight: "rgb(153, 200, 255)", LinkText: "rgb(158, 158, 255)",
  ButtonBorder: "rgb(133, 133, 133)", ButtonFace: "rgb(107, 107, 107)", GrayText: "rgb(169, 169, 169)", ButtonText: "rgb(255, 255, 255)",
};

/**
 * The page globals `mount` reaches for, over a fake document, with a manual frame pump: `step(now)` runs
 * the one pending animation frame callback. `restore()` removes the globals.
 */
function fakeDom(app, ctx) {
  const doc = new FakeEl(null, "document");
  doc.doc = doc;
  doc.body = new FakeEl(doc, "body");
  doc.activeElement = doc.body;
  doc.hidden = false;
  doc.createElement = (tag) => new FakeEl(doc, tag);
  const canvas = new FakeEl(doc, "canvas");
  canvas.ctx = ctx;
  doc.body.appendChild(canvas);
  let pending = null;
  const g = globalThis;
  const saved = {};
  const set = (k, v) => { saved[k] = Object.getOwnPropertyDescriptor(g, k); Object.defineProperty(g, k, { value: v, configurable: true, writable: true }); };
  set("document", doc);
  // The page's CSS system colours and media queries: `sys.colors` maps a keyword to its computed `rgb()`, `sys.media` a query to whether
  // it matches; `sys.set(query, on)` flips one and fires its `change` listeners as a browser does.
  const sys = { colors: { ...LIGHT_KEYWORDS }, media: {}, mqls: new Map() };
  sys.set = (q, on) => { sys.media[q] = on; for (const m of sys.mqls.get(q) ?? []) m.fire(); };
  set("window", {
    devicePixelRatio: 1,
    getComputedStyle: (el) => ({ color: sys.colors[el.style.color] ?? "" }),
    matchMedia: (q) => {
      const ls = new Set();
      const mql = {
        get matches() { return !!sys.media[q]; },
        addEventListener: (_t, fn) => ls.add(fn),
        removeEventListener: (_t, fn) => ls.delete(fn),
        fire() { for (const fn of [...ls]) fn({ matches: !!sys.media[q] }); },
      };
      if (!sys.mqls.has(q)) sys.mqls.set(q, new Set());
      sys.mqls.get(q).add(mql);
      return mql;
    },
  });
  set("ImageData", RecordedImage);
  set("requestAnimationFrame", (fn) => { pending = fn; return 1; });
  set("cancelAnimationFrame", () => { pending = null; });
  const observers = [];
  set("ResizeObserver", class {
    constructor(cb) { this.cb = cb; observers.push(this); }
    observe() { this.cb([{ contentRect: { width: canvas.width, height: canvas.height } }]); }
    disconnect() {}
  });
  return {
    doc, canvas, observers, sys,
    step(now) { const fn = pending; pending = null; assert.ok(fn, "a frame callback is pending"); fn(now); },
    restore() {
      for (const [k, d] of Object.entries(saved)) { if (d) Object.defineProperty(g, k, d); else delete g[k]; }
    },
  };
}

/** A mounted demo: boot + fake DOM + `mount`, one frame run, the canvas focused. */
async function bootMounted(tag, mountOpts = {}, height = 0) {
  const h = await boot(tag);
  const dom = fakeDom(h.app, h.ctx);
  if (height) dom.canvas.height = height;
  const running = mount(dom.canvas, h.app, mountOpts);
  dom.canvas.focus();
  dom.step(1000);
  const ta = dom.doc.body.children.find((c) => c.tagName === "textarea");
  assert.ok(ta, "mount owns a textarea");
  dom.step(1016);
  return { ...h, dom, ta, running, canvas: dom.canvas, doc: dom.doc };
}

/** The demo TextInput's value, read from the semantic bytes: its `field` node (depth 1, role 4) is a length-prefixed UTF-8 string. */
function inputValue(app) {
  const b = app.semantic();
  let at = -1;
  for (let i = 0; i + 4 < b.length && at < 0; i += 1) { // an open (1), role field (4), focused (1), then its name and id
    if (b[i] === 1 && b[i + 1] === 4 && b[i + 2] === 1) at = i + 4 + b[i + 3] + 1 + b[i + 4 + b[i + 3]];
  }
  assert.ok(at >= 0, "the field node is in the semantic bytes");
  return new TextDecoder("utf-8").decode(b.slice(at + 1, at + 1 + b[at]));
}

/** The demo's counters, read from the semantic bytes (its status line is a labelled node). */
function counters(app) {
  const text = new TextDecoder("latin1").decode(app.semantic());
  const m = /keys held: (\d+) {2}clicks: (\d+) {2}paused: (\d) {2}slider: (\d+) {2}scroll: (\d+) {2}ctx: (\d+) {2}ctx_row: (-?\d+)/.exec(text);
  assert.ok(m, "the status node is in the semantic bytes");
  return { held: Number(m[1]), clicks: Number(m[2]), paused: Number(m[3]), slider: Number(m[4]), scroll: Number(m[5]), ctx: Number(m[6]), ctxRow: Number(m[7]) };
}

/** What the demo's tick paints at image pixel (x, y) for frame time `nowMs`. */
function plasma(nowMs, x, y) {
  const t = Math.floor(nowMs / 16) >>> 0;
  return [(x + t) & 0xff, (y + t * 2) & 0xff, ((x ^ y) + t * 3) & 0xff];
}

/** The colour at the middle of the focused Image's rect, expected for `nowMs`: integer scale, centered. */
function expectedCentre(app, nowMs) {
  const IMG_W = 160, IMG_H = 120;
  const r = app.focusRect();
  const s = Math.max(1, Math.min(Math.floor(r.w / IMG_W), Math.floor(r.h / IMG_H)));
  const ox = r.x + ((r.w - IMG_W * s) >> 1);
  const oy = r.y + ((r.h - IMG_H * s) >> 1);
  const cx = r.x + (r.w >> 1), cy = r.y + (r.h >> 1);
  return { at: [cx, cy], rgb: plasma(nowMs, Math.floor((cx - ox) / s), Math.floor((cy - oy) / s)) };
}

const pixel = (img, x, y) => [...img.data.slice((y * img.width + x) * 4, (y * img.width + x) * 4 + 4)];

/** A module that exports only memory and a prism_web_abi returning `v` (v < 64): enough to be refused or accepted by the ABI check. */
function stubModule(v) {
  const str = (s) => [s.length, ...Buffer.from(s)];
  const section = (id, body) => [id, body.length, ...body];
  return new Uint8Array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    ...section(1, [1, 0x60, 0, 1, 0x7f]),
    ...section(3, [1, 0]),
    ...section(5, [1, 0, 1]),
    ...section(7, [2, ...str("memory"), 0x02, 0, ...str("prism_web_abi"), 0x00, 0]),
    ...section(10, [1, 4, 0, 0x41, v, 0x0b]),
  ]);
}

/**
 * A module with the one import `prism_web.clipboard` and exports `memory`, `prism_web_abi` (the current version) and
 * `clip()`, which calls the import on `len` bytes at address 0 (len < 64) and returns its answer.
 */
function clipboardStub(len) {
  const str = (s) => [s.length, ...Buffer.from(s)];
  const section = (id, body) => [id, body.length, ...body];
  return new Uint8Array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    ...section(1, [2, 0x60, 0, 1, 0x7f, 0x60, 2, 0x7f, 0x7f, 1, 0x7f]),
    ...section(2, [1, ...str("prism_web"), ...str("clipboard"), 0x00, 1]),
    ...section(3, [2, 0, 0]),
    ...section(5, [1, 0, 1]),
    ...section(7, [3, ...str("memory"), 0x02, 0, ...str("prism_web_abi"), 0x00, 1, ...str("clip"), 0x00, 2]),
    ...section(10, [2, 4, 0, 0x41, ABI_VERSION, 0x0b, 8, 0, 0x41, 0, 0x41, len, 0x10, 0, 0x0b]),
  ]);
}

/** Run `fn` with `globalThis.navigator` replaced by `nav` (undefined = none), restoring the real one after. */
async function withNavigator(nav, fn) {
  const saved = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  Object.defineProperty(globalThis, "navigator", { value: nav, configurable: true, writable: true });
  try { return await fn(); } finally {
    if (saved) Object.defineProperty(globalThis, "navigator", saved); else delete globalThis.navigator;
  }
}

async function clipAnswer(text, opts = {}) {
  const bytes = Buffer.from(text);
  const app = await instantiate(clipboardStub(bytes.length), opts);
  new Uint8Array(app.host.exports.memory.buffer).set(bytes, 0);
  return app.host.exports.clip();
}

// ── the tests ──────────────────────────────────────────────────────────────────────────────────────

const results = [];
async function test(name, fn) {
  try {
    await fn();
    results.push({ ok: true, name });
  } catch (e) {
    results.push({ ok: false, name, err: e });
  }
}
const skip = (name, why) => results.push({ ok: true, name, skip: why });

for (const tag of TAGS) {
  const T = (name, fn) => test(`${tag}: ${name}`, fn);

  await T("first frame paints 320x240 once, the Image centre is the tick's colour for `now`, and a later `now` differs", async () => {
    const h = await boot(tag);
    assert.equal(h.app.resize(320, 240, 1000), true);
    const flags = h.pump(1000);
    assert.ok(flags & FRAME.PAINTED, "painted");
    assert.equal(h.ctx.calls.length, 1, "one putImageData");
    const first = h.ctx.calls[0].img;
    assert.deepEqual([first.width, first.height], [320, 240]);
    assert.equal(first.data.length, 320 * 240 * 4);

    h.tabTo(3); // input -> Button -> Pause -> Image
    assert.equal(h.app.focusRect().h, 120, "the Image holds focus");
    const a = expectedCentre(h.app, 1000);
    const got1 = pixel(first, ...a.at);
    assert.deepEqual(got1.slice(0, 3), a.rgb, "centre colour at now=1000");
    assert.equal(got1[3], 255, "opaque");

    h.pump(2000);
    const second = h.ctx.calls[h.ctx.calls.length - 1].img;
    const b = expectedCentre(h.app, 2000);
    const got2 = pixel(second, ...b.at);
    assert.deepEqual(got2.slice(0, 3), b.rgb, "centre colour at now=2000");
    assert.notDeepEqual(got1, got2, "two distinct colours");
  });

  await T("damage: the first frame and a resize damage the whole surface; an Image-only frame damages just the Image's region", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    assert.deepEqual(h.app.damage(), { x: 0, y: 0, w: 320, h: 240 }, "first frame: everything");
    let c = h.ctx.calls[h.ctx.calls.length - 1];
    assert.deepEqual([c.dx, c.dy, c.dw, c.dh], [0, 0, 320, 240], "presented as the dirty-rect form over the whole surface");
    h.tabTo(3); // the Image takes focus
    for (let i = 0; i < 3; i += 1) h.pump(1016 + 16 * i); // focus and hover repaints settle
    const before = h.ctx.calls.length;
    assert.ok(h.pump(1100) & FRAME.PAINTED, "the animation paints");
    assert.equal(h.ctx.calls.length, before + 1);
    const img = h.app.focusRect();
    const d = h.app.damage();
    assert.ok(d.x <= img.x && d.y <= img.y && d.x + d.w >= img.x + img.w && d.y + d.h >= img.y + img.h, `damage ${JSON.stringify(d)} covers the Image ${JSON.stringify(img)}`);
    assert.ok(d.h < 240 && d.w * d.h < (320 * 240) * 0.75, "and is a fraction of the surface");
    assert.ok(d.w - img.w < 32 && d.h - img.h < 64, "snapped by less than a cell either side");
    c = h.ctx.calls[h.ctx.calls.length - 1];
    assert.deepEqual([c.dx, c.dy, c.dw, c.dh], [d.x, d.y, d.w, d.h], "putImageData got exactly the reported rect");
    // A resize repaints whole again.
    h.app.resize(400, 300, 1000);
    h.pump(1200);
    assert.deepEqual(h.app.damage(), { x: 0, y: 0, w: 400, h: 300 }, "after a resize: everything");
  });

  await T("damage: a canvas fed only the dirty rects equals the full present buffer through hover, focus, clicks and a pause", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    let canvas = new Uint8ClampedArray(320 * 240 * 4);
    let now = 1000;
    const settle = () => {
      const n = h.ctx.calls.length;
      h.pump((now += 16));
      for (const c of h.ctx.calls.slice(n)) {
        for (let y = c.dy; y < c.dy + c.dh; y += 1) {
          const o = (y * c.img.width + c.dx) * 4;
          canvas.set(c.img.data.subarray(o, o + c.dw * 4), o);
        }
      }
      assert.deepEqual(Array.from(canvas), Array.from(h.app.frameImage().data), "the canvas shows the whole buffer");
    };
    settle();
    const move = (x, y) => { h.app.pointer(POINTER_KIND.MOVE, x, y); settle(); };
    h.tabTo(1); settle(); // the text input
    h.tabTo(1); settle(); // the button
    const btn = h.center();
    move(...btn);
    move(10, 230);
    h.tabTo(1); settle();
    move(...h.center());
    h.click(...btn); settle();
    h.tabTo(1); settle();
    for (let i = 0; i < 4; i += 1) settle();
    h.app.pointer(POINTER_KIND.LEAVE, 0, 0); settle();
  });

  await T("idle: with the animation paused a frame returns 0 and presents nothing", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    assert.ok(h.pump(1016) & FRAME.PAINTED, "the animation paints every frame");
    h.tabTo(2); // the Pause button
    h.click(...h.center());
    assert.equal(h.paused(), 1, "the toggle took");
    let now = 1032;
    for (let i = 0; i < 4; i += 1) h.pump((now += 16)); // settle: focus and hover repaints
    const before = h.ctx.calls.length;
    for (let i = 0; i < 3; i += 1) assert.equal(h.pump((now += 16)), 0, "idle frame");
    assert.equal(h.ctx.calls.length, before, "no putImageData while idle");
  });

  await T("key map: ArrowLeft and ArrowRight are known and differ; an unknown code is undefined", async () => {
    const h = await boot(tag);
    const m = h.app.keyMap();
    assert.notEqual(m.get("ArrowLeft"), undefined);
    assert.notEqual(m.get("ArrowRight"), undefined);
    assert.notEqual(m.get("ArrowLeft"), m.get("ArrowRight"));
    assert.equal(m.get("NoSuchCode"), undefined);
    assert.equal(new Set(m.values()).size, m.size, "every code has its own ordinal");
  });

  await T("edges: ArrowLeft down on the focused Image is consumed and held=1; up releases it", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    h.tabTo(3);
    assert.equal(h.held(), 0);
    const down = h.app.key(h.keys.get("ArrowLeft"), KEY_ACTION.DOWN, 0);
    assert.ok(down & KEY.CONSUMED, "down consumed");
    assert.equal(down & KEY.TRANSLATED, 0, "a consumed edge owes no translated key");
    assert.equal(h.held(), 1);
    const up = h.app.key(h.keys.get("ArrowLeft"), KEY_ACTION.UP, 0);
    assert.ok(up & KEY.CONSUMED, "the recipient gets its up");
    assert.equal(h.held(), 0);
  });

  await T("pairing: a down then focus(false) releases it; a later up leaves the count at 0", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    h.tabTo(3);
    h.app.key(h.keys.get("ArrowLeft"), KEY_ACTION.DOWN, 0);
    assert.equal(h.held(), 1);
    h.app.focus(false);
    assert.equal(h.held(), 0, "released on blur");
    h.app.key(h.keys.get("ArrowLeft"), KEY_ACTION.UP, 0);
    assert.equal(h.held(), 0, "the late up is dropped");
  });

  await T("click: down+up on the focused Button adds exactly 1; down inside, up outside adds none", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    h.tabTo(1); // the Button
    const r = h.app.focusRect();
    assert.ok(r.w > 0 && r.h > 0, "the Button has a rect");
    const [cx, cy] = h.center();
    assert.equal(h.clicks(), 0);
    h.click(cx, cy);
    assert.equal(h.clicks(), 1, "one click");
    h.app.pointer(POINTER_KIND.DOWN, cx, cy, 0, BUTTONS.PRIMARY);
    h.app.pointer(POINTER_KIND.UP, cx, 230); // below every control
    assert.equal(h.clicks(), 1, "released elsewhere: no click");
  });

  await T("memory growth: a resize that grows memory leaves frameImage valid at the new size", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    const cachedBuffer = h.app.memory.buffer;
    assert.equal(h.app.frameImage().data.length, 320 * 240 * 4);
    assert.equal(h.app.resize(4000, 3000, 1000), true, "the module took the big surface");
    assert.notEqual(h.app.memory.buffer, cachedBuffer, "memory.buffer is a new object: the old views are detached");
    h.pump(2000);
    const rec = h.ctx.calls[h.ctx.calls.length - 1].img;
    assert.deepEqual([rec.width, rec.height], [4000, 3000]);
    const img = h.app.frameImage();
    assert.equal(img.data.length, 4000 * 3000 * 4);
    assert.doesNotThrow(() => img.data.slice(0, 16), "reading the view does not throw");
    assert.equal(img.data[3], 255);
  });

  await T("text: UTF-8 is committed in scalar-aligned chunks (9000 bytes cross the 4096 staging cut)", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    assert.ok(h.pump(1016) & FRAME.TEXT_FOCUS, "the TextInput holds focus first");
    assert.equal(h.app.text("a\u{1F600}"), 2);
    assert.equal(h.app.text("あ".repeat(3000)), 3000, "no chunk was cut inside a scalar");
  });

  await T("translated: the page's key translation and the module's verdicts agree", async () => {
    const h = await boot(tag);
    const keys = h.keys;
    assert.equal(translateKey({ key: "ArrowLeft" }, keys), chordWire(keys.get("ArrowLeft")));
    assert.equal(translateKey({ key: "ArrowLeft", shiftKey: true }, keys), chordWire(keys.get("ArrowLeft"), MODS.SHIFT));
    assert.equal(translateKey({ key: "c", ctrlKey: true }, keys), chordWire(keys.get("KeyC"), MODS.CTRL));
    assert.equal(translateKey({ key: "F5" }, keys), 0);
    assert.equal(h.app.translated(0xd800), TRANSLATED.REJECTED, "a surrogate is not a scalar");
    assert.equal(h.app.translated(0x41), TRANSLATED.HANDLED);
  });

  await T("translated: every case of the shared key table (src/backends/key_cases.json, also run through the host's translate)", async () => {
    const h = await boot(tag);
    const table = JSON.parse(await readFile(path.join(here, "..", "src", "backends", "key_cases.json"), "utf8"));
    assert.ok(table.cases.length > 20);
    const modsOf = (letters) => [...letters].reduce((m, ch) => m | { s: MODS.SHIFT, c: MODS.CTRL, a: MODS.ALT, m: MODS.META }[ch], 0);
    for (const c of table.cases) {
      const wire = translateKey(c.page, h.keys, !!c.page.apple);
      const e = c.expect;
      if (e === null) assert.equal(wire, 0, c.name);
      else if ("text" in e) assert.equal(wire, e.text, c.name);
      else if ("chord" in e) {
        assert.ok(h.keys.has(e.dom), `${c.name}: dom ${e.dom} is no key code the module knows`);
        assert.equal(wire, chordWire(h.keys.get(e.dom), modsOf(e.mods)), c.name);
      }
      else assert.equal(wire === chordWire(h.keys.get("ContextMenu"), 0), e.context, c.name);
    }
  });

  await T("translated: a pasted Nerd Font glyph is one text scalar", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    assert.equal(translateKey({ key: "\uf003" }, h.keys), 0xf003);
    assert.ok(isText(0xf003));
    const before = h.app.focusRect();
    assert.equal(h.app.translated(0xf003), TRANSLATED.HANDLED);
    assert.deepEqual(h.app.focusRect(), before, "the focused control is unchanged");
  });

  await T("translated: the old command codes are refused", async () => {
    const h = await boot(tag);
    assert.equal(h.app.translated(0x0d), TRANSLATED.REJECTED);
    assert.equal(h.app.translated(0x19), TRANSLATED.REJECTED);
  });

  await T("text anchor: the caret rect of the TextInput moves right as text is committed; zero-sized for the Image", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    const a0 = h.app.textAnchor();
    assert.ok(a0.w > 0 && a0.h > 0, "the focused TextInput has a caret rect");
    h.app.text("ab");
    h.pump(1016);
    const a2 = h.app.textAnchor();
    assert.ok(a2.x > a0.x, "the caret moved right");
    assert.equal(a2.y, a0.y);
    h.tabTo(3);
    const z = h.app.textAnchor();
    assert.equal(z.w + z.h, 0, "the Image takes no text");
  });

  // The canvas path: these assert the page half without the mirror (`a11y: "off"`), the opt-out.
  const mountedTest = (name, fn) => T(name, async () => {
    const m = await bootMounted(tag, { a11y: "off" });
    try { await fn(m); } finally { m.running.stop(); m.dom.restore(); }
  });

  await mountedTest("dom: an `input` carrying \"é\" commits it to the TextInput", async (m) => {
    assert.equal(m.doc.activeElement, m.ta, "the element holds focus while the TextInput does");
    assert.equal(inputValue(m.app), "");
    m.ta.value = "é";
    m.ta.fire("input", { data: "é", inputType: "insertText" });
    assert.equal(inputValue(m.app), "é");
    assert.equal(m.ta.value, "", "the element is cleared");
  });

  await mountedTest("dom: a composition commits only its final string; the interim never enters", async (m) => {
    const real = m.app.preedit.bind(m.app);
    const pre = [];
    m.app.preedit = (str, cursor) => { pre.push(str); return real(str, cursor); };
    m.ta.fire("compositionstart", {});
    m.ta.value = "に";
    m.ta.fire("compositionupdate", { data: "に" });
    m.ta.fire("input", { data: "に", inputType: "insertCompositionText", isComposing: true });
    assert.equal(inputValue(m.app), "", "the interim string stays in the element");
    m.ta.fire("compositionend", { data: "日本" });
    assert.equal(inputValue(m.app), "日本");
    m.ta.fire("input", { data: "日本", inputType: "insertText" }); // a trailing input repeating the commit
    assert.equal(inputValue(m.app), "日本", "the same commit is not entered twice");
    assert.deepEqual(pre, ["", "に", ""], "the module saw the composition start, the interim string, and the clear before the commit");
  });

  await mountedTest("dom: compositionupdate forwards the string and the caret as UTF-8 bytes", async (m) => {
    const real = m.app.preedit.bind(m.app);
    const seen = [];
    m.app.preedit = (str, cursor) => { seen.push([str, cursor]); return real(str, cursor); };
    m.ta.fire("compositionstart", {});
    m.ta.value = "にほ"; // taBase is the field's committed text, empty here
    m.ta.selectionStart = 1; // after the first character (UTF-16)
    m.ta.fire("compositionupdate", { data: "にほ" });
    assert.deepEqual(seen.at(-1), ["にほ", 1]);
    // The wrapper's own encoding: 6 bytes, the caret at byte 3 (red when the module is handed UTF-16 units).
    const calls = [];
    const raw = m.app.x;
    m.app.x = { ...raw, prism_web_preedit: (len, a, b) => { calls.push([len, a, b]); return raw.prism_web_preedit(len, a, b); } };
    real("にほ", 1);
    real("にほ", null);
    m.app.x = raw;
    assert.deepEqual(calls, [[6, 3, 3], [6, 0xFFFFFFFF, 0xFFFFFFFF]]);
    m.ta.fire("compositionend", { data: "" });
  });

  await mountedTest("dom: a blur during a composition clears the preedit", async (m) => {
    const real = m.app.preedit.bind(m.app);
    const seen = [];
    m.app.preedit = (str, cursor) => { seen.push(str); return real(str, cursor); };
    m.ta.fire("compositionstart", {});
    m.ta.fire("compositionupdate", { data: "に" });
    seen.length = 0;
    m.ta.fire("blur", { relatedTarget: null });
    assert.deepEqual(seen, [""]);
    m.ta.fire("compositionend", { data: "" });
  });

  await mountedTest("dom: an internal focus move swallows the browser's commit", async (m) => {
    m.ta.fire("compositionstart", {});
    m.ta.value = "にほ";
    m.ta.fire("compositionupdate", { data: "にほ" });
    let cancels = 1;
    m.app.takeCompositionCancel = () => cancels-- > 0; // the module committed the composition when focus moved
    m.dom.step(1032);
    m.ta.fire("compositionend", { data: "にほ" }); // the blur/focus the page did ends the browser's composition
    assert.equal(inputValue(m.app), "", "the page forwarded nothing: prism already inserted the text");
    m.ta.fire("compositionstart", {}); // a later, ordinary composition commits again
    m.ta.fire("compositionend", { data: "x" });
    assert.equal(inputValue(m.app), "x");
  });

  await mountedTest("dom: after a swallowed compositionend a trailing `input` repeating it is not typed (b11 M2)", async (m) => {
    m.ta.fire("compositionstart", {});
    m.ta.value = "にほ";
    m.ta.fire("compositionupdate", { data: "にほ" });
    let cancels = 1;
    m.app.takeCompositionCancel = () => cancels-- > 0;
    m.dom.step(1032);
    m.ta.fire("compositionend", { data: "にほ" });
    m.ta.fire("input", { data: "にほ", inputType: "insertText" }); // Safari's trailing input
    assert.equal(inputValue(m.app), "", "neither the swallowed end nor the input reached the new field");
  });

  await mountedTest("dom: an asynchronously dispatched compositionend is still swallowed (b11 L6)", async (m) => {
    m.ta.fire("compositionstart", {});
    m.ta.value = "にほ";
    m.ta.fire("compositionupdate", { data: "にほ" });
    let cancels = 1;
    m.app.takeCompositionCancel = () => cancels-- > 0;
    m.dom.step(1032);
    await new Promise((res) => setTimeout(res, 20)); // well past the old zero-delay clear
    m.ta.fire("compositionend", { data: "にほ" });
    assert.equal(inputValue(m.app), "", "the late compositionend is the one prism already inserted");
    m.ta.fire("keydown", { code: "KeyA", key: "a" }); // a key press ends the swallow: a later end is a new composition's
    m.ta.fire("compositionstart", {});
    m.ta.fire("compositionend", { data: "x" });
    assert.equal(inputValue(m.app), "x");
  });

  await mountedTest("dom: AltGr text (Ctrl+Alt with a printable key) is no chord; the element's input carries it", async (m) => {
    const d = m.ta.fire("keydown", { code: "KeyQ", key: "@", ctrlKey: true, altKey: true });
    assert.equal(d.defaultPrevented, false, "the element produces the character");
    m.ta.value = "@";
    m.ta.fire("input", { data: "@", inputType: "insertText" });
    assert.equal(inputValue(m.app), "@");
  });

  await mountedTest("dom: keys during a composition forward nothing", async (m) => {
    m.ta.fire("compositionstart", {});
    const enter = m.ta.fire("keydown", { code: "Enter", key: "Enter", isComposing: true });
    assert.equal(enter.defaultPrevented, false, "the IME owns the key");
    const flagged = m.ta.fire("keydown", { code: "Backspace", key: "Backspace" }); // no isComposing: the composing state alone
    assert.equal(flagged.defaultPrevented, false);
    m.ta.fire("compositionend", { data: "x" });
    assert.equal(inputValue(m.app), "x");
  });

  await mountedTest("dom: during a composition a keyup still reaches the module (ups never translate); a keydown does not", async (m) => {
    const seen = [];
    const real = m.app.key.bind(m.app);
    m.app.key = (ordinal, action, mods) => { seen.push(action); return real(ordinal, action, mods); };
    m.ta.fire("compositionstart", {});
    m.ta.fire("keydown", { code: "KeyA", key: "a" });
    assert.deepEqual(seen, [], "the down belongs to the IME");
    m.ta.fire("keyup", { code: "KeyA", key: "a" });
    assert.equal(seen.length, 1, "the up is forwarded so no key stays held in the pairing table");
    m.ta.fire("compositionend", { data: "" });
  });

  await mountedTest("dom: a resize the module refuses leaves the canvas at its old size", async (m) => {
    const w = m.canvas.width, h = m.canvas.height;
    const real = m.app.resize.bind(m.app);
    m.app.resize = () => false;
    m.dom.observers[0].cb([{ contentRect: { width: w + 100, height: h + 100 } }]);
    assert.equal(m.canvas.width, w, "the canvas is not resized (and so not cleared) for a refused resize");
    assert.equal(m.canvas.height, h);
    m.app.resize = real;
    m.dom.observers[0].cb([{ contentRect: { width: w + 100, height: h + 100 } }]);
    assert.equal(m.canvas.width, w + 100, "an accepted resize sizes the canvas");
  });

  await mountedTest("dom: printable keys keep their default with the element focused, so text enters once; command keys translate", async (m) => {
    const a = m.ta.fire("keydown", { code: "KeyA", key: "a" });
    assert.equal(a.defaultPrevented, false, "the element produces the text");
    assert.equal(inputValue(m.app), "", "no translated copy of the key");
    m.ta.value = "a";
    m.ta.fire("input", { data: "a", inputType: "insertText" });
    m.ta.fire("keyup", { code: "KeyA", key: "a" });
    assert.equal(inputValue(m.app), "a", "entered once");
    const bs = m.ta.fire("keydown", { code: "Backspace", key: "Backspace" });
    assert.equal(bs.defaultPrevented, true, "a command key is translated and its default prevented");
    assert.equal(inputValue(m.app), "");
    m.ta.fire("keyup", { code: "Backspace", key: "Backspace" });
    const bi = m.ta.fire("beforeinput", { inputType: "deleteContentBackward" }); // a soft keyboard's Backspace
    assert.equal(bi.defaultPrevented, true);
  });

  await mountedTest("dom: Shift+Insert on the textarea is the browser's paste (not translated, not prevented); Ctrl+Insert and plain Insert still translate (01M9V8719)", async (m) => {
    const sent = [];
    const real = m.app.translated.bind(m.app);
    m.app.translated = (w) => { sent.push(w); return real(w); };
    const si = m.ta.fire("keydown", { code: "Insert", key: "Insert", shiftKey: true });
    assert.equal(si.defaultPrevented, false, "the native paste runs and arrives through input");
    assert.deepEqual(sent, [], "nothing was translated");
    const ci = m.ta.fire("keydown", { code: "Insert", key: "Insert", ctrlKey: true });
    assert.equal(ci.defaultPrevented, true, "Ctrl+Insert is still prism's");
    assert.equal(sent.length, 1);
    const pi = m.ta.fire("keydown", { code: "Insert", key: "Insert" });
    assert.equal(pi.defaultPrevented, true, "plain Insert unchanged");
    assert.equal(sent.length, 2);
  });

  await mountedTest("dom: Delete, Ctrl+Delete and Shift+Delete reach the TextInput as translated chords (01M9V8719)", async (m) => {
    const press = (code, props = {}) => { const e = m.ta.fire("keydown", { code, key: code, ...props }); m.ta.fire("keyup", { code, key: code, ...props }); return e; };
    m.ta.value = "ab cd";
    m.ta.fire("input", { data: "ab cd", inputType: "insertText" });
    assert.equal(inputValue(m.app), "ab cd");
    press("Home");
    const d = press("Delete");
    assert.equal(d.defaultPrevented, true, "Delete is a command key: translated, its default prevented");
    assert.equal(inputValue(m.app), "b cd", "Delete removed the character after the caret");
    press("Delete", { ctrlKey: true });
    assert.equal(inputValue(m.app), " cd", "Ctrl+Delete removed the word after the caret");
    const sd = press("Delete", { shiftKey: true });
    assert.equal(sd.defaultPrevented, true, "Shift+Delete reaches prism too");
  });

  await mountedTest("dom: the element is placed at the caret rect and follows it", async (m) => {
    const a0 = m.app.textAnchor();
    assert.equal(m.ta.style.left, `${a0.x}px`);
    assert.equal(m.ta.style.top, `${a0.y}px`);
    assert.equal(m.ta.style.height, `${a0.h}px`);
    m.ta.fire("input", { data: "ab" });
    m.dom.step(1032);
    const a1 = m.app.textAnchor();
    assert.ok(a1.x > a0.x);
    assert.equal(m.ta.style.left, `${a1.x}px`);
  });

  await mountedTest("dom: focus follows the focused control: the Image takes it back to the canvas, the TextInput to the element", async (m) => {
    assert.equal(m.doc.activeElement, m.ta, "TextInput focused: the element holds DOM focus");
    m.ta.fire("keydown", { code: "Tab", key: "Tab" });
    m.ta.fire("keydown", { code: "Tab", key: "Tab" });
    m.ta.fire("keydown", { code: "Tab", key: "Tab" }); // input -> Button -> Pause -> Image
    m.dom.step(1032);
    assert.equal(m.app.textAnchor().w + m.app.textAnchor().h, 0, "the Image holds focus");
    assert.equal(m.doc.activeElement, m.canvas, "the canvas holds DOM focus");
    m.canvas.fire("pointerdown", { clientX: 4, clientY: 4, pointerId: 1, button: 0, buttons: 1 }); // a click on the TextInput row
    m.canvas.fire("pointerup", { clientX: 4, clientY: 4, pointerId: 1, button: 0, buttons: 0 });
    m.dom.step(1048);
    assert.equal(m.doc.activeElement, m.ta, "back on the TextInput: the element holds DOM focus");
  });

  await mountedTest("dom: the hand-off between canvas and element is not the host losing the keyboard", async (m) => {
    const calls = [];
    const real = m.app.focus.bind(m.app);
    m.app.focus = (f) => { calls.push(f); real(f); };
    m.canvas.focus(); // the pointer-down path: the element blurs towards the canvas
    m.dom.step(1032); // and the next frame hands focus back to the element
    assert.equal(m.doc.activeElement, m.ta);
    assert.ok(!calls.includes(false), "no focus(false) during the hand-offs");
    m.ta.blur(); // focus leaves the host entirely
    assert.deepEqual(calls.slice(-1), [false]);
    m.dom.step(1048);
    assert.equal(m.doc.activeElement, m.doc.body, "the page does not take the keyboard back");
  });


  // ── buttons, capture and the wheel ───────────────────────────────────────────────────────────────
  // The Slider and the ScrollViewer below the Image are reached by Tab, as a keyboard user does (the Image's
  // edge handler consumes every key it is offered, yet Tab moves past it), and the focus rect is then the
  // control's rect. The surface is 320x340: the ScrollViewer shows about half of its ten rows.

  /** Tab to the next ring member and answer its rect. */
  const tabFocus = (h) => {
    h.tap("Tab");
    return h.app.focusRect();
  };
  /** The Slider's and the ScrollViewer's rects (surface pixels) in an already-framed demo. */
  const findRects = (h) => {
    h.tabTo(3);
    const img = h.app.focusRect();
    const slider = tabFocus(h);
    const viewer = tabFocus(h);
    assert.ok(slider.w > 0 && slider.h > 0 && viewer.w > 0 && viewer.h > 0, "the Slider and the ScrollViewer have rects");
    assert.ok(viewer.y > slider.y && slider.y >= img.y + img.h, "they sit below the Image, in order");
    assert.ok(viewer.h < 10 * 14, `the viewer shows fewer rows than it holds (${viewer.h}px)`);
    return { slider, viewer };
  };
  const mid = (r) => [r.x + (r.w >> 1), r.y + (r.h >> 1)];

  /** A booted, framed demo at 320x340 with the Slider's and the ScrollViewer's rects. */
  const pointerRig = async () => {
    const h = await boot(tag);
    h.app.resize(320, 340, 1000);
    h.pump(1000);
    return { h, ...findRects(h), mid };
  };

  await T("tab: Tab passes through the Image, whose edge handler takes every key, to the Slider and the ScrollViewer, and Shift-Tab returns", async () => {
    const h = await boot(tag);
    h.app.resize(320, 340, 1000);
    h.pump(1000);
    h.tabTo(3);
    const img = h.app.focusRect();
    const heldBefore = h.held();
    const slider = tabFocus(h);
    assert.ok(slider.y >= img.y + img.h, "Tab left the Image for the Slider below it");
    assert.equal(h.held(), heldBefore, "the Image was not offered the Tab edge");
    const viewer = tabFocus(h);
    assert.ok(viewer.y > slider.y, "and on to the ScrollViewer");
    assert.equal(translateKey({ key: "Tab", shiftKey: true }, h.keys), chordWire(h.keys.get("Tab"), MODS.SHIFT), "Shift-Tab is the Tab chord with Shift, not Tab again");
    h.tap("Tab", 1); // Shift-Tab
    assert.deepEqual(h.app.focusRect(), slider);
    h.tap("Tab", 1);
    assert.deepEqual(h.app.focusRect(), img, "Shift-Tab re-enters the Image");
    h.tap("Tab", 1);
    assert.notDeepEqual(h.app.focusRect(), img, "and leaves it again");
  });

  await T("slider: a down, a move outside the canvas and an up: the value follows, the click counter does not move", async () => {
    const { h, slider, mid } = await pointerRig();
    const [cx, cy] = mid(slider);
    assert.equal(h.slider(), 0);
    const d = h.app.pointer(POINTER_KIND.DOWN, cx, cy, POINTER_BUTTON.PRIMARY, BUTTONS.PRIMARY);
    assert.ok(d & POINTER.CONSUMED && d & POINTER.CAPTURED, "the Slider took the press and holds capture");
    const mid1 = h.slider();
    assert.ok(mid1 > 20 && mid1 < 80, `the value followed the press (${mid1})`);
    const far = h.app.pointer(POINTER_KIND.MOVE, 5000, -300, 0, BUTTONS.PRIMARY);
    assert.ok(far & POINTER.CAPTURED, "outside the canvas the capture still routes");
    assert.equal(h.slider(), 100, "a move far right and above the canvas pins the value at its maximum");
    h.app.pointer(POINTER_KIND.MOVE, -5000, 9000, 0, BUTTONS.PRIMARY);
    assert.equal(h.slider(), 0, "and far left at its minimum");
    const u = h.app.pointer(POINTER_KIND.UP, -5000, 9000);
    assert.equal(u & POINTER.CAPTURED, 0, "the up ends the capture");
    assert.equal(h.clicks(), 0, "no click ran");
    h.app.pointer(POINTER_KIND.MOVE, cx, cy);
    assert.equal(h.slider(), 0, "a move after the up drags nothing");
  });

  await T("cancel: after a consumed down a cancel releases it; a later move and up change nothing", async () => {
    const { h, slider, mid } = await pointerRig();
    const [cx, cy] = mid(slider);
    h.app.pointer(POINTER_KIND.DOWN, slider.x + 2, cy, 0, BUTTONS.PRIMARY);
    const down = h.slider();
    h.app.pointer(POINTER_KIND.CANCEL, 0, 0);
    const mv = h.app.pointer(POINTER_KIND.MOVE, 5000, cy, 0, BUTTONS.PRIMARY);
    assert.equal(mv & POINTER.CAPTURED, 0, "no capture after the cancel");
    h.app.pointer(POINTER_KIND.UP, 5000, cy);
    assert.equal(h.slider(), down, "neither the move nor the up moved the value");
    assert.equal(h.clicks(), 0);
    void cx;
  });

  await T("buttons: a move whose mask lost the held button is the up the page missed; the drag ends", async () => {
    const { h, slider, mid } = await pointerRig();
    const [cx, cy] = mid(slider);
    h.app.pointer(POINTER_KIND.DOWN, slider.x + 2, cy, 0, BUTTONS.PRIMARY);
    const down = h.slider();
    const mv = h.app.pointer(POINTER_KIND.MOVE, 5000, cy, 0, 0); // the mouse went up outside the window
    assert.equal(mv & POINTER.CAPTURED, 0, "the router was owed its up");
    assert.equal(h.slider(), down, "the move did not drag");
    h.app.pointer(POINTER_KIND.MOVE, 5000, cy, 0, BUTTONS.PRIMARY); // a stale held mask on a later move is a hover, not a drag
    assert.equal(h.slider(), down);
    void cx;
  });

  await T("out of range: a kind, a button or a wheel unit past the table reaches nothing", async () => {
    const { h, slider, viewer, mid } = await pointerRig();
    const [cx, cy] = mid(slider);
    assert.equal(h.app.x.prism_web_pointer(6, cx, cy, 0, 1, 0), 0, "kind 6");
    assert.equal(h.app.x.prism_web_pointer(0xffffffff, cx, cy, 0, 1, 0), 0, "kind -1");
    assert.equal(h.app.x.prism_web_pointer(POINTER_KIND.DOWN, cx, cy, 3, 1, 0), 0, "button 3");
    assert.equal(h.app.x.prism_web_pointer(POINTER_KIND.DOWN, cx, cy, 0xffffffff, 1, 0), 0, "button -1");
    assert.equal(h.slider(), 0, "nothing reached the Slider");
    const [vx, vy] = mid(viewer);
    assert.equal(h.app.x.prism_web_wheel(vx, vy, 0, 360, 3, 0), 0, "unit 3");
    assert.equal(h.app.x.prism_web_wheel(vx, vy, 0, 360, 0xffffffff, 0), 0, "unit -1");
    h.pump(1016);
    assert.equal(h.scroll(), 0, "nothing reached the viewer");
    // The same press with a valid button does reach it.
    assert.ok(h.app.pointer(POINTER_KIND.DOWN, cx, cy, 0, 1) & POINTER.CONSUMED);
    assert.ok(h.slider() > 0);
  });

  await T("wheel: a line wheel over the viewer scrolls it; at the limit it does not", async () => {
    const { h, viewer, mid } = await pointerRig();
    const [vx, vy] = mid(viewer);
    assert.equal(h.scroll(), 0);
    const f = h.app.wheel(vx, vy, 0, 360, WHEEL_UNIT.LINE);
    assert.ok(f & POINTER.CONSUMED, "consumed");
    h.pump(1016);
    assert.equal(h.scroll(), 48, "three 16px lines (the native look scrolls in pixels)");
    let last = 0;
    for (let i = 0; i < 20; i += 1) last = h.app.wheel(vx, vy, 0, 360, WHEEL_UNIT.LINE);
    assert.equal(last & POINTER.CONSUMED, 0, "at the limit nothing moved");
    h.pump(1032);
    const end = h.scroll();
    assert.ok(end > 3, "it reached the end");
    assert.ok(h.app.wheel(vx, vy, 0, -360, WHEEL_UNIT.LINE) & POINTER.CONSUMED, "back up");
    // Nothing under the wheel scrolls: the TextInput row.
    assert.equal(h.app.wheel(4, 4, 0, 360, WHEEL_UNIT.LINE) & POINTER.CONSUMED, 0);
  });

  const mountedRig = async (name, fn) => mountedTest(name, async (m) => {
    m.dom.observers[0].cb([{ contentRect: { width: 320, height: 340 } }]);
    m.dom.step(1032);
    const { slider, viewer } = findRects(m);
    m.dom.step(1048);
    await fn(m, slider, viewer);
  });
  const centre = mid;

  await mountedRig("dom: a wheel over the viewer is preventDefaulted; at the limit and over a non-scroller it is not", async (m, _s, viewer) => {
    const [x, y] = centre(viewer);
    const wheel = (cx, cy, dy, mode = 1) => m.canvas.fire("wheel", { clientX: cx, clientY: cy, deltaX: 0, deltaY: dy, deltaMode: mode });
    const first = wheel(x, y, 3);
    assert.equal(first.defaultPrevented, true, "consumed: the page does not scroll");
    m.dom.step(1064);
    assert.equal(m.scroll(), 48);
    for (let i = 0; i < 20; i += 1) wheel(x, y, 3);
    const atLimit = wheel(x, y, 3);
    assert.equal(atLimit.defaultPrevented, false, "at the limit the wheel is the browser's");
    assert.equal(wheel(4, 4, 3).defaultPrevented, false, "over a control that scrolls nothing");
    const reg = [...(m.canvas.listenerOpts.get("wheel") ?? [])];
    assert.deepEqual(reg, [{ passive: false }], "registered non-passive");
  });

  await mountedRig("dom: wheel deltas cross by mode: lines and pages in 120ths, pixels scaled by the backing ratio", async (m, _s, viewer) => {
    const seen = [];
    const real = m.app.wheel.bind(m.app);
    m.app.wheel = (...a) => { seen.push(a); return real(...a); };
    const [x, y] = centre(viewer);
    m.canvas.fire("wheel", { clientX: x, clientY: y, deltaX: 1, deltaY: 3, deltaMode: 1 });
    m.canvas.fire("wheel", { clientX: x, clientY: y, deltaX: 0, deltaY: 1, deltaMode: 2, shiftKey: true });
    m.canvas.getBoundingClientRect = () => ({ left: 0, top: 0, width: m.canvas.width / 2, height: m.canvas.height / 2 }); // a 2x backing ratio
    m.canvas.fire("wheel", { clientX: x / 2, clientY: y / 2, deltaX: 5, deltaY: 40, deltaMode: 0 });
    assert.deepEqual(seen[0].slice(2), [120, 360, WHEEL_UNIT.LINE, 0]);
    assert.deepEqual(seen[1].slice(2), [0, 120, WHEEL_UNIT.PAGE, 1], "a page, with its modifier");
    assert.deepEqual(seen[2], [x, y, 10, 80, WHEEL_UNIT.PIXEL, 0], "pixels are scaled, and the position is in backing pixels");
  });

  await mountedRig("dom: pointercancel after a consumed down leaves no capture: a later move and up change nothing", async (m, slider) => {
    const [x, y] = [slider.x + 2, slider.y + (slider.h >> 1)];
    const ev = (extra) => ({ pointerId: 1, isPrimary: true, ...extra });
    const down = m.canvas.fire("pointerdown", ev({ clientX: x, clientY: y, button: 0, buttons: 1 }));
    assert.equal(down.defaultPrevented, true);
    const held = m.slider();
    m.canvas.fire("pointercancel", ev({ clientX: x, clientY: y }));
    m.canvas.fire("pointermove", ev({ clientX: 5000, clientY: y, buttons: 1 }));
    m.canvas.fire("pointerup", ev({ clientX: 5000, clientY: y, button: 0, buttons: 0 }));
    assert.equal(m.slider(), held, "the gesture was taken away");
    assert.equal(m.clicks(), 0);
  });

  await mountedRig("dom: a drag follows the pointer outside the canvas; `lostpointercapture` after the up is not a cancel, before it is", async (m, slider) => {
    const y = slider.y + (slider.h >> 1);
    const ev = (extra) => ({ pointerId: 1, isPrimary: true, ...extra });
    const kinds = [];
    const real = m.app.pointer.bind(m.app);
    m.app.pointer = (k, ...a) => { kinds.push(k); return real(k, ...a); };
    m.canvas.fire("pointerdown", ev({ clientX: slider.x + 2, clientY: y, button: 0, buttons: 1 }));
    m.canvas.fire("pointermove", ev({ clientX: 9000, clientY: -40, buttons: 1 }));
    assert.equal(m.slider(), 100, "the value follows a pointer outside the canvas");
    m.canvas.fire("pointerup", ev({ clientX: 9000, clientY: -40, button: 0, buttons: 0 }));
    m.canvas.fire("lostpointercapture", ev({}));
    assert.deepEqual(kinds, [POINTER_KIND.DOWN, POINTER_KIND.MOVE, POINTER_KIND.UP], "the release's own lostpointercapture sends nothing");
    m.canvas.fire("pointerdown", ev({ clientX: slider.x + 2, clientY: y, button: 0, buttons: 1 }));
    m.canvas.fire("lostpointercapture", ev({})); // the browser took the capture away mid-drag
    assert.equal(kinds.at(-1), POINTER_KIND.CANCEL);
  });

  await mountedRig("dom: only primary pointers and known buttons cross", async (m, slider) => {
    const y = slider.y + (slider.h >> 1);
    const seen = [];
    const real = m.app.pointer.bind(m.app);
    m.app.pointer = (...a) => { seen.push(a); return real(...a); };
    m.canvas.fire("pointerdown", { pointerId: 2, isPrimary: false, clientX: slider.x + 2, clientY: y, button: 0, buttons: 1 });
    m.canvas.fire("pointerdown", { pointerId: 1, isPrimary: true, clientX: slider.x + 2, clientY: y, button: 3, buttons: 8 });
    assert.deepEqual(seen, []);
    const right = m.canvas.fire("pointerdown", { pointerId: 1, isPrimary: true, clientX: slider.x + 2, clientY: y, button: 2, buttons: 2 });
    assert.equal(seen[0][3], POINTER_BUTTON.SECONDARY, "the DOM's right button is the module's secondary");
    assert.equal(seen[0][4], BUTTONS.SECONDARY);
    assert.equal(right.defaultPrevented, true);
  });


  // ── the accessibility mirror ─────────────────────────────────────────────────────────────────────
  // The default mount: the mirror on. Boxes are relative to the parent element; `absBox` sums them to the
  // surface pixels the module's `focusRect` is in (the fake canvas is 1:1 with its backing store).

  const mirrorTest = (name, fn) => T(name, async () => {
    const m = await bootMounted(tag);
    let t = 1032;
    m.next = () => m.dom.step((t += 16));
    try { await fn(m); } finally { m.running.stop(); m.dom.restore(); }
  });
  const walk = (el, f) => { f(el); for (const c of el.children) walk(c, f); };
  const findEl = (m, pred) => { let r = null; walk(m.running.a11y.root, (e) => { if (!r && pred(e)) r = e; }); return r; };
  const byLabel = (m, label) => findEl(m, (e) => e.attrs["aria-label"] === label);
  const absBox = (m, el) => {
    let x = 0, y = 0;
    for (let n = el; n && n !== m.running.a11y.root; n = n.parentNode) { x += parseFloat(n.style.left); y += parseFloat(n.style.top); }
    return { x, y, w: parseFloat(el.style.width), h: parseFloat(el.style.height) };
  };
  const press = (m, code) => {
    const at = m.doc.activeElement;
    at.fire("keydown", { code, key: code });
    at.fire("keyup", { code, key: code });
    m.next();
  };

  await mirrorTest("mirror: Alt+letter on a control's access key is handled and default-prevented; on none the browser keeps it (M6, 01M9V871N)", async (m) => {
    const alt = (code, key, extra = {}) => m.canvas.fire("keydown", { code, key, altKey: true, ...extra });
    const before = counters(m.app).paused;
    const miss = alt("KeyZ", "z");
    assert.equal(miss.defaultPrevented, false, "no control has the Z access key: the press is the browser's (a menu, Firefox's menu bar)");
    const missDigit = alt("Digit9", "9");
    assert.equal(missDigit.defaultPrevented, false);
    const hit = alt("KeyP", "p");
    assert.equal(hit.defaultPrevented, true, "the Pause button's access key is taken from the browser");
    m.canvas.fire("keyup", { code: "KeyP", key: "p", altKey: true });
    m.next();
    assert.notEqual(counters(m.app).paused, before, "and it activated the button");
    const shifted = alt("KeyP", "P", { shiftKey: true });
    assert.equal(shifted.defaultPrevented, true, "Alt+Shift+P is the chord too");
  });

  await mirrorTest("mirror: a control that an access key activates carries aria-keyshortcuts; cues off removes it (M6, 01M9V871N)", async (m) => {
    const pause = byLabel(m, "Pause");
    assert.ok(pause, "the name is the stripped label");
    assert.equal(pause.attrs["aria-keyshortcuts"], "Alt+P");
    assert.equal(byLabel(m, "Click me").attrs["aria-keyshortcuts"], undefined, "a label with no access key advertises none");
    m.app.mnemonicCues(false);
    m.next(); m.next();
    assert.equal(byLabel(m, "Pause").attrs["aria-keyshortcuts"], undefined, "cues off: nothing is advertised that is not on the canvas");
    m.app.mnemonicCues(true);
    m.next(); m.next();
    assert.equal(byLabel(m, "Pause").attrs["aria-keyshortcuts"], "Alt+P");
  });

  await mirrorTest("mirror: Alt+ф on a Cyrillic layout (physical KeyA) is the Latin chord of that key: handled and prevented when a control claims it", async (m) => {
    const hit = m.canvas.fire("keydown", { code: "KeyP", key: "з", altKey: true }); // Cyrillic з sits on the P key
    assert.equal(hit.defaultPrevented, true);
    m.canvas.fire("keyup", { code: "KeyP", key: "з", altKey: true });
    const miss = m.canvas.fire("keydown", { code: "KeyZ", key: "я", altKey: true });
    assert.equal(miss.defaultPrevented, false, "no control has the Z access key: the browser's");
  });


  /** The most frequent pixel of the last present: the surface clear, whatever the demo draws on it. */
  const surfaceOf = (h) => {
    const img = h.ctx.calls[h.ctx.calls.length - 1].img;
    const n = new Map();
    for (let i = 0; i < img.data.length; i += 4) {
      const k = (img.data[i] << 16) | (img.data[i + 1] << 8) | img.data[i + 2];
      n.set(k, (n.get(k) ?? 0) + 1);
    }
    return [...n.entries()].sort((a, b) => b[1] - a[1])[0][0];
  };

  await T("system colours: the page's CSS colours are pushed at mount and appear in the canvas pixels", async () => {
    const m = await bootMounted(tag);
    assert.equal(surfaceOf(m), 0xFFFFFF, "the demo runs the system theme: its surface is the page's Canvas");
    m.running.stop();
    m.dom.restore();
  });

  await T("system colours: a prefers-color-scheme change pushes again; the repaint changes no layout", async () => {
    const m = await bootMounted(tag);
    const semantic = Buffer.from(m.app.semantic());
    const before = m.ctx.calls.length;
    m.dom.sys.colors = { ...DARK_KEYWORDS };
    m.dom.sys.set("(prefers-color-scheme: dark)", true);
    m.dom.step(2000);
    assert.equal(m.ctx.calls.length, before + 1, "one repaint");
    assert.equal(surfaceOf(m), 0x121212, "the dark Canvas");
    assert.deepEqual(Buffer.from(m.app.semantic()), semantic, "the semantic tree (rects included) is the same: nothing was measured or arranged again");
    m.dom.sys.colors = { ...LIGHT_KEYWORDS };
    m.dom.sys.set("(prefers-color-scheme: dark)", false);
    m.dom.step(2016);
    assert.equal(surfaceOf(m), 0xFFFFFF, "and back");
    m.running.stop();
    m.dom.restore();
  });

  await T("system colours: a forced-colors change pushes the forced palette; stop() removes the listeners", async () => {
    const m = await bootMounted(tag);
    m.dom.sys.colors = { ...DARK_KEYWORDS, Canvas: "rgb(0, 0, 0)", CanvasText: "rgb(255, 255, 0)" };
    m.dom.sys.set("(forced-colors: active)", true);
    m.dom.step(2000);
    assert.equal(surfaceOf(m), 0x000000, "the user's forced Canvas");
    m.running.stop();
    const n = m.ctx.calls.length;
    m.dom.sys.set("(forced-colors: active)", false);
    assert.equal(m.ctx.calls.length, n, "a stopped page paints nothing");
    m.dom.restore();
  });

  await T("system colours: mount with systemColors: false leaves the module's built-in set", async () => {
    const m = await bootMounted(tag, { systemColors: false });
    m.dom.sys.colors = { ...DARK_KEYWORDS };
    m.dom.sys.set("(prefers-color-scheme: dark)", true);
    assert.equal(surfaceOf(m), 0xF0F0F0, "the classic BTNFACE grey");
    m.running.stop();
    m.dom.restore();
  });

  await T("system colours: a module's prism_web_system_colors export takes 0x00RRGGBB", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    const set = { bg: 0x102030, fg: 0xF0E0D0, accent: 1, danger: 2, hover: 3, border: 4, bevelLight: 5, bevelDark: 6, dark: true, highContrast: false };
    h.app.systemColors(set);
    assert.ok(h.pump(1016) & FRAME.PAINTED, "painted");
    assert.equal(surfaceOf(h), 0x102030);
  });

  await T("readSystemColors: maps the CSS keywords to the roles, derives the bevels and danger, and reads the scheme", async () => {
    const m = await bootMounted(tag);
    const win = globalThis.window;
    const light = readSystemColors(win, m.doc);
    assert.deepEqual(light, {
      bg: 0xFFFFFF, fg: 0x000000, accent: 0x0075FF, danger: 0xC00000, hover: 0x0000EE, border: 0x767676,
      bevelLight: 0xFFFFFF, bevelDark: 0x6D6D6D, dark: false, highContrast: false,
    });
    m.dom.sys.colors = { ...DARK_KEYWORDS };
    m.dom.sys.media["(prefers-color-scheme: dark)"] = true;
    const dark = readSystemColors(win, m.doc);
    assert.equal(dark.dark, true);
    assert.equal(dark.bg, 0x121212);
    assert.equal(dark.bevelLight, 0x6B6B6B, "the lighter of Canvas and ButtonFace");
    assert.equal(dark.danger, 0xFF6B6B);
    m.dom.sys.media["(forced-colors: active)"] = true;
    const forced = readSystemColors(win, m.doc);
    assert.equal(forced.highContrast, true);
    assert.equal(forced.dark, true, "the scheme is the surface's luminance under forced colours");
    assert.deepEqual([forced.bevelLight, forced.bevelDark, forced.danger], [0xFFFFFF, 0xFFFFFF, 0xFFFFFF], "flat, in the button text colour");
    m.dom.sys.colors = {};
    const none = readSystemColors(win, m.doc);
    assert.equal(none.accent, 0x0078D7, "a keyword the browser lacks leaves the classic role colour");
    m.running.stop();
    m.dom.restore();
  });

  await T("parseCssColor: rgb, rgba, color(srgb) and nothing else", async () => {
    assert.equal(parseCssColor("rgb(1, 2, 3)"), 0x010203);
    assert.equal(parseCssColor("rgba(255, 0, 128, 0.5)"), 0xFF0080);
    assert.equal(parseCssColor("rgb(255 255 0 / 1)"), 0xFFFF00);
    assert.equal(parseCssColor("color(srgb 1 0.5 0)"), 0xFF8000);
    assert.equal(parseCssColor(""), null);
    assert.equal(parseCssColor("Canvas"), null);
  });

  T("isApplePlatform: Option composes text on Apple platforms, so the page turns the cues off there", () => {
    assert.equal(isApplePlatform({ platform: "MacIntel" }), true);
    assert.equal(isApplePlatform({ userAgentData: { platform: "macOS" }, platform: "" }), true);
    assert.equal(isApplePlatform({ platform: "iPhone" }), true);
    assert.equal(isApplePlatform({ platform: "Win32" }), false);
    assert.equal(isApplePlatform({ platform: "Linux x86_64" }), false);
    assert.equal(isApplePlatform(undefined), false);
  });

  await mirrorTest("mirror: Pause is a role=button element with its name; focused, its box is focusRect; a click on it toggles the pause", async (m) => {
    const pause = byLabel(m, "Pause");
    assert.ok(pause, "the Pause button has an element");
    assert.equal(pause.attrs.role, "button");
    assert.equal(pause.attrs.tabindex, "0", "a ring member the ring's Tab stops on is tabbable");
    assert.equal(m.canvas.attrs["aria-hidden"], "true", "the canvas is out of the tree");
    assert.equal(m.running.a11y.root.attrs["aria-label"], "Application");
    assert.equal(m.running.a11y.root.attrs.role, "group", "never role=application");
    press(m, "Tab");
    press(m, "Tab"); // input -> Click me -> Pause
    assert.equal(m.doc.activeElement, pause, "DOM focus follows the ring");
    assert.deepEqual(absBox(m, pause), m.app.focusRect(), "its box is the focused control's rect");
    assert.equal(m.paused(), 0);
    pause.fire("click");
    assert.equal(m.paused(), 1, "a click on the element is the control's invoke");
  });

  await mirrorTest("mirror: after a counter changes the same element object is there with new text", async (m) => {
    const status = findEl(m, (e) => e.textContent.startsWith("keys held"));
    assert.ok(status, "the status line is an element");
    assert.match(status.textContent, /clicks: 0/);
    byLabel(m, "Click me").fire("click");
    m.next();
    const after = findEl(m, (e) => e.textContent.startsWith("keys held"));
    assert.equal(after, status, "the element was reused");
    assert.match(status.textContent, /clicks: 1/);
  });

  await mirrorTest("mirror: Tab moves document.activeElement to the next ring member's element", async (m) => {
    assert.equal(m.doc.activeElement, m.ta, "the TextInput's input element stands in first");
    press(m, "Tab");
    assert.equal(m.doc.activeElement, byLabel(m, "Click me"));
    press(m, "Tab");
    assert.equal(m.doc.activeElement, byLabel(m, "Pause"));
    press(m, "Tab");
    assert.equal(m.doc.activeElement, byLabel(m, "a frame-rate picture"));
  });

  await mirrorTest("mirror: the demo's radios sit in the named radiogroup Size with one tabbable radio (the checked one), and its toolbar is role=toolbar with one tabbable button", async (m) => {
    const radios = ["Small", "Medium", "Large"].map((l) => byLabel(m, l));
    assert.ok(radios.every((r) => r && r.attrs.role === "radio"), "three role=radio elements");
    const grp = radios[0].parentNode;
    assert.equal(grp.attrs.role, "radiogroup", "the radios' parent is a radiogroup");
    assert.equal(grp.attrs["aria-label"], "Size", "the radiogroup is named by its host");
    assert.deepEqual(radios.map((r) => [r.attrs["aria-posinset"], r.attrs["aria-setsize"]]), [["1", "3"], ["2", "3"], ["3", "3"]]);
    assert.ok(radios.every((r) => r.parentNode === grp), "all three in the one group");
    assert.deepEqual(radios.map((r) => r.attrs.tabindex), ["-1", "0", "-1"], "one tabbable radio: the checked one");
    assert.deepEqual(radios.map((r) => r.attrs["aria-checked"]), ["false", "true", "false"]);
    const tb = byLabel(m, "Bold").parentNode;
    assert.equal(tb.attrs.role, "toolbar");
    assert.equal(tb.attrs["aria-orientation"], "horizontal");
    assert.deepEqual(["Bold", "Italic"].map((l) => byLabel(m, l).attrs.tabindex), ["0", "-1"], "the toolbar's first button is its stop until another is focused");
  });

  await mirrorTest("mirror: choosing a ContextMenu item (its element removed with the menu) hands DOM focus to the table, not <body> (01M9SQK0P)", async (m) => {
    for (let i = 0; i < 12 && m.doc.activeElement.attrs.role !== "grid"; i += 1) press(m, "Tab");
    const grid = m.doc.activeElement;
    assert.equal(grid.attrs.role, "grid", "Tab reaches the table");
    press(m, "ContextMenu");
    assert.equal(m.doc.activeElement.attrs.role, "menuitem", "the menu's item holds focus");
    press(m, "Enter");
    assert.ok(!findEl(m, (e) => e.attrs.role === "menu"), "the menu closed");
    assert.equal(m.doc.activeElement, grid, "focus is on the table, not <body>");
  });
  await mirrorTest("copy: Ctrl+C with DOM focus on the mirror's table grid hands the cursor row's text to onclipboard (01M9V8719)", async (m) => {
    const clip = [];
    m.app.host.onclipboard = (t) => { clip.push(t); return true; };
    for (let i = 0; i < 12 && m.doc.activeElement.attrs.role !== "grid"; i += 1) press(m, "Tab");
    const grid = m.doc.activeElement;
    assert.equal(grid.attrs.role, "grid", "Tab reaches the table");
    grid.fire("keydown", { code: "KeyC", key: "c", ctrlKey: true });
    grid.fire("keyup", { code: "KeyC", key: "c", ctrlKey: true });
    m.next();
    assert.equal(clip.length, 1, "one copy");
    assert.ok(clip[0].includes("\t"), `the row's cells joined by TAB, got ${JSON.stringify(clip[0])}`);
  });

  await mirrorTest("mirror: a focus event the page did not cause moves the ring, and focusRect follows", async (m) => {
    const btn = byLabel(m, "Click me");
    btn.focus(); // a reader moved focus
    m.next();
    assert.deepEqual(absBox(m, btn), m.app.focusRect());
    assert.equal(m.doc.activeElement, btn);
    byLabel(m, "level").focus();
    m.next();
    assert.deepEqual(absBox(m, byLabel(m, "level")), m.app.focusRect());
  });

  await mirrorTest("mirror: with a TextInput focused the input element carries its name and value, and its own element is hidden", async (m) => {
    assert.equal(m.doc.activeElement, m.ta);
    assert.equal(m.ta.attrs["aria-label"], "your name");
    assert.equal(m.ta.attrs["aria-hidden"], undefined, "the stand-in is in the tree");
    const own = byLabel(m, "your name");
    assert.equal(own.attrs["aria-hidden"], "true", "the node's own element is out of it");
    assert.equal(own.attrs.tabindex, undefined, "and not focusable while hidden");
    m.ta.value = "é";
    m.ta.fire("input", { data: "é", inputType: "insertText" });
    m.next();
    assert.equal(inputValue(m.app), "é");
    assert.equal(m.ta.value, "é", "the element holds the control's value");
    press(m, "Tab");
    assert.equal(m.ta.attrs["aria-hidden"], "true", "off the text control the element leaves the tree");
    assert.equal(byLabel(m, "your name").attrs["aria-hidden"], undefined);
    assert.equal(byLabel(m, "your name").textContent, "é", "a text field's element reads its value");
  });

  await mirrorTest("mirror: a range input's change becomes focus and an arrow key; the control moves and the input shows its value", async (m) => {
    const range = findEl(m, (e) => e.tagName === "input" && e.attrs.type === "range");
    assert.ok(range, "the Slider is a native range input");
    assert.equal(range.attrs["aria-label"], "level");
    assert.equal(m.slider(), 0);
    range.value = "0.05"; // one grid above the minimum
    range.fire("input");
    m.next();
    assert.equal(m.slider(), 5, "one arrow key, the control's own step");
    assert.equal(range.value, "5", "the input shows the control's value, in the control's own units, not the page's");
    assert.equal(range.attrs.min, "0");
    assert.equal(range.attrs.max, "100");
    assert.equal(range.attrs["aria-valuetext"], "5", "the text is the same number");
    assert.equal(m.doc.activeElement, range);
    range.value = "0";
    range.fire("input");
    m.next();
    assert.equal(m.slider(), 0, "an input at the minimum is Home");
    range.value = "100"; // the element's own max
    range.fire("input");
    m.next();
    assert.equal(m.slider(), 100, "an input at the maximum is End");
  });

  await mirrorTest("mirror: a declined arrow on a mirror form element is still default-prevented (the range does not step); on the canvas it keeps its default", async (m) => {
    const range = findEl(m, (e) => e.tagName === "input" && e.attrs.type === "range");
    m.app.key = () => KEY.TRANSLATED; // the module translates the press ...
    m.app.translated = () => TRANSLATED.DECLINED; // ... and nobody keeps it
    for (const code of ["ArrowLeft", "ArrowRight"]) {
      const ev = range.fire("keydown", { code, key: code });
      assert.equal(ev.defaultPrevented, true, `${code} declined on the range: the browser must not step it`);
    }
    const onCanvas = m.canvas.fire("keydown", { code: "ArrowLeft", key: "ArrowLeft" });
    assert.equal(onCanvas.defaultPrevented, false, "a declined arrow on the canvas keeps its default (the page scrolls)");
    const onRoot = m.running.a11y.root.fire("keydown", { code: "ArrowLeft", key: "ArrowLeft" });
    assert.equal(onRoot.defaultPrevented, false, "and on the mirror container");
  });

  await mirrorTest("mirror: an unfocused range stepped twice before a frame takes both steps (the second focus act is not refused as stale)", async (m) => {
    const range = findEl(m, (e) => e.tagName === "input" && e.attrs.type === "range");
    assert.equal(m.slider(), 0);
    assert.notEqual(m.doc.activeElement, range, "not the focused control yet");
    range.value = "0.05";
    range.fire("input");
    range.value = "5.1"; // a second step in the same generation: no frame has run between the two
    range.fire("input");
    m.next();
    assert.equal(m.slider(), 10, "two arrow keys, one per step");
  });

  await mirrorTest("mirror: blur retires the generation (an act the page read before it is refused as stale)", async (m) => {
    const gen = m.running.a11y.generation();
    const pause = byLabel(m, "Pause");
    const key = m.running.a11y.entryOf(pause).node.key;
    m.app.focus(false); // the host window lost focus: synthetic ups and leave ran, so a handler may have
    assert.equal(m.app.act(key, VERB.INVOKE, gen), ACT.STALE);
    m.next();
    assert.equal(m.app.act(key, VERB.INVOKE, m.running.a11y.generation()), ACT.DONE, "the next frame's stream is current again");
  });

  await mirrorTest("mirror: an act on a stale generation or an unknown key is refused; the page re-syncs", async (m) => {
    const gen = m.running.a11y.generation();
    assert.ok(gen > 0);
    const pause = byLabel(m, "Pause");
    const key = m.running.a11y.entryOf(pause).node.key;
    assert.equal(m.app.act(key, VERB.INVOKE, gen - 1), ACT.STALE);
    assert.equal(m.app.act(key + 8, VERB.INVOKE, gen), ACT.UNKNOWN);
    assert.equal(m.app.act(key, VERB.SET_VALUE, gen), ACT.REFUSED, "the verb the node does not offer");
    assert.equal(m.paused(), 0, "nothing ran");
    assert.equal(m.app.act(key, VERB.INVOKE, gen), ACT.DONE);
    assert.equal(m.paused(), 1);
  });

  await mirrorTest("mirror: boxes are in CSS pixels: they follow the backing ratio and the container follows the canvas", async (m) => {
    const pause = byLabel(m, "Pause");
    const full = absBox(m, pause);
    assert.equal(full.w, m.canvas.width);
    m.canvas.getBoundingClientRect = () => ({ left: 10, top: 20, width: m.canvas.width / 2, height: m.canvas.height / 2 }); // a 2x backing ratio, moved
    m.next();
    const half = absBox(m, pause);
    assert.deepEqual([half.x, half.y, half.w, half.h], [full.x / 2, full.y / 2, full.w / 2, full.h / 2]);
    const root = m.running.a11y.root;
    assert.deepEqual([root.style.left, root.style.top, root.style.width], ["10px", "20px", `${m.canvas.width / 2}px`]);
  });

  await mirrorTest("mirror: the elements take no pointer, so a press reaches the canvas", async (m) => {
    walk(m.running.a11y.root, (e) => assert.equal(e.style.pointerEvents, "none"));
    assert.equal(m.running.a11y.root.style.position, "fixed");
  });

  await T("mirror: `a11y: \"off\"` creates no element and never reads the mirror; the canvas stays as it was", async () => {
    const h = await boot(tag);
    const dom = fakeDom(h.app, h.ctx);
    let reads = 0;
    const real = h.app.mirror.bind(h.app);
    h.app.mirror = () => { reads += 1; return real(); };
    const running = mount(dom.canvas, h.app, { a11y: "off" });
    try {
      dom.canvas.focus();
      for (let i = 0; i < 4; i += 1) dom.step(1000 + 16 * i);
      assert.equal(reads, 0, "prism_web_mirror was never called");
      assert.equal(running.a11y, null);
      assert.deepEqual(dom.doc.body.children.filter((c) => c.tagName === "div"), [], "no mirror element");
      assert.equal(dom.canvas.attrs["aria-hidden"], undefined);
      assert.equal(dom.canvas.tabIndex, 0);
      assert.equal(real(), null, "the module builds nothing");
    } finally { running.stop(); dom.restore(); }
  });

  await T("mirror: `stop` removes the container and gives the canvas back", async () => {
    const m = await bootMounted(tag);
    m.running.stop();
    assert.equal(m.doc.body.children.some((c) => c.tagName === "div"), false);
    assert.equal(m.canvas.attrs["aria-hidden"], undefined);
    assert.equal(m.canvas.tabIndex, 0);
    m.dom.restore();
  });

  // The context request (rendering-projections.md "Context requests", item 6): the demo's table is below the fold of
  // 320x240, so these run on a 320x520 surface (header 36 px, then rows 28 px from y 444).
  const ctxRig = async () => {
    const m = await bootMounted(tag, { a11y: "off" }, 520);
    const sent = [];
    const real = m.app.pointer.bind(m.app);
    m.app.pointer = (kind, ...rest) => { if (kind === POINTER_KIND.CONTEXT) sent.push([kind, ...rest]); return real(kind, ...rest); };
    const clip = [];
    m.app.host.onclipboard = (t) => { clip.push(t); return true; };
    const translated = [];
    const realT = m.app.translated.bind(m.app);
    m.app.translated = (sc) => { translated.push(sc); return realT(sc); };
    const mods = { shiftKey: false, ctrlKey: false, altKey: false, metaKey: false };
    const key = (type, props) => m.canvas.fire(type, { ...mods, ...props });
    const ctxMenu = (x, y) => m.canvas.fire("contextmenu", { ...mods, clientX: x, clientY: y });
    return { m, sent, clip, translated, key, ctxMenu, mods, done() { m.running.stop(); m.dom.restore(); } };
  };

  await T("contextmenu: over the table it is one kind-5 pointer input at its point, prevented, naming the data row; over the Image it is sent and left to the browser", async () => {
    const r = await ctxRig();
    try {
      const ev = r.ctxMenu(40, 485); // row 1 (y 472..499)
      assert.deepEqual(r.sent.map((c) => c.slice(0, 3)), [[POINTER_KIND.CONTEXT, 40, 485]]);
      assert.equal(ev.defaultPrevented, true, "a control took it: the browser's menu is not shown");
      assert.deepEqual([r.m.app.focusRect().y, counters(r.m.app).ctx, counters(r.m.app).ctxRow], [408, 1, 1], "the table took focus and the hook ran once for record 1");
      const hdr = r.ctxMenu(40, 420); // the header: a request with no row
      assert.equal(hdr.defaultPrevented, true);
      assert.deepEqual([counters(r.m.app).ctx, counters(r.m.app).ctxRow], [2, -1]);
      const img = r.ctxMenu(160, 160);
      assert.equal(r.sent.length, 3, "the page still sends it");
      assert.equal(img.defaultPrevented, false, "no control wants one here: the browser's menu stays");
      assert.equal(counters(r.m.app).ctx, 2);
    } finally { r.done(); }
  });

  await T("contextmenu: the secondary button alone makes no request (the router does not synthesize in a browser)", async () => {
    const r = await ctxRig();
    try {
      const at = { ...r.mods, clientX: 40, clientY: 485, pointerId: 1, isPrimary: true };
      r.m.canvas.fire("pointerdown", { ...at, button: 2, buttons: 2 });
      r.m.canvas.fire("pointerup", { ...at, button: 2, buttons: 0 });
      assert.equal(counters(r.m.app).ctx, 0, "down and up on the secondary button asked for nothing");
      r.ctxMenu(40, 485);
      assert.equal(counters(r.m.app).ctx, 1, "the page's contextmenu is the one request");
    } finally { r.done(); }
  });

  await T("contextmenu: the Menu key and Shift+F10 reach the ContextMenu chord once each; the browser's contextmenu that follows (before or after the keyup) is no second request", async () => {
    const r = await ctxRig();
    try {
      r.m.tabTo(6); // input -> Button -> Pause -> Image -> Slider -> ScrollViewer -> the table
      r.translated.length = 0;
      assert.equal(r.m.app.focusRect().y, 408, "the table has focus");
      const down = r.key("keydown", { code: "ContextMenu", key: "ContextMenu" });
      assert.equal(down.defaultPrevented, true);
      assert.deepEqual(r.translated, [chordWire(r.m.app.keyMap().get("ContextMenu"))]);
      assert.deepEqual([counters(r.m.app).ctx, counters(r.m.app).ctxRow], [1, 0], "the cursor's record");
      // Linux and macOS fire it on keydown, Windows after the keyup: both orders are the same press.
      assert.equal(r.ctxMenu(0, 0).defaultPrevented, true, "kept from opening the browser's menu");
      r.key("keyup", { code: "ContextMenu", key: "ContextMenu" });
      assert.equal(r.ctxMenu(0, 0).defaultPrevented, true);
      assert.equal(r.sent.length, 0, "no pointer request for a keyboard press");
      assert.equal(counters(r.m.app).ctx, 1, "exactly one request for the press");
      // A held key repeats without asking again.
      r.key("keydown", { code: "ContextMenu", key: "ContextMenu", repeat: true });
      assert.equal(counters(r.m.app).ctx, 1);
      // The press is over once its task has: a later right-click is a pointer request. The menu the key opened is sized
      // in the surface's pixels now and sits over that point, so it is closed first (a request over an open menu is the
      // menu's, not the table's).
      await new Promise((res) => setTimeout(res, 5));
      r.key("keydown", { code: "Escape", key: "Escape" });
      r.key("keyup", { code: "Escape", key: "Escape" });
      r.ctxMenu(40, 485);
      assert.deepEqual([r.sent.length, counters(r.m.app).ctx, counters(r.m.app).ctxRow], [1, 2, 1]);
      // Shift+F10 is the same key (the right-click's menu is open and owns the keyboard: Escape closes it); plain F10 is not.
      r.key("keydown", { code: "Escape", key: "Escape" });
      r.key("keyup", { code: "Escape", key: "Escape" });
      const f10 = r.key("keydown", { code: "F10", key: "F10", shiftKey: true });
      assert.equal(f10.defaultPrevented, true);
      assert.equal(counters(r.m.app).ctx, 3);
      r.key("keyup", { code: "F10", key: "F10", shiftKey: true });
      const plain = r.key("keydown", { code: "F10", key: "F10" });
      assert.equal(plain.defaultPrevented, false);
      assert.equal(counters(r.m.app).ctx, 3);
    } finally { r.done(); }
  });

  await T("contextmenu: the menu the hook opens answers Enter on \"Copy ID\" with the row's id on the clipboard", async () => {
    const r = await ctxRig();
    try {
      r.m.tabTo(6);
      r.key("keydown", { code: "ArrowDown", key: "ArrowDown" });
      r.key("keyup", { code: "ArrowDown", key: "ArrowDown" });
      r.key("keydown", { code: "ContextMenu", key: "ContextMenu" });
      r.key("keyup", { code: "ContextMenu", key: "ContextMenu" });
      assert.equal(counters(r.m.app).ctxRow, 1);
      r.m.dom.step(1032);
      r.key("keydown", { code: "Enter", key: "Enter" });
      assert.deepEqual(r.clip, ["B-202"]);
    } finally { r.done(); }
  });

  await T("copy: Ctrl+C with the table focused (DOM focus on the canvas) hands the cursor row's text to onclipboard; Ctrl+Insert too; Ctrl+Shift+C does not (01M9V8719)", async () => {
    const r = await ctxRig();
    try {
      r.m.tabTo(6);
      assert.equal(r.m.app.focusRect().y, 408, "the table has focus");
      r.key("keydown", { code: "ArrowDown", key: "ArrowDown" });
      r.key("keyup", { code: "ArrowDown", key: "ArrowDown" });
      const ev = r.key("keydown", { code: "KeyC", key: "c", ctrlKey: true });
      r.key("keyup", { code: "KeyC", key: "c", ctrlKey: true });
      assert.equal(r.clip.length, 1, "one copy");
      assert.ok(r.clip[0].includes("B-202") && r.clip[0].includes("\t"), `the row's cells joined by TAB, got ${JSON.stringify(r.clip[0])}`);
      assert.equal(ev.defaultPrevented, true, "the chord was taken");
      const row = r.clip[0];
      r.key("keydown", { code: "Insert", key: "Insert", ctrlKey: true });
      r.key("keyup", { code: "Insert", key: "Insert", ctrlKey: true });
      assert.deepEqual(r.clip, [row, row], "Ctrl+Insert copies the same row");
      r.key("keydown", { code: "KeyC", key: "C", ctrlKey: true, shiftKey: true });
      r.key("keyup", { code: "KeyC", key: "C", ctrlKey: true, shiftKey: true });
      assert.equal(r.clip.length, 2, "Ctrl+Shift+C is not the copy chord");
    } finally { r.done(); }
  });

  await T("no error was logged through the page's log import", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    assert.deepEqual(h.logs.filter(([l]) => l === "err"), []);
  });
}

// ── the keyed diff, on hand-made streams ─────────────────────────────────────────────────────────────

/** A mirror over a fake canvas with a scripted module; `show(roots)` applies a model as the module's next stream. */
function diffRig(labels) {
  const h = { app: null };
  const doc = new FakeEl(null, "document");
  doc.doc = doc;
  doc.body = new FakeEl(doc, "body");
  doc.activeElement = doc.body;
  doc.createElement = (tag) => new FakeEl(doc, tag);
  const canvas = new FakeEl(doc, "canvas");
  doc.body.appendChild(canvas);
  const saved = globalThis.document;
  globalThis.document = doc;
  const acts = [];
  const sent = []; // the codes of the physical keys the page sent, by the ordinal `keyMap` gives them
  const keyMap = new Map(["ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End"].map((c, i) => [c, i + 1]));
  const names = [...keyMap.keys()];
  const app = {
    act: (...a) => { acts.push(a); return ACT.DONE; }, mirror: () => h.model,
    key: (ordinal, action) => { if (action === KEY_ACTION.DOWN) sent.push(names[ordinal - 1]); return 0; }, translated: () => 0,
  };
  const mirror = createMirror({ canvas, app, label: "t", labels, listen: (el, t, fn) => el.addEventListener(t, fn), keyMap, isMoving: () => false, handOff: (el) => el.focus() });
  let gen = 0;
  const node = (key, role, name, children = [], extra = {}) => ({
    key, tomb: false, layer: false, role, kind: null, state: { focused: false, disabled: false, checked: false, selected: false, expanded: null },
    ring: false, text: false, verbs: 0, num: null, rect: { x: 0, y: 0, w: 0, h: 0 }, name, value: "", typed: null, children, ...extra,
  });
  return {
    doc, mirror, acts, sent, node,
    show(roots) { h.model = { generation: (gen += 1), roots }; mirror.apply(h.model); },
    restore() { globalThis.document = saved; },
  };
}

await test("mirror labels: an unnamed ScrollViewer takes the page's scrollArea label, English when none is given, and its own name beats both", async () => {
  const viewer = (r, name) => r.node(2, "region", name, [], { kind: "scrollviewer", ring: true, rect: { x: 0, y: 0, w: 10, h: 5 } });
  const labelOf = (labels, name) => {
    const r = diffRig(labels);
    try {
      r.show([r.node(1, "group", "app", [viewer(r, name)])]);
      return r.mirror.root.children[0].children[0].attrs["aria-label"];
    } finally { r.restore(); }
  };
  assert.equal(labelOf(undefined, ""), "Scrollable area", "no option: the English default");
  assert.equal(labelOf({ scrollArea: "Zone defilable" }, ""), "Zone defilable", "the page's words");
  assert.equal(labelOf({ scrollArea: "Zone defilable" }, "rows"), "rows", "the control's own name wins");
});

await test("mirror diff: an unchanged stream rewrites and moves nothing; a changed name rewrites one attribute of the same element", async () => {
  const r = diffRig();
  try {
    const build = (name) => [r.node(1, "group", "list", [r.node(2, "button", "a", [], { ring: true, rect: { x: 0, y: 0, w: 10, h: 5 } }), r.node(3, "button", name, [], { ring: true, rect: { x: 0, y: 5, w: 10, h: 5 } })])];
    r.show(build("b"));
    const root = r.mirror.root;
    const els = [];
    const walk = (e) => { els.push(e); e.children.forEach(walk); };
    walk(root);
    const snap = () => els.map((e) => [e.writes, e.ops]);
    const before = snap();
    r.show(build("b"));
    assert.deepEqual(snap(), before, "nothing was written or moved");
    const third = root.children[0].children[1];
    r.show(build("renamed"));
    assert.equal(root.children[0].children[1], third, "the same element object");
    assert.equal(third.attrs["aria-label"], "renamed");
    assert.equal(third.writes, before[els.indexOf(third)][0] + 1, "one attribute written");
    assert.deepEqual(snap().filter((_, i) => els[i] !== third), before.filter((_, i) => els[i] !== third), "no other element touched");
  } finally { r.restore(); }
});

await test("mirror diff: moving one child of four moves one element; a vanished key leaves; a new key arrives", async () => {
  const r = diffRig();
  try {
    const leaf = (k) => r.node(k, "button", `n${k}`, [], { ring: true });
    r.show([r.node(1, "group", "g", [leaf(10), leaf(11), leaf(12), leaf(13)])]);
    const g = r.mirror.root.children[0];
    const [a, b, c, d] = [...g.children];
    const ops0 = g.ops;
    r.show([r.node(1, "group", "g", [leaf(10), leaf(12), leaf(11), leaf(13)])]);
    assert.deepEqual([...g.children], [a, c, b, d], "reordered, the same elements");
    assert.equal(g.ops - ops0, 1, "one move");
    r.show([r.node(1, "group", "g", [leaf(11), leaf(12), leaf(13), leaf(10)])]);
    assert.deepEqual([...g.children], [b, c, d, a]);
    r.show([r.node(1, "group", "g", [leaf(11), leaf(14), leaf(13)])]);
    assert.equal(g.children.length, 3);
    assert.equal(g.children[0], b);
    assert.equal(g.children[2], d);
    assert.equal(c.parentNode, null, "a vanished key's element is gone");
    assert.notEqual(g.children[1], c);
  } finally { r.restore(); }
});

await test("mirror diff: a role change replaces the element and the focus comes back to it", async () => {
  const r = diffRig();
  try {
    const n = (role, extra) => [r.node(1, "group", "g", [r.node(5, role, "x", [], { ring: true, ...extra })])];
    r.show(n("button"));
    const before = r.mirror.root.children[0].children[0];
    before.focus();
    assert.equal(r.doc.activeElement, before);
    r.show(n("toggle"));
    const after = r.mirror.root.children[0].children[0];
    assert.notEqual(after, before, "a role change is the one case that replaces");
    assert.equal(after.attrs.role, "checkbox");
    assert.equal(before.parentNode, null);
    assert.equal(r.doc.activeElement, after, "focus was restored");
    // A move keeps focus too: a browser drops it on insertBefore.
    const two = (order) => [r.node(1, "group", "g", order.map((k) => r.node(k, "button", `n${k}`, [], { ring: true })))];
    r.show(two([6, 5]));
    const five = r.mirror.root.children[0].children[1];
    five.focus();
    const ops = r.mirror.root.children[0].ops;
    r.show(two([5, 6]));
    assert.ok(r.mirror.root.children[0].ops > ops, "something moved");
    assert.equal(r.mirror.root.children[0].children[0], five);
    assert.equal(r.doc.activeElement, five, "focus survived the move that dropped it");
  } finally { r.restore(); }
});

await test("mirror diff: an empty rect stays at one pixel; boxes are relative to the parent; reading order is stream order with layers after the base", async () => {
  const r = diffRig();
  try {
    r.show([
      r.node(1, "group", "outer", [
        r.node(2, "button", "in", [], { rect: { x: 30, y: 40, w: 10, h: 8 } }),
        r.node(3, "button", "clipped", []),
      ], { rect: { x: 20, y: 30, w: 100, h: 50 } }),
      r.node(4, "group", "popup", [], { rect: { x: 5, y: 6, w: 7, h: 8 }, layer: true }),
    ]);
    const [outer, popup] = r.mirror.root.children;
    const [inner, clipped] = outer.children;
    assert.deepEqual([outer.style.left, outer.style.top], ["20px", "30px"]);
    assert.deepEqual([inner.style.left, inner.style.top, inner.style.width, inner.style.height], ["10px", "10px", "10px", "8px"], "relative to the parent's origin");
    assert.deepEqual([clipped.style.left, clipped.style.top, clipped.style.width, clipped.style.height], ["0px", "0px", "1px", "1px"], "empty: present, one pixel");
    assert.equal(popup.attrs["aria-label"], "popup");
    assert.deepEqual([popup.style.left, popup.style.top], ["5px", "6px"], "a layer's box is against the surface");
  } finally { r.restore(); }
});

await test("mirror diff: a range input's step is the arrow the control's own axis takes (a vertical scroll bar: Down raises, Up lowers; a horizontal one and a slider: Right and Left)", async () => {
  const r = diffRig();
  try {
    const bar = (key, kind, horizontal) => r.node(key, "field", `n${key}`, [], { kind, horizontal, ring: true, num: kind === "slider" ? 500 : 0.5, min: 0, max: kind === "slider" ? 1000 : 0, step: 1, rect: { x: 0, y: 0, w: 10, h: 40 } });
    r.show([r.node(1, "group", "g", [bar(2, "scrollbar", false), bar(3, "scrollbar", true), bar(4, "slider", false)])]);
    const [vert, horiz, slider] = r.mirror.root.children[0].children;
    assert.equal(vert.attrs["aria-orientation"], "vertical");
    assert.equal(horiz.attrs["aria-orientation"], "horizontal");
    assert.equal(slider.attrs["aria-orientation"], undefined, "only a scroll bar names an axis");
    const step = (el, to) => { el.value = String(to); el.fire("input"); };
    step(vert, 70);
    step(vert, 30);
    step(horiz, 70);
    step(horiz, 30);
    step(slider, 700);
    assert.deepEqual(r.sent, ["ArrowDown", "ArrowUp", "ArrowRight", "ArrowLeft", "ArrowRight"]);
  } finally { r.restore(); }
});

await test("range mapping: a slider is in the control's units on a display grid; the value and text are one number; an end is only written at the end", () => {
  const sl = (num, min, max, step, extra = {}) => ({ kind: "slider", num: Math.fround(num), min: Math.fround(min), max: Math.fround(max), step: Math.fround(step), typed: null, ...extra });
  assert.deepEqual(rangeAttrs(sl(64.93506, 0, 100, 5)), { min: "0", max: "100", step: "0.05", value: "64.95", text: "64.95" });
  assert.equal(rangeAttrs(sl(99.99, 0, 100, 5)).value, "99.95", "rounded up to max but the control is short of it: one grid short");
  assert.equal(rangeAttrs(sl(99.99, 0, 100, 5)).text, "99.95");
  assert.equal(rangeAttrs(sl(0.01, 0, 100, 5)).value, "0.05", "and the same at the minimum end");
  assert.equal(rangeAttrs(sl(100, 0, 100, 5)).value, "100", "at the end it is the end");
  assert.equal(rangeAttrs(sl(0, 0, 100, 5)).value, "0");
  const z = rangeAttrs(sl(37, 0, 100, 0));
  assert.equal(z.step, "0.1", "a step of 0 is a thousandth of the range");
  assert.equal(z.value, "37");
  assert.equal(rangeAttrs(sl(3, 0, 10, 0.0001)).step, "0.0001", "never finer than a hundred-thousandth of the range");
  assert.deepEqual(rangeAttrs(sl(0.4, 0, 1, 0.05)), { min: "0", max: "1", step: "0.0005", value: "0.4", text: "0.4" });
  assert.equal(rangeAttrs(sl(5, 0, 10, 1, { typed: { type: "text", text: "medium" } })).text, "medium", "a typed value's text wins");
  assert.equal(rangeAttrs(sl(5, 0, 10, 1, { typed: { type: "text", text: "medium" } })).value, "5");
  const bar = (num) => rangeAttrs({ kind: "scrollbar", num: Math.fround(num), typed: null });
  assert.deepEqual(bar(0.5), { min: "0", max: "100", step: "1", value: "50", text: "50%" });
  assert.equal(bar(0.999).value, "99", "a scroll bar short of the end is not 100");
  assert.equal(bar(0.001).value, "1");
  assert.equal(bar(1).text, "100%");
  assert.equal(bar(0).text, "0%");
  assert.equal(rangeAttrs({ kind: "button", num: null }), null);
});

await test("mirror diff: a slider, a scroll bar and a spin button write their range in the control's units", async () => {
  const r = diffRig();
  try {
    const f = Math.fround;
    r.show([r.node(1, "group", "g", [
      r.node(2, "field", "level", [], { kind: "slider", num: f(64.93506), min: 0, max: 100, step: 5, ring: true, rect: { x: 0, y: 0, w: 10, h: 40 } }),
      r.node(3, "field", "pos", [], { kind: "scrollbar", num: f(0.25), ring: true, rect: { x: 0, y: 0, w: 10, h: 40 } }),
      r.node(4, "field", "count", [], { kind: "numericupdown", num: 3, min: 0, max: 10, step: 1, ring: true, rect: { x: 0, y: 0, w: 10, h: 40 } }),
    ])]);
    const [slider, bar, spin] = r.mirror.root.children[0].children;
    assert.deepEqual([slider.attrs.min, slider.attrs.max, slider.attrs.step, slider.value, slider.attrs["aria-valuetext"]], ["0", "100", "0.05", "64.95", "64.95"]);
    assert.deepEqual([bar.attrs.min, bar.attrs.max, bar.attrs.step, bar.value, bar.attrs["aria-valuetext"]], ["0", "100", "1", "25", "25%"]);
    assert.deepEqual([spin.attrs["aria-valuenow"], spin.attrs["aria-valuemin"], spin.attrs["aria-valuemax"]], ["3", "0", "10"]);
  } finally { r.restore(); }
});

await test("mirror diff: a disclosure's expanded state is aria-expanded; a node that is not one writes none", async () => {
  const r = diffRig();
  try {
    const row = (key, expanded) => r.node(key, "listitem", `n${key}`, [], { state: { focused: false, disabled: false, checked: false, selected: false, expanded } });
    r.show([r.node(1, "list", "t", [row(2, true), row(3, false), row(4, null)], { kind: "tree" })]);
    const [open, shut, leaf] = r.mirror.root.children[0].children;
    assert.equal(open.attrs["aria-expanded"], "true");
    assert.equal(shut.attrs["aria-expanded"], "false");
    assert.equal(leaf.attrs["aria-expanded"], undefined, "a leaf is not a disclosure");
  } finally { r.restore(); }
});

await test("mirror diff: a named exclusive container is the radiogroup and holds its radios through unnamed intermediates; the roving tabindex follows the stop; a toolbar is role=toolbar", async () => {
  const r = diffRig();
  try {
    const radio = (key, group, pos, size, stop, checked) => r.node(key, "toggle", `r${key}`, [], {
      kind: "radio", ring: true, stop, group, groupPos: pos, groupSize: size, state: { focused: false, disabled: false, checked, selected: false, expanded: null }, rect: { x: key * 10, y: 0, w: 10, h: 5 },
    });
    const tree = (stop) => [r.node(1, "group", "", [
      r.node(7, "group", "Size", [radio(2, 77, 1, 3, stop === 2, stop === 2), r.node(8, "group", "", [radio(3, 77, 2, 3, stop === 3, stop === 3), radio(4, 77, 3, 3, false, false)])], { group: 77, groupHost: true }),
      r.node(5, "group", "", [r.node(6, "button", "b", [], { kind: "button", ring: true, stop: true, group: 5 })], { kind: "toolbar" })])];
    r.show(tree(2));
    const top = r.mirror.root.children[0];
    const g77 = top.children[0];
    assert.equal(g77.attrs.role, "radiogroup");
    assert.equal(g77.attrs["aria-label"], "Size");
    assert.equal(g77.children.length, 2, "the radio and the unnamed intermediate");
    assert.equal(g77.children[1].attrs.role, undefined, "the intermediate is not a group");
    const radios = [g77.children[0], ...g77.children[1].children];
    assert.deepEqual(radios.map((c) => c.attrs.role), ["radio", "radio", "radio"]);
    assert.deepEqual(radios.map((c) => c.attrs.tabindex), ["0", "-1", "-1"]);
    assert.deepEqual(radios.map((c) => c.attrs["aria-setsize"]), ["3", "3", "3"]);
    assert.deepEqual(radios.map((c) => c.attrs["aria-posinset"]), ["1", "2", "3"]);
    assert.equal(top.children[1].attrs.role, "toolbar");
    assert.equal(top.children[1].attrs["aria-orientation"], "horizontal");
    assert.equal(top.children[1].children[0].attrs.tabindex, "0");
    r.show(tree(3));
    assert.equal(top.children[0], g77, "the group element is reused");
    assert.deepEqual(radios.map((c) => c.attrs.tabindex), ["-1", "0", "-1"], "the tab stop follows the module's");
  } finally { r.restore(); }
});

await test("mirror diff: radios in split columns under one host are one radiogroup with the whole group's size; an unnamed group has no radiogroup element and its radios still carry position and size", async () => {
  const r = diffRig();
  try {
    const radio = (key, group, pos, size) => r.node(key, "toggle", `r${key}`, [], {
      kind: "radio", ring: true, stop: pos === 1, group, groupPos: pos, groupSize: size, rect: { x: key * 10, y: 0, w: 10, h: 5 },
    });
    r.show([r.node(1, "group", "", [
      r.node(2, "group", "Colour", [r.node(3, "group", "", [radio(4, 90, 1, 3), radio(5, 90, 2, 3)]), r.node(6, "group", "", [radio(7, 90, 3, 3)])], { group: 90, groupHost: true }),
      r.node(8, "group", "", [radio(9, 91, 1, 2), radio(10, 91, 2, 2)]),
    ])]);
    const top = r.mirror.root.children[0];
    const host = top.children[0];
    assert.equal(host.attrs.role, "radiogroup");
    assert.equal(host.attrs["aria-label"], "Colour");
    const split = [...host.children[0].children, ...host.children[1].children];
    assert.deepEqual(split.map((c) => c.attrs["aria-setsize"]), ["3", "3", "3"], "the whole group's size across both columns");
    assert.deepEqual(split.map((c) => c.attrs["aria-posinset"]), ["1", "2", "3"]);
    const loose = top.children[1];
    assert.equal(loose.attrs.role, undefined, "an unnamed group has no group element");
    assert.equal(loose.children.length, 2);
    assert.deepEqual(loose.children.map((c) => [c.attrs.role, c.attrs["aria-posinset"], c.attrs["aria-setsize"]]), [["radio", "1", "2"], ["radio", "2", "2"]]);
    const walk = (e) => [e.attrs.role, ...e.children.flatMap(walk)];
    assert.equal(walk(top).filter((x) => x === "radiogroup").length, 1, "one radiogroup in the whole tree");
  } finally { r.restore(); }
});

await test("mirror decode: a v6 stream reads as nothing; a v7 header with no nodes reads as empty", () => {
  const hdr = (v) => { const b = new Uint8Array(16); new DataView(b.buffer).setUint32(0, v, true); return b; };
  assert.equal(decodeMirror(hdr(6)), null);
  assert.deepEqual(decodeMirror(hdr(7)).roots, []);
});

await test("mirror diff: park drops every stop to tabindex -1 (Escape leaves the page's Tab sequence clear); the next focus inside re-arms them", async () => {
  const r = diffRig();
  try {
    r.show([r.node(1, "group", "", [r.node(2, "button", "b", [], { kind: "button", ring: true, stop: true })])]);
    const b = r.mirror.root.children[0].children[0];
    assert.equal(b.attrs.tabindex, "0");
    r.mirror.park();
    assert.equal(b.attrs.tabindex, "-1");
    r.mirror.unpark();
    assert.equal(b.attrs.tabindex, "0");
  } finally { r.restore(); }
});

await test("mirror diff: a click is act(toggle) when the node offers it, else invoke; a node offering neither acts nothing", async () => {
  const r = diffRig();
  try {
    r.show([r.node(1, "group", "g", [
      r.node(2, "toggle", "t", [], { verbs: (1 << VERB.TOGGLE) | (1 << VERB.INVOKE), ring: true }),
      r.node(3, "button", "b", [], { verbs: 1 << VERB.INVOKE, ring: true }),
      r.node(4, "label", "l", []),
    ])]);
    const [t, b, l] = r.mirror.root.children[0].children;
    t.fire("click");
    b.fire("click");
    l.fire("click");
    assert.deepEqual(r.acts, [[2, VERB.TOGGLE, 1], [3, VERB.INVOKE, 1]]);
  } finally { r.restore(); }
});

await test("mirror diff: a button cell of a grid row sits in a gridcell (a row owns cells only); it keeps its key, its click and its focus", async () => {
  const r = diffRig();
  try {
    const grid = (name, focused) => [r.node(1, "list", "t", [
      r.node(2, "listitem", "row 1", [
        r.node(3, "field", "", [], { kind: "edit", value: "alpha" }),
        r.node(4, "button", name, [], { verbs: 1 << VERB.INVOKE, rect: { x: 10, y: 0, w: 10, h: 5 }, state: { focused, disabled: false, checked: false, selected: false } }),
      ]),
    ], { kind: "table", ring: true })];
    r.show(grid("Open", false));
    const row = r.mirror.root.children[0].children[0];
    assert.equal(row.attrs.role, "row");
    assert.deepEqual(row.children.map((c) => c.attrs.role), ["gridcell", "gridcell"], "every child of a row is a cell");
    const cell = row.children[1];
    assert.equal(cell.children.length, 1);
    const btn = cell.children[0];
    assert.equal(btn.attrs.role, "button");
    assert.equal(btn.attrs["aria-label"], "Open");
    assert.equal(cell.style.left, "10px", "the cell carries the box");
    btn.fire("click");
    cell.fire("click");
    assert.deepEqual(r.acts, [[4, VERB.INVOKE, 1], [4, VERB.INVOKE, 1]], "a click on the button or its cell invokes the node");
    r.show(grid("Run", true));
    assert.equal(row.children[1], cell, "the same cell element across syncs");
    assert.equal(cell.children[0], btn, "the same button element");
    assert.equal(btn.attrs["aria-label"], "Run");
    assert.equal(r.mirror.focusTarget(), btn, "focus lands on the button, not its cell");
    r.show([r.node(1, "list", "t", [r.node(2, "listitem", "row 1", [])], { kind: "table", ring: true })]);
    assert.equal(cell.parentNode, null, "a vanished button takes its cell with it");
  } finally { r.restore(); }
});

await test("mirror diff: DOM focus goes to the focused ring member over a later focused cell; with no ring member focused, a focused menu row takes it", async () => {
  const r = diffRig();
  try {
    const focusedState = { focused: true, disabled: false, checked: false, selected: false };
    // A TableView's cursor cell (a control-column button) carries `focused` whether or not the table holds focus.
    const cell = r.node(12, "button", "Open", [], { state: focusedState });
    r.show([r.node(1, "group", "g", [
      r.node(2, "button", "Save", [], { ring: true, state: focusedState }),
      r.node(10, "field", "", [r.node(11, "listitem", "row", [cell])], { kind: "table", ring: true }),
    ])]);
    const save = r.mirror.root.children[0].children[0];
    assert.equal(r.mirror.focusTarget(), save, "the ring's focused member, not the table's cursor cell after it");
    // A menu open: the keyboard belongs to the overlay, so only its row is focused (no ring member in it).
    r.show([
      r.node(1, "group", "g", [r.node(2, "button", "Save", [], { ring: true })]),
      r.node(20, "group", "", [r.node(21, "menuitem", "Copy ID", [], { state: focusedState })], { layer: true }),
    ]);
    const row = r.mirror.root.children[1].children[0];
    assert.equal(r.mirror.focusTarget(), row, "a focused menu row takes DOM focus");
    assert.equal(row.attrs.tabindex, "-1");
  } finally { r.restore(); }
});

await test("ABI refusal: a module reporting version+1 is rejected; version itself is accepted", async () => {
  // The messages are built from ABI_VERSION, so a bump needs no edit here (the page's number is pinned to the module's by the
  // instantiate of the built wasm in every other test).
  await assert.rejects(instantiate(stubModule(ABI_VERSION - 1)), new RegExp(`ABI version ${ABI_VERSION - 1}\\b`), "the previous version is refused");
  await assert.rejects(instantiate(stubModule(ABI_VERSION + 1)), new RegExp(`ABI version ${ABI_VERSION + 1}\\b`), "the next version is refused");
  const ok = await instantiate(stubModule(ABI_VERSION));
  assert.ok(ok, "the matching version loads");
});

await test("clipboard import: the page's onclipboard gets the module's UTF-8 text; false is unsupported, a throw is failed", async () => {
  const got = [];
  assert.equal(await clipAnswer("ID ✓ 7", { onclipboard: (t) => { got.push(t); } }), CLIPBOARD.OK);
  assert.deepEqual(got, ["ID ✓ 7"], "the bytes are decoded as UTF-8, not Latin-1");
  assert.equal(await clipAnswer("x", { onclipboard: () => false }), CLIPBOARD.UNSUPPORTED);
  assert.equal(await clipAnswer("x", { onclipboard: () => { throw new Error("denied"); } }), CLIPBOARD.FAILED);
});

await test("clipboard import: without an override it is navigator.clipboard.writeText, or unsupported where there is none", async () => {
  const written = [];
  const nav = { clipboard: { writeText: (t) => { written.push(t); return Promise.resolve(); } } };
  assert.equal(await withNavigator(nav, () => clipAnswer("abc")), CLIPBOARD.OK);
  assert.deepEqual(written, ["abc"]);
  assert.equal(await withNavigator(undefined, () => clipAnswer("abc")), CLIPBOARD.UNSUPPORTED, "no navigator (Node, a worker without one)");
  assert.equal(await withNavigator({}, () => clipAnswer("abc")), CLIPBOARD.UNSUPPORTED, "an insecure context has no navigator.clipboard");
  const refusing = { clipboard: { writeText: () => Promise.reject(new Error("NotAllowedError")) } };
  assert.equal(await withNavigator(refusing, () => clipAnswer("abc")), CLIPBOARD.OK, "issued: the refusal arrives later and is swallowed");
  await new Promise((r) => setImmediate(r)); // an unhandled rejection would kill the process here
  const throwing = { clipboard: { writeText: () => { throw new TypeError("sync"); } } };
  assert.equal(await withNavigator(throwing, () => clipAnswer("abc")), CLIPBOARD.FAILED);
});

await test("instantiate rejects a module whose imports the caller left out (the wasi build without a WASI object)", async () => {
  const bytes = await readFile(path.join(wasmDir, "web_demo_wasi.wasm"));
  await assert.rejects(instantiate(bytes), "the wasi build needs wasi_snapshot_preview1");
});

skip("real DOM event field values (code, key, repeat, isComposing)", "needs a browser");
skip("canvas pixels on a screen", "needs a browser");
skip("real wheel deltas: a trackpad's pixel stream, a notched wheel's lines, `deltaMode` per platform", "needs a browser");
skip("touch: a primary touch drags a Slider and scrolls nothing by itself (`touch-action: none`)", "needs a browser");
skip("HiDPI: devicePixelRatio and device-pixel-content-box sizes", "needs a browser");

// ── TAP ────────────────────────────────────────────────────────────────────────────────────────────

console.log("TAP version 13");
let bad = 0;
results.forEach((r, i) => {
  const n = i + 1;
  if (r.skip) console.log(`ok ${n} - ${r.name} # SKIP ${r.skip}`);
  else if (r.ok) console.log(`ok ${n} - ${r.name}`);
  else {
    bad += 1;
    console.log(`not ok ${n} - ${r.name}`);
    const lines = String(r.err && r.err.stack ? r.err.stack : r.err).split("\n").slice(0, 12);
    for (const l of lines) console.log(`  # ${l}`);
  }
});
console.log(`1..${results.length}`);
process.exit(bad > 0 || results.length === 0 ? 1 : 0);
