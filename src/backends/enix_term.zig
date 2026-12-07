//! Enix terminal backend — an in-place diff-present TUI driver for the Enix kernel console, now that
//! the console parses the ANSI cursor-addressing subset prism emits (`render/compositor.zig`
//! `diffToAnsi`: ESC[r;cH cursor, ESC[3<n>m / ESC[4<n>m SGR fg / bg (39 / 49 = default; every chunk ends ESC[39;49m), ESC[2J clear). It replaces prismtui's
//! stop-gap of scrolling a whole frame per key: each frame renders into a `back` surface, diffs it
//! against the presented `front`, and writes ONLY the changed-cell escapes — minimal blit.
//!
//! PLATFORM-FREE BY INJECTION. This file imports only prism's INTERNAL barrels (core/render) — no
//! `ulib`, no `std.posix`, and NOT `@import("prism")` (so it can be re-exported THROUGH the prism
//! barrel without a self-import cycle, and is host-tested by the barrel's own test root). All I/O is
//! supplied by the consumer through an `Io` vtable (write bytes / read one byte). On Enix prismtui wires
//! `Io.write`→`u.write(1,…)` and `Io.readByte`→a 1-byte `u.read(0,…)`; a host test wires them to
//! in-memory buffers. The diff loop and the arrow-key escape decoder — the whole reusable core — live
//! here; only the two function pointers cross the platform boundary, exactly the seam `enix.zig` left a
//! marker for. (tracker 01KVKHSVP)

const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pointer = @import("../input/pointer.zig");
const key_mod = @import("../input/key.zig");

const Control = core.Control;
const Surface = core.Surface;
const layout = core.layout;

// LEGACY (deleted by keystrokes 11/11): the decoder yields `key_mod.Keystroke` now; nothing here uses this.
/// Neutral key codes the decoder yielded. Printable bytes pass through as their ASCII value (< 0x100);
/// the arrow keys map to the private-use codes prism's controls already understand (see
/// `backends/terminal.zig`'s message-box decode), so a consumer routes them the same way.
pub const Key = struct {
    pub const up: u21 = 0xF002;
    pub const down: u21 = 0xF003;
    pub const left: u21 = 0xF004;
    pub const right: u21 = 0xF005;
    // 0xF006..0xF00B are TextInput's Home/End/Shift-nav block (text_input.zig header) — the next
    // free sentinels in prism's 0xF000..0xF00F block are 0xF00C/0xF00D, the same codes the
    // wire (wire/display.zig WIN_SEM lockstep mapping) uses for PgUp/PgDn; 0xF00E is `context`.
    pub const pgup: u21 = 0xF00C;
    pub const pgdn: u21 = 0xF00D;
    /// The Menu key (`CSI 29 ~`) and Shift+F10 (`CSI 21 ; 2 ~`): `core.KeySentinel.context`.
    pub const context: u21 = 0xF00E;
    pub const esc: u21 = 0x1B;
    /// Shift-Tab (`ESC [ Z`): the back-tab code `FocusRing.handleKey` reverses focus on (the same 0x19 the message box decodes).
    pub const back_tab: u21 = 0x19;
};

/// The Windows console's context-request keys as the VT sequences the `Decoder` reads: `VK_APPS` (the Menu
/// key) is `ESC [ 29 ~`; Shift+`VK_F10` (`dwControlKeyState` bit `SHIFT_PRESSED`) is `ESC [ 21 ; 2 ~`. Null for
/// any other key, plain F10 included. Pure, so the mapping is host-tested; `term_windows.zig` queues the bytes.
pub fn winContextKeySeq(vk: u16, ctrl_state: u32) ?[]const u8 {
    const vk_apps: u16 = 0x5D;
    const vk_f10: u16 = 0x79;
    const shift_pressed: u32 = 0x10;
    if (vk == vk_apps) return "\x1b[29~";
    if (vk == vk_f10 and ctrl_state & shift_pressed != 0) return "\x1b[21;2~";
    return null;
}

/// The most bytes `winKeySeq` writes: `ESC [ 2 4 ; 1 6 ~` is 8; an Alt chord is 2.
pub const win_key_seq_max = 12;

/// One console `KEY_EVENT_RECORD` key-down as the bytes a POSIX terminal sends for the same chord, so the
/// Windows console feeds the same `Decoder` and an app sees the same `Keystroke` on both: arrows, Home/End,
/// Insert/Delete, PgUp/PgDn and F1..F12 with any of Shift/Alt/Ctrl as the xterm `ESC [ 1 ; m X` /
/// `ESC [ n ; m ~` forms; unmodified, `ESC [ <final>` for an arrow, Home, End and F1..F4 and `ESC [ n ~`
/// for Insert, Delete, PgUp, PgDn and F5..F12; `ESC` + the character for a key typed with Alt held (`uchar` is the record's `uChar`, ASCII
/// only). Empty for a key with no translation (the caller then reads `uChar` as before). AltGr (reported
/// as Right-Alt + Left-Ctrl, or Left-Ctrl + Left-Alt) is neither Alt nor Ctrl: it types the character.
/// Alt+[ and Alt+Shift+O go as CSI-u (`ESC [ 91 ; 3 u`, `ESC [ 111 ; 4 u`), not as the `ESC [` / `ESC O` openers. Shift+F10 and the Menu key stay
/// `winContextKeySeq`'s, which the caller tries first. Pure, so the mapping is host-tested.
pub fn winKeySeq(vk: u16, ctrl_state: u32, uchar: u16, out: *[win_key_seq_max]u8) []const u8 {
    const right_alt: u32 = 0x1;
    const left_alt: u32 = 0x2;
    const right_ctrl: u32 = 0x4;
    const left_ctrl: u32 = 0x8;
    const shift_pressed: u32 = 0x10;
    const altgr = ctrl_state & right_alt != 0 and ctrl_state & left_ctrl != 0;
    const alt = !altgr and ctrl_state & (left_alt | right_alt) != 0;
    const ctrl = !altgr and ctrl_state & (left_ctrl | right_ctrl) != 0;
    const shift = ctrl_state & shift_pressed != 0;
    // The xterm parameter: 1 + Shift(1) + Alt(2) + Ctrl(4).
    const param: u32 = 1 + @as(u32, @intFromBool(shift)) + 2 * @as(u32, @intFromBool(alt)) + 4 * @as(u32, @intFromBool(ctrl));
    const modified = param != 1;
    const Form = union(enum) { final: u8, tilde: u8 };
    const form: Form = switch (vk) {
        0x26 => .{ .final = 'A' }, // VK_UP
        0x28 => .{ .final = 'B' },
        0x27 => .{ .final = 'C' },
        0x25 => .{ .final = 'D' },
        0x24 => .{ .final = 'H' }, // VK_HOME
        0x23 => .{ .final = 'F' }, // VK_END
        0x70 => .{ .final = 'P' }, // VK_F1..F4
        0x71 => .{ .final = 'Q' },
        0x72 => .{ .final = 'R' },
        0x73 => .{ .final = 'S' },
        0x2D => .{ .tilde = 2 }, // VK_INSERT
        0x2E => .{ .tilde = 3 }, // VK_DELETE
        0x21 => .{ .tilde = 5 }, // VK_PRIOR
        0x22 => .{ .tilde = 6 }, // VK_NEXT
        0x74 => .{ .tilde = 15 }, // VK_F5
        0x75 => .{ .tilde = 17 },
        0x76 => .{ .tilde = 18 },
        0x77 => .{ .tilde = 19 },
        0x78 => .{ .tilde = 20 },
        0x79 => .{ .tilde = 21 }, // VK_F10
        0x7A => .{ .tilde = 23 },
        0x7B => .{ .tilde = 24 }, // VK_F12
        else => {
            // Ctrl and Alt both held (either side) with a printable uChar is a layout character typed
            // (AltGr as Left-Ctrl + Left-Alt, or Right-Alt + Left-Ctrl): the character itself. A real
            // Ctrl+Alt chord reports a C0 code or 0.
            const ctrl_any = ctrl_state & (left_ctrl | right_ctrl) != 0;
            const alt_any = ctrl_state & (left_alt | right_alt) != 0;
            if (ctrl_any and alt_any and uchar >= 0x20 and uchar < 0x80) {
                out[0] = @intCast(uchar);
                return out[0..1];
            }
            // Alt+[ and Alt+Shift+O would be `ESC [` / `ESC O`, the CSI/SS3 openers. The console knows
            // the key, so send the CSI-u form (`CSI codepoint ; mods u`) the decoder reads as the chord.
            if (alt and !ctrl and uchar == '[') return std.mem.print(out, "\x1b[91;{d}u", .{param}) catch out[0..0];
            if (alt and !ctrl and uchar == 'O') return std.mem.print(out, "\x1b[111;{d}u", .{param}) catch out[0..0];
            // Not a sequence key: Alt + a typed character is ESC + that byte.
            if (alt and uchar != 0 and uchar < 0x80) {
                out[0] = 0x1b;
                out[1] = @intCast(uchar);
                return out[0..2];
            }
            return out[0..0];
        },
    };
    switch (form) {
        .final => |f| {
            const w = if (modified)
                std.mem.print(out, "\x1b[1;{d}{c}", .{ param, f }) catch return out[0..0]
            else
                std.mem.print(out, "\x1b[{c}", .{f}) catch return out[0..0];
            return w;
        },
        .tilde => |n| {
            const w = if (modified)
                std.mem.print(out, "\x1b[{d};{d}~", .{ n, param }) catch return out[0..0]
            else
                std.mem.print(out, "\x1b[{d}~", .{n}) catch return out[0..0];
            return w;
        },
    }
}

/// The injected I/O surface. `ctx` is an opaque consumer pointer (e.g. nothing on Enix — fds are
/// global — or a *Buffers in a host test). `write` emits all bytes (the ANSI delta); `readByte`
/// returns a `ReadOutcome` (RISK-5, 01M0VHVAT — replaces a bare `?u8`, which could only say "a byte"
/// or "nothing right now" and had no way to report a HARD stop distinctly from a momentary poll
/// miss). Both are plain function pointers so this file pulls in no platform code.
pub const Io = struct {
    ctx: ?*anyopaque = null,
    write: *const fn (ctx: ?*anyopaque, bytes: []const u8) void,
    readByte: *const fn (ctx: ?*anyopaque) ReadOutcome,
    /// The caller's monotonic clock, required: a freestanding host has none of its own, so the tick's
    /// `now` comes from here (an Enix app wires its monotonic time syscall). Read once per loop iteration.
    now: *const fn (ctx: ?*anyopaque) core.Instant,
};

/// A non-blocking read's outcome. `.byte` is ordinary input. `.idle` is the historical `null`
/// contract UNCHANGED — "nothing available right now, try again" — the loop re-renders and polls
/// again; on real hardware this is a live terminal legitimately waiting on the next keystroke, not a
/// bug, and must never time out on its own. `.quit` is a HARD stop: EOF or an unrecoverable read
/// error. The consumer (`run_app.zig`'s `runEnixTerminal`) treats `.quit` like an UNCONSUMABLE
/// Escape — it returns immediately, bypassing the FocusRing entirely, because a broken file
/// descriptor is not a keypress any control gets a vote on (RISK-5: the old `?u8` shims mapped
/// EVERY non-byte outcome — a genuine timeout AND a genuine EOF/error alike — to `null`, so a closed
/// or failed fd 0 produced a permanent hot idle-poll loop with no way out).
pub const ReadOutcome = union(enum) {
    byte: u8,
    idle,
    quit,
};

/// The arrow-key escape decoder — the platform-free heart of input handling, host-tested below. A VT
/// arrow arrives as `ESC [ <final>` (or `ESC O <final>`); a lone `ESC` is Escape. Because the injected
/// `readByte` is non-blocking, the decoder is FED one byte at a time and carries its own state across
/// calls (it cannot read-ahead like the blocking POSIX backend does). It returns:
///   - `.keystroke` when a complete key (text, or a named key as a chord) is decoded;
///   - `.pending` when mid-sequence (the byte was consumed, more needed);
/// A lone ESC only resolves to Escape on the NEXT non-continuation byte (or an explicit `flush`), since
/// we can't tell "ESC then nothing" from "ESC then [" without the following byte — the standard VT
/// ambiguity. `flush` resolves a dangling ESC to Escape when input is known idle.
///
/// Text (a printable byte or a UTF-8 scalar) is `.keystroke = .text`; every other key is a `.chord` carrying
/// `prism.Key` and `prism.Mods`: C0 bytes (`fromC0`), every CSI/SS3 key (Home, End, Insert, Delete and F1..F12
/// included, with the xterm `1;2`..`1;9` modifier parameter when present) and `ESC` + a byte (Alt).
///
/// With `mouse` set the decoder also reads an SGR 1006 report, `ESC [ < b ; x ; y M|m`, into a `.pointer`
/// result (cells, zero-based): a press (`M`), a release (`m`), a drag (the motion bit) and the four wheel
/// buttons, each wheel report one line (`+-120`, the unit `WheelEvent` calls a line). A report that does
/// not parse, or that names a button or shape the router has no input for, is swallowed whole: no
/// pointer and no key. With `mouse` clear, `ESC [ <` is an unmodeled CSI, swallowed as before.
pub const Decoder = struct {
    state: enum { ground, esc, csi, mouse, utf8 } = .ground,
    /// Decode SGR mouse reports (the consumer turned reporting on).
    mouse: bool = false,
    /// `ESC [` has not yet seen a parameter byte: a `<` now opens a mouse report.
    mouse_ok: bool = false,
    mouse_vals: [3]u32 = .{ 0, 0, 0 },
    mouse_idx: u8 = 0,
    mouse_digits: bool = false,
    mouse_bad: bool = false,
    /// UTF-8 assembly (`.utf8` state): continuation bytes still owed, the scalar so far, and the
    /// smallest scalar the sequence length may encode (rejects overlong forms).
    utf8_need: u8 = 0,
    utf8_acc: u21 = 0,
    utf8_min: u21 = 0,
    /// A byte that broke a UTF-8 sequence: `feed` returned U+FFFD for the broken sequence, and this byte
    /// still has to be fed. The consumer drains it with `takeRedo` after handling each result.
    redo: ?u8 = null,
    /// Accumulated CSI parameter VALUE (`ESC[5~` → 5). The VALUE, not the last digit — `ESC[15~`
    /// (F5) ends in '5' and must never read as PgUp (`ESC[5~`). `null` after a ';' or non-digit
    /// param byte: a multi-param / modifier sequence is not one we model — swallow it whole.
    csi_param: ?u16 = 0,
    /// The value before the one `;` of `CSI a ; b ~` (null: no `;` yet, or a second one poisoned it). Only
    /// `21 ; 2 ~` (Shift+F10) is modeled; any other two-parameter `~` is swallowed.
    csi_first: ?u16 = null,
    /// The open sequence was `ESC O` (SS3), not `ESC [`: a lone parameter there is the modifier
    /// (`ESC O 5 C`), where after `ESC [` it is the key number (`ESC [ 5 ~`).
    ss3: bool = false,

    pub const Result = union(enum) {
        /// A decoded key: text, or a chord (`prism.Key` and `prism.Mods`, the vocabulary a pixel host's
        /// `KeyEdge` carries). A host offers a chord with a modifier as a `KeyEdge` first (`KeyEdges.tap`),
        /// then routes the same chord.
        keystroke: key_mod.Keystroke,
        pending: void,
        pointer: pointer.PointerInput,
    };

    /// True while the decoder is inside a CSI or SGR mouse sequence that more bytes will extend (the
    /// `.pending` a consumer drains until it is false).
    pub fn inSequence(self: *const Decoder) bool {
        return self.state == .csi or self.state == .mouse;
    }

    /// Feed one input byte. See the type doc for the state contract.
    pub fn feed(self: *Decoder, b: u8) Result {
        switch (self.state) {
            .ground => {
                if (b == 0x1b) {
                    self.state = .esc;
                    return .pending;
                }
                if (b < 0x20 or b == 0x7f) return if (key_mod.Keystroke.fromC0(b)) |ks| .{ .keystroke = ks } else .pending;
                if (b < 0x80) return .{ .keystroke = key_mod.Keystroke.char(b) };
                // A UTF-8 lead opens a pending scalar; a stray continuation or an invalid lead
                // (C0, C1, F5..FF) is one U+FFFD.
                const lead: struct { need: u8, bits: u8, min: u21 } = switch (b) {
                    0xC2...0xDF => .{ .need = 1, .bits = b & 0x1f, .min = 0x80 },
                    0xE0...0xEF => .{ .need = 2, .bits = b & 0x0f, .min = 0x800 },
                    0xF0...0xF4 => .{ .need = 3, .bits = b & 0x07, .min = 0x10000 },
                    else => return .{ .keystroke = key_mod.Keystroke.char(replacement) },
                };
                self.state = .utf8;
                self.utf8_need = lead.need;
                self.utf8_acc = lead.bits;
                self.utf8_min = lead.min;
                return .pending;
            },
            .utf8 => {
                if (b & 0xC0 != 0x80) {
                    // Not a continuation: the sequence is broken. Emit U+FFFD, keep `b` to be re-fed.
                    self.state = .ground;
                    self.redo = b;
                    return .{ .keystroke = key_mod.Keystroke.char(replacement) };
                }
                self.utf8_acc = (self.utf8_acc << 6) | (b & 0x3f);
                self.utf8_need -= 1;
                if (self.utf8_need > 0) return .pending;
                self.state = .ground;
                const cp = self.utf8_acc;
                const ok = cp >= self.utf8_min and cp <= 0x10FFFF and !(cp >= 0xD800 and cp <= 0xDFFF);
                const ks = if (ok) (key_mod.Keystroke.fromScalar(cp) orelse return .pending) else key_mod.Keystroke.char(replacement);
                return .{ .keystroke = ks };
            },
            .esc => {
                if (b == '[' or b == 'O') {
                    self.state = .csi;
                    self.csi_param = 0;
                    self.csi_first = null;
                    self.ss3 = b == 'O';
                    self.mouse_ok = self.mouse and b == '[';
                    return .pending;
                }
                // ESC followed by an ASCII byte is that byte with Alt held (`altChord`). `ESC [` and `ESC O`
                // stay the CSI/SS3 openers, so those two chords arrive as CSI-u instead (`csiFinal`'s 'u'). ESC followed by ESC is different: the second one OPENS the next sequence (an
                // Escape press, then a mouse report or an arrow), so it is kept via `redo` and fed fresh,
                // or the sequence's tail would arrive as printable keys. Any other byte (a UTF-8 lead) is
                // a lone Escape and the byte is discarded. A lone ESC with nothing after it is still
                // Escape: it waits here until `flush` (input idle) resolves it, as before.
                self.state = .ground;
                if (altChord(b)) |c| return .{ .keystroke = .{ .chord = c } };
                if (b == 0x1b) self.redo = b;
                return .{ .keystroke = key_mod.Keystroke.key(.escape) };
            },
            .mouse => return self.feedMouse(b),
            .csi => {
                // Accumulate CSI parameter bytes (digits; ';'/'<'/etc. invalidate) until the final
                // byte (0x40..0x7e).
                if (b >= 0x30 and b <= 0x3f) {
                    if (b == '<' and self.mouse_ok) {
                        self.state = .mouse;
                        self.mouse_vals = .{ 0, 0, 0 };
                        self.mouse_idx = 0;
                        self.mouse_digits = false;
                        self.mouse_bad = false;
                        return .pending;
                    }
                    self.mouse_ok = false;
                    if (b == ';' and self.csi_first == null and self.csi_param != null) {
                        self.csi_first = self.csi_param;
                        self.csi_param = 0;
                    } else if (self.csi_param) |v| {
                        self.csi_param = if (b >= '0' and b <= '9') v *| 10 +| (b - '0') else null;
                    }
                    return .pending; // params/intermediates — keep waiting
                }
                self.state = .ground;
                return self.csiFinal(b);
            },
        }
    }

    /// The result of a finished CSI/SS3 sequence ending in `b`.
    fn csiFinal(self: *const Decoder, b: u8) Result {
        // The xterm modifier parameter: `1 ; m` after CSI, and either that or a lone `m` after SS3.
        const mods: key_mod.Mods = if (self.csi_first != null or self.ss3) modsOf(self.csi_param orelse 0) else .{};
        const modified = @as(u8, @bitCast(mods)) != 0;
        const KS = key_mod.Keystroke;
        switch (b) {
            'A' => return .{ .keystroke = KS.with(.arrow_up, mods) },
            'B' => return .{ .keystroke = KS.with(.arrow_down, mods) },
            'C' => return .{ .keystroke = KS.with(.arrow_right, mods) },
            'D' => return .{ .keystroke = KS.with(.arrow_left, mods) },
            'H' => return .{ .keystroke = KS.with(.home, mods) },
            'F' => return .{ .keystroke = KS.with(.end, mods) },
            'P' => return .{ .keystroke = KS.with(.f1, mods) },
            'Q' => return .{ .keystroke = KS.with(.f2, mods) },
            'R' => return .{ .keystroke = KS.with(.f3, mods) },
            'S' => return .{ .keystroke = KS.with(.f4, mods) },
            // CSI-u (`CSI codepoint ; mods u`): a key sent as itself with its modifiers. Only the form that
            // keeps Alt+[ and Alt+Shift+O (which `ESC [` / `ESC O` cannot carry) is modeled: a printable
            // ASCII codepoint with a modifier. The codepoint names the unshifted key; Shift in the
            // parameter adds to whatever the codepoint's own case implies.
            'u' => {
                const cp = self.csi_first orelse return .pending;
                if (!modified or cp > 0x7f) return .pending;
                const a = asciiKey(@intCast(cp)) orelse return .pending;
                var m = mods;
                m.shift = m.shift or a.shift;
                return .{ .keystroke = KS.with(a.key, m) };
            },
            'Z' => return .{ .keystroke = KS.with(.tab, .{ .shift = true }) }, // CBT: the terminal's Shift-Tab
            // The `~`-terminated family: `CSI n ~` (or `CSI n ; m ~`), matched by parameter VALUE (see
            // csi_param). 29 is the Menu key; Shift+F10 is `CSI 21 ; 2 ~`, which `Keystroke.isContextRequest` reads.
            '~' => {
                if (self.csi_first) |first| {
                    if (self.csi_param == null) return .pending; // a third parameter: not a form we model
                    const k = tildeKey(first) orelse (if (first == 29) key_mod.Key.context_menu else return .pending);
                    return .{ .keystroke = KS.with(k, mods) };
                }
                const n = self.csi_param orelse 0;
                const k = tildeKey(n) orelse (if (n == 29) key_mod.Key.context_menu else return .pending);
                return .{ .keystroke = KS.key(k) };
            },
            else => return .pending, // an unmodeled final: consumed, yields nothing
        }
    }

    fn feedMouse(self: *Decoder, b: u8) Result {
        if (b >= '0' and b <= '9') {
            self.mouse_digits = true;
            const v = &self.mouse_vals[@min(self.mouse_idx, 2)];
            v.* = @min(v.* *| 10 +| (b - '0'), 1 << 20);
            return .pending;
        }
        if (b == ';') {
            if (!self.mouse_digits or self.mouse_idx >= 2) self.mouse_bad = true else self.mouse_idx += 1;
            self.mouse_digits = false;
            return .pending;
        }
        if (b >= 0x30 and b <= 0x3f) { // another parameter byte: not a report we model
            self.mouse_bad = true;
            return .pending;
        }
        if (b < 0x40 or b > 0x7e) {
            // A control byte (an ESC opening the next sequence) cuts the report off: drop it, and hand the
            // byte back to be fed fresh.
            self.state = .ground;
            self.redo = b;
            return .pending;
        }
        self.state = .ground;
        if (self.mouse_bad or !self.mouse_digits or self.mouse_idx != 2) return .pending;
        const x = self.mouse_vals[1];
        const y = self.mouse_vals[2];
        if (x == 0 or y == 0) return .pending; // cells are one-based
        const in = mouseInput(self.mouse_vals[0], @intCast(x - 1), @intCast(y - 1), b) orelse return .pending;
        return .{ .pointer = in };
    }

    /// The byte that broke a UTF-8 sequence, once, or null. Call after handling each `feed` result.
    pub fn takeRedo(self: *Decoder) ?u8 {
        const b = self.redo;
        self.redo = null;
        return b;
    }

    /// Resolve a dangling lone ESC (state `.esc` with no continuation) to Escape, or a truncated UTF-8 sequence to U+FFFD; otherwise nothing.
    /// Called when the consumer knows input is idle (readByte returned null) so a bare Escape press
    /// isn't swallowed waiting for a continuation that will never come.
    pub fn flush(self: *Decoder) ?key_mod.Keystroke {
        if (self.state == .esc) {
            self.state = .ground;
            return key_mod.Keystroke.key(.escape);
        }
        if (self.state == .utf8) { // input went idle mid-scalar
            self.state = .ground;
            return key_mod.Keystroke.char(replacement);
        }
        return null;
    }
};

/// The modifiers an xterm modifier parameter names: the value is `1 + bits`, bit 0 Shift, 1 Alt, 2 Ctrl,
/// 3 Meta (`2` = Shift .. `8` = Shift+Alt+Ctrl, `9` = Meta). A value under 2 is no modifier.
fn modsOf(param: u16) key_mod.Mods {
    if (param < 2) return .{};
    const v = param - 1;
    return .{ .shift = v & 1 != 0, .alt = v & 2 != 0, .ctrl = v & 4 != 0, .meta = v & 8 != 0 };
}

/// The key a `CSI <n> ~` number names: the VT220 editing keys, PgUp/PgDn and F1..F12 (F1..F4 are
/// `CSI 11..14 ~` on some terminals).
fn tildeKey(n: u16) ?key_mod.Key {
    return switch (n) {
        1, 7 => .home,
        2 => .insert,
        3 => .delete,
        4, 8 => .end,
        5 => .page_up,
        6 => .page_down,
        11 => .f1,
        12 => .f2,
        13 => .f3,
        14 => .f4,
        15 => .f5,
        17 => .f6,
        18 => .f7,
        19 => .f8,
        20 => .f9,
        21 => .f10,
        23 => .f11,
        24 => .f12,
        else => null,
    };
}

const Typed = struct { key: key_mod.Key, shift: bool };

/// The physical key (US legend) and Shift state a printable ASCII byte is typed with.
fn asciiKey(b: u8) ?Typed {
    const K = key_mod.Key;
    return switch (b) {
        'a'...'z' => .{ .key = @fromBackingInt(@intCast(@backingInt(K.a) + (b - 'a'))), .shift = false },
        'A'...'Z' => .{ .key = @fromBackingInt(@intCast(@backingInt(K.a) + (b - 'A'))), .shift = true },
        '0'...'9' => .{ .key = @fromBackingInt(@intCast(@backingInt(K.digit0) + (b - '0'))), .shift = false },
        ')' => .{ .key = .digit0, .shift = true },
        '!' => .{ .key = .digit1, .shift = true },
        '@' => .{ .key = .digit2, .shift = true },
        '#' => .{ .key = .digit3, .shift = true },
        '$' => .{ .key = .digit4, .shift = true },
        '%' => .{ .key = .digit5, .shift = true },
        '^' => .{ .key = .digit6, .shift = true },
        '&' => .{ .key = .digit7, .shift = true },
        '*' => .{ .key = .digit8, .shift = true },
        '(' => .{ .key = .digit9, .shift = true },
        '`' => .{ .key = .backquote, .shift = false },
        '~' => .{ .key = .backquote, .shift = true },
        '-' => .{ .key = .minus, .shift = false },
        '_' => .{ .key = .minus, .shift = true },
        '=' => .{ .key = .equal, .shift = false },
        '+' => .{ .key = .equal, .shift = true },
        '[' => .{ .key = .bracket_left, .shift = false },
        '{' => .{ .key = .bracket_left, .shift = true },
        ']' => .{ .key = .bracket_right, .shift = false },
        '}' => .{ .key = .bracket_right, .shift = true },
        '\\' => .{ .key = .backslash, .shift = false },
        '|' => .{ .key = .backslash, .shift = true },
        ';' => .{ .key = .semicolon, .shift = false },
        ':' => .{ .key = .semicolon, .shift = true },
        '\'' => .{ .key = .quote, .shift = false },
        '"' => .{ .key = .quote, .shift = true },
        ',' => .{ .key = .comma, .shift = false },
        '<' => .{ .key = .comma, .shift = true },
        '.' => .{ .key = .period, .shift = false },
        '>' => .{ .key = .period, .shift = true },
        '/' => .{ .key = .slash, .shift = false },
        '?' => .{ .key = .slash, .shift = true },
        ' ' => .{ .key = .space, .shift = false },
        else => null,
    };
}

/// The chord `ESC b` is: Alt plus the key `b` types. A printable ASCII byte maps through `asciiKey` (an
/// upper-case letter or shifted symbol adds Shift); CR is Enter, HT Tab, DEL Backspace; the other C0 bytes
/// `0x01..0x1A` are Ctrl+letter, so `ESC 0x03` is Ctrl+Alt+C. Null for anything else.
fn altChord(b: u8) ?key_mod.Chord {
    var mods = key_mod.Mods{ .alt = true };
    const k: key_mod.Key = switch (b) {
        '\r' => .enter,
        '\t' => .tab,
        0x7f => .backspace,
        1...8, 10...12, 14...26 => blk: {
            mods.ctrl = true;
            break :blk @fromBackingInt(@intCast(@backingInt(key_mod.Key.a) + (b - 1)));
        },
        else => blk: {
            const a = asciiKey(b) orelse return null;
            mods.shift = a.shift;
            break :blk a.key;
        },
    };
    return .{ .key = k, .mods = mods };
}

/// The router input an SGR report means, or null for one with none (an extra button, a wheel release,
/// button 3 with no motion, a release that moves).
fn mouseInput(code: u32, x: i32, y: i32, final: u8) ?pointer.PointerInput {
    if (code >= 128 or (final != 'M' and final != 'm')) return null;
    const mods = pointer.Mods{ .shift = code & 4 != 0, .alt = code & 8 != 0, .ctrl = code & 16 != 0 };
    const motion = code & 32 != 0;
    const low: u2 = @intCast(code & 3);
    if (code & 64 != 0) {
        if (final != 'M' or motion) return null;
        const d: i32 = if (low & 1 == 0) -120 else 120;
        return .{ .wheel = .{ .x = x, .y = y, .dx = if (low >= 2) d else 0, .dy = if (low < 2) d else 0, .unit = .line, .mods = mods } };
    }
    const button: pointer.Button = switch (low) {
        0 => .primary,
        1 => .middle,
        2 => .secondary,
        3 => .primary,
    };
    const s = pointer.Sample{ .x = x, .y = y, .button = button, .mods = mods };
    if (motion) return if (final == 'M') .{ .move = s } else null;
    if (low == 3) return null;
    return if (final == 'M') .{ .down = s } else .{ .up = s };
}

/// Turn mouse reporting on / off: button-event tracking (1002: press, release, drag) in SGR encoding
/// (1006). Off is the reverse order, so every exit path leaves the terminal as it was found.
pub const mouse_on = "\x1b[?1002h\x1b[?1006h";
pub const mouse_off = "\x1b[?1006l\x1b[?1002l";

/// A Win32 console `MOUSE_EVENT_RECORD`, reduced to what the translation reads: the cell (zero-based, in
/// the visible window), `dwButtonState`, `dwEventFlags` and `dwControlKeyState`.
pub const WinMouse = struct { x: i32, y: i32, buttons: u32, flags: u32, ctrl: u32 };

/// The buttons the console reported held at its last record (primary, secondary, middle), so a record
/// that merely carries the new mask can be told apart into a press and a release.
pub const WinMouseState = struct { held: u3 = 0 };

/// Translate one console mouse record into the SGR report the decoder reads, so the Windows console
/// feeds the same `Decoder` a POSIX terminal does and no second mouse path exists. Returns the report in
/// `out`, or an empty slice for a record with none (buttonless motion: a terminal reports none either, and
/// the hover rule of `PointerRouter.buttonless_motion` is the same on both). One report per CHANGED button (a coalesced record such as L|R -> 0 reports each), or the one wheel/drag report.
pub fn winMouseReport(st: *WinMouseState, m: WinMouse, out: *[win_mouse_report_max]u8) []const u8 {
    const moved: u32 = 0x1;
    const wheeled: u32 = 0x4;
    const hwheeled: u32 = 0x8;
    var mods: u32 = 0;
    if (m.ctrl & 0x10 != 0) mods |= 4; // SHIFT_PRESSED
    if (m.ctrl & 0x3 != 0) mods |= 8; // RIGHT_ALT_PRESSED | LEFT_ALT_PRESSED
    if (m.ctrl & 0xC != 0) mods |= 16; // RIGHT_CTRL_PRESSED | LEFT_CTRL_PRESSED
    const col: i32 = @max(m.x, 0) + 1;
    const row: i32 = @max(m.y, 0) + 1;
    var len: usize = 0;
    if (m.flags & (wheeled | hwheeled) != 0) {
        // The signed delta is the high word of dwButtonState; positive is forward / right.
        const delta: i16 = @bitCast(@as(u16, @truncate(m.buttons >> 16)));
        if (delta == 0) return out[0..0];
        const away = delta > 0;
        const code: u32 = if (m.flags & wheeled != 0) (if (away) 64 else 65) else (if (away) 67 else 66);
        return appendWinReport(out, &len, code | mods, col, row, 'M');
    }
    // dwButtonState bit 0 is the primary, 1 the secondary (rightmost), 2 the middle (second from left).
    // SGR numbers them primary 0, middle 1, secondary 2.
    const sgr = [3]u32{ 0, 2, 1 }; // by bit index
    const now: u3 = @truncate(m.buttons & 7);
    const pressed = now & ~st.held;
    const released = st.held & ~now;
    // A coalesced record can change several buttons at once (L|R -> 0): one report per changed button, or
    // the ones left over stay held in the router until some later click.
    var bit: u2 = 0;
    while (bit < 3) : (bit += 1) {
        if (pressed & (@as(u3, 1) << bit) != 0) _ = appendWinReport(out, &len, sgr[bit] | mods, col, row, 'M');
    }
    bit = 0;
    while (bit < 3) : (bit += 1) {
        if (released & (@as(u3, 1) << bit) != 0) _ = appendWinReport(out, &len, sgr[bit] | mods, col, row, 'm');
    }
    st.held = now;
    if (len != 0) return out[0..len];
    if (m.flags & moved != 0 and st.held != 0) {
        return appendWinReport(out, &len, (sgr[@ctz(st.held)] | 32) | mods, col, row, 'M'); // a drag
    }
    return out[0..0];
}

/// The most bytes `winMouseReport` writes for one record: up to three press and three release reports.
pub const win_mouse_report_max = 96;

fn appendWinReport(out: *[win_mouse_report_max]u8, len: *usize, code: u32, col: i32, row: i32, final: u8) []const u8 {
    const w = std.mem.print(out[len.*..], "\x1b[<{d};{d};{d}{c}", .{ code, col, row, final }) catch return out[0..len.*];
    len.* += w.len;
    return out[0..len.*];
}

/// U+FFFD, what a malformed UTF-8 sequence decodes to.
pub const replacement: u21 = 0xFFFD;

/// One in-place present: render `root` into `back`, diff against `front`, write the minimal delta
/// through `io`, then swap `front`/`back` (the just-presented frame becomes the next baseline). On the
/// FIRST present (`force_full`), clear the screen and diff against a blanked `front` so everything
/// repaints. The caller owns the two same-sized surfaces (Enix prism apps use static buffers, no
/// allocator). Returns nothing — the surfaces are swapped in place via the in/out pointers.
///
/// Unconditional: measures/arranges/renders `back` from scratch every call, regardless of whether
/// anything actually changed (RISK-1, 01M0VHVAT — this is the expensive half `runEnixTerminal` now
/// SKIPS on an idle frame by gating on a `prism.Scheduler` instead and calling `presentDiff` alone).
/// Kept as-is for any direct caller (this file's own tests) that wants the simple, always-repaint
/// shape with no dirty-tracking of its own.
pub fn present(io: Io, root: *Control, front: *Surface, back: *Surface, force_full: *bool) void {
    const w = back.w;
    const h = back.h;
    _ = root.measure(.{ .w = w, .h = h }, layout.cell);
    root.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
    @memset(back.cells, .{});
    root.render(back);
    presentDiff(io, front, back, force_full);
}

/// The diff+write+swap HALF of `present`, split out (RISK-1, 01M0VHVAT) so a caller holding its own
/// dirty-tracker (a `prism.Scheduler`) can gate the expensive measure/arrange/render pass on real
/// dirty state and still call this unconditionally every frame — cheap even when nothing changed,
/// since `diffToAnsi` emits no bytes for an unchanged `back` vs. `front`. Assumes `back` already
/// holds a fully laid-out + rendered frame (the caller's own responsibility, unlike `present` above).
pub fn presentDiff(io: Io, front: *Surface, back: *Surface, force_full: *bool) void {
    if (force_full.*) {
        io.write(io.ctx, "\x1b[2J"); // clear the whole screen
        @memset(front.cells, .{}); // diff against blank ⇒ every cell repaints
        force_full.* = false;
    }

    // Chunked (a frame can exceed one AnsiBuf): every changed cell is written before the swap below.
    const Sink = struct {
        io: Io,
        fn write(self: @This(), bytes: []const u8) void {
            self.io.write(self.io.ctx, bytes);
        }
    };
    render.diffPresent(front, back, Sink{ .io = io }, Sink.write);

    // Swap the cell backing so `front` now holds what we just presented (the next diff's baseline).
    const tmp = front.cells;
    front.cells = back.cells;
    back.cells = tmp;
}

// ── host tests ────────────────────────────────────────────────────────────────────────────────────
// Platform-free, so they run in `zig build test`. The decoder is the input core; `present`'s diff is
// already covered in compositor.zig, so here we just pin that present writes the clear + the delta and
// swaps the baseline (using an in-memory Io).
const std = @import("std");
const testing = std.testing;
const Ks = key_mod.Keystroke;

test "Decoder: printable bytes pass through; arrows decode from ESC [ <final>" {
    var d = Decoder{};
    try testing.expectEqual(Ks.char('x'), d.feed('x').keystroke);
    // Up arrow: ESC [ A
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expect(d.feed('[') == .pending);
    try testing.expectEqual(Ks.key(.arrow_up), d.feed('A').keystroke);
    // Down / Right / Left
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expectEqual(Ks.key(.arrow_down), d.feed('B').keystroke);
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expectEqual(Ks.key(.arrow_right), d.feed('C').keystroke);
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expectEqual(Ks.key(.arrow_left), d.feed('D').keystroke);
}

test "Decoder: the context keys" {
    var d = Decoder{};
    try testing.expectEqual(Ks.key(.context_menu), feedAll(&d, "\x1b[29~").keystroke);
    const sf10 = feedAll(&d, "\x1b[21;2~").keystroke;
    try testing.expectEqual(Ks.with(.f10, .{ .shift = true }), sf10);
    try testing.expect(sf10.isContextRequest());
    const f10 = feedAll(&d, "\x1b[21~").keystroke;
    try testing.expectEqual(Ks.key(.f10), f10);
    try testing.expect(!f10.isContextRequest());
    // Other two-parameter forms are not context requests.
    try testing.expect(!feedAll(&d, "\x1b[21;5~").keystroke.isContextRequest());
    try testing.expect(feedAll(&d, "\x1b[21;2;3~") == .pending);
    try testing.expect(feedAll(&d, "\x1b[7;2;3~") == .pending);
    // The Windows console's mapping yields sequences the decoder reads as context requests.
    for ([_]?[]const u8{ winContextKeySeq(0x5D, 0), winContextKeySeq(0x79, 0x10) }) |seq| {
        try testing.expect(feedAll(&d, seq.?).keystroke.isContextRequest());
    }
    try testing.expect(winContextKeySeq(0x79, 0) == null);
    try testing.expect(winContextKeySeq(0x41, 0x10) == null);
}

test "Decoder: ESC [ Z (Shift-Tab) decodes to back-tab" {
    var d = Decoder{};
    _ = d.feed(0x1b);
    try testing.expect(d.feed('[') == .pending);
    try testing.expectEqual(Ks.with(.tab, .{ .shift = true }), d.feed('Z').keystroke);
}

test "Decoder: ESC O <final> form, parameterized CSI, and a lone ESC via flush" {
    var d = Decoder{};
    // ESC O A (application-cursor-key mode) also decodes to Up.
    _ = d.feed(0x1b);
    try testing.expect(d.feed('O') == .pending);
    try testing.expectEqual(Ks.key(.arrow_up), d.feed('A').keystroke);
    // A parameterized CSI (ESC [ 1 ; 5 A — Ctrl-Up) is a chord with Ctrl (the full table is below).
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expect(d.feed('1') == .pending);
    try testing.expect(d.feed(';') == .pending);
    try testing.expect(d.feed('5') == .pending);
    try testing.expectEqual(Ks.with(.arrow_up, .{ .ctrl = true }), d.feed('A').keystroke);
    // A lone ESC with no continuation resolves to Escape only on flush.
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(Ks.key(.escape), d.flush().?);
    try testing.expect(d.flush() == null); // idempotent once resolved
}

test "Decoder: `~`-family decodes by parameter VALUE — PgUp/PgDn land; F5 (15~) is NOT PgUp; Ctrl-PgUp (5;5~) is a chord, not a bare PgUp" {
    var d = Decoder{};
    // PgUp = ESC [ 5 ~ (the kernel's own emission, src/kernel/drivers/input/input.zig).
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expect(d.feed('5') == .pending);
    try testing.expectEqual(Ks.key(.page_up), d.feed('~').keystroke);
    // PgDn = ESC [ 6 ~.
    _ = d.feed(0x1b);
    _ = d.feed('[');
    _ = d.feed('6');
    try testing.expectEqual(Ks.key(.page_down), d.feed('~').keystroke);
    // The trap this parse exists for: F5 = ESC [ 1 5 ~ — its LAST DIGIT is '5', but the parameter
    // VALUE is 15, so it must NOT decode as PgUp (a last-byte match would).
    _ = d.feed(0x1b);
    _ = d.feed('[');
    _ = d.feed('1');
    _ = d.feed('5');
    try testing.expectEqual(Ks.key(.f5), d.feed('~').keystroke);
    // A modifier form (ESC [ 5 ; 5 ~, Ctrl-PgUp): the ';' invalidates the single-param value — a chord
    // (Ctrl+PgUp) rather than misread as a bare PgUp.
    _ = d.feed(0x1b);
    _ = d.feed('[');
    _ = d.feed('5');
    _ = d.feed(';');
    _ = d.feed('5');
    try testing.expectEqual(Ks.with(.page_up, .{ .ctrl = true }), d.feed('~').keystroke);
    // And the decoder is back in ground: the next plain byte passes straight through.
    try testing.expectEqual(Ks.char('x'), d.feed('x').keystroke);
}

const Cap = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,
    fn write(ctx: ?*anyopaque, bytes: []const u8) void {
        const self: *Cap = @ptrCast(@alignCast(ctx.?));
        for (bytes) |b| {
            if (self.len < self.buf.len) self.buf[self.len] = b;
            self.len += 1;
        }
    }
    fn noByte(_: ?*anyopaque) ReadOutcome {
        return .idle;
    }
    fn now(_: ?*anyopaque) core.Instant {
        return core.Instant.fromMicros(0);
    }
    fn slice(self: *const Cap) []const u8 {
        return self.buf[0..self.len];
    }
};

test "present: first frame clears + emits the full delta; second frame emits only the change" {
    const controls = @import("../controls/controls.zig");
    const alloc = testing.allocator;
    var front = try Surface.init(alloc, 6, 1);
    defer front.deinit(alloc);
    var back = try Surface.init(alloc, 6, 1);
    defer back.deinit(alloc);

    var cap = Cap{};
    const io = Io{ .ctx = &cap, .write = Cap.write, .readByte = Cap.noByte, .now = Cap.now };

    // A single TextBlock "hi" as the root.
    var tb = controls.TextBlock.init("hi");
    const root = &tb.control;

    var force_full = true;
    present(io, root, &front, &back, &force_full);
    // The first present must clear the screen and then emit the changed cells.
    try testing.expect(std.mem.find(u8, cap.slice(), "\x1b[2J") != null);
    try testing.expect(std.mem.find(u8, cap.slice(), "h") != null);
    try testing.expect(std.mem.find(u8, cap.slice(), "i") != null);
    try testing.expect(!force_full); // cleared after the first present

    // A second present with the SAME tree: identical frame ⇒ no clear, an empty delta (diff finds
    // nothing). Proves the in-place loop is a true diff, not a re-blit.
    cap.len = 0;
    present(io, root, &front, &back, &force_full);
    try testing.expect(std.mem.find(u8, cap.slice(), "\x1b[2J") == null);
    try testing.expectEqual(@as(usize, 0), cap.slice().len);
}

test "Decoder: UTF-8 sequences assemble to one scalar; malformed input is U+FFFD and never wedges (01M8QEP4G)" {
    var d = Decoder{};
    try testing.expectEqual(Decoder.Result.pending, d.feed(0xC3));
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char(0xE9) }, d.feed(0xA9));
    try testing.expectEqual(Decoder.Result.pending, d.feed(0xE3));
    try testing.expectEqual(Decoder.Result.pending, d.feed(0x81));
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char(0x3042) }, d.feed(0x82));
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char(replacement) }, d.feed(0xA9)); // lone continuation
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char('x') }, d.feed('x')); // not wedged
    // Broken sequence: U+FFFD now, the breaking byte handed back for re-feeding.
    try testing.expectEqual(Decoder.Result.pending, d.feed(0xC3));
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char(replacement) }, d.feed('y'));
    try testing.expectEqual(@as(?u8, 'y'), d.takeRedo());
    try testing.expectEqual(@as(?u8, null), d.takeRedo());
    // Overlong (C0, E0 80 80), surrogate (ED A0 80), and a truncated scalar flushed on idle.
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char(replacement) }, d.feed(0xC0));
    _ = d.feed(0xE0);
    _ = d.feed(0x80);
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char(replacement) }, d.feed(0x80));
    _ = d.feed(0xED);
    _ = d.feed(0xA0);
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char(replacement) }, d.feed(0x80));
    _ = d.feed(0xF0);
    try testing.expectEqual(@as(?Ks, Ks.char(replacement)), d.flush());
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char('z') }, d.feed('z'));
}

fn feedAll(d: *Decoder, bytes: []const u8) Decoder.Result {
    var last: Decoder.Result = .pending;
    for (bytes) |b| last = d.feed(b);
    return last;
}

test "Decoder (mouse): press, drag, release and wheel each decode to one pointer input in zero-based cells (01M8QSBE8)" {
    var d = Decoder{ .mouse = true };
    const press = feedAll(&d, "\x1b[<0;10;5M").pointer.down;
    try testing.expectEqual(@as(i32, 9), press.x);
    try testing.expectEqual(@as(i32, 4), press.y);
    try testing.expectEqual(pointer.Button.primary, press.button);
    const drag = feedAll(&d, "\x1b[<32;11;5M").pointer.move;
    try testing.expectEqual(@as(i32, 10), drag.x);
    const rel = feedAll(&d, "\x1b[<0;11;5m").pointer.up;
    try testing.expectEqual(pointer.Button.primary, rel.button);
    try testing.expectEqual(pointer.Button.middle, feedAll(&d, "\x1b[<1;1;1M").pointer.down.button);
    try testing.expectEqual(pointer.Button.secondary, feedAll(&d, "\x1b[<2;1;1m").pointer.up.button);
    const up = feedAll(&d, "\x1b[<64;3;4M").pointer.wheel;
    try testing.expectEqual(@as(i32, -120), up.dy);
    try testing.expectEqual(pointer.WheelUnit.line, up.unit);
    try testing.expectEqual(@as(i32, 120), feedAll(&d, "\x1b[<65;3;4M").pointer.wheel.dy);
    try testing.expectEqual(@as(i32, -120), feedAll(&d, "\x1b[<66;3;4M").pointer.wheel.dx);
    try testing.expectEqual(@as(i32, 120), feedAll(&d, "\x1b[<67;3;4M").pointer.wheel.dx);
    // Modifiers: shift 4, alt 8, ctrl 16.
    const m = feedAll(&d, "\x1b[<28;1;1M").pointer.down.mods;
    try testing.expect(m.shift and m.alt and m.ctrl);
    // Large coordinates survive.
    try testing.expectEqual(@as(i32, 299), feedAll(&d, "\x1b[<0;300;1M").pointer.down.x);
    try testing.expect(d.state == .ground);
}

test "Decoder (mouse): a malformed report yields no pointer and no key, and the decoder is back in ground" {
    var d = Decoder{ .mouse = true };
    const bad = [_][]const u8{
        "\x1b[<0;10M", // two fields
        "\x1b[<0;1;2;3M", // four fields
        "\x1b[<0:1;1;1M", // a non-digit parameter byte
        "\x1b[<;1;1M", // empty field
        "\x1b[<0;0;1M", // columns are one-based
        "\x1b[<128;1;1M", // an extra-button report
        "\x1b[<65;1;1m", // a wheel release
        "\x1b[<3;1;1M", // button 3 press
        "\x1b[<0;1;1X", // unknown final
    };
    for (bad) |seq| {
        try testing.expect(feedAll(&d, seq) == .pending);
        try testing.expect(d.state == .ground);
        try testing.expectEqual(@as(?u8, null), d.takeRedo());
    }
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char('x') }, d.feed('x'));
    // A report cut off by ESC: dropped, the ESC handed back to be fed, then it opens the next sequence.
    _ = feedAll(&d, "\x1b[<6");
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(@as(?u8, 0x1b), d.takeRedo());
    try testing.expectEqual(Ks.key(.arrow_up), feedAll(&d, "\x1b[A").keystroke);
}

test "Decoder (mouse): lone Escape, Alt-key and arrows keep their meaning with mouse on; mouse off swallows a report whole" {
    var d = Decoder{ .mouse = true };
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(Ks.key(.escape), d.flush().?);
    try testing.expectEqual(key_mod.Key.x, feedAll(&d, "\x1bx").keystroke.chord.key); // Alt-x is a chord now (no Escape, no drop)
    try testing.expectEqual(Ks.key(.arrow_up), feedAll(&d, "\x1b[A").keystroke);
    try testing.expectEqual(Ks.key(.page_up), feedAll(&d, "\x1b[5~").keystroke);
    try testing.expectEqual(Ks.with(.arrow_up, .{ .ctrl = true }), feedAll(&d, "\x1b[1;5A").keystroke);
    try testing.expectEqual(Ks.key(.arrow_up), feedAll(&d, "\x1bOA").keystroke);
    // `<` after a parameter, or after SS3, is not a mouse report.
    try testing.expect(feedAll(&d, "\x1b[1<0;1;1M") == .pending);
    try testing.expect(feedAll(&d, "\x1bO<0;1;1M") == .pending);
    // Mouse off: the same report is an unmodeled CSI, no pointer and no key.
    var off = Decoder{};
    try testing.expect(feedAll(&off, "\x1b[<0;1;1M") == .pending);
    try testing.expect(off.state == .ground);
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.char('y') }, off.feed('y'));
}

test "Decoder: ESC ESC yields Escape and keeps the second ESC to open the next sequence (a report after an Escape is not typed as text)" {
    var d = Decoder{ .mouse = true };
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.key(.escape) }, d.feed(0x1b));
    try testing.expectEqual(@as(?u8, 0x1b), d.takeRedo());
    // The kept ESC opens the report; it decodes whole instead of its tail arriving as keys.
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(@as(?u8, null), d.takeRedo());
    const r = feedAll(&d, "[<32;5;1M");
    try testing.expect(r == .pointer);
    // An Alt-combo consumes its second byte (no redo); a byte with no chord (a UTF-8 lead) is an Escape
    // that drops it.
    try testing.expectEqual(key_mod.Key.x, feedAll(&d, "\x1bx").keystroke.chord.key);
    try testing.expectEqual(@as(?u8, null), d.takeRedo());
    try testing.expectEqual(Ks.key(.escape), feedAll(&d, "\x1b\xc3").keystroke);
    try testing.expectEqual(@as(?u8, null), d.takeRedo());
}

test "winMouseReport: press, drag, release, wheel and modifiers become the SGR reports the decoder reads; buttonless motion is none" {
    var st = WinMouseState{};
    var buf: [win_mouse_report_max]u8 = undefined;
    const L: u32 = 0x1;
    try testing.expectEqualStrings("\x1b[<0;5;3M", winMouseReport(&st, .{ .x = 4, .y = 2, .buttons = L, .flags = 0, .ctrl = 0 }, &buf));
    try testing.expectEqualStrings("\x1b[<32;6;3M", winMouseReport(&st, .{ .x = 5, .y = 2, .buttons = L, .flags = 1, .ctrl = 0 }, &buf));
    try testing.expectEqualStrings("\x1b[<0;6;3m", winMouseReport(&st, .{ .x = 5, .y = 2, .buttons = 0, .flags = 0, .ctrl = 0 }, &buf));
    try testing.expectEqual(@as(usize, 0), winMouseReport(&st, .{ .x = 7, .y = 2, .buttons = 0, .flags = 1, .ctrl = 0 }, &buf).len); // no hover motion
    // The right button is SGR 2, the middle 1; Shift adds 4.
    try testing.expectEqualStrings("\x1b[<2;1;1M", winMouseReport(&st, .{ .x = 0, .y = 0, .buttons = 0x2, .flags = 0, .ctrl = 0 }, &buf));
    try testing.expectEqualStrings("\x1b[<2;1;1m", winMouseReport(&st, .{ .x = 0, .y = 0, .buttons = 0, .flags = 0, .ctrl = 0 }, &buf));
    try testing.expectEqualStrings("\x1b[<5;1;1M", winMouseReport(&st, .{ .x = 0, .y = 0, .buttons = 0x4, .flags = 0, .ctrl = 0x10 }, &buf));
    _ = winMouseReport(&st, .{ .x = 0, .y = 0, .buttons = 0, .flags = 0, .ctrl = 0 }, &buf);
    // A wheel: the signed delta rides in the high word; forward (positive) is up.
    const fwd: u32 = 120 << 16;
    const back: u32 = @as(u32, @as(u16, @bitCast(@as(i16, -120)))) << 16;
    try testing.expectEqualStrings("\x1b[<64;2;2M", winMouseReport(&st, .{ .x = 1, .y = 1, .buttons = fwd, .flags = 4, .ctrl = 0 }, &buf));
    try testing.expectEqualStrings("\x1b[<65;2;2M", winMouseReport(&st, .{ .x = 1, .y = 1, .buttons = back, .flags = 4, .ctrl = 0 }, &buf));
    try testing.expectEqualStrings("\x1b[<67;2;2M", winMouseReport(&st, .{ .x = 1, .y = 1, .buttons = fwd, .flags = 8, .ctrl = 0 }, &buf));
    // And the decoder reads what it wrote.
    var d = Decoder{ .mouse = true };
    const rep = winMouseReport(&st, .{ .x = 3, .y = 1, .buttons = L, .flags = 0, .ctrl = 0 }, &buf);
    var last: Decoder.Result = .pending;
    for (rep) |b| last = d.feed(b);
    try testing.expectEqual(@as(i32, 3), last.pointer.down.x);
    try testing.expectEqual(@as(i32, 1), last.pointer.down.y);
}

test "winMouseReport: a coalesced record that changes several buttons reports every one, so none is left held" {
    var st = WinMouseState{};
    var buf: [win_mouse_report_max]u8 = undefined;
    // Left and right pressed in ONE record: a press report for each (primary 0, secondary 2).
    try testing.expectEqualStrings("\x1b[<0;2;2M\x1b[<2;2;2M", winMouseReport(&st, .{ .x = 1, .y = 1, .buttons = 0x3, .flags = 0, .ctrl = 0 }, &buf));
    // Both released in one record (L|R -> 0): a release report for each, and the state is clear again.
    try testing.expectEqualStrings("\x1b[<0;2;2m\x1b[<2;2;2m", winMouseReport(&st, .{ .x = 1, .y = 1, .buttons = 0, .flags = 0, .ctrl = 0 }, &buf));
    try testing.expectEqual(@as(usize, 0), winMouseReport(&st, .{ .x = 3, .y = 1, .buttons = 0, .flags = 1, .ctrl = 0 }, &buf).len);
    // One released while another is pressed in the same record: the release first would leave nothing
    // held; both appear, press and release of different buttons.
    _ = winMouseReport(&st, .{ .x = 0, .y = 0, .buttons = 0x1, .flags = 0, .ctrl = 0 }, &buf);
    try testing.expectEqualStrings("\x1b[<2;1;1M\x1b[<0;1;1m", winMouseReport(&st, .{ .x = 0, .y = 0, .buttons = 0x2, .flags = 0, .ctrl = 0 }, &buf));
    try testing.expectEqualStrings("\x1b[<2;1;1m", winMouseReport(&st, .{ .x = 0, .y = 0, .buttons = 0, .flags = 0, .ctrl = 0 }, &buf));
}

// ── modifiers on keys (01M93SW0Q) ───────────────────────────────────────────────────────────────────

const M = key_mod.Mods;

/// Feed `bytes` and return the chord the last one completes (fails the test when it is not one).
fn chordOf(bytes: []const u8) !key_mod.Chord {
    var d = Decoder{};
    const r = feedAll(&d, bytes);
    return switch (r) {
        .keystroke => |k| switch (k) {
            .chord => |c| c,
            .text => error.NotAChord,
        },
        else => error.NotAChord,
    };
}

test "Decoder: every xterm modifier parameter 2..9 on each CSI arrow decodes to its Shift/Alt/Ctrl/Meta set" {
    const finals = "ABCD";
    const keys = [_]key_mod.Key{ .arrow_up, .arrow_down, .arrow_right, .arrow_left };
    const want = [_]M{
        .{ .shift = true }, // 2
        .{ .alt = true }, // 3
        .{ .shift = true, .alt = true }, // 4
        .{ .ctrl = true }, // 5
        .{ .shift = true, .ctrl = true }, // 6
        .{ .alt = true, .ctrl = true }, // 7
        .{ .shift = true, .alt = true, .ctrl = true }, // 8
        .{ .meta = true }, // 9
    };
    for (finals, keys) |fin, k| {
        for (want, 2..) |m, param| {
            var buf: [16]u8 = undefined;
            const seq = try std.fmt.bufPrint(&buf, "\x1b[1;{d}{c}", .{ param, fin });
            const c = try chordOf(seq);
            try testing.expectEqual(k, c.key);
            try testing.expectEqual(m, c.mods);
        }
    }
}

test "Decoder: Home/End, PgUp/PgDn and the `~` keys carry their modifiers; F-keys too" {
    const c1 = try chordOf("\x1b[1;5H");
    try testing.expectEqual(key_mod.Key.home, c1.key);
    try testing.expectEqual(M{ .ctrl = true }, c1.mods);
    try testing.expectEqual(key_mod.Key.end, (try chordOf("\x1b[1;2F")).key);
    const pu = try chordOf("\x1b[5;3~");
    try testing.expectEqual(key_mod.Key.page_up, pu.key);
    try testing.expectEqual(M{ .alt = true }, pu.mods);
    const pd = try chordOf("\x1b[6;4~");
    try testing.expectEqual(key_mod.Key.page_down, pd.key);
    try testing.expectEqual(M{ .shift = true, .alt = true }, pd.mods);
    try testing.expectEqual(key_mod.Key.delete, (try chordOf("\x1b[3;5~")).key);
    try testing.expectEqual(key_mod.Key.insert, (try chordOf("\x1b[2;2~")).key);
    try testing.expectEqual(key_mod.Key.home, (try chordOf("\x1b[1;6~")).key);
    try testing.expectEqual(key_mod.Key.end, (try chordOf("\x1b[4;5~")).key);
    try testing.expectEqual(key_mod.Key.f5, (try chordOf("\x1b[15;5~")).key);
    try testing.expectEqual(key_mod.Key.f12, (try chordOf("\x1b[24;8~")).key);
    try testing.expectEqual(M{ .shift = true, .alt = true, .ctrl = true }, (try chordOf("\x1b[24;8~")).mods);
    try testing.expectEqual(key_mod.Key.f1, (try chordOf("\x1b[1;5P")).key);
    try testing.expectEqual(key_mod.Key.f4, (try chordOf("\x1b[1;2S")).key);
    // An unknown `~` number stays swallowed even with modifiers.
    var d = Decoder{};
    try testing.expect(feedAll(&d, "\x1b[99;5~") == .pending);
}

test "Decoder: SS3 keys carry the modifier when the terminal sends it (`ESC O 5 C`, `ESC O 1 ; 5 C`); plain SS3 is unchanged" {
    const a = try chordOf("\x1bO5C");
    try testing.expectEqual(key_mod.Key.arrow_right, a.key);
    try testing.expectEqual(M{ .ctrl = true }, a.mods);
    try testing.expectEqual(M{ .shift = true }, (try chordOf("\x1bO2P")).mods);
    try testing.expectEqual(key_mod.Key.f1, (try chordOf("\x1bO2P")).key);
    try testing.expectEqual(key_mod.Key.arrow_up, (try chordOf("\x1bO1;3A")).key);
    var d = Decoder{};
    try testing.expectEqual(Ks.key(.arrow_up), feedAll(&d, "\x1bOA").keystroke);
    try testing.expectEqual(Ks.key(.f1), feedAll(&d, "\x1bOP").keystroke);
}

test "Decoder: ESC + byte is Alt + that key; the lone-ESC and ESC ESC disambiguation is untouched" {
    const x = try chordOf("\x1bx");
    try testing.expectEqual(key_mod.Key.x, x.key);
    try testing.expectEqual(M{ .alt = true }, x.mods);
    try testing.expectEqual(M{ .alt = true, .shift = true }, (try chordOf("\x1bX")).mods);
    try testing.expectEqual(key_mod.Key.digit7, (try chordOf("\x1b7")).key);
    try testing.expectEqual(key_mod.Key.digit1, (try chordOf("\x1b!")).key);
    try testing.expectEqual(key_mod.Key.slash, (try chordOf("\x1b/")).key);
    try testing.expectEqual(key_mod.Key.space, (try chordOf("\x1b ")).key);
    try testing.expectEqual(key_mod.Key.enter, (try chordOf("\x1b\r")).key);
    try testing.expectEqual(key_mod.Key.backspace, (try chordOf("\x1b\x7f")).key);
    const ca = try chordOf("\x1b\x03"); // Ctrl+Alt+C
    try testing.expectEqual(key_mod.Key.c, ca.key);
    try testing.expectEqual(M{ .alt = true, .ctrl = true }, ca.mods);
    // A lone ESC still waits for idle and resolves to Escape; ESC ESC is Escape + a fresh ESC.
    var d = Decoder{};
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(Ks.key(.escape), d.flush().?);
    _ = d.feed(0x1b);
    try testing.expectEqual(Decoder.Result{ .keystroke = Ks.key(.escape) }, d.feed(0x1b));
    try testing.expectEqual(@as(?u8, 0x1b), d.takeRedo());
}

test "Decoder: unmodified keys are chords with no modifiers; `;1` (no modifier) adds none" {
    var d = Decoder{};
    try testing.expectEqual(Ks.key(.arrow_up), feedAll(&d, "\x1b[A").keystroke);
    try testing.expectEqual(Ks.key(.arrow_left), feedAll(&d, "\x1b[D").keystroke);
    try testing.expectEqual(Ks.key(.page_up), feedAll(&d, "\x1b[5~").keystroke);
    try testing.expectEqual(Ks.key(.page_down), feedAll(&d, "\x1b[6~").keystroke);
    try testing.expectEqual(Ks.with(.tab, .{ .shift = true }), feedAll(&d, "\x1b[Z").keystroke);
    try testing.expectEqual(Ks.key(.context_menu), feedAll(&d, "\x1b[29~").keystroke);
    try testing.expectEqual(Ks.with(.f10, .{ .shift = true }), feedAll(&d, "\x1b[21;2~").keystroke);
    try testing.expectEqual(Ks.key(.arrow_up), feedAll(&d, "\x1b[1;1A").keystroke);
    try testing.expectEqual(Ks.key(.home), feedAll(&d, "\x1b[H").keystroke);
    try testing.expectEqual(Ks.key(.delete), feedAll(&d, "\x1b[3~").keystroke);
    try testing.expectEqual(Ks.char('a'), feedAll(&d, "a").keystroke);
    try testing.expectEqual(Ks.with(.c, .{ .ctrl = true }), feedAll(&d, "\x03").keystroke);
}

test "winKeySeq: console key records become the VT bytes the decoder reads as the same chord a POSIX terminal sends" {
    var buf: [win_key_seq_max]u8 = undefined;
    const SHIFT: u32 = 0x10;
    const LCTRL: u32 = 0x8;
    const LALT: u32 = 0x2;
    const RALT: u32 = 0x1;
    // Ctrl+Right, Shift+Left, Ctrl+Shift+Up, Alt+Down.
    try testing.expectEqualStrings("\x1b[1;5C", winKeySeq(0x27, LCTRL, 0, &buf));
    try testing.expectEqualStrings("\x1b[1;2D", winKeySeq(0x25, SHIFT, 0, &buf));
    try testing.expectEqualStrings("\x1b[1;6A", winKeySeq(0x26, SHIFT | LCTRL, 0, &buf));
    try testing.expectEqualStrings("\x1b[1;3B", winKeySeq(0x28, LALT, 0, &buf));
    // Delete, PgUp, F5 with modifiers; Home.
    try testing.expectEqualStrings("\x1b[3;5~", winKeySeq(0x2E, LCTRL, 0, &buf));
    try testing.expectEqualStrings("\x1b[5;2~", winKeySeq(0x21, SHIFT, 0, &buf));
    try testing.expectEqualStrings("\x1b[15;7~", winKeySeq(0x74, LCTRL | LALT, 0, &buf));
    try testing.expectEqualStrings("\x1b[1;5H", winKeySeq(0x24, LCTRL, 0, &buf));
    try testing.expectEqualStrings("\x1b[1;5P", winKeySeq(0x70, LCTRL, 0, &buf));
    // Unmodified: every sequence key as its plain sequence; a plain letter is none (the caller reads uChar).
    try testing.expectEqualStrings("\x1b[A", winKeySeq(0x26, 0, 0, &buf));
    try testing.expectEqualStrings("\x1b[5~", winKeySeq(0x21, 0, 0, &buf));
    try testing.expectEqualStrings("\x1b[6~", winKeySeq(0x22, 0, 0, &buf));
    try testing.expectEqualStrings("\x1b[H", winKeySeq(0x24, 0, 0, &buf));
    try testing.expectEqualStrings("\x1b[3~", winKeySeq(0x2E, 0, 0, &buf));
    try testing.expectEqual(@as(usize, 0), winKeySeq(0x41, 0, 'a', &buf).len); // a plain letter: the caller reads uChar
    // Alt + a character is ESC + the byte; AltGr (Right-Alt + Left-Ctrl) is not Alt.
    try testing.expectEqualStrings("\x1bx", winKeySeq(0x58, LALT, 'x', &buf));
    try testing.expectEqualStrings("\x1b\x03", winKeySeq(0x43, LALT | LCTRL, 3, &buf));
    try testing.expectEqualStrings("@", winKeySeq(0x51, RALT | LCTRL, '@', &buf));
    // Ctrl+Alt layout characters (German AltGr+Q is '@' with Left-Ctrl + Left-Alt) are typed, not dropped.
    try testing.expectEqualStrings("@", winKeySeq(0x51, LCTRL | LALT, '@', &buf));
    try testing.expectEqualStrings("{", winKeySeq(0x37, LCTRL | LALT, '{', &buf));
    try testing.expectEqualStrings("\\", winKeySeq(0xDB, LCTRL | LALT, '\\', &buf));
    // Alt+[ and Alt+Shift+O are not the CSI/SS3 openers: the real chord, through CSI-u.
    try testing.expectEqualStrings("\x1b[91;3u", winKeySeq(0xDB, LALT, '[', &buf));
    try testing.expectEqualStrings("\x1b[111;4u", winKeySeq(0x4F, LALT | SHIFT, 'O', &buf));
    // End to end: the decoder reads each as the same chord the POSIX bytes give.
    var d = Decoder{};
    const ab = feedAll(&d, winKeySeq(0xDB, LALT, '[', &buf)).keystroke.chord;
    try testing.expectEqual(key_mod.Key.bracket_left, ab.key);
    try testing.expectEqual(M{ .alt = true }, ab.mods);
    const ao = feedAll(&d, winKeySeq(0x4F, LALT | SHIFT, 'O', &buf)).keystroke.chord;
    try testing.expectEqual(key_mod.Key.o, ao.key);
    try testing.expectEqual(M{ .shift = true, .alt = true }, ao.mods);
    // A POSIX terminal sending the same CSI-u forms decodes identically.
    try testing.expectEqual(key_mod.Key.bracket_left, feedAll(&d, "\x1b[91;3u").keystroke.chord.key);
    try testing.expectEqual(M{ .shift = true, .alt = true }, feedAll(&d, "\x1b[111;4u").keystroke.chord.mods);
    try testing.expectEqual(M{ .shift = true, .alt = true }, feedAll(&d, "\x1b[79;4u").keystroke.chord.mods);
    try testing.expect(feedAll(&d, "\x1b[91u") == .pending); // unmodified CSI-u: unmodeled, swallowed
    const r = feedAll(&d, winKeySeq(0x27, LCTRL | SHIFT, 0, &buf)).keystroke.chord;
    try testing.expectEqual(key_mod.Key.arrow_right, r.key);
    try testing.expectEqual(M{ .shift = true, .ctrl = true }, r.mods);
    const al = feedAll(&d, winKeySeq(0x58, LALT, 'x', &buf)).keystroke.chord;
    try testing.expectEqual(key_mod.Key.x, al.key);
    try testing.expectEqual(M{ .alt = true }, al.mods);
    // Every modifier set on every sequence key survives the round trip with the modifier it was sent with.
    const vks = [_]struct { vk: u16, key: key_mod.Key }{
        .{ .vk = 0x26, .key = .arrow_up },    .{ .vk = 0x28, .key = .arrow_down }, .{ .vk = 0x25, .key = .arrow_left },
        .{ .vk = 0x27, .key = .arrow_right }, .{ .vk = 0x24, .key = .home },       .{ .vk = 0x23, .key = .end },
        .{ .vk = 0x21, .key = .page_up },     .{ .vk = 0x22, .key = .page_down },  .{ .vk = 0x2D, .key = .insert },
        .{ .vk = 0x2E, .key = .delete },      .{ .vk = 0x70, .key = .f1 },         .{ .vk = 0x73, .key = .f4 },
        .{ .vk = 0x74, .key = .f5 },          .{ .vk = 0x7B, .key = .f12 },
    };
    for (vks) |e| {
        for (1..8) |bits| {
            const st: u32 = (if (bits & 1 != 0) SHIFT else 0) | (if (bits & 2 != 0) LALT else 0) | (if (bits & 4 != 0) LCTRL else 0);
            const c = feedAll(&d, winKeySeq(e.vk, st, 0, &buf)).keystroke.chord;
            try testing.expectEqual(e.key, c.key);
            try testing.expectEqual(M{ .shift = bits & 1 != 0, .alt = bits & 2 != 0, .ctrl = bits & 4 != 0 }, c.mods);
        }
    }
}

test "Decoder: unmodified named keys" {
    const cases = [_]struct { seq: []const u8, key: key_mod.Key }{
        .{ .seq = "\x1b[H", .key = .home },
        .{ .seq = "\x1b[F", .key = .end },
        .{ .seq = "\x1b[1~", .key = .home },
        .{ .seq = "\x1b[4~", .key = .end },
        .{ .seq = "\x1b[2~", .key = .insert },
        .{ .seq = "\x1b[3~", .key = .delete },
        .{ .seq = "\x1bOP", .key = .f1 },
        .{ .seq = "\x1b[15~", .key = .f5 },
        .{ .seq = "\x1b[24~", .key = .f12 },
    };
    for (cases) |c| {
        var d = Decoder{};
        try testing.expectEqual(Ks.key(c.key), feedAll(&d, c.seq).keystroke);
    }
}

test "Decoder: C0 bytes are chords, never text" {
    const cases = [_]struct { b: u8, ks: Ks }{
        .{ .b = '\r', .ks = Ks.key(.enter) },
        .{ .b = '\n', .ks = Ks.key(.enter) },
        .{ .b = '\t', .ks = Ks.key(.tab) },
        .{ .b = 0x7f, .ks = Ks.key(.backspace) },
        .{ .b = 0x08, .ks = Ks.key(.backspace) },
        .{ .b = 0x03, .ks = Ks.with(.c, .{ .ctrl = true }) },
        .{ .b = 0x19, .ks = Ks.with(.y, .{ .ctrl = true }) }, // not a tab
        .{ .b = 0x00, .ks = Ks.with(.space, .{ .ctrl = true }) },
    };
    for (cases) |c| {
        var d = Decoder{};
        try testing.expectEqual(Ks{ .chord = c.ks.chord }, d.feed(c.b).keystroke);
    }
}

test "Decoder: a PUA scalar is text; a C1 scalar is dropped" {
    var d = Decoder{};
    try testing.expectEqual(@as(u21, 0xF002), feedAll(&d, "\xEF\x80\x82").keystroke.text);
    try testing.expect(feedAll(&d, "\xC2\x85") == .pending);
    try testing.expectEqual(Ks.char('x'), d.feed('x').keystroke); // not wedged
}

test "winKeySeq + Decoder round trip: unmodified sequence keys" {
    const cases = [_]struct { vk: u16, key: key_mod.Key }{
        .{ .vk = 0x24, .key = .home },   .{ .vk = 0x23, .key = .end },
        .{ .vk = 0x2D, .key = .insert }, .{ .vk = 0x2E, .key = .delete },
        .{ .vk = 0x70, .key = .f1 },     .{ .vk = 0x74, .key = .f5 },
        .{ .vk = 0x7B, .key = .f12 },
    };
    var buf: [win_key_seq_max]u8 = undefined;
    for (cases) |c| {
        var d = Decoder{};
        try testing.expectEqual(Ks.key(c.key), feedAll(&d, winKeySeq(c.vk, 0, 0, &buf)).keystroke);
    }
}
