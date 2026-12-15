//! The ANSI-diff compositor — diff a freshly-rendered Surface against the previously-presented one and
//! emit ONLY the changed cells (cursor-move + SGR-on-change + cluster bytes): the "minimal delta" half
//! of the render loop. Writer-API-free (builds on `core.FixedBuf`) to stay robust across std churn. A
//! run-length / adjacency optimization (drop the cursor-move when the prior emitted cell was adjacent)
//! is later.
//!
//! The delta buffer is fixed-size and allocator-free (the freestanding Enix build uses this file), so a
//! frame larger than one buffer is emitted as several chunks: `diffChunk` is resumable and `diffPresent`
//! drives it, writing every chunk. A host must present through `diffPresent` (or loop `diffChunk`)
//! before adopting a frame as the on-screen baseline — a cell that was dropped is never repainted.

const std = @import("std");
const core = @import("../core/core.zig");
const Surface = core.Surface;
const Color = core.Color;
const FixedBuf = core.FixedBuf;
const framebuffer = @import("framebuffer.zig");

const ESC = "\x1b";

/// `.default` and every host role that IS the terminal's default colour (`sys_border`, `sys_bg`, `sys_fg`).
fn isTerminalDefault(c: Color) bool {
    return c == .default or (framebuffer.terminalRole(c) orelse c) == .default;
}

fn sgrCode(c: Color) u16 {
    // 9 = 39 / 49, the terminal's default foreground / background.
    return if (isTerminalDefault(c)) 9 else framebuffer.paletteIndex(c, false);
}

/// A fixed-capacity ANSI delta buffer over a `FixedBuf` (one chunk of a diff; a frame that needs more
/// is split by `diffChunk`). `changed` is the count of cells the diff emitted into it.
pub const AnsiBuf = struct {
    buf: FixedBuf(8192) = .{},
    changed: usize = 0,

    pub fn put(self: *AnsiBuf, s: []const u8) void {
        self.buf.put(s);
    }
    fn num(self: *AnsiBuf, v: u16) void {
        self.buf.putNum(v);
    }
    pub fn slice(self: *const AnsiBuf) []const u8 {
        return self.buf.slice();
    }
};

/// The end-of-chunk reset: default foreground AND background, so a styled last cell never bleeds into
/// whatever the host writes next (a `ESC[2J` clear fills with the current background).
const RESET = ESC ++ "[39;49m";

/// Worst-case bytes one changed cell appends, from the emitter's parts: `ESC[row;colH` (2 + 5 digits + 1 +
/// 5 digits + 1), an fg and a bg SGR (`ESC[3<n>m`: ESC [ 3 n m = 5 each), an underline switch
/// (`ESC[24m` = 5) and its chunk-end close (5), the cluster, plus the chunk's closing `RESET`, which must
/// always still fit.
const CELL_RESERVE = (2 + 5 + 1 + 5 + 1) + 2 * (3 + 1 + 1) + 2 * 5 + core.MAX_CLUSTER_BYTES + RESET.len;

/// `diffChunk`/`diffToAnsi`/`diffPresent` compare cell for cell, so both surfaces must have the same
/// dimensions; anything else is refused rather than diffed against blanks (a smaller baseline would
/// silently repaint the whole frame).
pub const DiffError = error{DimensionMismatch};

/// Where a chunked diff resumes: the linear cell index (`y * w + x`) of the next cell to examine.
pub const DiffCursor = struct { next: usize = 0 };

/// Append the minimal ANSI delta turning `old` into `new` (same dimensions, else `error.DimensionMismatch`) into `out`, starting at
/// `cur`, and stop BEFORE a cell whose bytes would not fit whole (a cell is emitted entirely or not at
/// all). Returns true when the whole frame has been examined; false means `out` is full and the caller
/// must present it, then call again with a fresh buffer and the same cursor. Cursor moves are
/// `ESC[row;colH` (1-based); a foreground SGR (`ESC[3Nm`, 39 = default) and a background SGR (`ESC[4Nm`,
/// 49 = default) are each emitted at a chunk's first cell and on change. A chunk that emitted any cell
/// ends with `ESC[39;49m`, so every chunk leaves the terminal at default colours.
pub fn diffChunk(old: *const Surface, new: *const Surface, out: *AnsiBuf, cur: *DiffCursor) DiffError!bool {
    if (old.w != new.w or old.h != new.h) return error.DimensionMismatch;
    var cur_fg: ?Color = null;
    var cur_bg: ?Color = null;
    var cur_ul = false;
    const total = @as(usize, new.w) * new.h;
    while (cur.next < total) : (cur.next += 1) {
        const y: u16 = @intCast(cur.next / new.w);
        const x: u16 = @intCast(cur.next % new.w);
        const nc = new.at(x, y);
        if (std.meta.eql(old.at(x, y), nc)) continue;
        if (nc.cont) continue; // a wide glyph's right half — emitted with the cell to its left
        if (out.buf.bytes.len - out.buf.len < CELL_RESERVE) {
            if (cur_ul) out.put(ESC ++ "[24m");
            if (cur_fg != null) out.put(RESET);
            return false;
        }
        out.put(ESC ++ "[");
        out.num(y + 1);
        out.put(";");
        out.num(x + 1);
        out.put("H");
        if (cur_fg == null or cur_fg.? != nc.fg) {
            out.put(ESC ++ "[3");
            out.num(sgrCode(nc.fg));
            out.put("m");
            cur_fg = nc.fg;
        }
        if (cur_bg == null or cur_bg.? != nc.bg) {
            out.put(ESC ++ "[4");
            out.num(sgrCode(nc.bg));
            out.put("m");
            cur_bg = nc.bg;
        }
        if (cur_ul != nc.underline) {
            out.put(if (nc.underline) ESC ++ "[4m" else ESC ++ "[24m");
            cur_ul = nc.underline;
        }
        // The cluster's UTF-8 (the terminal advances the cursor by its width); a control cell (ESC, CSI,
        // C1) is masked to '?' so surface content can never inject terminal commands.
        out.put(if (nc.isControl()) "?" else nc.glyph());
        out.changed += 1;
    }
    if (cur_ul) out.put(ESC ++ "[24m");
    if (cur_fg != null) out.put(RESET);
    return true;
}

/// Single-buffer diff: `diffChunk` from the top. Returns false if the frame did not fit in `out` (the
/// buffer then holds only a prefix; the remaining cells were NOT emitted, so the frame is not presented).
/// Hosts present through `diffPresent`, which never loses cells.
pub fn diffToAnsi(old: *const Surface, new: *const Surface, out: *AnsiBuf) DiffError!bool {
    var cur = DiffCursor{};
    return diffChunk(old, new, out, &cur);
}

/// Diff `old` -> `new` and hand every byte to `write(ctx, bytes)`, in as many `AnsiBuf`-sized chunks as
/// the frame needs. On return every changed cell has been written, so the caller may adopt `new` as the
/// on-screen baseline. Allocator-free (one stack `AnsiBuf`), so it is freestanding-safe.
pub fn diffPresent(old: *const Surface, new: *const Surface, ctx: anytype, comptime write: fn (@TypeOf(ctx), []const u8) void) DiffError!void {
    var cur = DiffCursor{};
    var first = true;
    while (true) {
        var delta = AnsiBuf{};
        const done = try diffChunk(old, new, &delta, &cur);
        // The first write is unconditional (an unchanged frame still calls the sink once, empty — hosts
        // count presents); later chunks are never empty.
        if (first or delta.buf.len > 0) write(ctx, delta.slice());
        first = false;
        if (done) return;
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "sgrCode and paletteIndex agree for every non-default colour (one ANSI order)" {
    inline for (@typeInfo(Color).@"enum".field_names) |name| {
        const c = @field(Color, name);
        if (isTerminalDefault(c)) {
            try testing.expectEqual(@as(u16, 9), sgrCode(c));
        } else {
            try testing.expectEqual(@as(u16, framebuffer.paletteIndex(c, false)), sgrCode(c));
            try testing.expectEqual(@as(u16, framebuffer.paletteIndex(c, true)), sgrCode(c));
        }
    }
    // the host's bg / fg roles are the terminal's defaults (SGR 49 / 39)
    try testing.expectEqual(@as(u16, 9), sgrCode(.sys_bg));
    try testing.expectEqual(@as(u16, 9), sgrCode(.sys_fg));
    // the ANSI SGR digits themselves: 30 black, 31 red, ... 37 white
    try testing.expectEqual(@as(u16, 1), sgrCode(.red));
    try testing.expectEqual(@as(u16, 3), sgrCode(.yellow));
    try testing.expectEqual(@as(u16, 7), sgrCode(.white));
}

test "diffToAnsi: emits only the changed cells; identical frames emit nothing" {
    var a = try Surface.init(testing.allocator, 4, 1);
    defer a.deinit(testing.allocator);
    var b = try Surface.init(testing.allocator, 4, 1);
    defer b.deinit(testing.allocator);
    var out = AnsiBuf{};
    try testing.expect(try diffToAnsi(&a, &b, &out)); // identical ⇒ nothing
    try testing.expectEqual(@as(usize, 0), out.changed);
    try testing.expectEqual(@as(usize, 0), out.slice().len);
    // change one cell
    b.putCluster(2, 0, "Z", 1, .red, .default);
    out = AnsiBuf{};
    try testing.expect(try diffToAnsi(&a, &b, &out));
    try testing.expectEqual(@as(usize, 1), out.changed);
    // cursor move to row1/col3 (1-based), red foreground (SGR 31), the rune
    try testing.expect(std.mem.find(u8, out.slice(), ESC ++ "[1;3H") != null);
    try testing.expect(std.mem.find(u8, out.slice(), ESC ++ "[31m") != null);
    try testing.expect(std.mem.find(u8, out.slice(), "Z") != null);
}

test "diffToAnsi: a non-default background is emitted (ESC[4Nm); default is 49; bg only on first cell and on change; frame resets fg+bg (01M9422ZT)" {
    var a = try Surface.init(testing.allocator, 6, 1);
    defer a.deinit(testing.allocator);
    var b = try Surface.init(testing.allocator, 6, 1);
    defer b.deinit(testing.allocator);
    // black ink over a green fill (a focused selected row), two cells; then a default-bg cell; then the
    // same green fill again.
    b.putCluster(0, 0, "A", 1, .black, .green);
    b.putCluster(1, 0, "B", 1, .black, .green);
    b.putCluster(2, 0, "C", 1, .black, .default);
    b.putCluster(3, 0, "D", 1, .black, .green);
    var out = AnsiBuf{};
    try testing.expect(try diffToAnsi(&a, &b, &out));
    // One fg (30) at the chunk's first cell only; bg 42 on the first cell, 49 on change to default, 42 on change back.
    try testing.expectEqualStrings(
        ESC ++ "[1;1H" ++ ESC ++ "[30m" ++ ESC ++ "[42mA" ++
            ESC ++ "[1;2HB" ++
            ESC ++ "[1;3H" ++ ESC ++ "[49mC" ++
            ESC ++ "[1;4H" ++ ESC ++ "[42mD" ++
            ESC ++ "[39;49m",
        out.slice(),
    );
    // A bg-only change is a changed cell (the dirty check covers bg).
    var c = try Surface.init(testing.allocator, 6, 1);
    defer c.deinit(testing.allocator);
    c.putCluster(0, 0, " ", 1, .default, .red);
    out = AnsiBuf{};
    try testing.expect(try diffToAnsi(&a, &c, &out));
    try testing.expectEqual(@as(usize, 1), out.changed);
    try testing.expect(std.mem.find(u8, out.slice(), ESC ++ "[41m") != null);
}

test "diffPresent: every chunk of a multi-chunk frame ends at default fg+bg and leads with its own colours (01M9422ZT)" {
    const W = 120;
    const H = 30;
    var blank = try Surface.init(testing.allocator, W, H);
    defer blank.deinit(testing.allocator);
    var full = try Surface.init(testing.allocator, W, H);
    defer full.deinit(testing.allocator);
    var y: u16 = 0;
    while (y < H) : (y += 1) {
        var x: u16 = 0;
        while (x < W) : (x += 1) full.putCluster(x, y, "\u{2588}", 1, .red, .blue);
    }
    const Chunks = struct {
        n: usize = 0,
        ok: bool = true,
        fn write(self: *@This(), bytes: []const u8) void {
            self.n += 1;
            if (!std.mem.endsWith(u8, bytes, ESC ++ "[39;49m")) self.ok = false;
            // the chunk is self-contained: it sets its own bg before the first glyph
            const first_glyph = std.mem.find(u8, bytes, "\u{2588}") orelse return;
            if (std.mem.find(u8, bytes[0..first_glyph], ESC ++ "[44m") == null) self.ok = false;
        }
    };
    var ch = Chunks{};
    try diffPresent(&blank, &full, &ch, Chunks.write);
    try testing.expect(ch.n > 1);
    try testing.expect(ch.ok);
}

test "diffToAnsi: an unchanged frame emits no bytes at all (no stray reset)" {
    var a = try Surface.init(testing.allocator, 3, 1);
    defer a.deinit(testing.allocator);
    var b = try Surface.init(testing.allocator, 3, 1);
    defer b.deinit(testing.allocator);
    var out = AnsiBuf{};
    try testing.expect(try diffToAnsi(&a, &b, &out));
    try testing.expectEqual(@as(usize, 0), out.slice().len);
}

const Collect = struct {
    list: std.ArrayList(u8) = .empty,
    chunks: usize = 0,
    fn write(self: *Collect, bytes: []const u8) void {
        self.list.appendSlice(testing.allocator, bytes) catch @panic("oom");
        self.chunks += 1;
    }
};

test "diffPresent: a frame larger than AnsiBuf is emitted whole across several chunks" {
    const W = 120;
    const H = 30;
    var blank = try Surface.init(testing.allocator, W, H);
    defer blank.deinit(testing.allocator);
    var full = try Surface.init(testing.allocator, W, H);
    defer full.deinit(testing.allocator);
    var y: u16 = 0;
    while (y < H) : (y += 1) {
        var x: u16 = 0;
        while (x < W) : (x += 1) full.putCluster(x, y, "\u{2588}", 1, if (x % 2 == 0) .red else .green, .default);
    }
    // The single-buffer form reports the overflow instead of hiding it.
    var one = AnsiBuf{};
    try testing.expect(!try diffToAnsi(&blank, &full, &one));
    try testing.expect(one.changed < W * H);

    var got = Collect{};
    defer got.list.deinit(testing.allocator);
    try diffPresent(&blank, &full, &got, Collect.write);
    try testing.expect(got.chunks > 1);
    try testing.expect(got.list.items.len > 8192);
    // Every cell's cursor-move + glyph is in the concatenated stream.
    try testing.expectEqual(@as(usize, W * H), std.mem.count(u8, got.list.items, "\u{2588}"));
    try testing.expect(std.mem.find(u8, got.list.items, ESC ++ "[30;120H") != null);
    try testing.expect(std.mem.find(u8, got.list.items, ESC ++ "[1;1H") != null);
}

test "diffChunk: a baseline of different dimensions is an explicit error, not a diff against blanks" {
    var small = try Surface.init(testing.allocator, 2, 1);
    defer small.deinit(testing.allocator);
    var big = try Surface.init(testing.allocator, 4, 2);
    defer big.deinit(testing.allocator);
    var out = AnsiBuf{};
    try testing.expectError(error.DimensionMismatch, diffToAnsi(&small, &big, &out));
    try testing.expectError(error.DimensionMismatch, diffToAnsi(&big, &small, &out));
    var cur = DiffCursor{};
    try testing.expectError(error.DimensionMismatch, diffChunk(&small, &big, &out, &cur));
}

test "diffChunk: a control-byte cell is masked to '?' (ESC, DEL, C1 CSI never reach the terminal)" {
    const old = try Surface.init(testing.allocator, 3, 1);
    defer testing.allocator.free(old.cells);
    var new = try Surface.init(testing.allocator, 3, 1);
    defer new.deinit(testing.allocator);
    new.putCluster(0, 0, "\x1b", 0, .default, .default);
    new.putCluster(1, 0, "\x7f", 0, .default, .default);
    new.putCluster(2, 0, "\u{9b}", 0, .default, .default);
    var out = AnsiBuf{};
    try testing.expect(try diffToAnsi(&old, &new, &out));
    try testing.expectEqual(@as(usize, 3), out.changed);
    try testing.expectEqual(@as(?usize, null), std.mem.findScalar(u8, out.slice()[0..], 0x7f));
    try testing.expectEqual(@as(?usize, null), std.mem.find(u8, out.slice(), "\xc2\x9b"));
    try testing.expectEqualStrings(
        ESC ++ "[1;1H" ++ ESC ++ "[39m" ++ ESC ++ "[49m?" ++ ESC ++ "[1;2H?" ++ ESC ++ "[1;3H?" ++ ESC ++ "[39;49m",
        out.slice(),
    );
}

test "an underlined cell is written between ESC[4m and ESC[24m, and the chunk ends not underlined" {
    var old = try Surface.init(std.testing.allocator, 4, 1);
    defer old.deinit(std.testing.allocator);
    var new = try Surface.init(std.testing.allocator, 4, 1);
    defer new.deinit(std.testing.allocator);
    new.putUnderlined(1, 0, "a", 1, .green, .default);
    new.putCluster(2, 0, "b", 1, .green, .default);
    var out = AnsiBuf{};
    try std.testing.expect(try diffToAnsi(&old, &new, &out));
    const s = out.slice();
    const ul = std.mem.indexOf(u8, s, ESC ++ "[4m").?;
    const off = std.mem.indexOf(u8, s, ESC ++ "[24m").?;
    try std.testing.expect(ul < std.mem.indexOf(u8, s, "a").?);
    try std.testing.expect(std.mem.indexOf(u8, s, "a").? < off);
    try std.testing.expect(off < std.mem.indexOf(u8, s, "b").?);
}

test "diffChunk: a worst-case cell emitted with exactly CELL_RESERVE free still fits its underline-off and the closing reset" {
    // Column 20000 (5 digits), a 16-byte cluster, fg and bg both changing, underline switching on: the
    // longest cell a realistic surface produces, with only the reserve left in the buffer.
    var old = try Surface.init(testing.allocator, 20000, 1);
    defer old.deinit(testing.allocator);
    var new = try Surface.init(testing.allocator, 20000, 1);
    defer new.deinit(testing.allocator);
    new.cells[19999] = .{ .fg = .red, .bg = .blue, .underline = true, .len = core.MAX_CLUSTER_BYTES };
    @memset(new.cells[19999].bytes[0..], 'x');
    var out = AnsiBuf{};
    out.buf.len = out.buf.bytes.len - CELL_RESERVE;
    var cur = DiffCursor{ .next = 19999 };
    try testing.expect(try diffChunk(&old, &new, &out, &cur));
    try testing.expect(!out.buf.truncated);
    try testing.expect(std.mem.endsWith(u8, out.slice(), ESC ++ "[24m" ++ RESET));
}

test "diffToAnsi: sys_* roles emit the terminal's own colours (accent yellow, danger red, hover cyan, border default, bevels white / black)" {
    var a = try Surface.init(testing.allocator, 6, 1);
    defer a.deinit(testing.allocator);
    var b = try Surface.init(testing.allocator, 6, 1);
    defer b.deinit(testing.allocator);
    b.putCluster(0, 0, "A", 1, .sys_accent, .default);
    b.putCluster(1, 0, "B", 1, .sys_danger, .default);
    b.putCluster(2, 0, "C", 1, .sys_hover, .default);
    b.putCluster(3, 0, "D", 1, .sys_border, .default);
    b.putCluster(4, 0, "E", 1, .sys_bevel_light, .default);
    b.putCluster(5, 0, "F", 1, .sys_bevel_dark, .sys_border);
    var out = AnsiBuf{};
    try testing.expect(try diffToAnsi(&a, &b, &out));
    try testing.expectEqualStrings(
        ESC ++ "[1;1H" ++ ESC ++ "[33m" ++ ESC ++ "[49mA" ++
            ESC ++ "[1;2H" ++ ESC ++ "[31mB" ++
            ESC ++ "[1;3H" ++ ESC ++ "[36mC" ++
            ESC ++ "[1;4H" ++ ESC ++ "[39mD" ++
            ESC ++ "[1;5H" ++ ESC ++ "[37mE" ++
            ESC ++ "[1;6H" ++ ESC ++ "[30m" ++ ESC ++ "[49mF" ++
            ESC ++ "[39;49m",
        out.slice(),
    );
}

test "diffToAnsi: a tree rendered under theme.system writes the default foreground and background, never a palette fill" {
    const controls = @import("../controls/controls.zig");
    var tb = controls.TextBlock.init("hi");
    var a = try Surface.init(testing.allocator, 4, 1);
    defer a.deinit(testing.allocator);
    var b = try Surface.init(testing.allocator, 4, 1);
    defer b.deinit(testing.allocator);
    b.theme = &core.theme.system;
    _ = tb.control.measure(.{ .w = 4, .h = 1 }, core.layout.cell);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 1 });
    tb.control.render(&b);
    var out = AnsiBuf{};
    try testing.expect(try diffToAnsi(&a, &b, &out));
    // Only the reset (39 / 49) and no SGR 30..37 / 40..47 colour: the terminal's own colours.
    try testing.expect(std.mem.find(u8, out.slice(), "h") != null and std.mem.find(u8, out.slice(), "i") != null);
    const bytes = out.slice();
    for (bytes, 0..) |ch, i| {
        if (ch == 0x1b and i + 3 < bytes.len and bytes[i + 1] == '[' and (bytes[i + 2] == '3' or bytes[i + 2] == '4'))
            try testing.expectEqual(@as(u8, '9'), bytes[i + 3]);
    }
}
