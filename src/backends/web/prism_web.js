// prism_web.js -- the page half of the prism browser host ("rendering-projections.md" "Pixel hosts" item 8).
// An ES module in two halves. The core has no DOM and runs under Node: it loads a prism_web wasm module and
// wraps its `prism_web_*` exports. The DOM layer (`mount`) drives that core from a canvas.
//
// ABI (src/backends/web.zig): scalars, plus descriptors of u32s in module memory valid until the next
// export. Every view over module memory is re-derived on use, because growing memory detaches them all.

export const ABI_VERSION = 3;

/** `frame` result bits. */
export const FRAME = Object.freeze({ PAINTED: 1, QUIT: 2, TEXT_FOCUS: 4 });
/** `key` result bits. */
export const KEY = Object.freeze({ CONSUMED: 1, TRANSLATED: 2 });
/** `pointer` result bits. */
export const POINTER = Object.freeze({ HIT: 1, HOVER_CHANGED: 2, CONSUMED: 4, CAPTURED: 8 });
/** CANCEL is a gesture taken away (`pointercancel`, `lostpointercapture`): the module releases what is held. */
export const POINTER_KIND = Object.freeze({ MOVE: 0, DOWN: 1, UP: 2, LEAVE: 3, CANCEL: 4 });
/** The module's button order (the DOM's `button` is 0 left, 1 middle, 2 right). */
export const POINTER_BUTTON = Object.freeze({ PRIMARY: 0, SECONDARY: 1, MIDDLE: 2 });
/** The held-button mask bits: the DOM's `buttons` values for the three the module knows. */
export const BUTTONS = Object.freeze({ PRIMARY: 1, SECONDARY: 2, MIDDLE: 4 });
export const WHEEL_UNIT = Object.freeze({ LINE: 0, PIXEL: 1, PAGE: 2 });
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

  /**
   * Kind is a POINTER_KIND; x and y are signed surface pixels (a captured drag leaves the canvas);
   * `button` a POINTER_BUTTON (a `down` or `up`'s); `buttons` the BUTTONS mask held after the event;
   * `mods` a MODS mask. Returns the POINTER bits: CONSUMED = a control took it, CAPTURED = keep the capture.
   */
  pointer(kind, x, y, button = 0, buttons = 0, mods = 0) {
    return this.x.prism_web_pointer(kind, Math.round(x), Math.round(y), button, buttons, mods);
  }

  /**
   * One wheel event at surface pixels (x, y). `unit` a WHEEL_UNIT: line and page deltas are in 120ths of a
   * unit (a DOM line delta of 3 is 360), pixel deltas are surface pixels. Returns the POINTER bits; CONSUMED
   * only when a control moved, so the page prevents its own scroll exactly then.
   */
  wheel(x, y, dx, dy, unit, mods = 0) {
    return this.x.prism_web_wheel(Math.round(x), Math.round(y), Math.round(dx), Math.round(dy), unit, mods);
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

  /** The focused text control's caret rect in surface pixels: { x, y, w, h }; zero-sized when the focused control takes no text. */
  textAnchor() {
    const d = this.desc(this.x.prism_web_text_anchor(), 4);
    return { x: d[0], y: d[1], w: d[2], h: d[3] };
  }

  /** The focused control's whole rect in surface pixels: { x, y, w, h }. */
  focusRect() {
    const d = this.desc(this.x.prism_web_focus_rect(), 4);
    return { x: d[0], y: d[1], w: d[2], h: d[3] };
  }

  /**
   * The rect the last painted frame rewrote in the present buffer, in surface pixels: { x, y, w, h }. The
   * whole surface after a resize, a layout or overlay change; zero-sized when nothing that shows changed.
   * Everything outside it is as the frame before left it, so presenting just this rect is exact.
   */
  damage() {
    const d = this.desc(this.x.prism_web_damage(), 4);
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
 * One display frame against a 2D context: run `frame(now)` and, only when the frame painted, present the
 * damaged rect of the RGBA buffer with the dirty-rect form of `putImageData`. The canvas keeps every
 * pixel outside the rect from the frame before; a resize clears it, and the first frame after one is a
 * whole-surface damage. Returns the FRAME bits.
 */
export function pumpFrame(app, ctx, now, ImageDataCtor = globalThis.ImageData) {
  const flags = app.frame(now);
  if (flags & FRAME.PAINTED) {
    const img = app.frameImage();
    const d = app.damage();
    if (img && d.w > 0 && d.h > 0) ctx.putImageData(new ImageDataCtor(img.data, img.width, img.height), 0, 0, d.x, d.y, d.w, d.h);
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

/** A translated scalar that is text (the input element produces it), not a command key. */
export function isPrintable(scalar) {
  return scalar >= 0x20 && scalar !== 0x7f && scalar < 0xf000;
}

/**
 * Drive `app` from `canvas`. Returns { exited, stop }: `exited` resolves when the program quits or
 * `stop()` is called.
 *
 * Text: one transparent <textarea>, owned here, is placed at the focused text control's caret rect each
 * frame. While the module reports `text_focus` it holds DOM focus (the canvas holds it otherwise, so a
 * touch device raises its keyboard only for a text control). Printable keys keep their default so the
 * element produces the text; its `input` events and a finished composition's committed string go to the
 * module through `text`. Between `compositionstart` and `compositionend` nothing is forwarded, keys
 * included: the IME owns them. Command keys still go as translated keys with their default prevented.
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
    // The module first: setting canvas.width/height clears the canvas, so a refused resize must leave it be.
    if (!app.resize(w, h, Math.round(dpr * 1000))) {
      (onlog || console.warn)("warn", `prism: resize ${w}x${h} refused`);
      return;
    }
    canvas.width = w;
    canvas.height = h;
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

  // Pointer, in surface pixels. Primary pointers only (a second touch is not a second pointer here).
  const modsOf = (e) => (e.shiftKey ? MODS.SHIFT : 0) | (e.ctrlKey ? MODS.CTRL : 0) | (e.altKey ? MODS.ALT : 0) | (e.metaKey ? MODS.META : 0);
  const at = (e) => {
    const r = canvas.getBoundingClientRect();
    return [(e.clientX - r.left) * (canvas.width / (r.width || 1)), (e.clientY - r.top) * (canvas.height / (r.height || 1))];
  };
  const domButton = [POINTER_BUTTON.PRIMARY, POINTER_BUTTON.MIDDLE, POINTER_BUTTON.SECONDARY]; // by `button`
  const bitOf = [BUTTONS.PRIMARY, BUTTONS.SECONDARY, BUTTONS.MIDDLE]; // by POINTER_BUTTON
  let held = 0; // the BUTTONS mask this page has told the module is down
  let active = null; // the pointerId of the gesture in progress
  const primary = (e) => e.isPrimary !== false;
  listen(canvas, "pointermove", (e) => {
    if (!primary(e)) return;
    const [x, y] = at(e);
    const mods = modsOf(e);
    const buttons = (e.buttons ?? held) & 7;
    // A button pressed while another is held arrives as a move with a wider mask, not as a pointerdown.
    if (held) for (const b of [POINTER_BUTTON.PRIMARY, POINTER_BUTTON.SECONDARY, POINTER_BUTTON.MIDDLE]) {
      if (buttons & bitOf[b] & ~held) {
        held |= bitOf[b];
        app.pointer(POINTER_KIND.DOWN, x, y, b, held, mods);
      }
    }
    if (held) { held = buttons; if (!held) active = null; } // a mask that dropped to zero: the module owes itself the up
    app.pointer(POINTER_KIND.MOVE, x, y, POINTER_BUTTON.PRIMARY, buttons, mods);
  });
  listen(canvas, "pointerdown", (e) => {
    if (!primary(e)) return;
    const button = domButton[e.button];
    if (button === undefined) return; // back, forward, eraser: nothing to route
    e.preventDefault();
    canvas.focus();
    try { canvas.setPointerCapture(e.pointerId); } catch { /* a synthetic pointer */ }
    active = e.pointerId;
    held = ((e.buttons ?? 0) | bitOf[button]) & 7;
    app.pointer(POINTER_KIND.DOWN, ...at(e), button, held, modsOf(e));
  });
  listen(canvas, "pointerup", (e) => {
    if (!primary(e)) return;
    const button = domButton[e.button];
    if (button === undefined) return;
    held = (e.buttons ?? 0) & 7;
    if (!held) active = null; // before the release: its `lostpointercapture` is not a cancel
    app.pointer(POINTER_KIND.UP, ...at(e), button, held, modsOf(e));
    if (!held) try { canvas.releasePointerCapture(e.pointerId); } catch { /* not captured */ }
  });
  const cancel = (e) => {
    if (!primary(e) || active === null) return;
    active = null;
    held = 0;
    app.pointer(POINTER_KIND.CANCEL, 0, 0);
  };
  listen(canvas, "pointercancel", cancel);
  listen(canvas, "lostpointercapture", cancel);
  listen(canvas, "pointerleave", (e) => { if (primary(e)) app.pointer(POINTER_KIND.LEAVE, 0, 0); });
  // The wheel: non-passive, so a consumed one can keep the page from scrolling; an unconsumed one (the
  // limit, or nothing under it) is the browser's. Pixel deltas are CSS pixels: scale them to the backing.
  listen(canvas, "wheel", (e) => {
    const r = canvas.getBoundingClientRect();
    const sx = canvas.width / (r.width || 1);
    const sy = canvas.height / (r.height || 1);
    const [x, y] = at(e);
    let dx = e.deltaX, dy = e.deltaY, unit = WHEEL_UNIT.PIXEL;
    if (e.deltaMode === 1) { unit = WHEEL_UNIT.LINE; dx *= 120; dy *= 120; }
    else if (e.deltaMode === 2) { unit = WHEEL_UNIT.PAGE; dx *= 120; dy *= 120; }
    else { dx *= sx; dy *= sy; }
    if (app.wheel(x, y, dx, dy, unit, modsOf(e)) & POINTER.CONSUMED) e.preventDefault();
  }, { passive: false });

  // The text element: the platform's input surface for a focused text control (see the doc comment).
  const ta = document.createElement("textarea");
  ta.setAttribute("aria-hidden", "true");
  ta.setAttribute("autocomplete", "off");
  ta.setAttribute("autocapitalize", "off");
  ta.setAttribute("autocorrect", "off");
  ta.spellcheck = false;
  ta.rows = 1;
  Object.assign(ta.style, {
    position: "fixed", left: "0px", top: "0px", width: "1px", height: "1px", margin: "0", padding: "0",
    border: "0", outline: "none", resize: "none", overflow: "hidden", whiteSpace: "pre",
    background: "transparent", color: "transparent", caretColor: "transparent", opacity: "0.01",
    zIndex: "-1", pointerEvents: "none",
  });
  (canvas.parentNode || document.body).appendChild(ta);
  cleanups.push(() => ta.remove());
  const ours = (t) => t === canvas || t === ta;
  let textFocus = false; // the last frame's `text_focus`
  let composing = false;
  let justCommitted = null; // a composition's string, until the end of its task: Safari's trailing `input` repeats it
  let moving = false; // a focus hand-off between the canvas and the element is not the host losing the keyboard
  let placed = "";

  const place = () => {
    const a = app.textAnchor();
    const r = canvas.getBoundingClientRect();
    const sx = r.width / (canvas.width || 1);
    const sy = r.height / (canvas.height || 1);
    const css = {
      left: `${r.left + a.x * sx}px`, top: `${r.top + a.y * sy}px`,
      width: `${Math.max(1, a.w * sx)}px`, height: `${Math.max(1, a.h * sy)}px`, fontSize: `${Math.max(1, a.h * sy)}px`,
    };
    const key = JSON.stringify(css);
    if (key === placed) return;
    placed = key;
    Object.assign(ta.style, css);
  };
  const handOff = (to) => {
    moving = true;
    try { to.focus(); } finally { moving = false; }
  };
  const syncText = (flags) => {
    textFocus = !!(flags & FRAME.TEXT_FOCUS);
    if (textFocus) place();
    const active = document.activeElement;
    if (textFocus && active === canvas) handOff(ta);
    else if (!textFocus && active === ta) handOff(canvas);
  };
  const release = () => {
    const a = document.activeElement;
    if (ours(a)) a.blur();
  };

  // Keys: edges by physical `code`; the default is prevented exactly when the wasm side took or translated it.
  // With the element focused a printable press keeps its default (the element produces the text, which
  // arrives through `input`), and a press during a composition belongs to the IME.
  const onKey = (down) => (e) => {
    // A composition belongs to the IME, so its downs are skipped; its ups are still forwarded (they never
    // translate), else a key whose down was consumed before the composition would stay held.
    if (down && (e.isComposing || composing)) return;
    const ordinal = keyMap.get(e.code);
    if (ordinal === undefined) return;
    const action = !down ? KEY_ACTION.UP : e.repeat ? KEY_ACTION.REPEAT : KEY_ACTION.DOWN;
    const flags = app.key(ordinal, action, modsOf(e));
    if (flags & KEY.CONSUMED) {
      e.preventDefault();
    } else if (flags & KEY.TRANSLATED) {
      const scalar = translateKey(e);
      if (!scalar) return;
      if (e.currentTarget === ta && isPrintable(scalar)) return;
      e.preventDefault();
      if (app.translated(scalar) === TRANSLATED.UNCLAIMED) release();
    }
  };
  for (const el of [canvas, ta]) {
    listen(el, "keydown", onKey(true));
    listen(el, "keyup", onKey(false));
  }

  // Text: the element's committed input, and a finished composition's string, as scalars.
  const commit = (s) => {
    if (typeof s === "string" && s !== "") app.text(s);
  };
  listen(ta, "compositionstart", () => { composing = true; });
  listen(ta, "compositionend", (e) => {
    composing = false;
    const s = typeof e.data === "string" ? e.data : ta.value;
    ta.value = "";
    if (!s) return;
    justCommitted = s;
    setTimeout(() => { justCommitted = null; }, 0);
    commit(s);
  });
  listen(ta, "input", (e) => {
    if (composing || e.isComposing) return;
    const s = typeof e.data === "string" ? e.data : ta.value;
    ta.value = "";
    if (s === justCommitted) return;
    commit(s);
  });
  // A soft keyboard may deliver Backspace and Enter only as edits to the element, not as key events.
  listen(ta, "beforeinput", (e) => {
    if (composing || e.isComposing) return;
    const scalar = e.inputType === "deleteContentBackward" ? 0x7f : e.inputType === "insertLineBreak" ? 0x0d : 0;
    if (!scalar) return;
    e.preventDefault();
    app.translated(scalar);
  });

  // Focus: the host holds the keyboard while the canvas or the element does. Losing it, or the tab
  // hiding, releases every held key.
  const onFocus = () => { if (!moving) app.focus(true); };
  const onBlur = (e) => { if (!moving && !ours(e.relatedTarget)) app.focus(false); };
  for (const el of [canvas, ta]) {
    listen(el, "focus", onFocus);
    listen(el, "blur", onBlur);
  }
  listen(document, "visibilitychange", () => {
    if (document.hidden) app.focus(false);
    else app.focus(ours(document.activeElement));
  });
  app.focus(ours(document.activeElement));

  const loop = (now) => {
    if (!running) return;
    const flags = pumpFrame(app, ctx, now);
    syncText(flags);
    if (flags & FRAME.QUIT) finish();
    else raf = requestAnimationFrame(loop);
  };
  raf = requestAnimationFrame(loop);

  return { exited, stop: finish };
}
