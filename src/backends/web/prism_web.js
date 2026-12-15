// prism_web.js -- the page half of the prism browser host ("rendering-projections.md" "Pixel hosts" item 8).
// An ES module in two halves. The core has no DOM and runs under Node: it loads a prism_web wasm module and
// wraps its `prism_web_*` exports. The DOM layer (`mount`) drives that core from a canvas.
//
// ABI (src/backends/web.zig): scalars, plus descriptors of u32s in module memory valid until the next
// export. Every view over module memory is re-derived on use, because growing memory detaches them all.

export const ABI_VERSION = 10;

/** What the `clipboard` import answers the module. */
export const CLIPBOARD = Object.freeze({ UNSUPPORTED: 0, OK: 1, FAILED: 2 });

/** `frame` result bits. */
export const FRAME = Object.freeze({ PAINTED: 1, QUIT: 2, TEXT_FOCUS: 4, SEMANTIC: 8 });
/** `key` result bits. */
export const KEY = Object.freeze({ CONSUMED: 1, TRANSLATED: 2 });
/** `pointer` result bits. */
export const POINTER = Object.freeze({ HIT: 1, HOVER_CHANGED: 2, CONSUMED: 4, CAPTURED: 8 });
/** CANCEL is a gesture taken away (`pointercancel`, `lostpointercapture`): the module releases what is held. */
export const POINTER_KIND = Object.freeze({ MOVE: 0, DOWN: 1, UP: 2, LEAVE: 3, CANCEL: 4, CONTEXT: 5 });
/** The module's button order (the DOM's `button` is 0 left, 1 middle, 2 right). */
export const POINTER_BUTTON = Object.freeze({ PRIMARY: 0, SECONDARY: 1, MIDDLE: 2 });
/** The held-button mask bits: the DOM's `buttons` values for the three the module knows. */
export const BUTTONS = Object.freeze({ PRIMARY: 1, SECONDARY: 2, MIDDLE: 4 });
export const WHEEL_UNIT = Object.freeze({ LINE: 0, PIXEL: 1, PAGE: 2 });
export const KEY_ACTION = Object.freeze({ DOWN: 0, REPEAT: 1, UP: 2 });
export const TRANSLATED = Object.freeze({ REJECTED: 0, HANDLED: 1, UNCLAIMED: 2, DECLINED: 3 });
export const MODS = Object.freeze({ SHIFT: 1, CTRL: 2, ALT: 4, META: 8 });
/** The module's `Verb` ordinals, for `act`; `VERBS` are the bits of a mirror node's `verbs`. */
export const VERB = Object.freeze({ INVOKE: 0, TOGGLE: 1, SET_VALUE: 2, FOCUS: 3, SCROLL: 4, TEXT: 5 });
/** What `act` answers. STALE: the page re-reads the mirror and does not retry. */
export const ACT = Object.freeze({ DONE: 0, STALE: 1, UNKNOWN: 2, REFUSED: 3, OFF: 4 });
export const LOG_LEVELS = Object.freeze(["err", "warn", "info", "debug"]);

const TEXT_CAP = 4096;

/** The `clipboard` import's body, on its own so the harness can drive it. `sink` is the page's override or null. */
function writeClipboard(sink, text) {
  try {
    if (sink) return sink(text) === false ? CLIPBOARD.UNSUPPORTED : CLIPBOARD.OK;
    const api = globalThis.navigator && globalThis.navigator.clipboard;
    if (!api || typeof api.writeText !== "function") return CLIPBOARD.UNSUPPORTED;
    Promise.resolve(api.writeText(text)).catch(() => {}); // a refusal arrives after we have answered
    return CLIPBOARD.OK;
  } catch {
    return CLIPBOARD.FAILED;
  }
}

/**
 * Load a prism_web module and start it.
 * `bytes`: a BufferSource or a WebAssembly.Module.
 * `imports`: the caller's import namespaces (a WASI object, a program's own); merged with `prism_web`.
 * `start(instance)`: replaces the default start (`_initialize` if exported, else `_start`), for a WASI
 *   shim that must run the start itself.
 * `onlog(level, message)` and `onquit()`: the page's side of the log and quit imports.
 * `onclipboard(text)`: the page's side of the clipboard import (`prism.clipboard.setText`); return false for
 *   "no clipboard here", throw for "refused". Without it the import uses `navigator.clipboard.writeText`, which
 *   a browser grants only inside a user gesture, so a module calls it from a key or pointer handler; the promise's
 *   later rejection is swallowed (it cannot be reported back).
 * Rejects when the module reports an ABI version this page does not know.
 */
export async function instantiate(bytes, { imports = {}, start = null, onlog = null, onquit = null, onclipboard = null } = {}) {
  const host = { exports: null, onlog, onquit, onclipboard };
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
    clipboard(ptr, len) {
      const text = new TextDecoder().decode(new Uint8Array(host.exports.memory.buffer, ptr, len));
      return writeClipboard(host.onclipboard, text);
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

  /** One keystroke in wire form: a text scalar, or a chord from `chordWire`. Returns a TRANSLATED value. */
  translated(wire) {
    return this.x.prism_web_translated(wire);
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

  /**
   * The IME composition in progress, drawn by the focused text control at its caret and never in its text; "" clears it.
   * `cursor` is a UTF-16 offset into `str` (the caret inside the composition), or null for none. A composition longer
   * than the staging buffer is cut at a code point. Returns whether a control took it.
   */
  preedit(str, cursor = null) {
    let bytes = 0;
    let kept = "";
    let at = null; // the UTF-16 length of `kept` at the cursor
    for (const ch of str) {
      const n = this.encoder.encode(ch).length;
      if (bytes + n > TEXT_CAP) break;
      if (cursor !== null && at === null && kept.length >= cursor) at = bytes;
      kept += ch;
      bytes += n;
    }
    if (cursor !== null && at === null) at = bytes; // the cursor is at (or past) the end
    const enc = this.encoder.encode(kept);
    new Uint8Array(this.memory.buffer, this.x.prism_web_text_buf(), enc.length).set(enc);
    const c = cursor === null ? 0xFFFFFFFF : at;
    return this.x.prism_web_preedit(enc.length, c, c) !== 0;
  }

  /** Whether an internal focus move committed the composition since the last call: the page then ends the browser's. */
  takeCompositionCancel() {
    return this.x.prism_web_take_composition_cancel() !== 0;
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

  /**
   * The accessibility mirror: the decoded tree `{ generation, roots }` (see `decodeMirror`), or null when the
   * mirror is off, nothing has painted, or the stream does not decode.
   */
  mirror() {
    const d = this.desc(this.x.prism_web_mirror(), 2);
    if (d[1] === 0) return null;
    return decodeMirror(new Uint8Array(this.memory.buffer, d[0], d[1]).slice());
  }

  /**
   * An assistive technology's activation or focus move on the node `key` of the mirror read at
   * `generation`: `verb` a VERB. Returns an ACT value; the module runs the verb under the session's caps.
   */
  act(key, verb, generation) {
    return this.x.prism_web_act(key >>> 0, verb, generation >>> 0);
  }

  /** Access-key cues (the canvas underline and the mirror's `aria-keyshortcuts`) on or off; the module's default is on. */
  mnemonicCues(on) {
    this.x.prism_web_mnemonic_cues(on ? 1 : 0);
  }

  /**
   * The host's colours for the system theme (what a program with no theme of its own paints in): `{ bg, fg, accent, danger, hover,
   * border, bevelLight, bevelDark }` each 0xRRGGBB, `dark` and `highContrast` booleans (see `readSystemColors`). The surface repaints
   * on the next frame; nothing is measured again, and a program whose author set a theme does not change.
   */
  systemColors(c) {
    this.x.prism_web_system_colors(
      c.bg >>> 0, c.fg >>> 0, c.accent >>> 0, c.danger >>> 0, c.hover >>> 0, c.border >>> 0, c.bevelLight >>> 0, c.bevelDark >>> 0,
      (c.dark ? 1 : 0) | (c.highContrast ? 2 : 0),
    );
  }

  /** Switch the mirror in the module. Returns whether it is on afterwards. */
  a11y(on) {
    return this.x.prism_web_a11y(on ? 1 : 0) === 1;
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

const MIRROR_VERSION = 8;
/** A mirror record's tag byte, and the bits of a node's `state` and `flags` bytes (mirror_sink.zig `Tag`, `state_*`, `flag_*`;
 * a host test in mirror_sink.zig compares these tables with the Zig ones, as it does ROLES, KINDS and VERB). */
const MIRROR_TAG = Object.freeze({ OPEN: 1, TOMB: 2, CLOSE: 3, LAYER: 4 });
const MIRROR_STATE = Object.freeze({ FOCUSED: 1, DISABLED: 2, CHECKED: 4, SELECTED: 8, EXPANDABLE: 16, EXPANDED: 32 });
const MIRROR_FLAG = Object.freeze({ RING: 1, TEXT: 2, HORIZONTAL: 4, STOP: 8, GROUP_HOST: 16 });
const ROLES = ["group", "region", "label", "button", "field", "toggle", "list", "listitem", "menuitem"];
const KINDS = {
  1: "label", 2: "button", 3: "checkbox", 4: "edit", 5: "progress", 6: "radio", 7: "combo", 8: "slider", 9: "group",
  10: "tab", 11: "listbox", 12: "statusbar", 13: "tree", 14: "table", 15: "scrollbar", 16: "numericupdown",
  17: "textarea", 18: "context_menu", 19: "completion_list", 20: "tooltip", 21: "scrollviewer", 22: "toolbar", 23: "calendar", 24: "datepicker", 25: "timepicker", 26: "separator",
};

/**
 * Decode a mirror stream (src/semantic/mirror_sink.zig) into `{ generation, roots }`. A node is
 * `{ key, tomb, role, kind, state: { focused, disabled, checked, selected, expanded }, ring, stop, group, groupPos, groupSize, mnemonic, groupHost, text, horizontal, verbs, num,
 * rect, name, value, typed, layer, children }` (plus `min`, `max`, `step`, zero unless the node is ranged); `stop` is a ring member the ring's Tab stops on and `group` the key of the radio group or ToolBar it belongs to (0 for none; on a `groupHost` node, the key of the radio group it is the `radiogroup` of); `groupPos` / `groupSize` a radio's 1-based place in its group and the group's size (0 for a non-radio); `mnemonic` the char code of the access key that activates the node, 0 for none; `horizontal` is a scroll bar's axis (false for a vertical bar and every other node); `key` is the control's address (opaque: matched, never used as
 * anything else), `rect` is in surface pixels (zero width or height = empty), `num` is the normalized value
 * of a scroll bar or progress bar, the value in the control's own units of a slider or numeric up-down, or null, and `layer` is true on
 * the first top-level node of each floating entry. Returns null for a stream that does not decode whole.
 */
export function decodeMirror(bytes) {
  try {
    const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    if (bytes.length < 16 || dv.getUint32(0, true) !== MIRROR_VERSION) return null;
    if (16 + dv.getUint32(8, true) !== bytes.length) return null;
    const generation = dv.getUint32(4, true);
    const dec = new TextDecoder();
    let p = 16;
    const u8 = () => dv.getUint8(p++);
    const u16 = () => { const v = dv.getUint16(p, true); p += 2; return v; };
    const u32 = () => { const v = dv.getUint32(p, true); p += 4; return v; };
    const f32 = () => { const v = dv.getFloat32(p, true); p += 4; return v; };
    const str = () => { const n = u32(); const v = dec.decode(bytes.subarray(p, p + n)); p += n; return v; };
    const rect = () => ({ x: u32(), y: u32(), w: u32(), h: u32() });
    const roots = [];
    const stack = [];
    let layer = false;
    while (p < bytes.length) {
      const tag = u8();
      if (tag === MIRROR_TAG.OPEN || tag === MIRROR_TAG.TOMB) {
        const lo = u32();
        const hi = u32();
        const node = { key: hi * 4294967296 + lo, tomb: tag === MIRROR_TAG.TOMB, layer, children: [] };
        layer = false;
        if (tag === MIRROR_TAG.TOMB) {
          node.role = ROLES[u8()];
          node.rect = rect();
          Object.assign(node, { kind: null, state: { focused: false, disabled: true, checked: false, selected: false, expanded: null }, ring: false, stop: false, group: 0, groupPos: 0, groupSize: 0, mnemonic: 0, groupHost: false, text: false, horizontal: false, verbs: 0, num: null, min: 0, max: 0, step: 0, name: "", value: "", typed: null });
        } else {
          node.role = ROLES[u8()];
          const kind = u8();
          const st = u8();
          const fl = u8();
          const glo = u32();
          node.group = u32() * 4294967296 + glo;
          node.groupPos = u16();
          node.groupSize = u16();
          node.mnemonic = u8();
          node.verbs = u8();
          const numKind = u8();
          if (numKind > 2) return null;
          const typedTag = u8();
          node.rect = rect();
          const num = f32();
          node.min = f32();
          node.max = f32();
          node.step = f32();
          node.kind = kind === 255 ? null : (KINDS[kind] ?? "other");
          node.state = { focused: !!(st & MIRROR_STATE.FOCUSED), disabled: !!(st & MIRROR_STATE.DISABLED), checked: !!(st & MIRROR_STATE.CHECKED), selected: !!(st & MIRROR_STATE.SELECTED), expanded: st & MIRROR_STATE.EXPANDABLE ? !!(st & MIRROR_STATE.EXPANDED) : null };
          node.ring = !!(fl & MIRROR_FLAG.RING);
          node.stop = !!(fl & MIRROR_FLAG.STOP);
          node.groupHost = !!(fl & MIRROR_FLAG.GROUP_HOST);
          node.text = !!(fl & MIRROR_FLAG.TEXT);
          node.horizontal = !!(fl & MIRROR_FLAG.HORIZONTAL);
          node.num = numKind ? num : null;
          node.name = str();
          node.value = str();
          node.typed = null;
          if (typedTag === 1) node.typed = { type: "date", year: u16(), month: u8(), day: u8() };
          else if (typedTag === 2) node.typed = { type: "index", index: u32(), count: u32(), label: str() };
          else if (typedTag === 3) node.typed = { type: "text", text: str() };
          else if (typedTag !== 0) return null;
        }
        if (node.role === undefined) return null;
        (stack.length ? stack[stack.length - 1].children : roots).push(node);
        if (tag === MIRROR_TAG.OPEN) stack.push(node);
      } else if (tag === MIRROR_TAG.CLOSE) {
        if (!stack.pop()) return null;
      } else if (tag === MIRROR_TAG.LAYER) {
        u8();
        stack.length = 0;
        layer = true;
      } else {
        return null;
      }
    }
    return stack.length === 0 ? { generation, roots } : null;
  } catch {
    return null;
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

/** Bit 31 of a keystroke's wire form: set for a chord, clear for a text scalar. */
export const CHORD = 0x80000000;

/** A chord in wire form: `CHORD | mods << 8 | key ordinal` (`mods` a MODS mask, `ordinal` from keyMap()). */
export function chordWire(ordinal, mods = 0) {
  return (CHORD | ((mods & 0x0f) << 8) | ordinal) >>> 0;
}

// The keys the page translates to a chord, by DOM `key` name (for these also the DOM `code` keyMap() is keyed by).
const NAMED = ["Enter", "Tab", "Backspace", "Escape", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End", "Insert", "Delete", "PageUp", "PageDown", "ContextMenu"];

/** "The context menu of what has focus": the Menu key, or Shift+F10. */
export function isContextKey(ev) {
  return ev.key === "ContextMenu" || (ev.key === "F10" && !!ev.shiftKey && !ev.ctrlKey && !ev.altKey && !ev.metaKey);
}

/**
 * The keystroke wire form for a keydown-shaped `{ key, shiftKey, ctrlKey, altKey, metaKey }`, or 0 when the
 * press has none (a lone modifier, F-keys, a chord the page leaves to the browser). `keyMap` is `app.keyMap()`.
 */
export function translateKey(ev, keyMap, apple = isApplePlatform(globalThis.navigator)) {
  const key = ev.key;
  if (typeof key !== "string" || key === "") return 0;
  const mods = (ev.shiftKey ? MODS.SHIFT : 0) | (ev.ctrlKey ? MODS.CTRL : 0) | (ev.altKey ? MODS.ALT : 0) | (ev.metaKey ? MODS.META : 0);
  const chord = (code, m) => {
    const ordinal = keyMap.get(code);
    return ordinal === undefined ? 0 : chordWire(ordinal, m);
  };
  if (isContextKey(ev)) return chord("ContextMenu", 0);
  if (NAMED.includes(key)) return chord(key, mods);
  if (Array.from(key).length !== 1) return 0;
  // Alt (+Shift) with an ASCII letter or digit is the access-key chord, keyed by the character the layout produced (AZERTY's A
  // is `KeyA` whatever the physical key); macOS Option's composed character is not ASCII, so it stays text.
  // An ASCII digit is a chord only from the digit row (`Digit*`): Alt+numpad digits are Windows' Alt-codes (Alt+0233), no access key.
  if (ev.altKey && !ev.ctrlKey && !ev.metaKey && /^[0-9]$/.test(key) && !/^Digit[0-9]$/.test(ev.code || "")) return 0;
  if (ev.altKey && !ev.ctrlKey && !ev.metaKey && /^[A-Za-z0-9]$/.test(key)) return chord((/[0-9]/.test(key) ? "Digit" : "Key") + key.toUpperCase(), mods & ~MODS.META);
  // Alt with a non-ASCII character off Apple platforms is a non-Latin layout (Cyrillic, Greek): the physical letter or digit key names
  // the Latin mnemonic, as the host does. Option on Apple composes the character: text.
  if (ev.altKey && !ev.ctrlKey && !ev.metaKey && !apple && key.codePointAt(0) > 0x7f && /^(Key[A-Z]|Digit[0-9])$/.test(ev.code || "")) return chord(ev.code, mods);
  // AltGr reads as Ctrl+Alt on Windows browsers: the character is text, as on the host.
  if (ev.ctrlKey && ev.altKey && !ev.metaKey) return key.codePointAt(0);
  // Ctrl alone on a layout whose key types a non-ASCII character (a Cyrillic or Greek layout): the physical letter key, as the
  // host does, so the clipboard chords work there. A printable ASCII character that is no letter (Dvorak's `'`) names none.
  if (ev.ctrlKey && !ev.altKey && !ev.shiftKey && !ev.metaKey && key.codePointAt(0) > 0x7f && /^Key[A-Z]$/.test(ev.code || "")) {
    return chord(ev.code, MODS.CTRL);
  }
  if (ev.ctrlKey || ev.metaKey) {
    // Ctrl/Cmd + a letter is that letter with Ctrl (the clipboard chords; Cmd is the Mac modifier, the host's Meta is not that
    // and declines); any other chord is the browser's.
    const lower = key.toLowerCase();
    if (!ev.altKey && !ev.shiftKey && lower >= "a" && lower <= "z") return chord("Key" + key.toUpperCase(), MODS.CTRL);
    return 0;
  }
  return key.codePointAt(0);
}

/** Whether the platform is Apple's (macOS, iOS), where Option+letter is composed text. `nav`: a `navigator`-shaped object. */
export function isApplePlatform(nav) {
  const p = (nav && ((nav.userAgentData && nav.userAgentData.platform) || nav.platform)) || "";
  return /^(Mac|iPhone|iPad|iPod)/i.test(p);
}

/** An Alt (+Shift) chord with an ASCII letter or digit: a mnemonic, which the page leaves to the browser unless a control takes it. */
export function isAccessChord(ev, wire) {
  if (!ev.altKey || ev.ctrlKey || ev.metaKey || typeof ev.key !== "string") return false;
  // a non-Latin layout's character reaches here as the physical key's chord (`translateKey`); on Apple it is text
  if (/^[0-9]$/.test(ev.key)) return /^Digit[0-9]$/.test(ev.code || "");
  return /^[A-Za-z]$/.test(ev.key) || (Array.from(ev.key).length === 1 && ev.key.codePointAt(0) > 0x7f && !isText(wire));
}

/** A wire value that is text (the input element produces it), not a chord. */
export function isText(wire) {
  return wire !== 0 && wire < CHORD;
}

// ── the accessibility mirror's page half (accessibility-web.md) ─────────────────────────────────

const STYLE_BASE = {
  position: "absolute", margin: "0", padding: "0", border: "0", boxSizing: "border-box", overflow: "visible",
  pointerEvents: "none", whiteSpace: "pre", color: "transparent", background: "transparent", font: "1px sans-serif",
};

/** An `f32` from the stream as its shortest seven-digit decimal (an f32 carries about seven), as a number. */
const dec7 = (x) => Number(Number.isFinite(x) ? x.toPrecision(7) : 0);
const str7 = (x) => String(dec7(x));

/**
 * The range input's attributes for a slider or scroll bar node (accessibility-web.md "Slider value text"), as strings:
 * `{ min, max, step, value, text }`, or null for any other node. A slider keeps the control's own units; its `step` is
 * a display grid (a hundredth of the control's step, never finer than a hundred-thousandth of the range, a
 * thousandth of the range when the control's step is not positive), the value is the control's rounded to that grid
 * and never an end the control is not at (one grid short instead), and the text is the typed value's text else that
 * same number. A scroll bar is 0..100 step 1 with the rounded percentage under the same end rule, text "n%".
 */
export function rangeAttrs(n) {
  const num = n.num ?? 0;
  if (n.kind === "scrollbar") {
    let pct = Math.round(num * 100);
    if (pct >= 100 && num < 1) pct = 99;
    else if (pct <= 0 && num > 0) pct = 1;
    pct = Math.min(100, Math.max(0, pct));
    return { min: "0", max: "100", step: "1", value: String(pct), text: `${pct}%` };
  }
  if (n.kind !== "slider") return null;
  const min = dec7(n.min);
  const max = dec7(n.max);
  const span = max - min;
  const step = dec7(n.step);
  let grid = 1;
  if (span > 0) grid = step > 0 ? Math.max(step / 100, span / 100000) : span / 1000;
  grid = dec7(grid);
  const v = dec7(num);
  let at = grid > 0 && span > 0 ? min + Math.round((v - min) / grid) * grid : min;
  if (at >= max && v < max) at = max - grid;
  else if (at <= min && v > min) at = min + grid;
  at = Math.min(max, Math.max(min, at));
  const value = str7(at);
  return { min: str7(min), max: str7(max), step: String(grid), value, text: valueText(n.typed) ?? value };
}

/** The DOM role a node maps to, given its parent's: { tag, role, range } (accessibility-web.md "Role mapping"). */
function domSpec(n, parentRole) {
  const k = n.kind;
  const div = (role) => ({ tag: "div", role: role ?? null, range: false });
  switch (n.role) {
    case "group":
      if (n.groupHost) return div("radiogroup"); // the named container that holds one radio group (FocusRing.groupHost); it has a name by rule
      if (k === "toolbar") return div("toolbar"); // a ToolBar: one Tab stop, arrows inside (the roving tabindex is in `write`)
      return div(n.name ? "group" : null);
    case "region":
      if (k === "progress") return div("progressbar");
      if (k === "tooltip") return div("tooltip");
      if (k === "scrollviewer") return div("region"); // a focusable stop: a role and (below) a name, never a silent node
      return div(n.name ? "region" : null);
    case "label": return div(null);
    case "button": return div("button");
    case "toggle": return div(k === "radio" ? "radio" : "checkbox");
    case "field":
      if (k === "edit") return div(parentRole === "row" ? "gridcell" : "textbox"); // a cell of a grid row
      if (k === "textarea") return div("textbox");
      if (k === "slider" || k === "scrollbar") return { tag: "input", role: null, range: true };
      if (k === "numericupdown") return div("spinbutton");
      return div("group");
    case "list":
      if (k === "listbox" || k === "completion_list") return div("listbox");
      if (k === "combo") return div("combobox");
      if (k === "tree") return div("tree");
      if (k === "table") return div("grid");
      if (k === "context_menu") return div("menu");
      return div("list");
    case "listitem":
      if (parentRole === "listbox") return div("option");
      if (parentRole === "tree") return div("treeitem");
      if (parentRole === "grid") return div("row");
      return div("listitem");
    case "menuitem": return div(parentRole === "menu" ? "menuitem" : "button");
    default: return div(null);
  }
}

const SELECTABLE = new Set(["option", "treeitem", "row", "tab"]);
const pad = (v, n) => String(v).padStart(n, "0");

/** The `aria-valuetext` of a typed value: a date as ISO 8601, an index as "n of m" with its label. */
function valueText(t) {
  if (!t) return null;
  if (t.type === "date") return `${pad(t.year, 4)}-${pad(t.month, 2)}-${pad(t.day, 2)}`;
  if (t.type === "index") return `${t.index + 1} of ${t.count}${t.label ? `, ${t.label}` : ""}`;
  return t.text || null;
}

/**
 * The mirror's DOM: a positioned container beside the canvas of nested keyed elements, one per node of the
 * module's mirror stream, applied by comparison with what is there. `env`: `canvas`, `app`, `label` (the
 * container's name), `labels` (`{ scrollArea }`: the fallback name of a ScrollViewer with none of its own), `listen`, `keyMap`, `isMoving()` (the page is moving focus itself), `handOff(el)`.
 */
export function createMirror(env) {
  const { canvas, app, label, listen, keyMap, isMoving, handOff } = env;
  const scrollArea = (env.labels && env.labels.scrollArea) || "Scrollable area"; // the page's words for an unnamed ScrollViewer
  const root = document.createElement("div");
  root.setAttribute("role", "group");
  root.setAttribute("aria-label", label);
  root.setAttribute("tabindex", "0");
  Object.assign(root.style, STYLE_BASE, { position: "fixed", left: "0px", top: "0px", width: "0px", height: "0px", overflow: "hidden" });
  (canvas.parentNode || document.body).appendChild(root);

  let parked = false; // see `me.park`
  const entries = new Map(); // key -> { el, sig, node, attrs, text, css }
  const byEl = new Map();
  let model = null;
  let generation = 0;
  let focusedAt = null; // { key, generation } of the last focus act a range step made, until a frame moves the generation
  let sx = 1;
  let sy = 1;
  let placed = "";
  const within = (el, anc) => { for (let e = el; e; e = e.parentNode) if (e === anc) return true; return false; };
  let menuEn = null; // the entry of the topmost open context menu in the last stream, or null
  let focused = null; // the entry of the node the module says holds focus
  let textNode = null; // the focused node that takes text, if any
  // Whether `focused`/`textNode` came from a ring member. A ring member outranks any other focused node: a TableView's
  // cursor cell carries `focused` whether or not the table holds focus. A node off the ring holds focus only when no
  // ring member does (a menu row: with a menu open the keyboard is the overlay's and the ring's focus is not emitted).
  let focusFromRing = false;
  const me = { root, syncing: false };

  const entryOf = (el) => {
    for (let n = el; n; n = n.parentNode) {
      const en = byEl.get(n);
      if (en) return en;
      if (n === root) return null;
    }
    return null;
  };
  me.has = (el) => {
    for (let n = el; n; n = n.parentNode) if (n === root) return true;
    return false;
  };

  const css = (en, rect, origin) => {
    const empty = rect.w === 0 || rect.h === 0;
    const r2 = (v) => Math.round(v * 100) / 100;
    const s = empty
      ? { left: "0px", top: "0px", width: "1px", height: "1px" }
      : {
          left: `${r2((rect.x - origin.x) * sx)}px`, top: `${r2((rect.y - origin.y) * sy)}px`,
          width: `${r2(rect.w * sx)}px`, height: `${r2(rect.h * sy)}px`,
        };
    const key = `${s.left}|${s.top}|${s.width}|${s.height}`;
    if (en.css !== key) {
      en.css = key;
      Object.assign(en.box.style, s);
    }
    return empty ? origin : { x: rect.x, y: rect.y };
  };

  const setAttrs = (en, want) => {
    for (const k of Object.keys(want)) {
      if (en.attrs[k] !== want[k]) { en.el.setAttribute(k, want[k]); en.attrs[k] = want[k]; }
    }
    for (const k of Object.keys(en.attrs)) {
      if (!(k in want)) { en.el.removeAttribute(k); delete en.attrs[k]; }
    }
  };

  /** Write one node's attributes, text and box. Returns the origin its children are placed against. */
  const write = (en, n, spec, origin) => {
    const want = {};
    if (spec.role) want.role = spec.role;
    if (spec.role === "toolbar") want["aria-orientation"] = "horizontal";
    if (spec.range) {
      const ra = rangeAttrs(n);
      want.type = "range"; want.min = ra.min; want.max = ra.max; want.step = ra.step;
      if (n.kind === "scrollbar") want["aria-orientation"] = n.horizontal ? "horizontal" : "vertical";
    }
    const leaf = n.children.length === 0;
    const standing = n.state.focused && n.text; // the page's input element stands for it
    let text = "";
    if (n.tomb) {
      want["aria-disabled"] = "true";
    } else {
      if (n.name && !(n.role === "label" && leaf)) want["aria-label"] = n.name;
      else if (n.kind === "scrollviewer") want["aria-label"] = scrollArea;
      if (n.state.disabled) want["aria-disabled"] = "true";
      if (spec.role === "checkbox" || spec.role === "radio") want["aria-checked"] = String(n.state.checked);
      if (spec.role === "radio" && n.groupSize) { want["aria-posinset"] = String(n.groupPos); want["aria-setsize"] = String(n.groupSize); }
      if (n.mnemonic) want["aria-keyshortcuts"] = "Alt+" + String.fromCharCode(n.mnemonic).toUpperCase(); // not `accesskey`: the browser would bind its own modifier and click the element
      if (SELECTABLE.has(spec.role)) want["aria-selected"] = String(n.state.selected);
      if (n.state.expanded != null) want["aria-expanded"] = String(n.state.expanded);
      if (n.kind === "textarea") want["aria-multiline"] = "true";
      if (spec.role === "progressbar") {
        want["aria-valuemin"] = "0"; want["aria-valuemax"] = "100"; want["aria-valuenow"] = String(Math.round((n.num ?? 0) * 100));
      } else if (spec.role === "spinbutton" && n.num !== null) {
        want["aria-valuenow"] = str7(n.num);
        want["aria-valuemin"] = str7(n.min); want["aria-valuemax"] = str7(n.max);
      }
      const vt = spec.range ? rangeAttrs(n).text : valueText(n.typed);
      if (vt) want["aria-valuetext"] = vt;
      if (n.role === "label" && leaf) text = n.name;
      else if (leaf && (spec.role === "textbox" || spec.role === "gridcell" || (n.role === "field" && spec.role === "group"))) text = n.value;
    }
    // a ring member, or the node the projection says holds focus (a menu row: the menu owns the keys, not the ring)
    // Roving tabindex: 0 only on the member the ring's Tab stops on (the group's one stop for a radio or a toolbar button), -1 on the rest.
    if ((n.ring || n.state.focused || spec.role === "menu") && !n.tomb) { if (!standing) want.tabindex = n.ring && n.stop && !parked ? "0" : "-1"; } // a menu: it takes DOM focus while none of its rows is highlighted
    if (standing) want["aria-hidden"] = "true";
    setAttrs(en, want);
    if (en.text !== text) { en.el.textContent = text; en.text = text; }
    if (spec.range) {
      const v = rangeAttrs(n).value;
      if (en.el.value !== v) en.el.value = v;
      en.rangeValue = Number(v);
    }
    return css(en, n.rect, origin);
  };

  const seen = new Set();
  // The indices of a longest increasing run among the non-negative entries of `a`: the children that stay put.
  const stable = (a) => {
    const tails = [];
    const prev = new Array(a.length).fill(-1);
    for (let i = 0; i < a.length; i += 1) {
      if (a[i] < 0) continue;
      let lo = 0;
      let hi = tails.length;
      while (lo < hi) {
        const mid = (lo + hi) >> 1;
        if (a[tails[mid]] < a[i]) lo = mid + 1;
        else hi = mid;
      }
      prev[i] = lo > 0 ? tails[lo - 1] : -1;
      tails[lo] = i;
    }
    const keep = new Set();
    for (let k = tails.length ? tails[tails.length - 1] : -1; k >= 0; k = prev[k]) keep.add(k);
    return keep;
  };
  const place = (parentEl, nodes, parentRole, origin) => {
    const slots = []; // what the parent holds
    for (const n of nodes) {
      const spec = domSpec(n, parentRole);
      // A row owns cells only (ARIA): any other child of a row (a control column's button) sits in a gridcell
      // wrapper that carries the box, so the element keeps its own role, name and focus.
      const cell = parentRole === "row" && spec.role !== "gridcell";
      const sig = `${cell ? "cell|" : ""}${spec.tag}|${spec.role}|${spec.range}`; // ends in the range flag (the input and click listeners read it)
      let en = entries.get(n.key);
      let old = null;
      if (en && en.sig !== sig) { old = en; en = null; } // a role change is the one case that replaces an element
      if (!en) {
        const el = document.createElement(spec.tag);
        Object.assign(el.style, STYLE_BASE);
        if (spec.range) el.style.opacity = "0.01";
        let box = el; // what the parent holds and the rect is written to
        if (cell) {
          box = document.createElement("div");
          Object.assign(box.style, STYLE_BASE);
          box.setAttribute("role", "gridcell");
          Object.assign(el.style, { left: "0px", top: "0px", width: "100%", height: "100%" });
          box.appendChild(el);
        }
        en = { el, box, sig, node: n, attrs: {}, text: "", css: "", rangeValue: 0 };
        entries.set(n.key, en);
        byEl.set(el, en);
        if (cell) byEl.set(box, en);
      }
      seen.add(n.key);
      slots.push({ en, n, spec, old });
    }
    // What is no longer a child goes; what stays out of order moves; the longest run already in order stays.
    const want = new Set(slots.map((it) => it.en.box));
    for (const c of [...parentEl.children]) if (!want.has(c)) c.remove();
    const at = new Map([...parentEl.children].map((c, i) => [c, i]));
    const keep = stable(slots.map((it) => (at.has(it.en.box) ? at.get(it.en.box) : -1)));
    let ref = null;
    for (let i = slots.length - 1; i >= 0; i -= 1) {
      const el = slots[i].en.box;
      if (!keep.has(i)) parentEl.insertBefore(el, ref);
      ref = el;
    }
    for (const { en, n, spec, old } of slots) {
      if (old) { old.box.remove(); byEl.delete(old.el); byEl.delete(old.box); }
      en.node = n;
      const org = write(en, n, spec, origin);
      if (spec.role === "menu" && !n.tomb) menuEn = en;
      if (n.state.focused && !n.tomb && (n.ring || !focusFromRing)) {
        if (n.ring && !focusFromRing) {
          focusFromRing = true;
          focused = null;
          textNode = null;
        }
        if (n.text) textNode = n;
        else focused = en;
      }
      place(en.el, n.children, spec.role, org);
    }
  };

  /** Apply a decoded stream: reuse elements by key and role, write what differs, move only what is out of place. */
  me.apply = (m) => {
    model = m;
    generation = m.generation;
    const active = document.activeElement;
    const activeEn = active && active !== root && me.has(active) ? entryOf(active) : null;
    const activeKey = activeEn ? activeEn.node.key : null;
    me.syncing = true;
    try {
      seen.clear();
      focused = null;
      textNode = null;
      focusFromRing = false;
      menuEn = null;
      place(root, m.roots, null, { x: 0, y: 0 });
      // A menu open with none of its rows highlighted (one the pointer opened) holds the keyboard on its container, as one
      // with a highlighted row holds it on that row: the menu owns the keys either way, and Enter on it closes it unfired.
      if (menuEn && !within(focused && focused.el, menuEn.el)) { focused = menuEn; textNode = null; }
      for (const [k, en] of entries) {
        if (seen.has(k)) continue;
        entries.delete(k);
        byEl.delete(en.el);
        byEl.delete(en.box);
        if (en.box.parentNode) en.box.remove();
      }
      // A moved or replaced element loses focus in a browser: put it back where it was.
      const now = activeKey !== null ? entries.get(activeKey) : null;
      if (now && document.activeElement !== now.el && now.attrs.tabindex !== undefined) handOff(now.el);
      // The focused element was dropped (a closed menu's item): the browser parks focus on <body>, where no prism
      // listener hears keys and the browser's own context menu wins. Hand it to the module's focused member.
      else if (activeEn && !now && !active.isConnected) handOff(me.focusTarget());
    } finally {
      me.syncing = false;
    }
  };

  me.generation = () => generation;
  /** Escape left the mirror (focus is out, Tab is the page's again): no member stays in the page's Tab sequence, else the next
   * Tab would land on the first stop after the blurred element and the demo could never be left. The next focus inside re-arms them. */
  me.park = () => { if (!parked) { parked = true; if (model) me.apply(model); } };
  me.unpark = () => { if (parked) { parked = false; if (model) me.apply(model); } };
  /** The element DOM focus belongs on: the module's focused ring member, else the container. */
  me.focusTarget = () => (focused ? focused.el : root);
  /** The focused node that takes text (the page's input element stands for it), or null. */
  me.focusedText = () => textNode;
  me.entryOf = entryOf;

  /** Re-read the stream now (after a refused or stale act). */
  me.resync = () => {
    const m = app.mirror();
    if (m) me.apply(m);
  };

  /** Place the container over the canvas's box; true when the backing scale moved (the boxes are rewritten). */
  me.place = () => {
    const r = canvas.getBoundingClientRect();
    const key = `${r.left}|${r.top}|${r.width}|${r.height}|${canvas.width}|${canvas.height}`;
    if (key === placed) return;
    placed = key;
    Object.assign(root.style, { left: `${r.left}px`, top: `${r.top}px`, width: `${r.width}px`, height: `${r.height}px` });
    const nx = r.width / (canvas.width || 1);
    const ny = r.height / (canvas.height || 1);
    if (nx !== sx || ny !== sy) {
      sx = nx;
      sy = ny;
      for (const en of entries.values()) en.css = ""; // every box is rewritten at the new scale
      if (model) me.apply(model);
    }
  };

  /** Per display frame: read the stream when the module says it changed, and keep the container over the canvas. */
  me.frame = (flags) => {
    me.place();
    if (flags & FRAME.SEMANTIC) me.resync();
  };

  /** A focus event the page did not cause (an assistive technology moved it): the ring is the authority. */
  me.foreign = (target) => {
    const en = entryOf(target);
    if (!en || !en.node.ring || en.node.tomb || en.node.state.focused) return;
    if (app.act(en.node.key, VERB.FOCUS, generation) === ACT.STALE) me.resync();
  };

  // A screen reader's activate is a `click` on the element. The verb is toggle when the node offers it, else invoke.
  listen(root, "click", (e) => {
    const en = entryOf(e.target);
    if (!en || en.node.tomb || en.sig.endsWith("|true")) return;
    const n = en.node;
    const verb = n.verbs & (1 << VERB.TOGGLE) ? VERB.TOGGLE : n.verbs & (1 << VERB.INVOKE) ? VERB.INVOKE : -1;
    if (verb < 0) return;
    if (app.act(n.key, verb, generation) !== ACT.DONE) me.resync();
  });

  // A range input's change becomes focus on its node and one translated arrow key (Home or End at an end; Up or
  // Down for a vertical scroll bar), so the control's own key path moves the value; the element then shows what the module says.
  const press = (code) => {
    const ordinal = keyMap.get(code);
    if (ordinal === undefined) return;
    if (app.key(ordinal, KEY_ACTION.DOWN, 0) & KEY.TRANSLATED) {
      const wire = translateKey({ key: code }, keyMap);
      if (wire) app.translated(wire);
    }
    app.key(ordinal, KEY_ACTION.UP, 0);
  };
  listen(root, "input", (e) => {
    const en = entryOf(e.target);
    if (!en || !en.sig.endsWith("|true") || en.node.tomb) return;
    const v = Number(en.el.value);
    const old = en.rangeValue;
    en.el.value = String(old); // until the module speaks
    if (!(v !== old)) return;
    // Already the focused control, or focused by the previous step of this same generation (no frame has shown it
    // yet): no act, so a second step before the next frame is not refused as stale.
    if (!en.node.state.focused && !(focusedAt && focusedAt.key === en.node.key && focusedAt.generation === generation)) {
      const r = app.act(en.node.key, VERB.FOCUS, generation);
      if (r !== ACT.DONE) { me.resync(); return; }
      focusedAt = { key: en.node.key, generation };
    }
    // The key that raises the value is the one the control's own axis takes: a vertical scroll bar's
    // value grows downward, and it declines Left and Right (which would move focus instead).
    const vertical = en.node.kind === "scrollbar" && !en.node.horizontal;
    const hi = Number(en.el.getAttribute("max")); // the element's own ends: a slider's units, a scroll bar's 0..100
    const lo = Number(en.el.getAttribute("min"));
    press(v >= hi ? "End" : v <= lo ? "Home" : v > old ? (vertical ? "ArrowDown" : "ArrowRight") : vertical ? "ArrowUp" : "ArrowLeft");
  });

  me.destroy = () => {
    root.remove();
    entries.clear();
    byEl.clear();
  };
  return me;
}

// The CSS system colour each role is read from. The probe element declares `color-scheme: light dark`, so the keywords follow the
// user's `prefers-color-scheme`, and under forced colours they are the user's palette. Roles with no system colour (`danger`) and the
// bevel pair are derived in `readSystemColors`.
const SYSTEM_COLOR_KEYWORDS = { bg: "Canvas", fg: "CanvasText", accent: "Highlight", hover: "LinkText", border: "ButtonBorder", face: "ButtonFace", gray: "GrayText", text: "ButtonText" };

/** `rgb(r, g, b)`, `rgba(...)` or `color(srgb r g b)` as 0xRRGGBB; null for anything else (a keyword the browser does not know computes to nothing). */
export function parseCssColor(s) {
  if (typeof s !== "string") return null;
  let m = /^rgba?\(\s*(\d+(?:\.\d+)?)[\s,]+(\d+(?:\.\d+)?)[\s,]+(\d+(?:\.\d+)?)/.exec(s);
  if (m) return ((Math.round(+m[1]) & 255) << 16) | ((Math.round(+m[2]) & 255) << 8) | (Math.round(+m[3]) & 255);
  m = /^color\(srgb\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)/.exec(s);
  if (m) return ((Math.round(+m[1] * 255) & 255) << 16) | ((Math.round(+m[2] * 255) & 255) << 8) | (Math.round(+m[3] * 255) & 255);
  return null;
}

const luma = (c) => 0.2126 * ((c >> 16) & 255) + 0.7152 * ((c >> 8) & 255) + 0.0722 * (c & 255);

/**
 * Read the host's colours off the page: the CSS system colours of a probe element (`Canvas` for the surface, `CanvasText`, `Highlight`
 * for the accent, `LinkText` for hover, `ButtonBorder`; the bevel pair is the lighter and the darker of `Canvas` and `ButtonFace`, or
 * `ButtonText` flat under forced colours), `danger` a fixed red (`ButtonText` under forced colours), and the scheme: `prefers-color-scheme`,
 * or the surface's luminance under forced colours. Returns the object `PrismApp.systemColors` takes. `win` and `doc` default to the page's.
 */
export function readSystemColors(win = globalThis.window, doc = globalThis.document) {
  const probe = doc.createElement("div");
  probe.style.cssText = "position:absolute;visibility:hidden;pointer-events:none;width:0;height:0;color-scheme:light dark";
  doc.body.appendChild(probe);
  const read = (kw) => {
    probe.style.color = kw;
    return parseCssColor(win.getComputedStyle(probe).color);
  };
  const v = {};
  try {
    for (const [k, kw] of Object.entries(SYSTEM_COLOR_KEYWORDS)) v[k] = read(kw);
  } finally {
    probe.remove();
  }
  const media = (q) => !!(win.matchMedia && win.matchMedia(q).matches);
  const forced = media("(forced-colors: active)");
  // A keyword the browser lacks leaves the classic light value of that role.
  const bg = v.bg ?? 0xF0F0F0, fg = v.fg ?? 0x000000, face = v.face ?? bg;
  const dark = forced ? luma(bg) < luma(fg) : media("(prefers-color-scheme: dark)");
  const lighter = luma(bg) >= luma(face) ? bg : face;
  const darker = lighter === bg ? face : bg;
  const text = v.text ?? fg;
  return {
    bg, fg,
    accent: v.accent ?? 0x0078D7,
    danger: forced ? text : dark ? 0xFF6B6B : 0xC00000,
    hover: v.hover ?? 0x0066CC,
    border: v.border ?? 0x646464,
    bevelLight: forced ? text : lighter,
    bevelDark: forced ? text : (v.gray ?? darker),
    dark, highContrast: forced,
  };
}

/**
 * Push the page's system colours to `app` now and again whenever `prefers-color-scheme` or `forced-colors` changes. Returns a function
 * that stops listening.
 */
export function watchSystemColors(app, win = globalThis.window, doc = globalThis.document) {
  const push = () => app.systemColors(readSystemColors(win, doc));
  push();
  const stops = [];
  for (const q of ["(prefers-color-scheme: dark)", "(forced-colors: active)"]) {
    const mql = win.matchMedia && win.matchMedia(q);
    if (!mql) continue;
    if (mql.addEventListener) {
      mql.addEventListener("change", push);
      stops.push(() => mql.removeEventListener("change", push));
    } else if (mql.addListener) {
      mql.addListener(push);
      stops.push(() => mql.removeListener(push));
    }
  }
  return () => { for (const f of stops) f(); };
}

/**
 * Drive `app` from `canvas`. Returns { exited, stop }: `exited` resolves when the program quits or
 * `stop()` is called.
 *
 * Text: one transparent <textarea>, owned here, is placed at the focused text control's caret rect each
 * frame. While the module reports `text_focus` it holds DOM focus (the canvas holds it otherwise, so a
 * touch device raises its keyboard only for a text control). Printable keys keep their default so the
 * element produces the text; its `input` events and a finished composition's committed string go to the
 * module through `text`. Between `compositionstart` and `compositionend` the composition is forwarded as
 * preedit and drawn by the module; keys are not forwarded: the IME owns them. Command keys still go as translated keys with their default prevented.
 *
 * System colours (`systemColors`, on): `watchSystemColors` pushes the page's CSS system colours and keeps them current (a program with no
 * theme paints in them; a program whose author set a theme does not change). Pass `false` to leave the module's built-in set.
 *
 * Access-key cues (`mnemonicCues`, on unless the platform is Apple's: Option+letter composes text there): the underline and the mirror's `aria-keyshortcuts`.
 *
 * The accessibility mirror (`a11y`, on unless `"off"`; `{ label }` names its container, `{ labels: { scrollArea } }` the fallback name of an unnamed ScrollViewer (English default)): a positioned
 * container beside the canvas of keyed elements that mirror the semantic tree (accessibility-web.md).
 * The canvas is then `aria-hidden` and the mirror's ring members take DOM focus in its place; the key
 * listeners sit on the container, a `click` on an element is `act`, and the element for the focused text
 * control is this textarea.
 */
export function mount(canvas, app, { onlog = null, a11y = {}, mnemonicCues = !isApplePlatform(globalThis.navigator), systemColors = true } = {}) {
  const ctx = canvas.getContext("2d");
  const wantMirror = !(a11y === "off" || a11y === false);
  const mirrorLabel = (a11y && typeof a11y === "object" && a11y.label) || (canvas.getAttribute && canvas.getAttribute("aria-label")) || "Application";
  let mirror = null;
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
  const canvasTab = canvas.tabIndex;
  if (canvas.tabIndex < 0) canvas.tabIndex = 0;

  const finish = () => {
    if (!running) return;
    running = false;
    cancelAnimationFrame(raf);
    for (const c of cleanups) c();
    if (mirror) {
      mirror.destroy();
      canvas.removeAttribute("aria-hidden");
      canvas.tabIndex = canvasTab < 0 ? 0 : canvasTab;
    }
    resolveExited();
  };
  app.host.onquit = finish;
  if (systemColors) cleanups.push(watchSystemColors(app));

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
  // The press of a context key (the Menu key, Shift+F10) whose `contextmenu` the page is still to see: that event
  // is the same request, so it asks for nothing (a platform fires it on keydown or on keyup, after the handler).
  let keyContext = null; // performance.now() of the last such keydown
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
    keyContext = null; // a pointer press is not the key's
    e.preventDefault();
    focusHost();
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
  // The browser's own request for a context menu: after a secondary press or release, a touch long-press, or a
  // context key. A pointer one is a `context` input at its point and its default is prevented only when a
  // control took it, so the browser's menu stays wherever no control wants one; one that follows a context key
  // is that key's request (see `keyContext`) and is only kept from opening the browser's menu.
  const onContextMenu = (e) => {
    if (keyContext !== null && performance.now() - keyContext < 1000) {
      e.preventDefault();
      return;
    }
    if (e.target !== canvas) return;
    if (app.pointer(POINTER_KIND.CONTEXT, ...at(e), POINTER_BUTTON.SECONDARY, held, modsOf(e)) & POINTER.CONSUMED) e.preventDefault();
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
  const ours = (t) => t === canvas || t === ta || (mirror !== null && !!t && mirror.has(t));
  let textFocus = false; // the last frame's `text_focus`
  let composing = false;
  let swallowCompositionEnd = false; // an internal focus move ended the browser's composition: its `compositionend` text is already in
  let justCommitted = null; // a composition's string, until the end of its task: Safari's trailing `input` repeats it
  let moving = false; // a focus hand-off between the canvas and the element is not the host losing the keyboard
  let placed = "";
  let taBase = ""; // what the element holds for the focused text control: the content its input is added to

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
    try { to.focus({ preventScroll: true }); } finally { moving = false; }
  };
  // The page holds focus: on the canvas, or with the mirror on, on the element of the focused control.
  const focusHost = () => {
    if (!mirror) { canvas.focus(); return; }
    handOff(textFocus ? ta : mirror.focusTarget());
    app.focus(true);
  };
  // The input element stands for the focused text control: it is named by the node and holds its value.
  const standIn = () => {
    const tn = textFocus ? mirror.focusedText() : null;
    if (!tn) {
      ta.setAttribute("aria-hidden", "true");
      ta.removeAttribute("aria-label");
      return;
    }
    ta.removeAttribute("aria-hidden");
    if (tn.name) ta.setAttribute("aria-label", tn.name);
    else ta.removeAttribute("aria-label");
    if (!composing && ta.value !== tn.value) {
      ta.value = tn.value;
      if (ta.setSelectionRange) ta.setSelectionRange(tn.value.length, tn.value.length);
    }
    taBase = tn.value;
  };
  const syncText = (flags) => {
    textFocus = !!(flags & FRAME.TEXT_FOCUS);
    if (textFocus) place();
    const active = document.activeElement;
    if (mirror) {
      standIn();
      const want = textFocus ? ta : mirror.focusTarget();
      if (ours(active) && active !== want) handOff(want);
      return;
    }
    if (textFocus && active === canvas) handOff(ta);
    else if (!textFocus && active === ta) handOff(canvas);
  };
  const release = () => {
    const a = document.activeElement;
    if (ours(a)) a.blur();
    if (mirror) mirror.park();
  };

  // Option+letter composes text on macOS and no Alt chord arrives, so no access key is advertised there.
  if (!mnemonicCues) app.mnemonicCues(false);

  if (wantMirror) {
    mirror = createMirror({ canvas, app, label: mirrorLabel, labels: a11y && a11y.labels, listen, keyMap, isMoving: () => moving, handOff });
    canvas.setAttribute("aria-hidden", "true"); // the mirror speaks for it; `aria-hidden` may not sit on a focusable element
    canvas.tabIndex = -1;
    app.a11y(true);
    mirror.place();
    const first = app.mirror();
    if (first) mirror.apply(first);
  } else {
    app.a11y(false); // no projection walk runs
  }

  // Keys: edges by physical `code`; the default is prevented exactly when the wasm side took or translated it.
  // With the element focused a printable press keeps its default (the element produces the text, which
  // arrives through `input`), and a press during a composition belongs to the IME.
  const onKey = (down) => (e) => {
    if (down) swallowCompositionEnd = false; // a key press after the hand-off: the browser's old composition is over
    if (!down && keyContext !== null && (e.code === "ContextMenu" || e.code === "F10")) setTimeout(() => { keyContext = null; }, 0);
    if (down && isContextKey(e)) keyContext = performance.now();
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
      const wire = translateKey(e, keyMap);
      if (!wire) return;
      if (e.currentTarget === ta && isText(wire)) return;
      // Shift+Insert on the element is the browser's paste (Ctrl+V is prevented, so this is the one native path from the
      // system clipboard into a web text field): it arrives through `input`, so it is neither translated nor prevented.
      if (e.currentTarget === ta && e.key === "Insert" && e.shiftKey && !e.ctrlKey && !e.altKey && !e.metaKey) return;
      if (isContextKey(e)) {
        e.preventDefault();
        if (!e.repeat) app.translated(wire); // a held key's repeats ask for nothing
        return;
      }
      const verdict = app.translated(wire);
      if (isAccessChord(e, wire)) { // an Alt chord is the browser's (its menus, Firefox's menu bar) unless a visible control took it
        if (verdict === TRANSLATED.HANDLED) e.preventDefault();
        else if (verdict === TRANSLATED.UNCLAIMED) release();
        return;
      }
      // A declined arrow keeps its default (the page scrolls) only on the canvas or the mirror container; on a mirror
      // form element it is still prevented, else the browser steps a range and its `input` presses an arrow.
      if (verdict !== TRANSLATED.DECLINED || (e.target !== canvas && e.target !== mirror?.root)) e.preventDefault();
      if (verdict === TRANSLATED.UNCLAIMED) release();
    }
  };
  for (const el of [canvas, ta, ...(mirror ? [mirror.root] : [])]) {
    listen(el, "keydown", onKey(true));
    listen(el, "keyup", onKey(false));
    listen(el, "contextmenu", onContextMenu);
  }

  // Text: the element's committed input, and a finished composition's string, as scalars.
  const commit = (s) => {
    if (typeof s === "string" && s !== "") app.text(s);
  };
  listen(ta, "compositionstart", () => { composing = true; swallowCompositionEnd = false; app.preedit("", null); });
  listen(ta, "compositionupdate", (e) => {
    const s = typeof e.data === "string" ? e.data : "";
    const sel = ta.selectionStart - taBase.length;
    app.preedit(s, sel >= 0 && sel <= s.length ? sel : null);
  });
  listen(ta, "compositionend", (e) => {
    composing = false;
    if (swallowCompositionEnd) { // prism already inserted the text when focus moved inside it
      swallowCompositionEnd = false;
      const text = typeof e.data === "string" ? e.data : "";
      ta.value = taBase;
      if (text) { // Safari follows compositionend with an `input` repeating the string: not into the new field either
        justCommitted = text;
        setTimeout(() => { justCommitted = null; }, 0);
      }
      return;
    }
    app.preedit("", null);
    const s = typeof e.data === "string" ? e.data : ta.value.startsWith(taBase) ? ta.value.slice(taBase.length) : ta.value;
    ta.value = taBase;
    if (!s) return;
    justCommitted = s;
    setTimeout(() => { justCommitted = null; }, 0);
    commit(s);
  });
  listen(ta, "input", (e) => {
    if (composing || e.isComposing) return;
    const s = typeof e.data === "string" ? e.data : ta.value.startsWith(taBase) ? ta.value.slice(taBase.length) : ta.value;
    ta.value = taBase;
    if (s === justCommitted) return;
    commit(s);
  });
  // A soft keyboard may deliver Backspace and Enter only as edits to the element, not as key events.
  listen(ta, "beforeinput", (e) => {
    if (composing || e.isComposing) return;
    const code = e.inputType === "deleteContentBackward" ? "Backspace" : e.inputType === "insertLineBreak" ? "Enter" : "";
    if (!code) return;
    e.preventDefault();
    app.translated(chordWire(keyMap.get(code)));
  });

  // Focus: the host holds the keyboard while the canvas or the element does. Losing it, or the tab
  // hiding, releases every held key.
  const onFocus = () => { if (!moving) app.focus(true); };
  const onBlur = (e) => { if (!moving && !ours(e.relatedTarget)) app.focus(false); };
  for (const el of [canvas, ta]) {
    listen(el, "focus", onFocus);
    listen(el, "blur", onBlur);
  }
  listen(ta, "blur", () => { if (composing) app.preedit("", null); });
  // The module committed the composition into its old owner (an internal focus move): end the browser's.
  const cancelComposition = () => {
    if (!app.takeCompositionCancel() || !composing) return;
    composing = false;
    swallowCompositionEnd = true;
    // Cleared by the next compositionstart or key press; this bounds it for a browser that sends no compositionend (a
    // compositionend dispatched asynchronously still arrives inside it).
    setTimeout(() => { swallowCompositionEnd = false; }, 500);
    moving = true; // the element leaving and regaining focus is not the host losing the keyboard
    try { ta.blur(); ta.focus({ preventScroll: true }); } finally { moving = false; }
    ta.value = taBase;
  };
  if (mirror) {
    // DOM focus on any mirror element is the host holding the keyboard; one the page did not move there is
    // an assistive technology's, and the ring follows it. Focus moved by a sync or a hand-off is neither.
    listen(mirror.root, "focusin", (e) => {
      mirror.unpark();
      if (moving || mirror.syncing) return;
      app.focus(true);
      mirror.foreign(e.target);
    });
    listen(mirror.root, "focusout", (e) => { if (!moving && !mirror.syncing && !ours(e.relatedTarget)) app.focus(false); });
  }
  listen(document, "visibilitychange", () => {
    if (document.hidden) app.focus(false);
    else app.focus(ours(document.activeElement));
  });
  app.focus(ours(document.activeElement));

  const loop = (now) => {
    if (!running) return;
    const flags = pumpFrame(app, ctx, now);
    if (mirror) mirror.frame(flags);
    syncText(flags);
    cancelComposition();
    if (flags & FRAME.QUIT) finish();
    else raf = requestAnimationFrame(loop);
  };
  raf = requestAnimationFrame(loop);

  return { exited, stop: finish, a11y: mirror };
}
