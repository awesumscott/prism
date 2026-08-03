//! frame_glyphs — the single-line box-drawing frame glyph set shared by every bordered-container
//! control (`Border`, `GroupBox`, `Card`): the six corner/edge pieces of a 1-cell frame, plus the
//! tier-aware pick between the unicode/cp437 form and the ascii7 fallback.
//!
//! Extracted 2026-08-03 (reuse sweep): all three carried a byte-identical `Glyphs` struct type and
//! the same single-line constant VALUES under three different local names (`light`/`unicode_g`,
//! `ascii`/`ascii_g` — a naming drift that was itself a symptom of the copy). `Border` additionally
//! supports a DOUBLE-line frame (`thickness >= 2`), which only it needs — it reuses `single`/
//! `single_ascii` here for the single-line half of its own selection and keeps its own double-line
//! constants + the thickness-aware picker (its shape genuinely differs from the other two's plain
//! tier switch, so it is NOT folded into `current()` below).

const core = @import("../core/core.zig");

/// The six pieces of a 1-cell box frame.
pub const Glyphs = struct { tl: []const u8, tr: []const u8, bl: []const u8, br: []const u8, h: []const u8, v: []const u8 };

pub const single: Glyphs = .{ .tl = "┌", .tr = "┐", .bl = "└", .br = "┘", .h = "─", .v = "│" };
pub const single_ascii: Glyphs = .{ .tl = "+", .tr = "+", .bl = "+", .br = "+", .h = "-", .v = "|" };

/// The tier-aware pick `GroupBox`/`Card` (and any future plain-frame consumer) need directly:
/// unicode/cp437 ⇒ `single`, ascii7 ⇒ `single_ascii`.
pub fn current() Glyphs {
    return switch (core.glyphs.current()) {
        .unicode, .cp437 => single,
        .ascii7 => single_ascii,
    };
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const std = @import("std");
const testing = std.testing;

test "current: picks single on unicode/cp437, single_ascii on ascii7" {
    const saved = core.glyphs.mode;
    defer core.glyphs.mode = saved;

    core.glyphs.force(.unicode);
    try testing.expectEqualStrings("┌", current().tl);

    core.glyphs.force(.ascii7);
    try testing.expectEqualStrings("+", current().tl);
}
