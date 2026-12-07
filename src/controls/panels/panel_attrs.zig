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

/// Split `pool` among the entries of `weights` in proportion (`weight * pool / Σweight`), writing each
/// share to the same index of `out`. The rounding remainder goes to the first entry with a nonzero
/// weight, so the shares sum to `pool` exactly (whenever Σweight > 0). A zero weight gets 0; all-zero
/// weights give all-zero shares. The one rule `Grid`'s star tracks and `TileBox`'s peers both use.
pub fn distributeWeighted(weights: []const u16, pool: u16, out: []u16) void {
    var total: u32 = 0;
    for (weights) |w| total += w;
    @memset(out[0..weights.len], 0);
    if (total == 0) return;
    var assigned: u32 = 0;
    for (weights, 0..) |w, i| {
        const share: u16 = @intCast(@as(u32, pool) * w / total); // <= pool: w <= total
        out[i] = share;
        assigned += share;
    }
    for (weights, 0..) |w, i| {
        if (w == 0) continue;
        out[i] +|= @intCast(pool - assigned);
        break;
    }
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

test "distributeWeighted: shares by weight, remainder to the first weighted entry, zero weights get zero" {
    var out: [4]u16 = undefined;
    distributeWeighted(&.{ 0, 1, 1, 1 }, 10, &out);
    try testing.expectEqualSlices(u16, &.{ 0, 4, 3, 3 }, &out);
    distributeWeighted(&.{ 1, 3 }, 40, out[0..2]);
    try testing.expectEqualSlices(u16, &.{ 10, 30 }, out[0..2]);
    distributeWeighted(&.{ 0, 0 }, 40, out[0..2]);
    try testing.expectEqualSlices(u16, &.{ 0, 0 }, out[0..2]);
    distributeWeighted(&.{ 40000, 40000 }, 65535, out[0..2]);
    try testing.expectEqual(@as(u32, 65535), @as(u32, out[0]) + out[1]);
}
