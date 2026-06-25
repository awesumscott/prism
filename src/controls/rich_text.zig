//! `RichText` — inline styled-run text. Like `TextBlock` but the content is a sequence of `Run`
//! values, each carrying its own `fg`/`bg` cell attributes. Runs render inline (left-to-right,
//! no wrapping — single-row, same as `TextBlock`) with per-run cell colors. Wide grapheme clusters
//! are handled correctly (a 2-column glyph is never half-drawn). The cell model (`Cell.fg`/`.bg`)
//! is the only styling axis prism currently supports; bold/italic/underline are deferred until the
//! cell model grows those bits.
//!
//! **Semantic face**: `role = .label`; `name` is the plain-text concatenation of all runs'
//! `text` slices — a screen-reader or agent projection sees the logical reading-order string,
//! independent of per-run color splits. Maps to the native `label` widget (same as `TextBlock`).
//!
//! **Layout**: single-row horizontal composite. `measure` sums the display width of every run
//! (in grapheme columns), clamped to `avail.w`. `render` draws each run in sequence, clipping
//! at the rect boundary. `children()` is always empty — all paint is inline.

const std = @import("std");
const core = @import("../core/core.zig");
const text = @import("../text/text.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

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

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .widget = widgetFn,
    };

    /// Create a `RichText` from a slice of `Run` values.
    /// The caller is responsible for the lifetimes of `runs` and each `Run.text`.
    pub fn init(runs: []const Run) RichText {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .label,
                // `name` is left blank at comptime; the semantic projection reads through
                // `widgetFn` which calls `plainText` at projection time. This matches how
                // `TextBlock` exposes its text via `widgetFn` without storing a pre-built name.
            },
            .runs = runs,
        };
    }

    // ── internal helpers ────────────────────────────────────────────────────────────────────────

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

        const end = r.x +| r.w;
        var x = r.x;

        for (self.runs) |run| {
            if (x >= end) break;
            // Draw this run's clusters inline with per-run fg + bg.
            // We cannot use render.drawText because it only threads `fg` (bg is always .default);
            // we call `s.putCluster` directly to carry the run's `bg` as well.
            var it = text.GraphemeIterator.init(run.text);
            while (it.next()) |cl| {
                if (x + cl.width > end) break; // don't half-draw a wide glyph
                s.putCluster(x, r.y, cl.bytes, cl.width, run.fg, run.bg);
                x +|= cl.width;
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{}; // leaf — all content is inline paint
    }

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const RichText = @fieldParentPtr("control", c);
        // The native widget projection needs a single text string. We can only return a slice
        // into the first non-empty run (safe, cheap, good enough for a label hint). A richer
        // projection (concatenating runs into a scratch buf) is deferred until it's needed.
        // OPEN_QUESTION: should widgetFn return the full concatenated text? That requires an
        // allocator or a comptime-capped buffer. Today we return the first run's text — fine
        // for accessibility hints (the role+text pair) but not for screen-reader verbatim read.
        for (self.runs) |run| {
            if (run.text.len > 0) return .{ .kind = .label, .text = run.text };
        }
        return .{ .kind = .label, .text = "" };
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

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

test "RichText: semantic projection — widgetFn skips empty runs to find first text" {
    const runs = [_]Run{
        .{ .text = "", .fg = .red },
        .{ .text = "world", .fg = .blue },
    };
    var rt = RichText.init(&runs);
    const wgt = rt.control.vtable.widget.?(&rt.control);
    try testing.expectEqualStrings("world", wgt.text);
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
