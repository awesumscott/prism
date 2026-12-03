//! Where a native tab control's page content sits: the TCM_ADJUSTRECT display rect plus page padding (01M8X8EN3),
//! and the decoding of the probe reply that supplies it (`insetFromAdjusted`). Pure integers, so `build.zig` runs these tests on any host, like `win32_coords.zig`.
//!
//! SysTabControl32 draws the strip across the top and a frame (a border band) around the page area on the left, right
//! and bottom. A page widget placed flush at `x = r.x` laps that frame. `TabControl.arrangeFn` lays the SELECTED page
//! out with `TabControl.pageRect`; `Window.realizeTabPages` lays every OTHER page out with `pageRect` here. The two
//! MUST agree or switching tabs shifts the page by the difference, so a test below drives both from the same measured
//! `TabControl` and asserts equality.

const std = @import("std");
const prism = @import("prism");
const Rect = prism.Rect;

/// The page rect inside `outer` (the tab control's arranged rect): below the strip, inset by the frame band
/// (`frame_pad`, left/right/bottom) plus `page_pad` on all four sides. Both zero (the cell projection) gives everything
/// below the strip, full width. Saturating; never wraps on a rect smaller than its insets.
pub fn pageRect(outer: Rect, strip_h: u16, frame_pad: u16, page_pad: u16) Rect {
    const side = frame_pad +| page_pad; // left, right and bottom
    const top = strip_h +| page_pad;
    const h_used = top +| side;
    const w_used = side +| side;
    return .{
        .x = outer.x +| side,
        .y = outer.y +| top,
        .w = if (outer.w > w_used) outer.w - w_used else 0,
        .h = if (outer.h > h_used) outer.h - h_used else 0,
    };
}

/// The probe tab's size for `TCM_ADJUSTRECT`: large enough that one tab never wraps or clips, so the reply is the strip
/// and frame alone.
pub const probe_w: i32 = 1000;
pub const probe_h: i32 = 1000;

/// The display-rect inset from a `TCM_ADJUSTRECT(FALSE)` reply for a `probe_w` x `probe_h` window rect. Null when the reply
/// is not a rect inside the probe with a strip above it (the call failed or left the rect untouched), so the caller keeps
/// `TabControl`'s estimate.
pub fn insetFromAdjusted(left: i32, top: i32, right: i32, bottom: i32) ?prism.TabDisplayInset {
    if (left < 0 or top <= 0 or right > probe_w or bottom > probe_h) return null; // top 0: no strip was subtracted
    if (left >= right or top >= bottom) return null;
    const max_inset = 200; // a strip or frame past this is not a reply about one row of tabs
    const r = probe_w - right;
    const b = probe_h - bottom;
    if (left > max_inset or top > max_inset or r > max_inset or b > max_inset) return null;
    return .{ .left = @intCast(left), .top = @intCast(top), .right = @intCast(r), .bottom = @intCast(b) };
}

const testing = std.testing;

test "insetFromAdjusted: a real reply becomes the four insets; an untouched or nonsense rect is null" {
    // v5 SysTabControl32, 96 dpi, DEFAULT_GUI_FONT, measured on Windows 2026-12-03.
    try testing.expectEqual(prism.TabDisplayInset{ .left = 4, .top = 22, .right = 4, .bottom = 4 }, insetFromAdjusted(4, 22, 996, 996).?);
    try testing.expect(insetFromAdjusted(0, 0, probe_w, probe_h) == null); // the call did nothing
    try testing.expect(insetFromAdjusted(-1, 22, 996, 996) == null);
    try testing.expect(insetFromAdjusted(4, 22, 1001, 996) == null);
    try testing.expect(insetFromAdjusted(4, 996, 996, 22) == null); // inverted
    try testing.expect(insetFromAdjusted(4, 500, 996, 996) == null); // a strip half the probe tall
}

test "pageRect: zero frame and pad (cell projection) is everything below the strip, full width" {
    const r = pageRect(.{ .x = 2, .y = 1, .w = 30, .h = 10 }, 1, 0, 0);
    try testing.expectEqual(Rect{ .x = 2, .y = 2, .w = 30, .h = 9 }, r);
}

test "pageRect: the page is inset from the left, right and bottom frame, and from the strip, by frame + pad" {
    const r = pageRect(.{ .x = 10, .y = 20, .w = 200, .h = 100 }, 24, 3, 4);
    try testing.expectEqual(@as(u16, 17), r.x); // 10 + 3 + 4
    try testing.expectEqual(@as(u16, 48), r.y); // 20 + 24 + 4
    try testing.expectEqual(@as(u16, 186), r.w); // 200 - 2 * 7
    try testing.expectEqual(@as(u16, 65), r.h); // 100 - (24 + 4) - 7
    // right and bottom gaps equal the left gap: symmetric padding.
    try testing.expectEqual(r.x - 10, (10 + 200) - (r.x + r.w));
    try testing.expectEqual(r.x - 10, (20 + 100) - (r.y + r.h));
}

test "pageRect: a rect smaller than its insets collapses to zero without wrapping" {
    const r = pageRect(.{ .x = 0, .y = 0, .w = 5, .h = 5 }, 24, 3, 4);
    try testing.expectEqual(@as(u16, 0), r.w);
    try testing.expectEqual(@as(u16, 0), r.h);
}

test "agreement: realizeTabPages' rect equals the rect TabControl arranges the selected page into, both projections" {
    var tb = prism.TextBlock.init("page");
    const pages = [_]prism.TabPage{.{ .title = "One", .content = &tb.control }};
    const pm = prism.PixelMetrics{};
    var pix_ctx = prism.layout.cell;
    pix_ctx.unit_w = 7;
    pix_ctx.unit_h = 14; // > 1 => the native (win32) shape: frame_pad and page_pad both live
    pix_ctx.line_height = 14;
    pix_ctx.pixel = &pm;
    for ([_]prism.LayoutContext{ prism.layout.cell, pix_ctx }) |ctx| {
        var tc = prism.TabControl.init(&pages);
        const outer = Rect{ .x = 5, .y = 6, .w = 300, .h = 200 };
        _ = tc.control.measure(.{ .w = outer.w, .h = outer.h }, ctx);
        tc.control.arrange(outer);
        const want = tb.control.rect; // where arrangeFn put the selected page
        const got = pageRect(outer, tc.strip_h, tc.frame_pad, tc.page_pad);
        try testing.expectEqual(want, got);
        if (ctx.unit_h > 1) {
            try testing.expect(tc.page_pad > 0 and tc.frame_pad > 0); // the pixel leg is non-vacuous
            try testing.expect(got.x > outer.x + tc.frame_pad); // inset from the frame's left edge
        } else {
            try testing.expectEqual(@as(u16, 0), tc.page_pad); // the TUI loses no cell per side
            try testing.expectEqual(outer.x, got.x);
            try testing.expectEqual(outer.w, got.w);
        }
    }
}
