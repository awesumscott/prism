//! The scroll-code arithmetic of the native scroll bars (the `.scrollviewer` host's frame bars and the standalone `.scrollbar`
//! kind), and the follow-tail "at the bottom" test: pure integers, so `build.zig` runs these tests on any host.
//!
//! Two traps this module exists for. A thumb drag's position comes from `GetScrollInfo(SIF_TRACKPOS).nTrackPos`, a 32-bit
//! value: the HIWORD of the message's wParam is 16 bits, so past 32767 px a drag read negative. And a scroll range's `nMax` is
//! INCLUSIVE (the thumb's last position is `nMax - nPage + 1`), so "at the bottom" is `pos + page > max`, not `>=`.

const std = @import("std");

/// Scroll codes carried in LOWORD(wParam) of WM_HSCROLL / WM_VSCROLL (winuser.h).
pub const SB_LINEUP: u16 = 0;
pub const SB_LINEDOWN: u16 = 1;
pub const SB_PAGEUP: u16 = 2;
pub const SB_PAGEDOWN: u16 = 3;
pub const SB_THUMBPOSITION: u16 = 4;
pub const SB_THUMBTRACK: u16 = 5;
pub const SB_TOP: u16 = 6;
pub const SB_BOTTOM: u16 = 7;
pub const SB_ENDSCROLL: u16 = 8;

/// The part of a SCROLLINFO the step arithmetic reads. `max` is inclusive, as in the OS.
pub const Info = struct {
    pos: i32,
    page: u32,
    max: i32,
};

/// The furthest the thumb can sit: `max - page + 1`, never below 0.
pub fn travelMax(info: Info) i32 {
    const page: i64 = info.page;
    return @intCast(std.math.clamp(@as(i64, info.max) - page + 1, 0, std.math.maxInt(i32)));
}

/// The position a scroll message asks for, clamped to `[0, travelMax]`. `track` is the thumb's drag position for
/// SB_THUMBTRACK / SB_THUMBPOSITION (`nTrackPos`, never the 16-bit HIWORD); `line_step` is one SB_LINEUP / SB_LINEDOWN, in the
/// bar's own units (a line of text for a pixel host). SB_ENDSCROLL and unknown codes keep `info.pos`.
pub fn scrollStep(code: u16, track: i32, info: Info, line_step: i32) i32 {
    const page: i64 = info.page;
    const pos: i64 = info.pos;
    const step: i64 = @max(line_step, 1);
    const want: i64 = switch (code) {
        SB_LINEUP => pos - step,
        SB_LINEDOWN => pos + step,
        SB_PAGEUP => pos - page,
        SB_PAGEDOWN => pos + page,
        SB_TOP => 0,
        SB_BOTTOM => travelMax(info),
        SB_THUMBTRACK, SB_THUMBPOSITION => track,
        else => pos,
    };
    return @intCast(std.math.clamp(want, 0, travelMax(info)));
}

/// Is the view at the end of a range of inclusive `max`? A bar with no range reads pinned.
pub fn atBottom(pos: i32, page: u32, max: i32) bool {
    return @as(i64, pos) + page > max;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "scrollStep: a thumb drag past 32767 px keeps its 32-bit position" {
    const info: Info = .{ .pos = 0, .page = 100, .max = 99_999 };
    try testing.expectEqual(@as(i32, 40_000), scrollStep(SB_THUMBTRACK, 40_000, info, 16));
    try testing.expectEqual(@as(i32, 40_000), scrollStep(SB_THUMBPOSITION, 40_000, info, 16));
    // a track position past the travel clamps to it
    try testing.expectEqual(@as(i32, 99_900), scrollStep(SB_THUMBTRACK, 200_000, info, 16));
}

test "scrollStep: a line moves by the line step, a page by nPage, ends jump" {
    const info: Info = .{ .pos = 500, .page = 100, .max = 999 };
    try testing.expectEqual(@as(i32, 516), scrollStep(SB_LINEDOWN, 0, info, 16));
    try testing.expectEqual(@as(i32, 484), scrollStep(SB_LINEUP, 0, info, 16));
    try testing.expectEqual(@as(i32, 600), scrollStep(SB_PAGEDOWN, 0, info, 16));
    try testing.expectEqual(@as(i32, 400), scrollStep(SB_PAGEUP, 0, info, 16));
    try testing.expectEqual(@as(i32, 0), scrollStep(SB_TOP, 0, info, 16));
    try testing.expectEqual(@as(i32, 900), scrollStep(SB_BOTTOM, 0, info, 16)); // max - page + 1
    try testing.expectEqual(@as(i32, 500), scrollStep(SB_ENDSCROLL, 0, info, 16));
    try testing.expectEqual(@as(i32, 500), scrollStep(99, 0, info, 16));
}

test "scrollStep: clamps at both ends, and a bar with no travel stays at 0" {
    const near_end: Info = .{ .pos = 895, .page = 100, .max = 999 };
    try testing.expectEqual(@as(i32, 900), scrollStep(SB_LINEDOWN, 0, near_end, 16));
    const top: Info = .{ .pos = 3, .page = 100, .max = 999 };
    try testing.expectEqual(@as(i32, 0), scrollStep(SB_LINEUP, 0, top, 16));
    const none: Info = .{ .pos = 0, .page = 100, .max = 50 };
    try testing.expectEqual(@as(i32, 0), travelMax(none));
    try testing.expectEqual(@as(i32, 0), scrollStep(SB_PAGEDOWN, 0, none, 16));
    // a zero line step is still a step
    try testing.expectEqual(@as(i32, 501), scrollStep(SB_LINEDOWN, 0, .{ .pos = 500, .page = 100, .max = 999 }, 0));
}

test "atBottom: the last thumb position is max - page + 1; one line above is not the bottom" {
    const page: u32 = 100;
    const max: i32 = 999;
    try testing.expect(atBottom(max - @as(i32, page) + 1, page, max));
    try testing.expect(!atBottom(max - @as(i32, page) + 1 - 16, page, max));
    try testing.expect(!atBottom(max - @as(i32, page), page, max)); // the off-by-one the `>=` form got wrong
    try testing.expect(atBottom(0, 100, 50)); // no range: pinned
}
