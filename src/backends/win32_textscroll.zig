//! What a native TextArea EDIT's scroll and selection do when the model pushes new text (01M970S55): the platform-free half.
//!
//! `SetWindowTextW` resets an EDIT's first visible line and caret to the top. Only a `follow_tail` log whose reader was at the
//! bottom re-pins to the end; every other push (a live refresh of an ordinary TextArea, a paged-up log) must leave the reader
//! where they were, as the terminal backend's `scroll` does. The win32 glue reads (first visible line, selection) before the
//! push, calls `decide` after it, and applies the answer: selection first, then `EM_LINESCROLL` by (line - current first line).
//!
//! The EDIT has no ES_AUTOHSCROLL (it wraps), so there is no horizontal scroll position to keep.

const std = @import("std");

/// A selection in UTF-16 units of the EDIT's text (start may exceed end only if the caller says so; both are clamped alike).
pub const Sel = struct { start: u32, end: u32 };

pub const Action = union(enum) {
    /// Pin to the end: caret to the text end, then scroll it into view (the follow-tail log stance).
    repin,
    /// Put the selection back, then scroll so `line` is the first visible line.
    restore: struct { line: u32, sel: Sel },
};

/// `first_line` and `sel` were read before the push; `line_count` (>= 1 for an EDIT) and `text_len` (UTF-16 units) are the
/// new text's. `was_at_bottom` is meaningful only under `follow_tail`.
pub fn decide(first_line: u32, sel: Sel, line_count: u32, text_len: u32, follow_tail: bool, was_at_bottom: bool) Action {
    if (follow_tail and was_at_bottom) return .repin;
    const last_line = if (line_count == 0) 0 else line_count - 1;
    return .{ .restore = .{
        .line = @min(first_line, last_line),
        .sel = .{ .start = @min(sel.start, text_len), .end = @min(sel.end, text_len) },
    } };
}

/// The relative `EM_LINESCROLL` amount that takes the view from `current` first line to `target`.
pub fn scrollDelta(target: u32, current: u32) i32 {
    return @intCast(@as(i64, target) - @as(i64, current));
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "decide: a plain re-push keeps the first line and the selection" {
    const a = decide(40, .{ .start = 5, .end = 9 }, 200, 5000, false, true);
    try testing.expectEqual(@as(u32, 40), a.restore.line);
    try testing.expectEqual(Sel{ .start = 5, .end = 9 }, a.restore.sel);
}

test "decide: a follow_tail log paged up keeps its line instead of jumping to the top or the end" {
    const a = decide(12, .{ .start = 0, .end = 0 }, 300, 9000, true, false);
    try testing.expectEqual(@as(u32, 12), a.restore.line);
}

test "decide: a follow_tail log at the bottom re-pins" {
    try testing.expect(decide(280, .{ .start = 0, .end = 0 }, 300, 9000, true, true) == .repin);
}

test "decide: without follow_tail, at-bottom does not re-pin" {
    try testing.expect(decide(280, .{ .start = 0, .end = 0 }, 300, 9000, false, true) == .restore);
}

test "decide: shrunk text clamps the line and the selection" {
    const a = decide(90, .{ .start = 400, .end = 450 }, 10, 120, false, true);
    try testing.expectEqual(@as(u32, 9), a.restore.line);
    try testing.expectEqual(Sel{ .start = 120, .end = 120 }, a.restore.sel);
    const e = decide(3, .{ .start = 7, .end = 7 }, 0, 0, false, true); // an empty text reports no lines to a caller that guessed
    try testing.expectEqual(@as(u32, 0), e.restore.line);
    try testing.expectEqual(Sel{ .start = 0, .end = 0 }, e.restore.sel);
}

test "scrollDelta: relative to where the reset left the view" {
    try testing.expectEqual(@as(i32, 40), scrollDelta(40, 0));
    try testing.expectEqual(@as(i32, 0), scrollDelta(0, 0));
    try testing.expectEqual(@as(i32, -3), scrollDelta(2, 5));
}
