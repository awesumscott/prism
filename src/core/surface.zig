//! `Surface` — a cell buffer, the render target. Controls render into it; the compositor diffs two of
//! these into the minimal ANSI delta. (For a pixel backend, the same controls render into a pixel
//! Surface instead — the layout protocol is render-target-agnostic.)

const std = @import("std");
const cell = @import("cell.zig");
const theme_mod = @import("theme.zig");
const Cell = cell.Cell;
const Color = cell.Color;
const MAX_CLUSTER_BYTES = cell.MAX_CLUSTER_BYTES;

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
    pub fn putCluster(self: *Surface, x: u16, y: u16, glyph: []const u8, width: u8, fg: Color, bg: Color) void {
        var c = Cell{ .len = @intCast(@min(glyph.len, MAX_CLUSTER_BYTES)), .width = width, .fg = fg, .bg = bg };
        @memset(&c.bytes, 0);
        @memcpy(c.bytes[0..c.len], glyph[0..c.len]);
        self.set(x, y, c); // set already applies origin_y translation + clip
        if (width == 2) self.set(x + 1, y, .{ .bytes = [_]u8{0} ** MAX_CLUSTER_BYTES, .len = 0, .width = 0, .cont = true, .fg = fg, .bg = bg });
    }
    /// Dump the surface row-by-row, bracketed so the laid-out width is visible (the verifiable demo
    /// output). Emits each cell's actual cluster bytes — a UTF-8 terminal renders wide glyphs at their
    /// two columns — and skips continuation cells (their glyph belongs to the wide cell on their left).
    /// Control bytes are shown as '?'. Writes to `w` rather than stderr so the library stays free of
    /// OS IO (std.debug's stderr path does not compile for wasm32); the caller flushes.
    pub fn dumpPlain(self: *const Surface, w: *std.Io.Writer) std.Io.Writer.Error!void {
        var y: u16 = 0;
        while (y < self.h) : (y += 1) {
            var buf: [2048]u8 = undefined;
            var n: usize = 0;
            var x: u16 = 0;
            while (x < self.w) : (x += 1) {
                const c = self.at(x, y);
                if (c.cont) continue; // covered by the wide glyph to the left
                const g = c.glyph();
                if (g.len == 1 and (g[0] < 0x20 or g[0] == 0x7f)) {
                    if (n < buf.len) buf[n] = '?';
                    n += 1;
                } else if (n + g.len <= buf.len) {
                    @memcpy(buf[n..][0..g.len], g);
                    n += g.len;
                }
            }
            try w.print("|{s}|\n", .{buf[0..n]});
        }
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const geometry = @import("geometry.zig");

test "fillBackground: paints a region in the theme's bg token (the bg consumer)" {
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    // a theme whose bg ≠ .default so the fill is observable
    const t = theme_mod.Theme{
        .bg = .blue,
        .fg = .white,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .white,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    t.fillBackground(&s, geometry.Rect{ .x = 1, .y = 1, .w = 2, .h = 1 });
    try testing.expectEqual(Color.blue, s.at(1, 1).bg); // inside the rect ⇒ theme bg
    try testing.expectEqual(Color.blue, s.at(2, 1).bg);
    try testing.expectEqual(Color.default, s.at(0, 0).bg); // outside ⇒ untouched (blank default)
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), " ")); // a blank cell on the bg
}
