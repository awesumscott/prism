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
  instantiate, pumpFrame, translateKey, ABI_VERSION,
  FRAME, KEY, POINTER, POINTER_KIND, POINTER_BUTTON, BUTTONS, WHEEL_UNIT, KEY_ACTION, TRANSLATED, mount,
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
      if (down & KEY.TRANSLATED) app.translated(translateKey({ key: code, shiftKey: !!(mods & 1) }));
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

/** A minimal DOM element: listeners, focus bookkeeping through a shared document, no layout. */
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
  }
  setAttribute(k, v) { this.attrs[k] = v; }
  appendChild(c) { c.parentNode = this; this.children.push(c); return c; }
  remove() { if (this.parentNode) this.parentNode.children = this.parentNode.children.filter((c) => c !== this); this.parentNode = null; }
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
    if (prev) prev.fire("blur", { relatedTarget: this });
    this.fire("focus", { relatedTarget: prev });
  }
  blur() {
    if (this.doc.activeElement !== this) return;
    this.doc.activeElement = this.doc.body;
    this.fire("blur", { relatedTarget: null });
  }
  /** Dispatch a synthetic event; returns it (with `defaultPrevented`). */
  fire(type, props = {}) {
    const ev = {
      type, target: this, currentTarget: this, defaultPrevented: false, isComposing: false, repeat: false,
      preventDefault() { this.defaultPrevented = true; }, ...props,
    };
    for (const fn of [...(this.listeners.get(type) ?? [])]) fn(ev);
    return ev;
  }
}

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
  set("window", { devicePixelRatio: 1 });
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
    doc, canvas, observers,
    step(now) { const fn = pending; pending = null; assert.ok(fn, "a frame callback is pending"); fn(now); },
    restore() {
      for (const [k, d] of Object.entries(saved)) { if (d) Object.defineProperty(g, k, d); else delete g[k]; }
    },
  };
}

/** A mounted demo: boot + fake DOM + `mount`, one frame run, the canvas focused. */
async function bootMounted(tag) {
  const h = await boot(tag);
  const dom = fakeDom(h.app, h.ctx);
  const running = mount(dom.canvas, h.app);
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
  const marker = [0x01, 0x04, 0x01, 0x00, 0x00];
  let at = -1;
  for (let i = 0; i + marker.length < b.length && at < 0; i += 1) if (marker.every((m, j) => b[i + j] === m)) at = i + marker.length;
  assert.ok(at >= 0, "the field node is in the semantic bytes");
  return new TextDecoder("utf-8").decode(b.slice(at + 1, at + 1 + b[at]));
}

/** The demo's counters, read from the semantic bytes (its status line is a labelled node). */
function counters(app) {
  const text = new TextDecoder("latin1").decode(app.semantic());
  const m = /keys held: (\d+) {2}clicks: (\d+) {2}paused: (\d) {2}slider: (\d+) {2}scroll: (\d+)/.exec(text);
  assert.ok(m, "the status node is in the semantic bytes");
  return { held: Number(m[1]), clicks: Number(m[2]), paused: Number(m[3]), slider: Number(m[4]), scroll: Number(m[5]) };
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
    assert.equal(translateKey({ key: "ArrowLeft" }), 0xf004);
    assert.equal(translateKey({ key: "ArrowLeft", shiftKey: true }), 0xf008);
    assert.equal(translateKey({ key: "c", ctrlKey: true }), 3);
    assert.equal(translateKey({ key: "F5" }), 0);
    assert.equal(h.app.translated(0xd800), TRANSLATED.REJECTED, "a surrogate is not a scalar");
    assert.equal(h.app.translated(0x41), TRANSLATED.HANDLED);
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

  const mountedTest = (name, fn) => T(name, async () => {
    const m = await bootMounted(tag);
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
    m.ta.fire("compositionstart", {});
    m.ta.value = "に";
    m.ta.fire("input", { data: "に", inputType: "insertCompositionText", isComposing: true });
    assert.equal(inputValue(m.app), "", "the interim string stays in the element");
    m.ta.fire("compositionend", { data: "日本" });
    assert.equal(inputValue(m.app), "日本");
    m.ta.fire("input", { data: "日本", inputType: "insertText" }); // a trailing input repeating the commit
    assert.equal(inputValue(m.app), "日本", "the same commit is not entered twice");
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
    m.canvas.fire("pointerdown", { clientX: 4, clientY: 4, pointerId: 1, button: 0, buttons: 1 }); // a click on the TextInput row (the Image keeps Tab)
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
  // The Image keeps Tab, so the Slider and the ScrollViewer below it are reached the way a user does: a
  // press just under the control above takes focus (the ring member at or above the hit), and its rect is
  // then the focus rect. The surface is 320x340: the ScrollViewer shows about half of its ten rows.

  /** Focus the control under (x, y) with a click, and answer its rect. */
  const clickFocus = (h, x, y) => {
    h.app.pointer(POINTER_KIND.DOWN, x, y, POINTER_BUTTON.PRIMARY, BUTTONS.PRIMARY);
    h.app.pointer(POINTER_KIND.UP, x, y);
    return h.app.focusRect();
  };
  /** The Slider's and the ScrollViewer's rects (surface pixels) in an already-framed demo. */
  const findRects = (h) => {
    h.tabTo(3);
    const img = h.app.focusRect();
    const slider = clickFocus(h, 4, img.y + img.h + 2);
    const viewer = clickFocus(h, 4, slider.y + slider.h + 2);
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
    assert.equal(h.app.x.prism_web_pointer(5, cx, cy, 0, 1, 0), 0, "kind 5");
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

  await T("no error was logged through the page's log import", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    assert.deepEqual(h.logs.filter(([l]) => l === "err"), []);
  });
}

await test("ABI refusal: a module reporting version+1 is rejected; version itself is accepted", async () => {
  assert.equal(ABI_VERSION, 3);
  await assert.rejects(instantiate(stubModule(ABI_VERSION - 1)), /ABI version 2/, "a version-2 module (the old pointer signature) is refused");
  await assert.rejects(instantiate(stubModule(ABI_VERSION + 1)), /ABI version 4/);
  const ok = await instantiate(stubModule(ABI_VERSION));
  assert.ok(ok, "the matching version loads");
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
