//! Layout context — the per-projection measurement the layout pass consults. It is **threaded through
//! `measure`** (by value), not a global: a global would preclude two projections / windows in one
//! process (multi-window, mixed DPI) and make layout tests non-hermetic (the `glyphs` global already
//! shows that tax). The library ships the pure `cell` context (display columns × 1-row lines); a
//! pixel/native backend injects a font/native one.
//!
//! Only text-shaped numbers are unit-specific — leaf text width and the per-line height. The layout
//! *combinators* (StackPanel sum/max, Grid star-resolve) are unit-polymorphic and read nothing here.
//! Structural chrome a control *draws as text* (a `Button`'s `[ ]`, a `Border`'s frame glyphs) is
//! measured through `textWidth` too, so it scales with the unit. See rendering-projections.md.
//!
//! ## Multi-window / per-tree font metrics
//!
//! `textWidth` is a METHOD on `LayoutContext`, not a bare fn-pointer field. It dispatches through the
//! internal `textWidthFn(text_ctx, str)` pair, where `text_ctx` is an opaque pointer the backend
//! supplies (e.g. a `*const WinMeasureCtx` carrying the win32 font handle). This lets each window
//! carry its own font metrics without globals: two `LayoutContext` values with different `text_ctx`
//! pointers measure independently. The cell context needs no external state and leaves `text_ctx` null.
//!
//! ## The sizing rule
//!
//! A control measures in the units it is arranged in. Every literal size goes through a helper below
//! (`nativeControlH`, `nativeLinesH`, `fieldInset`, `scrollbarThick`, `indicatorW`, `textWidth`), so
//! the arranged rect equals the painted rect in every projection: a bare number in a `measure` is a
//! cell count and is wrong in a pixel context. The measure memo (`Control.measure`) compares the whole
//! context, `generation` included: a host that changes a metric in place (a DPI change rewriting
//! `PixelMetrics`, a font swap) bumps `generation` so cached sizes are not served stale.

const std = @import("std");
const unicode = @import("../text/unicode.zig");
const PixelMetrics = @import("theme.zig").PixelMetrics;
const mnemonic = @import("mnemonic.zig");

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
    /// Native-widget pixel metrics for the MEASURE pass. Non-null only in the native/pixel projection;
    /// `null` in the cell projection (the default). When set, measure helpers (`nativeControlH`,
    /// `nativeIndicatorH`) add bevel + padding chrome to `line_height`, so native controls get the
    /// vertical room their bevel frame + padding need (the "sliver button" fix — rendering-projections.md
    /// §"The native-widget arc"). Cell projection leaves this null and is UNTOUCHED by this field.
    pixel: ?*const PixelMetrics = null,
    /// True ONLY in a projection whose status bar is OS-SUPPLIED WINDOW CHROME that positions itself
    /// outside the laid-out area (win32's msctls_statusbar32: CCS_BOTTOM auto-docks at the true client
    /// bottom and ignores any rect the layout assigns). `StatusBar.measure` then collapses its in-tree
    /// slot to 0 and the backend lays the tree out in client-minus-bar — the standard win32 shape.
    /// Without BOTH halves, the dock reserves a slot the bar never occupies: a dead band of padding
    /// between the bottom-most laid-out control and the real bar (the 2026-08-14 win32 commlink
    /// eyeball). Distinct from `pixel != null` on purpose: the software-pixel projections (the Enix
    /// windowed face) carry PixelMetrics but DRAW their bar in-tree, so they leave this false.
    statusbar_is_chrome: bool = false,
    /// Pixel thickness of ONE `SplitView.divider` unit when the projection's divider is an OS-drawn sash window (win32: a
    /// DPI-scaled grab strip). `0` (default) = a divider unit is one measure unit, the cell/pixel behavior, so no other
    /// projection changes. Nonzero makes `divider * sash_px` the reserved gap.
    sash_px: u16 = 0,
    /// Bumped by the host on any metric change that does not change a pointer in this struct (it rewrote the
    /// `PixelMetrics` or the font behind `text_ctx` in place). The measure memo compares the whole context, so
    /// a new generation re-measures every node. Without a bump an in-place change is served from the memo.
    generation: u32 = 0,

    /// Natural display width of `str` in this projection's unit. Delegates to `textWidthFn` with
    /// the per-projection `text_ctx` opaque — callers use this method and are insulated from the
    /// ctx-pointer plumbing.
    pub inline fn textWidth(self: LayoutContext, str: []const u8) u16 {
        return self.textWidthFn(self.text_ctx, str);
    }

    /// Width of the label as drawn: `textWidth` of `mnemonic.display(raw, marked).text`, so a marked label
    /// measures without its `&`.
    pub fn labelWidth(self: LayoutContext, raw: []const u8, marked: bool) u16 {
        var buf: [mnemonic.display_cap]u8 = undefined;
        return self.textWidth(mnemonic.display(&buf, raw, marked).text);
    }

    /// Row height for a bevel-framed control (button, badge, tag, text field, progress bar …).
    /// Native: `line_height + 2 × (bevel_width + control_pad)` so the bevel stroke and interior
    /// padding do not eat into the text glyph. Cell: `line_height` unchanged (bevel is drawn as
    /// bracket glyphs that fit in one row). Zero avail.h → 0 (the existing zero-height contract).
    pub inline fn nativeControlH(self: LayoutContext, avail_h: u16) u16 {
        if (avail_h == 0) return 0;
        return self.nativeLinesH(1, avail_h);
    }

    /// Height of `n` text lines inside a bevel-framed field: native `n * line_height + 2 * (bevel_width +
    /// control_pad)`, cell `n * line_height`. `nativeLinesH(1, h)` is `nativeControlH(h)`. Zero `avail_h` or
    /// `n` is 0.
    pub inline fn nativeLinesH(self: LayoutContext, n: u16, avail_h: u16) u16 {
        if (avail_h == 0 or n == 0) return 0;
        return n *| self.line_height +| 2 *| self.fieldInset();
    }

    /// Per-side room a bevel-framed field keeps between its edge and its content: `bevel_width +
    /// control_pad` under `pixel`, 0 in cells.
    pub inline fn fieldInset(self: LayoutContext) u16 {
        if (self.pixel) |m| return m.fieldInset();
        return 0;
    }

    /// Per-side room of a plain bordered box (a popup, a menu): `fieldInset()` under `pixel`, so content
    /// clears the bevel stroke, and the 1-cell border in the cell look.
    pub inline fn boxInset(self: LayoutContext) u16 {
        if (self.pixel != null) return self.fieldInset();
        return 1;
    }

    /// Thickness of a scrollbar track across its axis: `pixel.scrollbar_thick`, 1 cell otherwise.
    pub inline fn scrollbarThick(self: LayoutContext) u16 {
        if (self.pixel) |m| return m.scrollbar_thick;
        return 1;
    }

    /// Width of an indicator glyph (an arrow, a chevron) the control draws as text.
    pub inline fn indicatorW(self: LayoutContext, glyph: []const u8) u16 {
        return self.textWidth(glyph);
    }

    /// Row height for an indicator-box control (checkbox, radio button).
    /// Native: `max(checkbox_box_px, line_height + 2 × control_pad)` so both the indicator square
    /// and the label text have vertical room. Cell: `line_height` unchanged.
    pub inline fn nativeIndicatorH(self: LayoutContext, avail_h: u16) u16 {
        if (avail_h == 0) return 0;
        if (self.pixel) |m| {
            return @max(m.checkbox_box_px, self.line_height +| 2 *| m.control_pad);
        }
        return self.line_height;
    }
};

fn cellTextWidth(_: ?*const anyopaque, str: []const u8) u16 {
    return unicode.displayWidth(str);
}

/// The default: character cells. Pure, in the library; every terminal + framebuffer backend reuses it.
/// The sash thickness for one `SplitView.divider` unit in pixels: a bevel stroke on each side, never under 4. One rule for the
/// host's `LayoutContext.sash_px`, the OS sash window and the self-rendered grip, so a `divider` reads the same in every pixel
/// projection. `bevel_width` is the projection's (DPI-scaled) stroke.
pub fn sashGripPx(bevel_width: u16) u16 {
    return @max(@as(u16, 4), bevel_width *| 2);
}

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

// ── nativeControlH / nativeIndicatorH — the chrome-aware measure helpers ──────────────────────────

fn testTextWidth(_: ?*const anyopaque, str: []const u8) u16 {
    return @intCast(str.len); // 1 px per byte (for test width arithmetic)
}

test "nativeControlH: cell ctx (pixel=null) returns line_height unchanged" {
    // The dual-mode invariant: cell projection is UNTOUCHED by the new field.
    const ctx: LayoutContext = .{ .textWidthFn = testTextWidth, .line_height = 8 };
    try testing.expectEqual(@as(u16, 8), ctx.nativeControlH(10)); // avail_h=10 > 0 → line_height
    try testing.expectEqual(@as(u16, 0), ctx.nativeControlH(0)); // avail_h=0 → 0 (zero-height contract)
}

test "nativeControlH: native ctx (pixel non-null) returns line_height + 2×(bevel_width + control_pad)" {
    // Default PixelMetrics: bevel_width=2, control_pad=4 → extra = 2×(2+4) = 12.
    const m = PixelMetrics{};
    const ctx: LayoutContext = .{ .textWidthFn = testTextWidth, .line_height = 8, .pixel = &m };
    // 8 + 2×(2+4) = 8 + 12 = 20 px.
    try testing.expectEqual(@as(u16, 20), ctx.nativeControlH(100));
    // zero-height contract still applies even with pixel set:
    try testing.expectEqual(@as(u16, 0), ctx.nativeControlH(0));
}

test "nativeControlH: custom pixel metrics produce the expected chrome-inclusive height" {
    // bevel_width=1, control_pad=3 → extra = 2×(1+3) = 8; line_height=10 → h=18.
    const m = PixelMetrics{ .bevel_width = 1, .control_pad = 3 };
    const ctx: LayoutContext = .{ .textWidthFn = testTextWidth, .line_height = 10, .pixel = &m };
    try testing.expectEqual(@as(u16, 18), ctx.nativeControlH(100));
}

test "nativeIndicatorH: cell ctx (pixel=null) returns line_height unchanged" {
    const ctx: LayoutContext = .{ .textWidthFn = testTextWidth, .line_height = 8 };
    try testing.expectEqual(@as(u16, 8), ctx.nativeIndicatorH(10));
    try testing.expectEqual(@as(u16, 0), ctx.nativeIndicatorH(0));
}

test "nativeIndicatorH: native ctx — max(checkbox_box_px, line_height + 2×control_pad)" {
    // Default: checkbox_box_px=13, control_pad=4, line_height=8 → text_h = 8+8=16; max(13,16)=16.
    const m = PixelMetrics{};
    const ctx: LayoutContext = .{ .textWidthFn = testTextWidth, .line_height = 8, .pixel = &m };
    try testing.expectEqual(@as(u16, 16), ctx.nativeIndicatorH(100));
    // zero-height contract:
    try testing.expectEqual(@as(u16, 0), ctx.nativeIndicatorH(0));
}

test "nativeIndicatorH: when checkbox_box_px > line_height + 2×control_pad, the box drives height" {
    // Large indicator: checkbox_box_px=32, control_pad=2, line_height=8 → text_h=8+4=12; max(32,12)=32.
    const m = PixelMetrics{ .checkbox_box_px = 32, .control_pad = 2 };
    const ctx: LayoutContext = .{ .textWidthFn = testTextWidth, .line_height = 8, .pixel = &m };
    try testing.expectEqual(@as(u16, 32), ctx.nativeIndicatorH(100));
}

test "nativeControlH / nativeIndicatorH: cell context (layout.cell) is unchanged (revert-proof guard)" {
    // The canonical cell context must return line_height=1 unchanged — the hard non-regression.
    try testing.expectEqual(@as(u16, 1), cell.nativeControlH(5));
    try testing.expectEqual(@as(u16, 1), cell.nativeIndicatorH(5));
    try testing.expectEqual(@as(u16, 0), cell.nativeControlH(0));
    try testing.expectEqual(@as(u16, 0), cell.nativeIndicatorH(0));
}

test "sashGripPx: a bevel stroke each side, never under 4 px, saturating" {
    try std.testing.expectEqual(@as(u16, 4), sashGripPx(0));
    try std.testing.expectEqual(@as(u16, 4), sashGripPx(2));
    try std.testing.expectEqual(@as(u16, 6), sashGripPx(3));
    try std.testing.expectEqual(@as(u16, std.math.maxInt(u16)), sashGripPx(std.math.maxInt(u16)));
}

test "labelWidth: a marked label measures without its marker" {
    try std.testing.expectEqual(cell.textWidth("Save"), cell.labelWidth("&Save", true));
    try std.testing.expectEqual(cell.textWidth("&Save"), cell.labelWidth("&Save", false));
}
