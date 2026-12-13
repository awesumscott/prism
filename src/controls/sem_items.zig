//! The semantic face's bounded scratch, shared by the controls that derive one stub node per row
//! (`ContextMenu`, `CompletionPopup`): the row cap, the name-arena cap, and the never-clamp-silently fit check.

/// Maximum rows exposed in the semantic face (the visual render is unbounded).
pub const MAX_SEM_ITEMS: usize = 64;

/// Name-arena capacity in bytes across one face's rows.
pub const SEM_NAMES_CAP: usize = MAX_SEM_ITEMS * 64;

/// Would a face of `rows` rows whose names total `name_bytes` bytes fit without a drop?
pub fn semFits(rows: usize, name_bytes: usize) bool {
    return rows <= MAX_SEM_ITEMS and name_bytes <= SEM_NAMES_CAP;
}

/// `semFits` over a slice of names.
pub fn namesFit(names: []const []const u8) bool {
    var bytes: usize = 0;
    for (names) |n| bytes += n.len;
    return semFits(names.len, bytes);
}

test "namesFit: the row cap and the arena cap each refuse" {
    const std = @import("std");
    const row: [1][]const u8 = .{"x"};
    var many: [MAX_SEM_ITEMS + 1][]const u8 = undefined;
    @memset(&many, "x");
    try std.testing.expect(namesFit(&row));
    try std.testing.expect(namesFit(many[0..MAX_SEM_ITEMS]));
    try std.testing.expect(!namesFit(&many));
    const big: [SEM_NAMES_CAP + 1]u8 = @splat('a');
    try std.testing.expect(!namesFit(&.{&big}));
}
