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

const ESC = "\x1b";

fn sgrCode(c: Color) u16 {
    return switch (c) {
        .default => 9, // SGR 39 = default foreground
        .black => 0,
        .red => 1,
        .green => 2,
        .yellow => 3,
        .blue => 4,
        .magenta => 5,
        .cyan => 6,
        .white => 7,
    };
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

/// Worst-case bytes one changed cell appends: `ESC[row;colH` (<= 14) + `ESC[3<n>m` (<= 6) + the cluster.
const CELL_RESERVE = 20 + core.MAX_CLUSTER_BYTES;

/// Where a chunked diff resumes: the linear cell index (`y * w + x`) of the next cell to examine.
pub const DiffCursor = struct { next: usize = 0 };

/// Append the minimal ANSI delta turning `old` into `new` (same dimensions) into `out`, starting at
/// `cur`, and stop BEFORE a cell whose bytes would not fit whole (a cell is emitted entirely or not at
/// all). Returns true when the whole frame has been examined; false means `out` is full and the caller
/// must present it, then call again with a fresh buffer and the same cursor. Cursor moves are
/// `ESC[row;colH` (1-based); a foreground SGR is emitted at a chunk's first cell and on change.
pub fn diffChunk(old: *const Surface, new: *const Surface, out: *AnsiBuf, cur: *DiffCursor) bool {
    var cur_fg: ?Color = null;
    const total = @as(usize, new.w) * new.h;
    while (cur.next < total) : (cur.next += 1) {
        const y: u16 = @intCast(cur.next / new.w);
        const x: u16 = @intCast(cur.next % new.w);
        const nc = new.at(x, y);
        if (std.meta.eql(old.at(x, y), nc)) continue;
        if (nc.cont) continue; // a wide glyph's right half — emitted with the cell to its left
        if (out.buf.bytes.len - out.buf.len < CELL_RESERVE) return false;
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
        out.put(nc.glyph()); // the cluster's UTF-8 (the terminal advances the cursor by its width)
        out.changed += 1;
    }
    return true;
}

/// Single-buffer diff: `diffChunk` from the top. Returns false if the frame did not fit in `out` (the
/// buffer then holds only a prefix; the remaining cells were NOT emitted, so the frame is not presented).
/// Hosts present through `diffPresent`, which never loses cells.
pub fn diffToAnsi(old: *const Surface, new: *const Surface, out: *AnsiBuf) bool {
    var cur = DiffCursor{};
    return diffChunk(old, new, out, &cur);
}

/// Diff `old` -> `new` and hand every byte to `write(ctx, bytes)`, in as many `AnsiBuf`-sized chunks as
/// the frame needs. On return every changed cell has been written, so the caller may adopt `new` as the
/// on-screen baseline. Allocator-free (one stack `AnsiBuf`), so it is freestanding-safe.
pub fn diffPresent(old: *const Surface, new: *const Surface, ctx: anytype, comptime write: fn (@TypeOf(ctx), []const u8) void) void {
    var cur = DiffCursor{};
    var first = true;
    while (true) {
        var delta = AnsiBuf{};
        const done = diffChunk(old, new, &delta, &cur);
        // The first write is unconditional (an unchanged frame still calls the sink once, empty — hosts
        // count presents); later chunks are never empty.
        if (first or delta.buf.len > 0) write(ctx, delta.slice());
        first = false;
        if (done) return;
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "diffToAnsi: emits only the changed cells; identical frames emit nothing" {
    var a = try Surface.init(testing.allocator, 4, 1);
    defer a.deinit(testing.allocator);
    var b = try Surface.init(testing.allocator, 4, 1);
    defer b.deinit(testing.allocator);
    var out = AnsiBuf{};
    try testing.expect(diffToAnsi(&a, &b, &out)); // identical ⇒ nothing
    try testing.expectEqual(@as(usize, 0), out.changed);
    try testing.expectEqual(@as(usize, 0), out.slice().len);
    // change one cell
    b.putCluster(2, 0, "Z", 1, .red, .default);
    out = AnsiBuf{};
    try testing.expect(diffToAnsi(&a, &b, &out));
    try testing.expectEqual(@as(usize, 1), out.changed);
    // cursor move to row1/col3 (1-based), red foreground (SGR 31), the rune
    try testing.expect(std.mem.indexOf(u8, out.slice(), ESC ++ "[1;3H") != null);
    try testing.expect(std.mem.indexOf(u8, out.slice(), ESC ++ "[31m") != null);
    try testing.expect(std.mem.indexOf(u8, out.slice(), "Z") != null);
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
    try testing.expect(!diffToAnsi(&blank, &full, &one));
    try testing.expect(one.changed < W * H);

    var got = Collect{};
    defer got.list.deinit(testing.allocator);
    diffPresent(&blank, &full, &got, Collect.write);
    try testing.expect(got.chunks > 1);
    try testing.expect(got.list.items.len > 8192);
    // Every cell's cursor-move + glyph is in the concatenated stream.
    try testing.expectEqual(@as(usize, W * H), std.mem.count(u8, got.list.items, "\u{2588}"));
    try testing.expect(std.mem.indexOf(u8, got.list.items, ESC ++ "[30;120H") != null);
    try testing.expect(std.mem.indexOf(u8, got.list.items, ESC ++ "[1;1H") != null);
}
