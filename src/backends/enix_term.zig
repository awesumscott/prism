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

const Control = core.Control;
const Surface = core.Surface;
const layout = core.layout;
const AnsiBuf = render.AnsiBuf;
const diffToAnsi = render.diffToAnsi;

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
    // wire (wire/display.zig WIN_SEM lockstep mapping) uses for PgUp/PgDn.
    pub const pgup: u21 = 0xF00C;
    pub const pgdn: u21 = 0xF00D;
    pub const esc: u21 = 0x1B;
};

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
pub const Decoder = struct {
    state: enum { ground, esc, csi, utf8 } = .ground,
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

    pub const Result = union(enum) {
        key: u21,
        pending: void,
    };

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
                    return .pending;
                }
                // ESC followed by an ordinary byte: a lone Escape, and `b` is a fresh ground byte. We can
                // only surface one key per feed, so resolve the Escape now and re-feed `b` next call would
                // drop it — instead, the common consumer treats Escape as quit, so emitting Escape here and
                // discarding the trailing byte is acceptable for an Alt-combo we don't model. Reset first.
                self.state = .ground;
                return .{ .key = Key.esc };
            },
            .csi => {
                // Accumulate CSI parameter bytes (digits; ';'/'<'/etc. invalidate) until the final
                // byte (0x40..0x7e).
                if (b >= 0x30 and b <= 0x3f) {
                    if (self.csi_param) |v| {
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
                    // The `~`-terminated family (the kernel's own emissions — src/kernel/drivers/input/input.zig):
                    // PgUp = `ESC[5~`, PgDn = `ESC[6~`. Matched by parameter VALUE (see csi_param).
                    '~' => switch (self.csi_param orelse 0) {
                        5 => .{ .key = Key.pgup },
                        6 => .{ .key = Key.pgdn },
                        else => .pending, // Home/End/Del/F-keys: consumed, yields nothing (unmodeled)
                    },
                    else => .pending, // an unmodeled final: consumed, yields nothing
                };
            },
        }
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

    var delta = AnsiBuf{};
    diffToAnsi(front, back, &delta);
    io.write(io.ctx, delta.slice());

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
    try testing.expect(std.mem.indexOf(u8, cap.slice(), "\x1b[2J") != null);
    try testing.expect(std.mem.indexOf(u8, cap.slice(), "h") != null);
    try testing.expect(std.mem.indexOf(u8, cap.slice(), "i") != null);
    try testing.expect(!force_full); // cleared after the first present

    // A second present with the SAME tree: identical frame ⇒ no clear, an empty delta (diff finds
    // nothing). Proves the in-place loop is a true diff, not a re-blit.
    cap.len = 0;
    present(io, root, &front, &back, &force_full);
    try testing.expect(std.mem.indexOf(u8, cap.slice(), "\x1b[2J") == null);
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
