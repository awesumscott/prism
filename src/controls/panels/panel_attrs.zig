//! Shared `attrsAt` body for every panel that stores optional per-child layout attrs in a
//! `child_attrs` slice and falls back to the type's zero value past the end. Extracted 2026-08-11
//! (reuse-sweep followups, Enix's prism-controls.md finding 6a) from 6 byte-identical copies across
//! `canvas.zig`/`dock_panel.zig`/`grid.zig`/`stack_panel.zig`/`uniform_grid.zig`/`wrap_panel.zig` —
//! each still keeps its own thin `fn attrsAt(self: *const P, i: usize) T` method (so call sites keep
//! reading `self.attrsAt(i)`), but the body is now one line delegating here.

/// `child_attrs[i]` if in range, else `T`'s default (`.{}`) — the fallback every panel's per-child
/// attrs type relies on (a child past the end of a caller-supplied `child_attrs` slice gets no
/// special treatment, not an out-of-bounds read).
pub fn attrsAt(comptime T: type, child_attrs: []const T, i: usize) T {
    return if (i < child_attrs.len) child_attrs[i] else .{};
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = @import("std").testing;

const Probe = struct { margin: u16 = 0 };

test "attrsAt: in-range index returns the stored attrs" {
    const attrs = [_]Probe{ .{ .margin = 5 }, .{ .margin = 9 } };
    try testing.expectEqual(@as(u16, 9), attrsAt(Probe, &attrs, 1).margin);
}

test "attrsAt: out-of-range index (including an empty slice) falls back to the default" {
    const attrs = [_]Probe{.{ .margin = 5 }};
    try testing.expectEqual(@as(u16, 0), attrsAt(Probe, &attrs, 1).margin);
    try testing.expectEqual(@as(u16, 0), attrsAt(Probe, &.{}, 0).margin);
}
