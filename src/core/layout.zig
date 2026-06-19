//! Layout context — the per-projection measurement the layout pass consults. It is **threaded through
//! `measure`** (by value), not a global: a global would preclude two projections / windows in one
//! process (multi-window, mixed DPI) and make layout tests non-hermetic (the `glyphs` global already
//! shows that tax). The library ships the pure `cell` context (display columns × 1-row lines); a
//! pixel/native backend injects a font/native one.
//!
//! Only text-shaped numbers are unit-specific — leaf text width and the per-line height. The layout
//! *combinators* (StackPanel sum/max, Grid star-resolve) are unit-polymorphic and read nothing here.
//! Structural chrome a control *draws as text* (a `Button`'s `[ ]`, a `Border`'s frame glyphs) is
//! measured through `textWidth` too, so it scales with the unit. See docs/rendering-projections.md.
//!
//! ## Multi-window / per-tree font metrics
//!
//! `textWidth` is a METHOD on `LayoutContext`, not a bare fn-pointer field. It dispatches through the
//! internal `textWidthFn(text_ctx, str)` pair, where `text_ctx` is an opaque pointer the backend
//! supplies (e.g. a `*const WinMeasureCtx` carrying the win32 font handle). This lets each window
//! carry its own font metrics without globals: two `LayoutContext` values with different `text_ctx`
//! pointers measure independently. The cell context needs no external state and leaves `text_ctx` null.

const std = @import("std");
const unicode = @import("../text/unicode.zig");

pub const LayoutContext = struct {
    /// The internal text-width implementation. Takes an opaque per-projection context (e.g. a
    /// `*const WinMeasureCtx` carrying the GDI font for the win32 backend; `null` for the cell
    /// context which needs no external state) and the UTF-8 string to measure. Returns the natural
    /// display width in this projection's units (cell columns or device pixels). Call sites use the
    /// `textWidth` method below — they never touch this field directly.
    textWidthFn: *const fn (ctx: ?*const anyopaque, str: []const u8) u16,
    /// Per-projection opaque context for `textWidthFn` (e.g. a `*const WinMeasureCtx` for win32;
    /// `null` for the cell context and any backend that needs no external state). Threaded through
    /// every measure call so each tree/window carries its own font without module-level globals.
    text_ctx: ?*const anyopaque = null,
    /// Height of one text line in this unit (cell: 1 row; pixel: the font's line height).
    line_height: u16 = 1,
    /// Size of one **abstract layout unit** in this projection's measure-units — what `Grid.Track.fixed`
    /// (and future spacing tokens) are authored in, so one tree's fixed sizes serve every projection.
    /// Cells: 1×1 (a fixed of 16 = 16 columns); a pixel context scales by these (16 = 16 unit-widths).
    unit_w: u16 = 1,
    unit_h: u16 = 1,

    /// Natural display width of `str` in this projection's unit. Delegates to `textWidthFn` with
    /// the per-projection `text_ctx` opaque — callers use this method and are insulated from the
    /// ctx-pointer plumbing.
    pub inline fn textWidth(self: LayoutContext, str: []const u8) u16 {
        return self.textWidthFn(self.text_ctx, str);
    }
};

fn cellTextWidth(_: ?*const anyopaque, str: []const u8) u16 {
    return unicode.displayWidth(str);
}

/// The default: character cells. Pure, in the library; every terminal + framebuffer backend reuses it.
pub const cell: LayoutContext = .{ .textWidthFn = cellTextWidth, .line_height = 1 };

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "LayoutContext: two contexts with different metrics measure independently (no globals)" {
    // A "narrow" font: every character is 2 units wide.
    const narrow_fn = struct {
        fn f(_: ?*const anyopaque, str: []const u8) u16 {
            return @as(u16, @intCast(str.len)) *| 2;
        }
    }.f;
    // A "wide" font: every character is 5 units wide.
    const wide_fn = struct {
        fn f(_: ?*const anyopaque, str: []const u8) u16 {
            return @as(u16, @intCast(str.len)) *| 5;
        }
    }.f;

    const narrow_ctx: LayoutContext = .{ .textWidthFn = narrow_fn, .line_height = 10 };
    const wide_ctx: LayoutContext = .{ .textWidthFn = wide_fn, .line_height = 20 };

    // "abcd" (4 chars): narrow gives 4×2=8, wide gives 4×5=20.
    try testing.expectEqual(@as(u16, 8), narrow_ctx.textWidth("abcd"));
    try testing.expectEqual(@as(u16, 20), wide_ctx.textWidth("abcd"));
    // Each carries its own line_height too.
    try testing.expectEqual(@as(u16, 10), narrow_ctx.line_height);
    try testing.expectEqual(@as(u16, 20), wide_ctx.line_height);
}

test "LayoutContext: opaque ctx pointer is threaded to textWidthFn (per-window font state)" {
    // A "font" that reads its per-character width from the opaque ctx.
    const ScaledCtx = struct { char_w: u16 };
    const scaled_fn = struct {
        fn f(ctx: ?*const anyopaque, str: []const u8) u16 {
            const c: *const ScaledCtx = @ptrCast(@alignCast(ctx.?));
            return @as(u16, @intCast(str.len)) *| c.char_w;
        }
    }.f;

    var ctx_3 = ScaledCtx{ .char_w = 3 };
    var ctx_7 = ScaledCtx{ .char_w = 7 };
    const lctx_3: LayoutContext = .{ .textWidthFn = scaled_fn, .text_ctx = &ctx_3 };
    const lctx_7: LayoutContext = .{ .textWidthFn = scaled_fn, .text_ctx = &ctx_7 };

    // "hi" (2 chars): width = 2×3=6 vs 2×7=14 — same fn, different ctx, independent results.
    try testing.expectEqual(@as(u16, 6), lctx_3.textWidth("hi"));
    try testing.expectEqual(@as(u16, 14), lctx_7.textWidth("hi"));
}
