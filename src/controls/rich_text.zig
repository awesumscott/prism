//! `RichText` — inline styled-run text. Like `TextBlock` but the content is a sequence of `Run`
//! values, each carrying its own `fg`/`bg` cell attributes. Runs render inline (left-to-right,
//! single-row and clipped, or word-wrapped across runs with `wrap` — same as `TextBlock`) with per-run
//! cell colors. Wide grapheme clusters
//! are handled correctly (a 2-column glyph is never half-drawn). The cell model (`Cell.fg`/`.bg`)
//! is the only styling axis prism currently supports; bold/italic/underline are deferred until the
//! cell model grows those bits.
//!
//! **Semantic face**: `role = .label`; the name (`vtable.semanticName`) is the plain-text concatenation of
//! all runs' `text` slices, capped at `PLAIN_CAP` bytes (a cut lands on a scalar boundary) — a screen-reader
//! or agent projection sees the logical reading-order string, independent of per-run color splits. The
//! native `label` widget's text is the same string. A control's own `name`, when an author sets one, wins.
//!
//! **Layout**: a horizontal composite. `measure` sums the display width of every run (in grapheme
//! columns), clamped to `avail.w`; wrapped, it reports the widest line and the line count (`text.wrap`
//! over the runs as segments). `render` draws each run in sequence, clipping at the rect boundary.
//! `children()` is always empty — all paint is inline.

const std = @import("std");
const core = @import("../core/core.zig");
const text = @import("../text/text.zig");
const wrap = text.wrap;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

/// One styled span of text within a `RichText`. Each run contributes its own cell `fg`/`bg`.
/// A `.default` color defers to the terminal/theme default.  Empty runs (`.text = ""`) are
/// accepted and contribute no columns.
pub const Run = struct {
    text: []const u8,
    fg: Color = .default,
    bg: Color = .default,
};

pub const RichText = struct {
    control: Control,
    /// The styled runs. Caller-owned; the slice + every `Run.text` must outlive the control.
    runs: []const Run,
    /// Word-wrap across runs to the arranged width (off: one row, clipped). Set before layout, or via `setWrap`.
    wrap: bool = false,
    /// Scratch the concatenated runs are built into (`plain`); rebuilt on every read, never a second copy of
    /// the runs to keep in step.
    plain_buf: core.FixedBuf(PLAIN_CAP) = .{},

    /// Most bytes of concatenated run text the semantic name and the native widget's text carry.
    pub const PLAIN_CAP = 512;

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
        .paint = paintFn,
        .semanticName = semanticNameFn,
    };

    /// Create a `RichText` from a slice of `Run` values.
    /// The caller is responsible for the lifetimes of `runs` and each `Run.text`.
    pub fn init(runs: []const Run) RichText {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .label,
                // `name` stays blank: the projection reads `semanticNameFn`, which joins the runs fresh.
            },
            .runs = runs,
        };
    }

    /// Turn word wrap on or off; the height changes, so this invalidates measure.
    pub fn setWrap(self: *RichText, on: bool) void {
        if (self.wrap == on) return;
        self.wrap = on;
        self.control.invalidate(.measure);
    }

    // ── internal helpers ────────────────────────────────────────────────────────────────────────

    /// Visit the pieces of global byte span `[a, b)`: `f.piece(run, bytes, advance_before)`, where
    /// `advance_before` is the width (by `measurer`) of the span's earlier pieces.
    fn eachPiece(self: *const RichText, a: usize, b: usize, measurer: anytype, f: anytype) void {
        var base: usize = 0;
        var adv: u32 = 0;
        for (self.runs) |run| {
            const lo = @max(a, base);
            const hi = @min(b, base + run.text.len);
            if (lo < hi) {
                const bytes = run.text[lo - base .. hi - base];
                f.piece(run, bytes, adv);
                adv += measurer.textWidth(bytes);
            }
            base += run.text.len;
            if (base >= b) break;
        }
    }

    /// Sum of display widths of all runs (grapheme columns).
    fn totalWidth(self: *const RichText, ctx: core.LayoutContext) u16 {
        var w: u16 = 0;
        for (self.runs) |run| {
            w +|= ctx.textWidth(run.text);
        }
        return w;
    }

    // ── vtable implementations ──────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *RichText = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        if (self.wrap) {
            const e = wrap.extent(self.runs, avail.w, ctx);
            return .{ .w = @min(e.width, avail.w), .h = e.lines *| ctx.line_height };
        }
        const w: u16 = @min(self.totalWidth(ctx), avail.w);
        return .{ .w = w, .h = @min(ctx.line_height, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // leaf — no children to place
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const RichText = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        if (self.wrap) {
            var sink = struct {
                rt: *const RichText,
                s: *Surface,
                r: Rect,
                y: u16,
                pub fn line(k: *@This(), l: wrap.Line) bool {
                    if (k.y >= k.r.y +| k.r.h) return false;
                    k.rt.eachPiece(l.start, l.end, wrap.Columns{}, k);
                    k.y += 1;
                    return true;
                }
                pub fn piece(k: *@This(), run: Run, bytes: []const u8, adv: u32) void {
                    if (adv >= k.r.w) return;
                    _ = putRun(k.s, k.r.x +| @as(u16, @intCast(adv)), k.y, k.r.x +| k.r.w, bytes, run);
                }
            }{ .rt = self, .s = s, .r = r, .y = r.y };
            wrap.forEachLine(self.runs, r.w, wrap.Columns{}, &sink);
            return;
        }

        const end = r.x +| r.w;
        var x = r.x;

        for (self.runs) |run| {
            if (x >= end) break;
            x = putRun(s, x, r.y, end, run.text, run);
        }
    }

    /// Lay `bytes` (part of `run`) into row `y` from `x0`, clipped at column `end` (never half-drawing a
    /// wide glyph), in the run's fg + bg; returns the next free column. Not `render.drawText`: that
    /// threads only `fg`.
    fn putRun(s: *Surface, x0: u16, y: u16, end: u16, bytes: []const u8, run: Run) u16 {
        var x = x0;
        var it = text.GraphemeIterator.init(bytes);
        while (it.next()) |cl| {
            if (x + cl.width > end) break;
            s.putCluster(x, y, cl.bytes, cl.width, run.fg, run.bg);
            x +|= cl.width;
        }
        return x;
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{}; // leaf — all content is inline paint
    }

    /// The runs' text, concatenated into `plain_buf` (cut at `PLAIN_CAP`). Valid until the next call. The
    /// walk that reads it is single-threaded and the buffer is scratch, hence the const-cast (the
    /// `ContextMenu` stubs' precedent).
    fn plain(c: *const Control) []const u8 {
        const self: *RichText = @constCast(@as(*const RichText, @fieldParentPtr("control", c)));
        self.plain_buf = .{};
        for (self.runs) |run| self.plain_buf.put(run.text);
        return self.plain_buf.slice();
    }

    fn semanticNameFn(c: *const Control) []const u8 {
        return if (c.name.len > 0) c.name else plain(c);
    }

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const RichText = @fieldParentPtr("control", c);
        return .{ .kind = .label, .text = plain(c), .wrap = self.wrap };
    }

    /// Pixel-paint vtable body (rendering Projection 2). RichText is a Label (frameless, content-only —
    /// the USER32 STATIC look), so it paints exactly like `TextBlock` EXCEPT each run carries its own
    /// fg AND bg: the runs are laid inline left-to-right, advancing by each run's pixel `textWidth`
    /// (the `Breadcrumb` advance idiom). A `.default` run color resolves to the theme fg/bg. Like the
    /// label, MEASURE = bare `textWidth × line_height` (no pad), so PAINT inks at the rect origin and
    /// centres vertically only when arranged taller than one line — keeping paint agreeing with measure
    /// (the descender-clip fix from `text_block.zig`). No-op fallback when native paint is not selected,
    /// leaving the CellAdapter cell-render fallback intact (the dual-mode invariant).
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const RichText = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const r = pc.r;
        if (self.runs.len == 0) return;

        const lh = @as(u32, painter.ps.metrics.line_height);
        if (self.wrap) {
            // The same breaks as measure (this face's widths, the arranged width), each line drawn run
            // piece by run piece; the block centred when arranged taller than its rows, like one line.
            const metrics = painter.ps.metrics;
            const max_w: u16 = @intCast(@min(r.w, std.math.maxInt(u16)));
            const block = @as(u32, wrap.extent(self.runs, max_w, metrics).lines) * lh;
            var sink = struct {
                rt: *const RichText,
                painter: *PixelPainter,
                theme: *const Theme,
                metrics: pixel_surface.FontMetrics,
                x: u32,
                y: u32,
                bottom: u32,
                lh: u32,
                pub fn line(k: *@This(), l: wrap.Line) bool {
                    if (k.y >= k.bottom) return false;
                    k.rt.eachPiece(l.start, l.end, k.metrics, k);
                    k.y += k.lh;
                    return true;
                }
                pub fn piece(k: *@This(), run: Run, bytes: []const u8, adv: u32) void {
                    const fg = k.painter.resolveColor(if (run.fg == .default) k.theme.color(.fg) else run.fg, false);
                    const bg = k.painter.resolveColor(if (run.bg == .default) k.theme.color(.bg) else run.bg, true);
                    k.painter.drawText(k.x +| adv, k.y, bytes, fg, bg);
                }
            }{ .rt = self, .painter = painter, .theme = theme, .metrics = metrics, .x = r.x, .y = if (r.h > block) r.y +| (r.h - block) / 2 else r.y, .bottom = r.y +| r.h, .lh = lh };
            wrap.forEachLine(self.runs, max_w, metrics, &sink);
            return;
        }
        const ty = if (r.h > lh) r.y +| (r.h - lh) / 2 else r.y;
        const right = r.x +| r.w;

        var x = r.x;
        for (self.runs) |run| {
            if (x >= right) break;
            if (run.text.len == 0) continue; // empty run: no columns (matches the cell render)
            const fg = painter.resolveColor(if (run.fg == .default) theme.color(.fg) else run.fg, false);
            const bg = painter.resolveColor(if (run.bg == .default) theme.color(.bg) else run.bg, true);
            painter.drawText(x, ty, run.text, fg, bg);
            x +|= @as(u32, painter.ps.metrics.textWidth(run.text));
        }
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const semantic = @import("../semantic/semantic.zig");

test "RichText: empty runs → zero size" {
    var rt = RichText.init(&.{});
    const d = rt.control.measure(.{ .w = 40, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
}

test "RichText: single run measures its display width, clipped to avail" {
    const runs = [_]Run{.{ .text = "hello", .fg = .green }};
    var rt = RichText.init(&runs);
    const d = rt.control.measure(.{ .w = 80, .h = 24 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
    // clip
    const d2 = rt.control.measure(.{ .w = 3, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 3), d2.w);
}

test "RichText: avail.h == 0 → zero size" {
    const runs = [_]Run{.{ .text = "hi" }};
    var rt = RichText.init(&runs);
    const d = rt.control.measure(.{ .w = 20, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "RichText: two runs — total width is the sum of both" {
    const runs = [_]Run{
        .{ .text = "foo", .fg = .red },
        .{ .text = "bar", .fg = .blue },
    };
    var rt = RichText.init(&runs);
    const d = rt.control.measure(.{ .w = 80, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 6), d.w); // 3 + 3
}

test "RichText: each run renders in its own fg color" {
    const runs = [_]Run{
        .{ .text = "ab", .fg = .red },
        .{ .text = "cd", .fg = .blue },
    };
    var rt = RichText.init(&runs);
    _ = rt.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    rt.control.render(&s);

    // first run: fg = red
    try testing.expectEqualStrings("a", s.at(0, 0).glyph());
    try testing.expectEqual(Color.red, s.at(0, 0).fg);
    try testing.expectEqualStrings("b", s.at(1, 0).glyph());
    try testing.expectEqual(Color.red, s.at(1, 0).fg);
    // second run: fg = blue
    try testing.expectEqualStrings("c", s.at(2, 0).glyph());
    try testing.expectEqual(Color.blue, s.at(2, 0).fg);
    try testing.expectEqualStrings("d", s.at(3, 0).glyph());
    try testing.expectEqual(Color.blue, s.at(3, 0).fg);
}

test "RichText: per-run bg color is written to cells" {
    const runs = [_]Run{
        .{ .text = "XY", .fg = .white, .bg = .blue },
    };
    var rt = RichText.init(&runs);
    _ = rt.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    rt.control.render(&s);

    try testing.expectEqual(Color.blue, s.at(0, 0).bg);
    try testing.expectEqual(Color.blue, s.at(1, 0).bg);
    try testing.expectEqual(Color.white, s.at(0, 0).fg);
}

test "RichText: empty run contributes no columns, does not break layout" {
    const runs = [_]Run{
        .{ .text = "A", .fg = .green },
        .{ .text = "", .fg = .red }, // empty — no-op
        .{ .text = "B", .fg = .yellow },
    };
    var rt = RichText.init(&runs);
    const d = rt.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 2), d.w); // "A" + "" + "B" = 2 columns
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    rt.control.render(&s);

    try testing.expectEqualStrings("A", s.at(0, 0).glyph());
    try testing.expectEqual(Color.green, s.at(0, 0).fg);
    try testing.expectEqualStrings("B", s.at(1, 0).glyph());
    try testing.expectEqual(Color.yellow, s.at(1, 0).fg);
}

test "RichText: run longer than the available width is clipped, no crash" {
    const runs = [_]Run{.{ .text = "abcdefgh", .fg = .cyan }};
    var rt = RichText.init(&runs);
    _ = rt.control.measure(.{ .w = 3, .h = 1 }, core.layout.cell);
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 3, .h = 1 });
    var s = try Surface.init(testing.allocator, 3, 1);
    defer s.deinit(testing.allocator);
    rt.control.render(&s);

    try testing.expectEqualStrings("a", s.at(0, 0).glyph());
    try testing.expectEqualStrings("b", s.at(1, 0).glyph());
    try testing.expectEqualStrings("c", s.at(2, 0).glyph());
    // nothing at column 3 (out of bounds — surface clips it) — just verify no crash
}

test "RichText: run boundary clip — second run starts exactly at width boundary" {
    // First run fills exactly 3 columns; second run has no room.
    const runs = [_]Run{
        .{ .text = "abc", .fg = .red },
        .{ .text = "XY", .fg = .blue },
    };
    var rt = RichText.init(&runs);
    _ = rt.control.measure(.{ .w = 3, .h = 1 }, core.layout.cell);
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 3, .h = 1 });
    var s = try Surface.init(testing.allocator, 3, 1);
    defer s.deinit(testing.allocator);
    rt.control.render(&s);

    try testing.expectEqualStrings("a", s.at(0, 0).glyph());
    try testing.expectEqualStrings("b", s.at(1, 0).glyph());
    try testing.expectEqualStrings("c", s.at(2, 0).glyph());
    // Second run ("XY") had no space — its fg=blue should NOT appear at any cell.
    try testing.expect(s.at(0, 0).fg == Color.red); // all visible cells are from run 0
}

test "RichText: wide glyph (2-column CJK) renders with continuation cell" {
    // "日" is display-width 2; confirm the continuation cell is written.
    const runs = [_]Run{.{ .text = "日", .fg = .white }};
    var rt = RichText.init(&runs);
    _ = rt.control.measure(.{ .w = 10, .h = 1 }, core.layout.cell);
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    rt.control.render(&s);

    try testing.expectEqualStrings("日", s.at(0, 0).glyph());
    try testing.expect(s.at(1, 0).cont); // right half of the wide glyph
}

test "RichText: wide glyph that doesn't fit is not half-drawn" {
    // A 1-column rect cannot fit a width-2 glyph; it must be skipped entirely.
    const runs = [_]Run{.{ .text = "日", .fg = .white }};
    var rt = RichText.init(&runs);
    _ = rt.control.measure(.{ .w = 1, .h = 1 }, core.layout.cell);
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 1, .h = 1 });
    var s = try Surface.init(testing.allocator, 1, 1);
    defer s.deinit(testing.allocator);
    rt.control.render(&s);

    // "日" was not drawn (it needs 2 cols, only 1 available).
    try testing.expectEqualStrings(" ", s.at(0, 0).glyph()); // blank default
}

test "RichText: semantic projection — role = label, widget kind = label" {
    const runs = [_]Run{.{ .text = "hello", .fg = .green }};
    var rt = RichText.init(&runs);
    try testing.expectEqual(core.Role.label, rt.control.role);
    const wgt = rt.control.vtable.widget.?(&rt.control);
    try testing.expectEqual(core.WidgetKind.label, wgt.kind);
    try testing.expectEqualStrings("hello", wgt.text);
}

test "RichText: semantic projection — widgetFn joins the runs, empty ones contributing nothing" {
    const runs = [_]Run{
        .{ .text = "", .fg = .red },
        .{ .text = "world", .fg = .blue },
    };
    var rt = RichText.init(&runs);
    const wgt = rt.control.vtable.widget.?(&rt.control);
    try testing.expectEqualStrings("world", wgt.text);
}

test "RichText: a two-run block projects as a label named by all its text (no hand-set name)" {
    const runs = [_]Run{ .{ .text = "Disk ", .fg = .red }, .{ .text = "full", .fg = .blue } };
    var rt = RichText.init(&runs);
    var v = semantic.SemanticText{};
    semantic.semanticView(&rt.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expectEqualStrings("label \"Disk full\"\n", v.slice());
}

test "RichText: children() always empty" {
    const runs = [_]Run{.{ .text = "x" }};
    var rt = RichText.init(&runs);
    try testing.expectEqual(@as(usize, 0), rt.control.vtable.children(&rt.control).len);
}

test "RichText: three runs render in correct column order" {
    const runs = [_]Run{
        .{ .text = "R", .fg = .red },
        .{ .text = "G", .fg = .green },
        .{ .text = "B", .fg = .blue },
    };
    var rt = RichText.init(&runs);
    _ = rt.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    rt.control.render(&s);

    try testing.expectEqualStrings("R", s.at(0, 0).glyph());
    try testing.expectEqual(Color.red, s.at(0, 0).fg);
    try testing.expectEqualStrings("G", s.at(1, 0).glyph());
    try testing.expectEqual(Color.green, s.at(1, 0).fg);
    try testing.expectEqualStrings("B", s.at(2, 0).glyph());
    try testing.expectEqual(Color.blue, s.at(2, 0).fg);
}

// ── native pixel paint — RichText (a per-run-colored Label; the USER32 STATIC, styled inline) ──────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color) Rgba {
    return palette[paletteIndex(c, false)];
}

test "RichText native paint: each run inks its own fg color, laid inline" {
    // Two runs, distinct fg colors, advanced by the 8px fixed-cell metrics — run 0 ("A") at x∈[0,8),
    // run 1 ("B") at x∈[8,16). Confirm each color appears in its own column band.
    var ps = try PixelSurface.init(testing.allocator, 64, 8);
    defer ps.deinit(testing.allocator);
    const runs = [_]Run{
        .{ .text = "A", .fg = .red },
        .{ .text = "B", .fg = .cyan },
    };
    var rt = RichText.init(&runs);
    rt.control.native_paint = true;
    rt.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 8 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 8 });
    rt.control.paint(&painter, rt.control.rect, &native_test_theme);

    const red = rgbaOf(.red);
    const cyan = rgbaOf(.cyan);
    const found = struct {
        fn f(surf: *PixelSurface, x0: u32, x1: u32, col: Rgba) bool {
            var y: u32 = 0;
            while (y < 8) : (y += 1) {
                var x: u32 = x0;
                while (x < x1) : (x += 1) if (surf.get(x, y) == col) return true;
            }
            return false;
        }
    }.f;
    try testing.expect(found(&ps, 0, 8, red)); // run 0 "A" (red) in its cell band
    try testing.expect(found(&ps, 8, 16, cyan)); // run 1 "B" (cyan) advanced past run 0
    // The colors do NOT bleed across the run boundary — cyan is absent from run 0's band.
    try testing.expect(!found(&ps, 0, 8, cyan));
}

test "RichText native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 64, 8);
    defer ps.deinit(testing.allocator);
    const runs = [_]Run{.{ .text = "Hi", .fg = .green }};
    var rt = RichText.init(&runs);
    rt.control.native_paint = true;
    rt.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 8 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    try testing.expect(!rt.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 8 });
    rt.control.paint(&painter, rt.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p); // nothing drawn natively
}

test "RichText native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const runs = [_]Run{
        .{ .text = "ab", .fg = .red },
        .{ .text = "cd", .fg = .blue },
    }; // native_paint = false (default)
    var rt = RichText.init(&runs);
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    _ = rt.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    rt.control.render(&s);
    try testing.expectEqualStrings("a", s.at(0, 0).glyph());
    try testing.expectEqual(Color.red, s.at(0, 0).fg);
    try testing.expectEqualStrings("c", s.at(2, 0).glyph());
    try testing.expectEqual(Color.blue, s.at(2, 0).fg); // unperturbed by the paint slot
}

test "RichText wrap: lines cross run boundaries and keep each run's colours" {
    const runs = [_]Run{
        .{ .text = "red ", .fg = .red },
        .{ .text = "blue gre", .fg = .blue },
        .{ .text = "en", .fg = .green },
    };
    var rt = RichText.init(&runs);
    rt.wrap = true;
    const d = rt.control.measure(.{ .w = 6, .h = 10 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 3), d.h); // "red" / "blue" / "green"
    try testing.expectEqual(@as(u16, 5), d.w);
    rt.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 3 });
    var s = try Surface.init(testing.allocator, 6, 3);
    defer s.deinit(testing.allocator);
    rt.control.render(&s);
    try testing.expectEqualStrings("r", s.at(0, 0).glyph());
    try testing.expectEqual(Color.red, s.at(0, 0).fg);
    try testing.expectEqualStrings("b", s.at(0, 1).glyph());
    try testing.expectEqual(Color.blue, s.at(0, 1).fg);
    try testing.expectEqualStrings("e", s.at(2, 2).glyph()); // "gre" blue, then "en" green
    try testing.expectEqual(Color.blue, s.at(2, 2).fg);
    try testing.expectEqualStrings("e", s.at(3, 2).glyph());
    try testing.expectEqual(Color.green, s.at(3, 2).fg);
    try testing.expect(rt.control.vtable.widget.?(&rt.control).wrap);
}
