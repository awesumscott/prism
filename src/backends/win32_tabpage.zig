//! Where a native tab control's page content sits: the TCM_ADJUSTRECT display rect plus page padding (01M8X8EN3),
//! and the decoding of the probe reply that supplies it (`insetFromAdjusted`). Pure integers, so `build.zig` runs these tests on any host, like `win32_coords.zig`.
//!
//! SysTabControl32 draws the strip across the top and a frame (a border band) around the page area on the left, right
//! and bottom. A page widget placed flush at `x = r.x` laps that frame. `TabControl.arrangeFn` lays the SELECTED page
//! out with `TabControl.pageRect`, and `Window.realizeTabPages` lays every OTHER page out with the same method, so
//! switching tabs cannot shift a page.

const std = @import("std");
const prism = @import("prism");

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

/// Which tab page a realized widget belongs to: the entry index of the TabControl that owns it and the page's
/// index. `owner == null` is a widget outside every tab page. A nested TabControl's own entry is tagged as a
/// widget of the OUTER page; its pages' widgets are tagged with it as owner.
pub const Tag = struct { owner: ?usize = null, page: i16 = -1 };

/// What a tab switch does to each entry (`tags` is the window's widget list, in creation order, so an owner's
/// index is always below its widgets'): `true` = show, `false` = hide, `null` = untouched. Entries owned by
/// `tab` follow `page == new_page`. A nested tab's page widgets follow their ancestor: hidden with it, and shown
/// again only when they are on that nested tab's own selected page (`selected[i]`, the page of tab entry `i`).
/// Entries of any other TabControl are never touched, so two tabs switch independently.
pub fn applySelection(tags: []const Tag, selected: []const i16, tab: usize, new_page: i16, out: []?bool) void {
    std.debug.assert(tags.len == selected.len and tags.len == out.len);
    for (tags, 0..) |t, i| {
        out[i] = null;
        const o = t.owner orelse continue;
        if (o == tab) {
            out[i] = (t.page == new_page);
        } else if (o < i) {
            if (out[o]) |ancestor_shown| out[i] = ancestor_shown and t.page == selected[o];
        }
    }
}

const testing = std.testing;

test "applySelection: two TabControls switch independently" {
    // 0: tab A, 1: A page0 widget, 2: A page1 widget, 3: tab B, 4: B page0 widget, 5: B page1 widget
    const tags = [_]Tag{ .{}, .{ .owner = 0, .page = 0 }, .{ .owner = 0, .page = 1 }, .{}, .{ .owner = 3, .page = 0 }, .{ .owner = 3, .page = 1 } };
    const sel = [_]i16{ 0, -1, -1, 0, -1, -1 };
    var out: [6]?bool = undefined;
    applySelection(&tags, &sel, 0, 1, &out);
    try testing.expectEqual(@as(?bool, false), out[1]);
    try testing.expectEqual(@as(?bool, true), out[2]);
    try testing.expectEqual(@as(?bool, null), out[4]); // B's pages are not A's to hide
    try testing.expectEqual(@as(?bool, null), out[5]);
    try testing.expectEqual(@as(?bool, null), out[0]);
}

test "applySelection: a nested tab's pages hide with the outer page and show only on their own selected page" {
    // 0: outer tab, 1: outer p0 widget, 2: nested tab (outer p1), 3: nested p0 widget, 4: nested p1 widget, 5: outer p1 widget
    const tags = [_]Tag{ .{}, .{ .owner = 0, .page = 0 }, .{ .owner = 0, .page = 1 }, .{ .owner = 2, .page = 0 }, .{ .owner = 2, .page = 1 }, .{ .owner = 0, .page = 1 } };
    const sel = [_]i16{ 0, -1, 1, -1, -1, -1 }; // the nested tab shows its page 1
    var out: [6]?bool = undefined;
    applySelection(&tags, &sel, 0, 1, &out); // outer -> page 1
    try testing.expectEqual(@as(?bool, false), out[1]);
    try testing.expectEqual(@as(?bool, true), out[2]);
    try testing.expectEqual(@as(?bool, false), out[3]); // nested page 0: not the nested tab's selection
    try testing.expectEqual(@as(?bool, true), out[4]);
    try testing.expectEqual(@as(?bool, true), out[5]);
    applySelection(&tags, &sel, 0, 0, &out); // outer -> page 0: the nested tab's pages all hide with it
    try testing.expectEqual(@as(?bool, true), out[1]);
    try testing.expectEqual(@as(?bool, false), out[2]);
    try testing.expectEqual(@as(?bool, false), out[3]);
    try testing.expectEqual(@as(?bool, false), out[4]);
    // switching the NESTED tab touches only its own pages
    applySelection(&tags, &sel, 2, 0, &out);
    try testing.expectEqual(@as(?bool, null), out[1]);
    try testing.expectEqual(@as(?bool, true), out[3]);
    try testing.expectEqual(@as(?bool, false), out[4]);
    try testing.expectEqual(@as(?bool, null), out[5]);
}

test "insetFromAdjusted: a real reply becomes the four insets; an untouched or nonsense rect is null" {
    // v5 SysTabControl32, 96 dpi, DEFAULT_GUI_FONT, measured on Windows 2026-12-03.
    try testing.expectEqual(prism.TabDisplayInset{ .left = 4, .top = 22, .right = 4, .bottom = 4 }, insetFromAdjusted(4, 22, 996, 996).?);
    try testing.expect(insetFromAdjusted(0, 0, probe_w, probe_h) == null); // the call did nothing
    try testing.expect(insetFromAdjusted(-1, 22, 996, 996) == null);
    try testing.expect(insetFromAdjusted(4, 22, 1001, 996) == null);
    try testing.expect(insetFromAdjusted(4, 996, 996, 22) == null); // inverted
    try testing.expect(insetFromAdjusted(4, 500, 996, 996) == null); // a strip half the probe tall
}
