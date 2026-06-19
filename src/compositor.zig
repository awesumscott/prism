//! The ANSI-diff compositor — diff a freshly-rendered Surface against the previously-presented one and
//! emit ONLY the changed cells (cursor-move + SGR-on-change + cluster bytes): the "minimal delta" half
//! of the render loop. Writer-API-free (a fixed appender) to stay robust across std churn. A run-length
//! / adjacency optimization (drop the cursor-move when the prior emitted cell was adjacent) is later.

const std = @import("std");
const core = @import("core.zig");
const Surface = core.Surface;
const Color = core.Color;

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

/// A fixed-capacity byte buffer for ANSI output (one screen's changed-cell escapes fit easily).
/// `changed` is the count of cells the diff emitted — 0 means the frames were identical. `put` is
/// public so other emitters (the semantic-tree text sink) can reuse it as a simple appender.
pub const AnsiBuf = struct {
    bytes: [8192]u8 = undefined,
    len: usize = 0,
    changed: usize = 0,

    pub fn put(self: *AnsiBuf, s: []const u8) void {
        const n = @min(s.len, self.bytes.len - self.len);
        @memcpy(self.bytes[self.len..][0..n], s[0..n]);
        self.len += n;
    }
    fn num(self: *AnsiBuf, v: u16) void {
        var t: [6]u8 = undefined;
        self.put(std.fmt.bufPrint(&t, "{d}", .{v}) catch return);
    }
    pub fn slice(self: *const AnsiBuf) []const u8 {
        return self.bytes[0..self.len];
    }
};

/// Append the minimal ANSI delta turning `old` into `new` (same dimensions) into `out`. Cursor moves
/// are `ESC[row;colH` (1-based); a foreground SGR is emitted only when it changes within the pass.
pub fn diffToAnsi(old: *const Surface, new: *const Surface, out: *AnsiBuf) void {
    var cur_fg: ?Color = null;
    var y: u16 = 0;
    while (y < new.h) : (y += 1) {
        var x: u16 = 0;
        while (x < new.w) : (x += 1) {
            const nc = new.at(x, y);
            if (std.meta.eql(old.at(x, y), nc)) continue;
            if (nc.cont) continue; // a wide glyph's right half — emitted with the cell to its left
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
    diffToAnsi(&a, &b, &out); // identical ⇒ nothing
    try testing.expectEqual(@as(usize, 0), out.changed);
    try testing.expectEqual(@as(usize, 0), out.len);
    // change one cell
    b.putCluster(2, 0, "Z", 1, .red, .default);
    out = AnsiBuf{};
    diffToAnsi(&a, &b, &out);
    try testing.expectEqual(@as(usize, 1), out.changed);
    // cursor move to row1/col3 (1-based), red foreground (SGR 31), the rune
    try testing.expect(std.mem.indexOf(u8, out.slice(), ESC ++ "[1;3H") != null);
    try testing.expect(std.mem.indexOf(u8, out.slice(), ESC ++ "[31m") != null);
    try testing.expect(std.mem.indexOf(u8, out.slice(), "Z") != null);
}
