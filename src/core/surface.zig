//! `Surface` — a cell buffer, the render target. Controls render into it; the compositor diffs two of
//! these into the minimal ANSI delta. (For a pixel backend, the same controls render into a pixel
//! Surface instead — the layout protocol is render-target-agnostic.)

const std = @import("std");
const cell = @import("cell.zig");
const theme_mod = @import("theme.zig");
const unicode = @import("../text/unicode.zig");
const Cell = cell.Cell;
const Color = cell.Color;
const MAX_CLUSTER_BYTES = cell.MAX_CLUSTER_BYTES;
const ZWJ = "\u{200D}";

pub const Surface = struct {
    cells: []Cell,
    w: u16,
    h: u16,
    /// Appearance policy for everything rendered into this surface — the per-window theme contract
    /// (Enix's `theming.md`). Held here, NOT shipped by each control: `render` already takes
    /// `*Surface`, so a control reads `s.theme` during render (zero vtable churn). Defaults to the
    /// built-in black/green identity; swap it for a different window's appearance.
    theme: *const theme_mod.Theme = &theme_mod.default,
    /// Does the window/surface presenting this tree currently hold the keyboard? The visual half of the
    /// two-factor focus fact (focus-model.md; tracker 01KZTV4VN/01KZTV1BY) — a focus-cue ink site reads
    /// `control.focused and s.host_focused`, never the raw `control.focused` bit alone, so a backgrounded
    /// window never paints a lit cursor. Defaults `true` (a standalone terminal program with no window
    /// manager IS the focus owner), matching `ViewCtx.host_focused`'s semantic-side no-default rationale
    /// stated the other way: a render surface that no windowed harness ever configures should paint as a
    /// focus owner, not silently suppress every cue.
    host_focused: bool = true,
    /// Underline each marked label's mnemonic character (`render.drawLabel`). Off, labels still draw stripped.
    mnemonic_cues: bool = true,
    /// The base theme while `Control.render` has a styled theme installed in `theme` (null otherwise). A
    /// control rendered inside a styled parent starts from this base again, so a style never leaks down.
    styled_over: ?*const theme_mod.Theme = null,
    /// Vertical origin offset for row-band rendering. When non-zero, `set(x, y, c)` and `at(x, y)`
    /// translate `y` by subtracting `origin_y` before the bounds check and cell index. A write to
    /// row `origin_y` lands at row 0 in `cells`; rows before `origin_y` wrap to huge values and are
    /// clipped. This allows the `ScrollViewer` to render into a viewport-sized scratch (h = vp_h)
    /// without re-arranging the child tree: set `origin_y = scroll_y` and the child's naturally-placed
    /// rows `[scroll_y, scroll_y + vp_h)` land in the band. Default 0 = no translation (transparent
    /// to all existing controls).
    origin_y: u16 = 0,

    pub fn init(alloc: std.mem.Allocator, w: u16, h: u16) !Surface {
        const cells = try alloc.alloc(Cell, @as(usize, w) * @as(usize, h));
        @memset(cells, .{});
        return .{ .cells = cells, .w = w, .h = h, .theme = &theme_mod.default };
    }
    pub fn deinit(self: *Surface, alloc: std.mem.Allocator) void {
        alloc.free(self.cells);
    }
    /// Every cell of `r` whose bg is still `.default` takes `bg` (a selected row's accent fill is not
    /// `.default` and stays). Clipped to the surface.
    pub fn fillDefaultBg(self: *Surface, r: @import("geometry.zig").Rect, bg: Color) void {
        var y: u16 = r.y;
        const y_end = r.y +| r.h;
        while (y < y_end) : (y += 1) {
            var x: u16 = r.x;
            const x_end = r.x +| r.w;
            while (x < x_end) : (x += 1) {
                const ty = y -% self.origin_y;
                if (x >= self.w or ty >= self.h) continue;
                const c = &self.cells[@as(usize, ty) * self.w + x];
                if (c.bg == .default) c.bg = bg;
            }
        }
    }
    pub fn set(self: *Surface, x: u16, y: u16, c: Cell) void {
        const ty = y -% self.origin_y; // wrapping: rows before origin_y become huge ⇒ clipped
        if (x >= self.w or ty >= self.h) return; // clip to bounds (the universal clip floor)
        self.cells[@as(usize, ty) * self.w + x] = c;
    }
    pub fn at(self: *const Surface, x: u16, y: u16) Cell {
        const ty = y -% self.origin_y;
        if (x >= self.w or ty >= self.h) return .{};
        return self.cells[@as(usize, ty) * self.w + x];
    }
    /// Write a grapheme cluster at (x, y), copying its bytes inline. A width-2 cluster also writes a
    /// continuation cell at x+1 (so nothing else paints into it and the diff skips it). The cluster's
    /// byte tail is zeroed so two equal glyphs compare equal (`std.meta.eql` over the whole cell).
    /// Respects `origin_y` — the same translation applied by `set` is applied here.
    ///
    /// Keeps wide glyphs whole: overwriting either half of a wide glyph blanks its partner half (a
    /// narrow cluster over a head blanks the orphaned `cont`; any cluster over a `cont` blanks the head
    /// that would otherwise claim width 2; a width-2 cluster whose `cont` lands on another wide head
    /// blanks that head's own `cont`). A width-2 cluster at the last column cannot fit, so it writes a
    /// space. A cluster longer than `MAX_CLUSTER_BYTES` is cut on a scalar boundary (and a trailing ZWJ
    /// dropped), so the cell always holds valid UTF-8.
    pub fn putCluster(self: *Surface, x: u16, y: u16, glyph: []const u8, width: u8, fg: Color, bg: Color) void {
        if (x >= self.w) return;
        var g = unicode.cutScalar(glyph, MAX_CLUSTER_BYTES);
        while (std.mem.endsWith(u8, g, ZWJ)) g = g[0 .. g.len - ZWJ.len];
        var wd = width;
        if (wd == 2 and x +| 1 >= self.w) { // no room for the right half
            g = " ";
            wd = 1;
        }
        var c = Cell{ .len = @intCast(g.len), .width = wd, .fg = fg, .bg = bg };
        @memset(&c.bytes, 0);
        @memcpy(c.bytes[0..c.len], g);
        const old = self.at(x, y);
        if (old.cont and x > 0 and self.at(x - 1, y).width == 2) self.blankHalf(x - 1, y); // the head to our left loses its right half
        if (old.width == 2 and !old.cont and wd != 2) self.blankHalf(x + 1, y); // our old `cont` is orphaned
        self.set(x, y, c); // set already applies origin_y translation + clip
        if (wd == 2) {
            const right = self.at(x + 1, y);
            if (right.width == 2 and !right.cont) self.blankHalf(x + 2, y); // overwritten head's `cont`
            self.set(x + 1, y, .{ .bytes = @splat(0), .len = 0, .width = 0, .cont = true, .fg = fg, .bg = bg });
        }
    }
    /// `putCluster` with the underline attribute on the cluster's cell(s).
    pub fn putUnderlined(self: *Surface, x: u16, y: u16, glyph: []const u8, width: u8, fg: Color, bg: Color) void {
        self.putCluster(x, y, glyph, width, fg, bg);
        var c = self.at(x, y);
        if (c.len == 0) return;
        c.underline = true;
        self.set(x, y, c);
        if (c.width == 2) {
            var r = self.at(x + 1, y);
            if (r.cont) {
                r.underline = true;
                self.set(x + 1, y, r);
            }
        }
    }
    /// Turn the half-glyph cell at (x, y) into a blank, keeping its colours (it was part of a wide glyph).
    fn blankHalf(self: *Surface, x: u16, y: u16) void {
        if (x >= self.w) return;
        const p = self.at(x, y);
        self.set(x, y, .{ .fg = p.fg, .bg = p.bg });
    }
    /// Dump the surface row-by-row, bracketed so the laid-out width is visible (the verifiable demo
    /// output). Emits each cell's actual cluster bytes — a UTF-8 terminal renders wide glyphs at their
    /// two columns — and skips continuation cells (their glyph belongs to the wide cell on their left).
    /// Control bytes are shown as '?'. A row longer than the 2048-byte line buffer is truncated. Writes to `w` rather than stderr so the library stays free of
    /// OS IO (std.debug's stderr path does not compile for wasm32); the caller flushes.
    pub fn dumpPlain(self: *const Surface, w: *std.Io.Writer) std.Io.Writer.Error!void {
        var y: u16 = 0;
        while (y < self.h) : (y += 1) {
            var buf: [2048]u8 = undefined;
            var n: usize = 0;
            var glyphs = self.rowGlyphs(y);
            while (glyphs.next()) |g| {
                if (n + g.len <= buf.len) {
                    @memcpy(buf[n..][0..g.len], g);
                    n += g.len;
                }
            }
            try w.print("|{s}|\n", .{buf[0..n]});
        }
    }

    /// The glyph bytes of row `y`, left to right: the one dump rule every plain-text view of a surface
    /// shares (`dumpPlain`, the C ABI's `prism_tree_row_text`, tests). A continuation cell (the right half of
    /// a wide glyph) is skipped, a lone control byte is shown as "?", anything else is the cell's cluster.
    pub fn rowGlyphs(self: *const Surface, y: u16) RowGlyphs {
        return .{ .surface = self, .y = y };
    }

    pub const RowGlyphs = struct {
        surface: *const Surface,
        y: u16,
        x: u16 = 0,

        pub fn next(self: *RowGlyphs) ?[]const u8 {
            while (self.x < self.surface.w) {
                const c = self.surface.at(self.x, self.y);
                self.x += 1;
                if (c.cont) continue;
                return if (c.isControl()) "?" else c.glyph();
            }
            return null;
        }
    };
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

fn expectBlank(c: Cell) !void {
    try testing.expectEqualStrings(" ", c.glyph());
    try testing.expectEqual(@as(u8, 1), c.width);
    try testing.expect(!c.cont);
}

test "putCluster: (a) a narrow cluster over a wide head blanks the orphaned continuation" {
    var s = try Surface.init(testing.allocator, 4, 1);
    defer s.deinit(testing.allocator);
    s.putCluster(1, 0, "日", 2, .red, .default);
    s.putCluster(1, 0, "x", 1, .green, .default);
    try testing.expectEqualStrings("x", s.at(1, 0).glyph());
    try expectBlank(s.at(2, 0)); // no stranded `cont`
}

test "putCluster: a stray continuation beside a narrow glyph is overwritten without erasing the glyph (guard: only a width-2 head to the left is blanked)" {
    var s = try Surface.init(testing.allocator, 4, 1);
    defer s.deinit(testing.allocator);
    s.putCluster(0, 0, "x", 1, .green, .default);
    s.set(1, 0, .{ .bytes = @splat(0), .len = 0, .width = 0, .cont = true, .fg = .red, .bg = .default }); // a stray cont
    s.putCluster(1, 0, "y", 1, .green, .default);
    try testing.expectEqualStrings("x", s.at(0, 0).glyph());
    try testing.expectEqualStrings("y", s.at(1, 0).glyph());
}

test "putCluster: (b) a cluster over a continuation blanks the head that claimed width 2" {
    var s = try Surface.init(testing.allocator, 4, 1);
    defer s.deinit(testing.allocator);
    s.putCluster(1, 0, "日", 2, .red, .default);
    s.putCluster(2, 0, "x", 1, .green, .default);
    try expectBlank(s.at(1, 0));
    try testing.expectEqualStrings("x", s.at(2, 0).glyph());
    // and a wide cluster landing on the cont: the old head is blanked too
    s.putCluster(1, 0, "日", 2, .red, .default);
    s.putCluster(2, 0, "月", 2, .red, .default);
    try expectBlank(s.at(1, 0));
    try testing.expectEqualStrings("月", s.at(2, 0).glyph());
    try testing.expect(s.at(3, 0).cont);
}

test "putCluster: a wide cluster whose right half lands on another wide head blanks that head's cont" {
    var s = try Surface.init(testing.allocator, 5, 1);
    defer s.deinit(testing.allocator);
    s.putCluster(2, 0, "日", 2, .red, .default); // head 2, cont 3
    s.putCluster(1, 0, "月", 2, .red, .default); // head 1, cont 2 (was a head), orphaning 3
    try testing.expect(s.at(2, 0).cont);
    try expectBlank(s.at(3, 0));
}

test "putCluster: (c) a width-2 cluster in the last column writes a space, never spilling" {
    var s = try Surface.init(testing.allocator, 3, 1);
    defer s.deinit(testing.allocator);
    s.putCluster(2, 0, "日", 2, .red, .default);
    try expectBlank(s.at(2, 0));
    try testing.expectEqual(@as(u8, 1), s.at(2, 0).width);
}

test "putCluster: an oversize cluster is cut on a scalar boundary, valid UTF-8, no trailing ZWJ" {
    var s = try Surface.init(testing.allocator, 4, 1);
    defer s.deinit(testing.allocator);
    const family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"; // 25 bytes
    try testing.expectEqual(@as(usize, 25), family.len);
    s.putCluster(0, 0, family, 2, .default, .default);
    const g = s.at(0, 0).glyph();
    try testing.expect(std.unicode.utf8ValidateSlice(g));
    try testing.expect(g.len <= MAX_CLUSTER_BYTES);
    try testing.expectEqualStrings("\u{1F468}\u{200D}\u{1F469}", g); // man ZWJ woman: the trailing ZWJ is gone
}

test "putCluster: x = 65535 on a maximum-width surface is clipped without overflow" {
    var s = Surface{ .cells = &.{}, .w = 65535, .h = 0 };
    s.putCluster(65535, 0, "日", 2, .default, .default);
    s.putCluster(65534, 0, "日", 2, .default, .default);
}

test "dumpPlain: a full 2048-byte row followed by a control cell does not overrun the line buffer" {
    var s = try Surface.init(testing.allocator, 2049, 1);
    defer s.deinit(testing.allocator);
    var x: u16 = 0;
    while (x < 2048) : (x += 1) s.putCluster(x, 0, "a", 1, .default, .default);
    s.putCluster(2048, 0, "\x01", 1, .default, .default);
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try s.dumpPlain(&aw.writer);
    try testing.expectEqual(@as(usize, 2048 + 3), aw.written().len); // |…|\n, control cell dropped
}

test "rowGlyphs: skips a wide glyph's continuation, shows controls (C0, DEL, C1) as '?'" {
    var s = try Surface.init(testing.allocator, 6, 1);
    defer s.deinit(testing.allocator);
    s.putCluster(0, 0, "日", 2, .default, .default); // cells 0-1
    s.putCluster(2, 0, "\x1b", 1, .default, .default);
    s.putCluster(3, 0, "\xc2\x9b", 1, .default, .default); // C1 CSI
    s.putCluster(4, 0, "a", 1, .default, .default);
    var g = s.rowGlyphs(0);
    try testing.expectEqualStrings("日", g.next().?);
    try testing.expectEqualStrings("?", g.next().?);
    try testing.expectEqualStrings("?", g.next().?);
    try testing.expectEqualStrings("a", g.next().?);
    try testing.expect(g.next() != null); // the blank last cell
    try testing.expect(g.next() == null);
}

test "Surface.fillDefaultBg: only default-bg cells in the rect take the colour, clipped to the surface" {
    var s = try Surface.init(std.testing.allocator, 4, 3);
    defer s.deinit(std.testing.allocator);
    var accent = Cell{};
    accent.bg = .yellow;
    s.set(1, 1, accent);
    s.fillDefaultBg(.{ .x = 1, .y = 1, .w = 10, .h = 10 }, .blue); // overshoots the surface
    try std.testing.expectEqual(Color.blue, s.at(2, 1).bg);
    try std.testing.expectEqual(Color.blue, s.at(3, 2).bg);
    try std.testing.expectEqual(Color.yellow, s.at(1, 1).bg); // not default: kept
    try std.testing.expectEqual(Color.default, s.at(0, 1).bg); // outside the rect
    try std.testing.expectEqual(Color.default, s.at(2, 0).bg);
}
