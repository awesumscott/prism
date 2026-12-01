// prism_web.js -- the page half of the prism browser host ("rendering-projections.md" "Pixel hosts" item 8).
// An ES module in two halves. The core has no DOM and runs under Node: it loads a prism_web wasm module and
// wraps its `prism_web_*` exports. The DOM layer (`mount`) drives that core from a canvas.
//
// ABI (src/backends/web.zig): scalars, plus descriptors of u32s in module memory valid until the next
// export. Every view over module memory is re-derived on use, because growing memory detaches them all.

export const ABI_VERSION = 1;

/** `frame` result bits. */
export const FRAME = Object.freeze({ PAINTED: 1, QUIT: 2, TEXT_FOCUS: 4 });
/** `key` result bits. */
export const KEY = Object.freeze({ CONSUMED: 1, TRANSLATED: 2 });
/** `pointer` result bits. */
export const POINTER = Object.freeze({ HIT: 1, HOVER_CHANGED: 2 });
export const POINTER_KIND = Object.freeze({ MOVE: 0, DOWN: 1, UP: 2, LEAVE: 3 });
export const KEY_ACTION = Object.freeze({ DOWN: 0, REPEAT: 1, UP: 2 });
export const TRANSLATED = Object.freeze({ REJECTED: 0, HANDLED: 1, UNCLAIMED: 2 });
export const MODS = Object.freeze({ SHIFT: 1, CTRL: 2, ALT: 4, META: 8 });
export const LOG_LEVELS = Object.freeze(["err", "warn", "info", "debug"]);

const TEXT_CAP = 4096;

/**
 * Load a prism_web module and start it.
 * `bytes`: a BufferSource or a WebAssembly.Module.
 * `imports`: the caller's import namespaces (a WASI object, a program's own); merged with `prism_web`.
 * `start(instance)`: replaces the default start (`_initialize` if exported, else `_start`), for a WASI
 *   shim that must run the start itself.
 * `onlog(level, message)` and `onquit()`: the page's side of the two imports.
 * Rejects when the module reports an ABI version this page does not know.
 */
export async function instantiate(bytes, { imports = {}, start = null, onlog = null, onquit = null } = {}) {
  const host = { exports: null, onlog, onquit };
  const merged = {};
  for (const [ns, members] of Object.entries(imports)) merged[ns] = { ...members };
  merged.prism_web = {
    ...(merged.prism_web || {}),
    log(ptr, len, level) {
      const text = new TextDecoder().decode(new Uint8Array(host.exports.memory.buffer, ptr, len));
      const name = LOG_LEVELS[level] ?? "info";
      if (host.onlog) host.onlog(name, text);
      else (name === "err" ? console.error : name === "warn" ? console.warn : console.log)(`prism: ${text}`);
    },
    quit() {
      if (host.onquit) host.onquit();
    },
  };
  const module = bytes instanceof WebAssembly.Module ? bytes : await WebAssembly.compile(bytes);
  const instance = await WebAssembly.instantiate(module, merged);
  const exports = instance.exports;
  host.exports = exports;
  if (typeof exports.prism_web_abi !== "function") throw new Error("not a prism_web module: no prism_web_abi export");
  const abi = exports.prism_web_abi();
  if (abi !== ABI_VERSION) throw new Error(`unsupported prism_web ABI version ${abi} (this page knows ${ABI_VERSION})`);
  if (start) start(instance);
  else if (typeof exports._initialize === "function") exports._initialize();
  else if (typeof exports._start === "function") exports._start();
  return new PrismApp(host, instance);
}

class PrismApp {
  constructor(host, instance) {
    this.host = host;
    this.instance = instance;
    this.x = instance.exports;
    this.encoder = new TextEncoder();
    this.view = null; // the cached RGBA view: { buffer, ptr, w, h, data }
    this.codes = null;
  }

  get memory() {
    return this.x.memory;
  }

  /** The u32 descriptor an export returned the address of. Call with the export's result, so the buffer is read after the call that may have grown memory. */
  desc(addr, n) {
    return new Uint32Array(this.memory.buffer, addr, n);
  }

  /** Set the surface size in device pixels. Returns false when the module refused it. */
  resize(w, h, dprMilli = 1000) {
    return this.x.prism_web_resize(w, h, dprMilli) === 1;
  }

  /** One display frame at `now` ms (the rAF timestamp). Returns the FRAME bits. */
  frame(now) {
    return this.x.prism_web_frame(now);
  }

  /** Kind is a POINTER_KIND; x and y are surface pixels. Returns the POINTER bits. */
  pointer(kind, x, y) {
    return this.x.prism_web_pointer(kind, Math.round(x), Math.round(y));
  }

  /** One physical key edge: `ordinal` from keyMap(), `action` a KEY_ACTION, `mods` a MODS mask. Returns KEY bits. */
  key(ordinal, action, mods = 0) {
    return this.x.prism_web_key(ordinal, action, mods);
  }

  /** One translated key (a scalar, a C0 control or an 0xF0xx editing sentinel). Returns a TRANSLATED value. */
  translated(scalar) {
    return this.x.prism_web_translated(scalar);
  }

  /** Commit a string to the focused text control: UTF-8 staged in chunks cut on scalar boundaries. Returns scalars delivered. */
  text(str) {
    let delivered = 0;
    let chunk = "";
    let bytes = 0;
    const flush = () => {
      if (!chunk) return;
      const enc = this.encoder.encode(chunk);
      const dst = this.x.prism_web_text_buf();
      new Uint8Array(this.memory.buffer, dst, enc.length).set(enc);
      delivered += this.x.prism_web_text(enc.length);
      chunk = "";
      bytes = 0;
    };
    for (const ch of str) { // iterates by scalar: a surrogate pair is one step
      const n = this.encoder.encode(ch).length;
      if (bytes + n > TEXT_CAP) flush();
      chunk += ch;
      bytes += n;
    }
    flush();
    return delivered;
  }

  /** Whether the host (the canvas) holds the keyboard focus. */
  focus(focused) {
    this.x.prism_web_focus(focused ? 1 : 0);
  }

  /** The focused control's rect in surface pixels: { x, y, w, h }. */
  textAnchor() {
    const d = this.desc(this.x.prism_web_text_anchor(), 4);
    return { x: d[0], y: d[1], w: d[2], h: d[3] };
  }

  /** DOM `KeyboardEvent.code` -> Key ordinal, built once from the module's own table. */
  keyMap() {
    if (this.codes) return this.codes;
    const map = new Map();
    const dec = new TextDecoder();
    for (let i = 0; ; i += 1) {
      const d = this.desc(this.x.prism_web_key_code(i), 2);
      if (d[1] === 0) break;
      map.set(dec.decode(new Uint8Array(this.memory.buffer, d[0], d[1])), i);
    }
    this.codes = map;
    return map;
  }

  /** A copy of the SemanticWire bytes of the tree. */
  semantic() {
    const d = this.desc(this.x.prism_web_semantic(), 2);
    return new Uint8Array(this.memory.buffer, d[0], d[1]).slice();
  }

  /**
   * The present buffer: { data: Uint8ClampedArray (RGBA8888, opaque), width, height }, or null before
   * the first resize. The view is re-derived whenever `memory.buffer` is not the buffer it was made over.
   */
  frameImage() {
    const d = this.desc(this.x.prism_web_pixels(), 3);
    const [ptr, w, h] = d;
    if (ptr === 0 || w === 0 || h === 0) return null;
    const buffer = this.memory.buffer;
    const v = this.view;
    if (!v || v.buffer !== buffer || v.ptr !== ptr || v.w !== w || v.h !== h) {
      this.view = { buffer, ptr, w, h, data: new Uint8ClampedArray(buffer, ptr, w * h * 4) };
    }
    return { data: this.view.data, width: w, height: h };
  }
}

/**
 * One display frame against a 2D context: run `frame(now)` and present the RGBA buffer with
 * `putImageData` only when the frame painted. Returns the FRAME bits.
 */
export function pumpFrame(app, ctx, now, ImageDataCtor = globalThis.ImageData) {
  const flags = app.frame(now);
  if (flags & FRAME.PAINTED) {
    const img = app.frameImage();
    if (img) ctx.putImageData(new ImageDataCtor(img.data, img.width, img.height), 0, 0);
  }
  return flags;
}

const NAMED_KEYS = {
  Enter: 0x0d, Tab: 0x09, Backspace: 0x7f, Escape: 0x1b,
  ArrowUp: 0xf002, ArrowDown: 0xf003, ArrowLeft: 0xf004, ArrowRight: 0xf005,
  Home: 0xf006, End: 0xf007, PageUp: 0xf00c, PageDown: 0xf00d,
};
const SHIFTED_KEYS = { ArrowLeft: 0xf008, ArrowRight: 0xf009, Home: 0xf00a, End: 0xf00b };

/**
 * The translated scalar for a keydown-shaped `{ key, shiftKey, ctrlKey, altKey, metaKey }`, or 0 when the
 * press has none (a lone modifier, F-keys, a chord the page leaves to the browser).
 */
export function translateKey(ev) {
  const key = ev.key;
  if (typeof key !== "string" || key === "") return 0;
  if (ev.shiftKey && SHIFTED_KEYS[key]) return SHIFTED_KEYS[key];
  if (NAMED_KEYS[key] !== undefined) return NAMED_KEYS[key];
  const cps = Array.from(key);
  if (cps.length !== 1) return 0;
  if (ev.ctrlKey || ev.metaKey) {
    // Ctrl/Cmd + a letter is that letter's control code (the clipboard chords); any other chord is the browser's.
    const lower = key.toLowerCase();
    if (!ev.altKey && !ev.shiftKey && lower >= "a" && lower <= "z") return lower.charCodeAt(0) - 0x60;
    return 0;
  }
  return cps[0].codePointAt(0);
}

/**
 * Drive `app` from `canvas`. Returns { exited, stop }: `exited` resolves when the program quits or
 * `stop()` is called. Text entry and IME are not here yet: printable keys reach a text control as
 * translated keys until the page's input element lands.
 */
export function mount(canvas, app, { onlog = null } = {}) {
  const ctx = canvas.getContext("2d");
  const keyMap = app.keyMap();
  let running = true;
  let raf = 0;
  let resolveExited;
  const exited = new Promise((r) => { resolveExited = r; });
  const cleanups = [];
  const listen = (target, type, fn, opts) => {
    target.addEventListener(type, fn, opts);
    cleanups.push(() => target.removeEventListener(type, fn, opts));
  };

  canvas.style.touchAction = "none";
  if (canvas.tabIndex < 0) canvas.tabIndex = 0;

  const finish = () => {
    if (!running) return;
    running = false;
    cancelAnimationFrame(raf);
    for (const c of cleanups) c();
    resolveExited();
  };
  app.host.onquit = finish;

  // Size: the canvas backing store tracks its device-pixel box.
  const applySize = (w, h, dpr) => {
    w = Math.max(1, Math.round(w));
    h = Math.max(1, Math.round(h));
    canvas.width = w;
    canvas.height = h;
    if (!app.resize(w, h, Math.round(dpr * 1000))) (onlog || console.warn)("warn", `prism: resize ${w}x${h} refused`);
  };
  const ro = new ResizeObserver((entries) => {
    const e = entries[entries.length - 1];
    const dpr = window.devicePixelRatio || 1;
    const dp = e.devicePixelContentBoxSize && e.devicePixelContentBoxSize[0];
    if (dp) applySize(dp.inlineSize, dp.blockSize, dpr);
    else applySize(e.contentRect.width * dpr, e.contentRect.height * dpr, dpr);
  });
  try {
    ro.observe(canvas, { box: "device-pixel-content-box" });
  } catch {
    ro.observe(canvas);
  }
  cleanups.push(() => ro.disconnect());

  // Pointer, in surface pixels.
  const at = (e) => {
    const r = canvas.getBoundingClientRect();
    return [(e.clientX - r.left) * (canvas.width / (r.width || 1)), (e.clientY - r.top) * (canvas.height / (r.height || 1))];
  };
  listen(canvas, "pointermove", (e) => app.pointer(POINTER_KIND.MOVE, ...at(e)));
  listen(canvas, "pointerdown", (e) => {
    e.preventDefault();
    canvas.focus();
    try { canvas.setPointerCapture(e.pointerId); } catch { /* a synthetic pointer */ }
    app.pointer(POINTER_KIND.DOWN, ...at(e));
  });
  listen(canvas, "pointerup", (e) => {
    app.pointer(POINTER_KIND.UP, ...at(e));
    try { canvas.releasePointerCapture(e.pointerId); } catch { /* not captured */ }
  });
  listen(canvas, "pointercancel", () => app.pointer(POINTER_KIND.LEAVE, 0, 0));
  listen(canvas, "pointerleave", () => app.pointer(POINTER_KIND.LEAVE, 0, 0));

  // Keys: edges by physical `code`; the default is prevented exactly when the wasm side took or translated it.
  const modsOf = (e) => (e.shiftKey ? MODS.SHIFT : 0) | (e.ctrlKey ? MODS.CTRL : 0) | (e.altKey ? MODS.ALT : 0) | (e.metaKey ? MODS.META : 0);
  const onKey = (down) => (e) => {
    if (e.isComposing) return;
    const ordinal = keyMap.get(e.code);
    if (ordinal === undefined) return;
    const action = !down ? KEY_ACTION.UP : e.repeat ? KEY_ACTION.REPEAT : KEY_ACTION.DOWN;
    const flags = app.key(ordinal, action, modsOf(e));
    if (flags & KEY.CONSUMED) {
      e.preventDefault();
    } else if (flags & KEY.TRANSLATED) {
      const scalar = translateKey(e);
      if (scalar) {
        e.preventDefault();
        if (app.translated(scalar) === TRANSLATED.UNCLAIMED) canvas.blur();
      }
    }
  };
  listen(canvas, "keydown", onKey(true));
  listen(canvas, "keyup", onKey(false));

  // Focus: a canvas that loses the keyboard or a tab that hides releases every held key.
  listen(canvas, "focus", () => app.focus(true));
  listen(canvas, "blur", () => app.focus(false));
  listen(document, "visibilitychange", () => {
    if (document.hidden) app.focus(false);
    else app.focus(document.activeElement === canvas);
  });
  app.focus(document.activeElement === canvas);

  const loop = (now) => {
    if (!running) return;
    const flags = pumpFrame(app, ctx, now);
    if (flags & FRAME.QUIT) finish();
    else raf = requestAnimationFrame(loop);
  };
  raf = requestAnimationFrame(loop);

  return { exited, stop: finish };
}
