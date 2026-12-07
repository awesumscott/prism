//! Native StatusBar decisions — the platform-free half (01M8W93NC). Pane edges (units x `unit_w`, `.fit` to the
//! text) and which parts are truncated are decided by `StatusBar.paneEdgesIn` / `truncatedIn` (host-tested in
//! status_bar.zig); this file holds what is specific to `msctls_statusbar32`: the message/style constants, the
//! per-part chrome derived from the bar's real `SB_GETBORDERS` metrics, and which tooltip text a part gets.
//!
//! What the tooltip logic relies on (commctrl.h / MSDN, not runtime-verified here — no real Windows): the bar
//! must be created with `SBARS_TOOLTIPS` (the style is read at creation only), and `SB_SETTIPTEXTW` supplies a
//! part's tip text. MSDN describes the tip as shown for a part whose text is truncated. Because that wording is
//! the only documented trigger, we never depend on it for correctness: only a part we measured as truncated
//! carries tip text, every other part is set to the empty string (no tip), so the outcome is the same whether
//! Windows shows tips for all parts or only for truncated ones.
//!
//! No extern, no `@compileError` guard: `zig build test` runs this on any host.

const std = @import("std");

pub const SBARS_TOOLTIPS: u32 = 0x0800; // commctrl.h: enable per-part tooltips (creation-time style)
pub const SB_GETBORDERS: u32 = 0x0407; // WM_USER+7 — lParam = *i32[3]: horizontal border, vertical border, gap between parts
pub const SB_SETTIPTEXTW: u32 = 0x0411; // WM_USER+17 — wParam = part index, lParam = LPCWSTR tip text

/// The three values `SB_GETBORDERS` writes: the bar's horizontal and vertical inner borders and the spacing
/// between adjacent parts, all in device pixels.
pub const Borders = struct { horz: u16 = 0, vert: u16 = 0, gap: u16 = 0 };

/// Decode the `i32[3]` `SB_GETBORDERS` fills (negative / absurd values clamp to 0).
pub fn bordersFromRaw(raw: [3]i32) Borders {
    const f = struct {
        fn c(v: i32) u16 {
            return @intCast(std.math.clamp(v, 0, 0xFFFF));
        }
    }.c;
    return .{ .horz = f(raw[0]), .vert = f(raw[1]), .gap = f(raw[2]) };
}

/// What one part spends beyond its text, in device pixels: the bar's horizontal border and the control padding
/// on both sides plus the spacing to the neighbouring part. The text inset inside a part is not exposed by any
/// message, so the padding side is the theme's `control_pad` (already scaled to the window's DPI) — an
/// estimate that errs wide, which only makes a `.fit` part slightly roomy and a truncation test slightly eager.
pub fn partChrome(b: Borders, control_pad: u16) u16 {
    return 2 *| (b.horz +| control_pad) +| b.gap;
}

/// The client height left for the tree once the status bar's `bar_h` is taken off `client_h`. Saturating: a
/// minimized or tiny client is shorter than the bar, and a plain `-` would underflow the u16.
pub fn clientBelowBar(client_h: u16, bar_h: u16) u16 {
    return client_h -| bar_h;
}

/// The tooltip text for a part: the full pane text when it is truncated, else empty (clears any earlier tip).
pub fn tipFor(truncated: bool, text: []const u8) []const u8 {
    return if (truncated) text else "";
}

const testing = std.testing;

test "bordersFromRaw: decodes the three SB_GETBORDERS values and clamps negatives" {
    const b = bordersFromRaw(.{ 2, 3, 2 });
    try testing.expectEqual(@as(u16, 2), b.horz);
    try testing.expectEqual(@as(u16, 3), b.vert);
    try testing.expectEqual(@as(u16, 2), b.gap);
    const z = bordersFromRaw(.{ -1, 0, 70000 });
    try testing.expectEqual(@as(u16, 0), z.horz);
    try testing.expectEqual(@as(u16, 0xFFFF), z.gap);
}

test "partChrome: both sides' border + padding plus the part gap" {
    try testing.expectEqual(@as(u16, 2 * (2 + 3) + 2), partChrome(.{ .horz = 2, .vert = 3, .gap = 2 }, 3));
    try testing.expectEqual(@as(u16, 0), partChrome(.{}, 0));
}

test "tipFor: text only for a truncated part, empty (clearing) otherwise" {
    try testing.expectEqualStrings("a long message", tipFor(true, "a long message"));
    try testing.expectEqualStrings("", tipFor(false, "short"));
}

test "clientBelowBar: saturates at zero on a client shorter than the bar" {
    try testing.expectEqual(@as(u16, 0), clientBelowBar(0, 22));
    try testing.expectEqual(@as(u16, 10), clientBelowBar(32, 22));
}
