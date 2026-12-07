//! Library-wide glyph TIER policy: how rich a glyph repertoire can the target render? Controls that
//! have multiple glyph forms (Checkbox, Border, …) query `current()` and pick the richest set the tier
//! supports — they own their actual glyph sets; this module only holds the *decision*.
//!
//! Tiers, increasing richness (each a superset of the previous for *our* purposes):
//!   .ascii7  — 7-bit ASCII only. No box-drawing ⇒ borders use `+ - |`; checkbox uses `[ ]`/`[x]`.
//!   .cp437   — IBM-PC / VGA text. HAS single + double box-drawing (─ ═ ║ ╔ …, tees and crosses), the
//!              shades/blocks (░▒▓█) and the pointer/arrow glyphs (▲▼►◄ ↑↓→←) but NO ballot boxes or
//!              emoji ⇒ borders get real frames, but checkbox still uses `[ ]`/`[x]`. Every glyph listed
//!              here encodes to its CP437 byte in `text/cp437.zig` (anything else prints '?'); the Unicode
//!              cells map to those bytes at present-time — a VGA backend's job.
//!   .unicode — full Unicode: ballot boxes ☐/☑, box-drawing, etc.
//!
//! Default is `.auto` → whatever the backend detected (initially `.unicode`, so the common case upgrades
//! with no app code). The backend records what it found (`Terminal.init` → `.unicode`/`.ascii7`; a future
//! VGA backend → `.cp437`). An app can force one tier library-wide, e.g. `prism.glyphs.force(.ascii7)` (returns a
//! `Restore` token).

pub const Tier = enum { ascii7, cp437, unicode };

pub const Mode = union(enum) { auto, forced: Tier };

/// Library-wide setting. Private: change it only through `force`, whose token puts the prior value back.
var mode: Mode = .auto;

var detected: Tier = .unicode; // backend-updated; default = assume Unicode (the modern terminal)

/// Record what the platform detected (called by the backend, e.g. from `Terminal.init`).
pub fn setDetected(t: Tier) void {
    detected = t;
}

/// Undo token from `force`: `restore()` puts back the mode that was in effect before the call, so nested
/// or sequential forces compose (a restore never discards an earlier force by resetting to `.auto`).
pub const Restore = struct {
    prev: Mode,
    pub fn restore(self: Restore) void {
        mode = self.prev;
    }
};

/// Pin a tier library-wide, overriding detection (e.g. `glyphs.force(.ascii7)`). Returns the token that
/// restores the previous mode: `const r = glyphs.force(.cp437); defer r.restore();`.
pub fn force(t: Tier) Restore {
    const prev = mode;
    mode = .{ .forced = t };
    return .{ .prev = prev };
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
    const r = force(.unicode); // a forced tier overrides detection
    try std.testing.expectEqual(Tier.unicode, current());
    r.restore(); // back to following detection
    try std.testing.expectEqual(Tier.ascii7, current());
}

test "glyphs: restore puts back the PRIOR mode, not .auto (nested forces compose)" {
    defer mode = .auto;
    const outer = force(.cp437);
    {
        const inner = force(.ascii7);
        try std.testing.expectEqual(Tier.ascii7, current());
        inner.restore();
    }
    try std.testing.expectEqual(Tier.cp437, current()); // the outer force survives the inner restore
    outer.restore();
    try std.testing.expectEqual(Mode.auto, mode);
}
