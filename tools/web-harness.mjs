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
  FRAME, KEY, POINTER_KIND, KEY_ACTION, TRANSLATED,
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
  return { calls, putImageData(img, x, y) { calls.push({ img, x, y }); } };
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
    center() { const a = app.textAnchor(); return [a.x + (a.w >> 1), a.y + (a.h >> 1)]; },
    click(x, y) { app.pointer(POINTER_KIND.DOWN, x, y); app.pointer(POINTER_KIND.UP, x, y); },
  };
  return h;
}

/** The demo's counters, read from the semantic bytes (its status line is a labelled node). */
function counters(app) {
  const text = new TextDecoder("latin1").decode(app.semantic());
  const m = /keys held: (\d+) {2}clicks: (\d+) {2}paused: (\d)/.exec(text);
  assert.ok(m, "the status node is in the semantic bytes");
  return { held: Number(m[1]), clicks: Number(m[2]), paused: Number(m[3]) };
}

/** What the demo's tick paints at image pixel (x, y) for frame time `nowMs`. */
function plasma(nowMs, x, y) {
  const t = Math.floor(nowMs / 16) >>> 0;
  return [(x + t) & 0xff, (y + t * 2) & 0xff, ((x ^ y) + t * 3) & 0xff];
}

/** The colour at the middle of the focused Image's rect, expected for `nowMs`: integer scale, centered. */
function expectedCentre(app, nowMs) {
  const IMG_W = 160, IMG_H = 120;
  const r = app.textAnchor();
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
    assert.equal(h.app.textAnchor().h, 120, "the Image holds focus");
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
    const r = h.app.textAnchor();
    assert.ok(r.w > 0 && r.h > 0, "the Button has a rect");
    const [cx, cy] = h.center();
    assert.equal(h.clicks(), 0);
    h.click(cx, cy);
    assert.equal(h.clicks(), 1, "one click");
    h.app.pointer(POINTER_KIND.DOWN, cx, cy);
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

  await T("no error was logged through the page's log import", async () => {
    const h = await boot(tag);
    h.app.resize(320, 240, 1000);
    h.pump(1000);
    assert.deepEqual(h.logs.filter(([l]) => l === "err"), []);
  });
}

await test("ABI refusal: a module reporting version+1 is rejected; version itself is accepted", async () => {
  await assert.rejects(instantiate(stubModule(ABI_VERSION + 1)), /ABI version 2/);
  const ok = await instantiate(stubModule(ABI_VERSION));
  assert.ok(ok, "the matching version loads");
});

await test("instantiate rejects a module whose imports the caller left out (the wasi build without a WASI object)", async () => {
  const bytes = await readFile(path.join(wasmDir, "web_demo_wasi.wasm"));
  await assert.rejects(instantiate(bytes), "the wasi build needs wasi_snapshot_preview1");
});

skip("real DOM event field values (code, key, repeat, isComposing)", "needs a browser");
skip("canvas pixels on a screen", "needs a browser");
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
