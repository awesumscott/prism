//! Library-wide glyph TIER policy: how rich a glyph repertoire can the target render? Controls that
//! have multiple glyph forms (Checkbox, Border, …) query `current()` and pick the richest set the tier
//! supports — they own their actual glyph sets; this module only holds the *decision*.
//!
//! Tiers, increasing richness (each a superset of the previous for *our* purposes):
//!   .ascii7  — 7-bit ASCII only. No box-drawing ⇒ borders use `+ - |`; checkbox uses `[ ]`/`[x]`.
//!   .cp437   — IBM-PC / VGA text. HAS single + double box-drawing (─ ═ ║ ╔ …) but NO ballot boxes or
//!              emoji ⇒ borders get real frames, but checkbox still uses `[ ]`/`[x]`. (The Unicode `─`
//!              cells map to CP437 bytes at present-time — see `text/cp437.zig` — a VGA backend's job.)
//!   .unicode — full Unicode: ballot boxes ☐/☑, box-drawing, etc.
//!
//! Default is `.auto` → whatever the backend detected (initially `.unicode`, so the common case upgrades
//! with no app code). The backend records what it found (`Terminal.init` → `.unicode`/`.ascii7`; a future
//! VGA backend → `.cp437`). An app can force one tier library-wide, e.g. `prism.glyphs.force(.ascii7)`.

pub const Tier = enum { ascii7, cp437, unicode };

pub const Mode = union(enum) { auto, forced: Tier };

/// Library-wide setting. `.auto` follows detection (default); `.{ .forced = … }` pins a tier.
pub var mode: Mode = .auto;

var detected: Tier = .unicode; // backend-updated; default = assume Unicode (the modern terminal)

/// Record what the platform detected (called by the backend, e.g. from `Terminal.init`).
pub fn setDetected(t: Tier) void {
    detected = t;
}
/// Pin a tier library-wide, overriding detection (e.g. `glyphs.force(.ascii7)`). `mode = .auto` resets.
pub fn force(t: Tier) void {
    mode = .{ .forced = t };
}
/// The tier controls render for.
pub fn current() Tier {
    return switch (mode) {
        .auto => detected,
        .forced => |t| t,
    };
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const std = @import("std");
test "glyphs: auto follows detection; force pins a tier" {
    defer { // restore globals so test order doesn't matter
        mode = .auto;
        detected = .unicode;
    }
    setDetected(.unicode);
    try std.testing.expectEqual(Tier.unicode, current());
    setDetected(.ascii7); // a non-UTF-8 terminal
    try std.testing.expectEqual(Tier.ascii7, current());
    force(.unicode); // a forced tier overrides detection
    try std.testing.expectEqual(Tier.unicode, current());
    force(.cp437);
    try std.testing.expectEqual(Tier.cp437, current());
    mode = .auto; // back to following detection
    try std.testing.expectEqual(Tier.ascii7, current());
}
