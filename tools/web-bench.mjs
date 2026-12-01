// web-bench.mjs -- per-frame cost of a whole-surface repaint + RGBA conversion on the browser host's wasm.
// A measurement, not a gate: it asserts only that every timed frame painted.
//
//   zig build web-bench-build && node tools/web-bench.mjs [dir] [frames]
//
// For each of ReleaseFast/ReleaseSmall x {demo, gallery} x {640x480, 1280x720, 1920x1080}, with the Image
// invalidated every frame (examples/web_bench.zig's tick), it times `frame()` alone and `frame()` +
// `frameImage()` (+ a read of the view's first byte), for `frames` frames (default 600) after a warmup, on
// the build with the RGBA conversion and on the build with it stubbed out. Paint = the stubbed build's
// `frame()`; conversion = the difference of the two builds' medians. Node, not a browser: the numbers
// leave out `putImageData` and the compositor.
//
// The accessibility mirror (docs/accessibility-web.md item 9) is measured on the same build: `frame()` with
// `a11y(true)` against `a11y(false)`, interleaved run by run, on the conversion build (the shipped shape). The
// frame is the worst case for it: the Image repaints every frame, so every frame is painted and the mirror
// rebuilds and hashes its stream every frame (its bytes change only when something but the picture does).
// The default is on while the overhead stays at or under 5% of `frame()`'s median on the gallery at 1920x1080.
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { instantiate, FRAME } from "../src/backends/web/prism_web.js";

const here = path.dirname(fileURLToPath(import.meta.url));
const dir = process.argv[2] ?? path.join(here, "..", "zig-out", "web-bench");
const FRAMES = Number(process.argv[3] ?? 600);
const WARMUP = 120;
const SIZES = [[640, 480], [1280, 720], [1920, 1080]];
const OPTS = ["ReleaseFast", "ReleaseSmall"];
const TREES = ["demo", "gallery"];

const ms = (ns) => Number(ns) / 1e6;
function pct(sorted, p) {
  return sorted[Math.min(sorted.length - 1, Math.ceil((p / 100) * sorted.length) - 1)];
}
function stats(a) {
  const s = Float64Array.from(a).sort();
  return { med: pct(s, 50), p99: pct(s, 99), max: s[s.length - 1] };
}

async function run(opt, tree, kind, w, h, withView, mirror = false) {
  const bytes = await readFile(path.join(dir, `web_bench_${opt}_${tree}_${kind}.wasm`));
  const app = await instantiate(bytes, { onlog: () => {} });
  app.a11y(mirror);
  if (!app.resize(w, h, 1000)) throw new Error(`resize ${w}x${h} refused`);
  let t = 1000;
  const step = () => {
    t += 1000 / 60;
    return app.frame(t);
  };
  for (let i = 0; i < WARMUP; i += 1) step();
  const samples = new Array(FRAMES);
  let sink = 0;
  for (let i = 0; i < FRAMES; i += 1) {
    t += 1000 / 60;
    const t0 = process.hrtime.bigint();
    const flags = app.frame(t);
    if (withView) sink += app.frameImage().data[0];
    const t1 = process.hrtime.bigint();
    if (!(flags & FRAME.PAINTED)) throw new Error(`${opt} ${tree} ${w}x${h}: frame ${i} did not paint`);
    samples[i] = ms(t1 - t0);
  }
  if (sink < 0) console.log(sink);
  const out = stats(samples);
  if (mirror) {
    const d = app.desc(app.x.prism_web_mirror(), 2);
    out.bytes = d[1];
  }
  return out;
}

const rows = [];
for (const opt of OPTS) {
  for (const tree of TREES) {
    for (const [w, h] of SIZES) {
      const conv = await run(opt, tree, "conv", w, h, false);
      const convView = await run(opt, tree, "conv", w, h, true);
      const stub = await run(opt, tree, "stub", w, h, false);
      // The mirror comparison: three alternating pairs, the medians of each side's medians.
      const offs = [];
      const ons = [];
      let bytes = 0;
      for (let i = 0; i < 3; i += 1) {
        offs.push((await run(opt, tree, "conv", w, h, false, false)).med);
        const on = await run(opt, tree, "conv", w, h, false, true);
        ons.push(on.med);
        bytes = on.bytes;
      }
      const mid = (a) => a.slice().sort((x, y) => x - y)[1];
      rows.push({ opt, tree, size: `${w}x${h}`, conv, convView, stub, mirror: { off: mid(offs), on: mid(ons), bytes } });
    }
  }
}

const f = (x) => x.toFixed(3).padStart(8);
console.log(`frames per cell: ${FRAMES} (after ${WARMUP} warmup); node ${process.version}; times in ms`);
console.log("opt          tree     size       | frame med   p99   | frame+view med   p99 | paint(stub) med   p99 | conv(med diff) | conv share");
for (const r of rows) {
  const conv = r.conv.med - r.stub.med;
  console.log(
    `${r.opt.padEnd(12)} ${r.tree.padEnd(8)} ${r.size.padEnd(10)} |${f(r.conv.med)}${f(r.conv.p99)} |${f(r.convView.med)}${f(r.convView.p99)} |${f(r.stub.med)}${f(r.stub.p99)} |${f(conv)} | ${((100 * conv) / r.conv.med).toFixed(0).padStart(3)}%`,
  );
}

console.log("");
console.log("mirror: frame() median, a11y off vs on (the Image repaints every frame; 3 alternating runs each, median)");
console.log("opt          tree     size       |  off med |   on med | overhead | stream bytes");
for (const r of rows) {
  const { off, on, bytes } = r.mirror;
  console.log(`${r.opt.padEnd(12)} ${r.tree.padEnd(8)} ${r.size.padEnd(10)} |${f(off)} |${f(on)} | ${(((on - off) / off) * 100).toFixed(1).padStart(6)}% | ${String(bytes).padStart(8)}`);
}
