//! The native SplitView sash — the platform-free half (01M8W93NCZ).
//!
//! `SplitView` is a native CONTAINER: both children are realized as themselves and the divider is a small child
//! window (`PrismSash`) at the control's `VTable.sash` strip. What the strip means is decided here and in the control,
//! host-tested; `win32.zig` keeps the USER32 calls (create, capture, cursor, paint) and the cross-build as its gate.
//! The drag arithmetic is NOT here: the sash window forwards its pointer and arrow keys to the control's own
//! `on_pointer_event` / `on_keystroke`, so the clamp to `min_ratio` / `min_pane` is the one the cell and pixel projections
//! use. This module only translates between the two coordinate spaces and names the cursor.
//!
//! No extern, no `@compileError` guard: `zig build test` runs this on any host, like win32_list.zig.

const std = @import("std");
const prism = @import("prism");

/// A point in the split's own space: what `Control.on_pointer_event` takes.
pub const Point = struct { x: i32, y: i32 };

/// A pointer position in the sash window's client pixels (signed: a captured drag runs past every edge) as the split's
/// own coordinates. `split` and `sash` are both in the split's PARENT space (`Control.rect` and `Sash.rect`), so their
/// difference is scroll-invariant: under a scroll host the sash window itself sits at a scrolled position, but the
/// strip keeps its place relative to the split.
pub fn splitPoint(split: prism.Rect, sash: prism.Rect, px: i32, py: i32) Point {
    return .{
        .x = @as(i32, sash.x) - @as(i32, split.x) + px,
        .y = @as(i32, sash.y) - @as(i32, split.y) + py,
    };
}

/// `IDC_SIZEWE` / `IDC_SIZENS` (winuser.h): the cursor a strip takes. A vertical bar (panes side by side) is dragged
/// left and right.
pub const IDC_SIZEWE: usize = 32644;
pub const IDC_SIZENS: usize = 32645;

pub fn cursorId(vertical_bar: bool) usize {
    return if (vertical_bar) IDC_SIZEWE else IDC_SIZENS;
}

/// VK_LEFT..VK_DOWN (winuser.h).
pub const VK_LEFT: usize = 0x25;
pub const VK_UP: usize = 0x26;
pub const VK_RIGHT: usize = 0x27;
pub const VK_DOWN: usize = 0x28;

/// The keystroke the control's `on_keystroke` hears for a WM_KEYDOWN on the sash, or null for a key a sash does not take. The
/// control itself answers only its own axis's pair (Left/Right for a vertical bar, Up/Down for a horizontal one) and
/// declines the rest, which then fall through to the default window procedure.
pub fn keyFor(vk: usize) ?prism.Keystroke {
    return switch (vk) {
        VK_LEFT => prism.Keystroke.key(.arrow_left),
        VK_RIGHT => prism.Keystroke.key(.arrow_right),
        VK_UP => prism.Keystroke.key(.arrow_up),
        VK_DOWN => prism.Keystroke.key(.arrow_down),
        else => null,
    };
}

/// One divider unit in pixels: the grab strip. A bevel stroke on each side, never thinner than 4px, matching the
/// self-rendered sash's grip (`SplitView.paintFn`), so the same `divider` reads the same in both pixel projections.
/// `bevel_width` is the window's DPI-scaled stroke.
pub fn sashPx(bevel_width: u16) u16 {
    return prism.layout.sashGripPx(bevel_width);
}

/// Does the sash window need to move: has the model's strip left where the window was last put? The sync tick asks
/// this each pass, so a model-driven `setRatio` (a Signal, a key on a focused control) relays out without an
/// invalidation channel of its own.
pub fn needsMove(applied: prism.Rect, now: prism.Rect) bool {
    return !std.meta.eql(applied, now);
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "splitPoint: the sash window's pixels land in the split's space, past the edges included" {
    const split: prism.Rect = .{ .x = 10, .y = 20, .w = 200, .h = 100 };
    const sash: prism.Rect = .{ .x = 107, .y = 20, .w = 6, .h = 100 };
    const p = splitPoint(split, sash, 3, 50);
    try testing.expectEqual(@as(i32, 100), p.x); // 97 + 3 in the split
    try testing.expectEqual(@as(i32, 50), p.y);
    const left = splitPoint(split, sash, -200, -5); // a drag far past the top-left of the sash window
    try testing.expectEqual(@as(i32, -103), left.x);
    try testing.expectEqual(@as(i32, -5), left.y);
}

test "splitPoint: a split that is not at its parent's origin offsets by the strip, not the scroll" {
    // The same strip 40 units into a split at x = 300: the window may sit anywhere; the offset is model-relative.
    const p = splitPoint(.{ .x = 300, .y = 0 }, .{ .x = 340, .y = 0, .w = 4, .h = 10 }, 2, 1);
    try testing.expectEqual(@as(i32, 42), p.x);
}

test "cursorId: a vertical bar takes east-west, a horizontal bar north-south" {
    try testing.expectEqual(IDC_SIZEWE, cursorId(true));
    try testing.expectEqual(IDC_SIZENS, cursorId(false));
    try testing.expect(IDC_SIZEWE != IDC_SIZENS);
}

test "keyFor: the four arrows reach the control as arrow keystrokes, nothing else does" {
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.key(.arrow_left)), keyFor(VK_LEFT));
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.key(.arrow_right)), keyFor(VK_RIGHT));
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.key(.arrow_up)), keyFor(VK_UP));
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.key(.arrow_down)), keyFor(VK_DOWN));
    try testing.expectEqual(@as(?prism.Keystroke, null), keyFor(0x0D)); // Enter
    try testing.expectEqual(@as(?prism.Keystroke, null), keyFor(0x41)); // 'A'
}

test "sashPx: never thinner than a 4px grab, a bevel stroke each side beyond that" {
    try testing.expectEqual(@as(u16, 4), sashPx(1));
    try testing.expectEqual(@as(u16, 4), sashPx(2));
    try testing.expectEqual(@as(u16, 6), sashPx(3)); // a 150% window
}

test "needsMove: only a strip that left its place moves the window" {
    const r: prism.Rect = .{ .x = 5, .y = 0, .w = 4, .h = 90 };
    try testing.expect(!needsMove(r, r));
    try testing.expect(needsMove(r, .{ .x = 6, .y = 0, .w = 4, .h = 90 }));
    try testing.expect(needsMove(r, .{ .x = 5, .y = 0, .w = 4, .h = 91 }));
}

// ── the control end to end: a split whose children are native-shaped, laid out under the native context ──────

const SplitView = prism.SplitView;
const TextBlock = prism.TextBlock;

test "sash seam: the strip the backend hosts is where the control's drag, given the translated point, grabs it" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var sv = SplitView.init(&a.control, &b.control);
    var ctx = prism.layout.cell;
    ctx.unit_w = 8;
    ctx.unit_h = 16;
    ctx.sash_px = sashPx(2);
    _ = sv.control.measure(.{ .w = 300, .h = 120 }, ctx);
    sv.control.arrange(.{ .x = 12, .y = 30, .w = 300, .h = 120 });
    const sash = sv.control.vtable.sash.?(&sv.control).rect;
    try testing.expectEqual(@as(u16, 4), sash.w);
    // A press in the middle of the sash window (2px in), translated, is a press the control takes...
    const down = splitPoint(sv.control.rect, sash, 2, 60);
    try testing.expect(sv.control.on_pointer_event.?(&sv.control, .{ .phase = .down, .x = down.x, .y = down.y }, .{}));
    // ...and dragging the window's pointer 50px left moves the strip 50px left (within the clamp).
    const before = sv.sashRect().x;
    const mv = splitPoint(sv.control.rect, sash, 2 - 50, 60);
    _ = sv.control.on_pointer_event.?(&sv.control, .{ .phase = .move, .x = mv.x, .y = mv.y }, .{});
    sv.control.arrange(.{ .x = 12, .y = 30, .w = 300, .h = 120 });
    try testing.expect(needsMove(sash, sv.sashRect()));
    try testing.expect(@as(i32, before) - @as(i32, sv.sashRect().x) >= 49);
    _ = sv.control.on_pointer_event.?(&sv.control, .{ .phase = .up, .x = mv.x, .y = mv.y }, .{});
}
