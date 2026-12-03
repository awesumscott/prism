//! Enix terminal backend — an in-place diff-present TUI driver for the Enix kernel console, now that
//! the console parses the ANSI cursor-addressing subset prism emits (`render/compositor.zig`
//! `diffToAnsi`: ESC[r;cH cursor, ESC[3<n>m / ESC[m SGR-fg, ESC[2J clear). It replaces prismtui's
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

const Control = core.Control;
const Surface = core.Surface;
const layout = core.layout;

/// Neutral key codes the decoder yields. Printable bytes pass through as their ASCII value (< 0x100);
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
///   - `.key` when a complete key (printable, Escape, or arrow) is decoded;
///   - `.pending` when mid-sequence (the byte was consumed, more needed);
/// A lone ESC only resolves to Escape on the NEXT non-continuation byte (or an explicit `flush`), since
/// we can't tell "ESC then nothing" from "ESC then [" without the following byte — the standard VT
/// ambiguity. `flush` resolves a dangling ESC to Escape when input is known idle.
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

    pub const Result = union(enum) {
        key: u21,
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
                if (b < 0x80) return .{ .key = b };
                // A UTF-8 lead opens a pending scalar; a stray continuation or an invalid lead
                // (C0, C1, F5..FF) is one U+FFFD.
                const lead: struct { need: u8, bits: u8, min: u21 } = switch (b) {
                    0xC2...0xDF => .{ .need = 1, .bits = b & 0x1f, .min = 0x80 },
                    0xE0...0xEF => .{ .need = 2, .bits = b & 0x0f, .min = 0x800 },
                    0xF0...0xF4 => .{ .need = 3, .bits = b & 0x07, .min = 0x10000 },
                    else => return .{ .key = replacement },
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
                    return .{ .key = replacement };
                }
                self.utf8_acc = (self.utf8_acc << 6) | (b & 0x3f);
                self.utf8_need -= 1;
                if (self.utf8_need > 0) return .pending;
                self.state = .ground;
                const cp = self.utf8_acc;
                const ok = cp >= self.utf8_min and cp <= 0x10FFFF and !(cp >= 0xD800 and cp <= 0xDFFF);
                return .{ .key = if (ok) cp else replacement };
            },
            .esc => {
                if (b == '[' or b == 'O') {
                    self.state = .csi;
                    self.csi_param = 0;
                    self.csi_first = null;
                    self.mouse_ok = self.mouse and b == '[';
                    return .pending;
                }
                // ESC followed by an ordinary byte: a lone Escape, and `b` is a fresh ground byte. We can
                // only surface one key per feed, so for an Alt-combo we don't model the Escape is emitted and
                // the trailing byte discarded. ESC followed by ESC is different: the second one OPENS the
                // next sequence (an Escape press, then a mouse report or an arrow), so it is kept via `redo`
                // and fed fresh, or the sequence's tail would arrive as printable keys.
                self.state = .ground;
                if (b == 0x1b) self.redo = b;
                return .{ .key = Key.esc };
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
                return switch (b) {
                    'A' => .{ .key = Key.up },
                    'B' => .{ .key = Key.down },
                    'C' => .{ .key = Key.right },
                    'D' => .{ .key = Key.left },
                    'Z' => .{ .key = Key.back_tab }, // CBT: the terminal's Shift-Tab
                    // The `~`-terminated family (the kernel's own emissions — src/kernel/drivers/input/input.zig):
                    // PgUp = `ESC[5~`, PgDn = `ESC[6~`. Matched by parameter VALUE (see csi_param).
                    '~' => if (self.csi_first) |first| (if (first == 21 and self.csi_param == 2)
                        Result{ .key = Key.context } // Shift+F10 (`CSI 21 ; 2 ~`); plain F10 is `CSI 21 ~`, unmodeled
                    else
                        Result.pending) else switch (self.csi_param orelse 0) {
                        5 => .{ .key = Key.pgup },
                        6 => .{ .key = Key.pgdn },
                        29 => .{ .key = Key.context }, // the Menu key
                        else => .pending, // Home/End/Del/F-keys: consumed, yields nothing (unmodeled)
                    },
                    else => .pending, // an unmodeled final: consumed, yields nothing
                };
            },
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
    pub fn flush(self: *Decoder) ?u21 {
        if (self.state == .esc) {
            self.state = .ground;
            return Key.esc;
        }
        if (self.state == .utf8) { // input went idle mid-scalar
            self.state = .ground;
            return replacement;
        }
        return null;
    }
};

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

test "Decoder: printable bytes pass through; arrows decode from ESC [ <final>" {
    var d = Decoder{};
    try testing.expectEqual(@as(u21, 'x'), d.feed('x').key);
    // Up arrow: ESC [ A
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expect(d.feed('[') == .pending);
    try testing.expectEqual(Key.up, d.feed('A').key);
    // Down / Right / Left
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expectEqual(Key.down, d.feed('B').key);
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expectEqual(Key.right, d.feed('C').key);
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expectEqual(Key.left, d.feed('D').key);
}

test "Decoder: the Menu key (CSI 29 ~) and Shift+F10 (CSI 21 ; 2 ~) are the context sentinel; plain F10 (CSI 21 ~) and other 21 ; n forms are not" {
    var d = Decoder{};
    const cases = [_]struct { seq: []const u8, want: ?u21 }{
        .{ .seq = "\x1b[29~", .want = Key.context },
        .{ .seq = "\x1b[21;2~", .want = Key.context },
        .{ .seq = "\x1b[21~", .want = null },
        .{ .seq = "\x1b[21;5~", .want = null },
        .{ .seq = "\x1b[29;2~", .want = null },
        .{ .seq = "\x1b[21;2;3~", .want = null },
        .{ .seq = "\x1b[5;2~", .want = null },
    };
    for (cases) |c| {
        var got: ?u21 = null;
        for (c.seq) |b| switch (d.feed(b)) {
            .key => |k| got = k,
            else => {},
        };
        try testing.expectEqual(c.want, got);
    }
    // The Windows console's mapping yields sequences the decoder reads as the sentinel.
    for ([_]?[]const u8{ winContextKeySeq(0x5D, 0), winContextKeySeq(0x79, 0x10) }) |seq| {
        var got: ?u21 = null;
        for (seq.?) |b| switch (d.feed(b)) {
            .key => |k| got = k,
            else => {},
        };
        try testing.expectEqual(@as(?u21, Key.context), got);
    }
    try testing.expect(winContextKeySeq(0x79, 0) == null);
    try testing.expect(winContextKeySeq(0x41, 0x10) == null);
}

test "Decoder: ESC [ Z (Shift-Tab) decodes to back-tab" {
    var d = Decoder{};
    _ = d.feed(0x1b);
    try testing.expect(d.feed('[') == .pending);
    try testing.expectEqual(Key.back_tab, d.feed('Z').key);
    try testing.expectEqual(@as(u21, 0x19), Key.back_tab);
}

test "Decoder: ESC O <final> form, parameterized CSI, and a lone ESC via flush" {
    var d = Decoder{};
    // ESC O A (application-cursor-key mode) also decodes to Up.
    _ = d.feed(0x1b);
    try testing.expect(d.feed('O') == .pending);
    try testing.expectEqual(Key.up, d.feed('A').key);
    // A parameterized CSI (ESC [ 1 ; 5 A — Ctrl-Up): params skipped, final 'A' ⇒ Up.
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expect(d.feed('1') == .pending);
    try testing.expect(d.feed(';') == .pending);
    try testing.expect(d.feed('5') == .pending);
    try testing.expectEqual(Key.up, d.feed('A').key);
    // A lone ESC with no continuation resolves to Escape only on flush.
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(Key.esc, d.flush().?);
    try testing.expect(d.flush() == null); // idempotent once resolved
}

test "Decoder: `~`-family decodes by parameter VALUE — PgUp/PgDn land; F5 (15~) is NOT PgUp; Ctrl-PgUp (5;5~) is swallowed" {
    var d = Decoder{};
    // PgUp = ESC [ 5 ~ (the kernel's own emission, src/kernel/drivers/input/input.zig).
    _ = d.feed(0x1b);
    _ = d.feed('[');
    try testing.expect(d.feed('5') == .pending);
    try testing.expectEqual(Key.pgup, d.feed('~').key);
    // PgDn = ESC [ 6 ~.
    _ = d.feed(0x1b);
    _ = d.feed('[');
    _ = d.feed('6');
    try testing.expectEqual(Key.pgdn, d.feed('~').key);
    // The trap this parse exists for: F5 = ESC [ 1 5 ~ — its LAST DIGIT is '5', but the parameter
    // VALUE is 15, so it must NOT decode as PgUp (a last-byte match would).
    _ = d.feed(0x1b);
    _ = d.feed('[');
    _ = d.feed('1');
    _ = d.feed('5');
    try testing.expect(d.feed('~') == .pending); // unmodeled: consumed, yields nothing
    // A modifier form (ESC [ 5 ; 5 ~, Ctrl-PgUp): the ';' invalidates the single-param value —
    // swallowed whole rather than misread as a bare PgUp.
    _ = d.feed(0x1b);
    _ = d.feed('[');
    _ = d.feed('5');
    _ = d.feed(';');
    _ = d.feed('5');
    try testing.expect(d.feed('~') == .pending);
    // And the decoder is back in ground: the next plain byte passes straight through.
    try testing.expectEqual(@as(u21, 'x'), d.feed('x').key);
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
    try testing.expectEqual(Decoder.Result{ .key = 0xE9 }, d.feed(0xA9));
    try testing.expectEqual(Decoder.Result.pending, d.feed(0xE3));
    try testing.expectEqual(Decoder.Result.pending, d.feed(0x81));
    try testing.expectEqual(Decoder.Result{ .key = 0x3042 }, d.feed(0x82));
    try testing.expectEqual(Decoder.Result{ .key = replacement }, d.feed(0xA9)); // lone continuation
    try testing.expectEqual(Decoder.Result{ .key = 'x' }, d.feed('x')); // not wedged
    // Broken sequence: U+FFFD now, the breaking byte handed back for re-feeding.
    try testing.expectEqual(Decoder.Result.pending, d.feed(0xC3));
    try testing.expectEqual(Decoder.Result{ .key = replacement }, d.feed('y'));
    try testing.expectEqual(@as(?u8, 'y'), d.takeRedo());
    try testing.expectEqual(@as(?u8, null), d.takeRedo());
    // Overlong (C0, E0 80 80), surrogate (ED A0 80), and a truncated scalar flushed on idle.
    try testing.expectEqual(Decoder.Result{ .key = replacement }, d.feed(0xC0));
    _ = d.feed(0xE0);
    _ = d.feed(0x80);
    try testing.expectEqual(Decoder.Result{ .key = replacement }, d.feed(0x80));
    _ = d.feed(0xED);
    _ = d.feed(0xA0);
    try testing.expectEqual(Decoder.Result{ .key = replacement }, d.feed(0x80));
    _ = d.feed(0xF0);
    try testing.expectEqual(@as(?u21, replacement), d.flush());
    try testing.expectEqual(Decoder.Result{ .key = 'z' }, d.feed('z'));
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
    try testing.expectEqual(Decoder.Result{ .key = 'x' }, d.feed('x'));
    // A report cut off by ESC: dropped, the ESC handed back to be fed, then it opens the next sequence.
    _ = feedAll(&d, "\x1b[<6");
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(@as(?u8, 0x1b), d.takeRedo());
    try testing.expectEqual(Key.up, feedAll(&d, "\x1b[A").key);
}

test "Decoder (mouse): lone Escape, Alt-key and arrows keep their meaning with mouse on; mouse off swallows a report whole" {
    var d = Decoder{ .mouse = true };
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(Key.esc, d.flush().?);
    try testing.expectEqual(Key.esc, feedAll(&d, "\x1bx").key); // Alt-x: the existing Escape-and-drop
    try testing.expectEqual(Key.up, feedAll(&d, "\x1b[A").key);
    try testing.expectEqual(Key.pgup, feedAll(&d, "\x1b[5~").key);
    try testing.expectEqual(Key.up, feedAll(&d, "\x1b[1;5A").key);
    try testing.expectEqual(Key.up, feedAll(&d, "\x1bOA").key);
    // `<` after a parameter, or after SS3, is not a mouse report.
    try testing.expect(feedAll(&d, "\x1b[1<0;1;1M") == .pending);
    try testing.expect(feedAll(&d, "\x1bO<0;1;1M") == .pending);
    // Mouse off: the same report is an unmodeled CSI, no pointer and no key.
    var off = Decoder{};
    try testing.expect(feedAll(&off, "\x1b[<0;1;1M") == .pending);
    try testing.expect(off.state == .ground);
    try testing.expectEqual(Decoder.Result{ .key = 'y' }, off.feed('y'));
}

test "Decoder: ESC ESC yields Escape and keeps the second ESC to open the next sequence (a report after an Escape is not typed as text)" {
    var d = Decoder{ .mouse = true };
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(Decoder.Result{ .key = Key.esc }, d.feed(0x1b));
    try testing.expectEqual(@as(?u8, 0x1b), d.takeRedo());
    // The kept ESC opens the report; it decodes whole instead of its tail arriving as keys.
    try testing.expect(d.feed(0x1b) == .pending);
    try testing.expectEqual(@as(?u8, null), d.takeRedo());
    const r = feedAll(&d, "[<32;5;1M");
    try testing.expect(r == .pointer);
    // An Alt-combo still drops its second byte (no redo).
    try testing.expectEqual(Key.esc, feedAll(&d, "\x1bx").key);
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
