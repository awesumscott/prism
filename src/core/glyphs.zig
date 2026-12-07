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
//! Per-tier forms live in one table: `set(role)` (spin arrows, disclosure/tree arrows, close, pager/crumb
//! arrows, scroll arrows/thumbs, submenu marker, progress bar fill/track, radio dot) and `spinnerFrames()`. Controls read it; none open-codes a
//! tier switch. Every `.cp437` form encodes in `text/cp437.zig`; every `.ascii7` form is 7-bit ASCII
//! (both checked by the tests below).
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
/// Glyph roles with a form per tier. Controls read `set(role)` instead of open-coding per-tier switches.
pub const Role = enum {
    spin_up,
    spin_down,
    disclosure_open,
    disclosure_closed,
    close,
    page_prev,
    page_next,
    page_gap,
    crumb_sep,
    bar_full,
    bar_empty,
    radio_on,
    radio_off,
    tree_open,
    tree_closed,
    arrow_left,
    arrow_right,
    branch,
    thumb_v,
    thumb_h,
    image_placeholder,
};

const Forms = struct { ascii7: []const u8, cp437: []const u8, unicode: []const u8 };

fn forms(role: Role) Forms {
    return switch (role) {
        .spin_up => .{ .ascii7 = "^", .cp437 = "\xe2\x96\xb2", .unicode = "\xe2\x96\xb2" }, // ▲ (CP437 0x1E)
        .spin_down => .{ .ascii7 = "v", .cp437 = "\xe2\x96\xbc", .unicode = "\xe2\x96\xbc" }, // ▼ (CP437 0x1F)
        .disclosure_open => .{ .ascii7 = "v", .cp437 = "\xe2\x96\xbc", .unicode = "\xe2\x96\xbe" }, // ▼ / ▾
        .disclosure_closed => .{ .ascii7 = ">", .cp437 = "\xe2\x96\xba", .unicode = "\xe2\x96\xb8" }, // ► / ▸
        .close => .{ .ascii7 = "x", .cp437 = "x", .unicode = "\xc3\x97" }, // × is not in CP437
        .page_prev => .{ .ascii7 = "<", .cp437 = "<", .unicode = "\xe2\x80\xb9" }, // ‹
        .page_next => .{ .ascii7 = ">", .cp437 = ">", .unicode = "\xe2\x80\xba" }, // ›
        .page_gap => .{ .ascii7 = "..", .cp437 = "..", .unicode = "\xe2\x80\xa6" }, // …
        .crumb_sep => .{ .ascii7 = ">", .cp437 = ">", .unicode = "\xe2\x80\xba" }, // ›
        .bar_full => .{ .ascii7 = "#", .cp437 = "\xe2\x96\x88", .unicode = "\xe2\x96\x88" }, // █ (CP437 0xDB)
        .bar_empty => .{ .ascii7 = "-", .cp437 = "\xe2\x96\x91", .unicode = "\xe2\x96\x91" }, // ░ (CP437 0xB0)
        .radio_on => .{ .ascii7 = "(*)", .cp437 = "(*)", .unicode = "(\xe2\x80\xa2)" }, // (•): • is not in the encoder
        .radio_off => .{ .ascii7 = "( )", .cp437 = "( )", .unicode = "( )" },
        .tree_open => .{ .ascii7 = "-", .cp437 = "\xe2\x96\xbc", .unicode = "\xe2\x96\xbe" }, // ▼ / ▾ (▾ is not in CP437)
        .tree_closed => .{ .ascii7 = "+", .cp437 = "\xe2\x96\xba", .unicode = "\xe2\x96\xb8" }, // ► / ▸
        .arrow_left => .{ .ascii7 = "<", .cp437 = "\xe2\x97\x84", .unicode = "\xe2\x97\x80" }, // ◄ (CP437 0x11) / ◀
        .arrow_right => .{ .ascii7 = ">", .cp437 = "\xe2\x96\xba", .unicode = "\xe2\x96\xb6" }, // ► (CP437 0x10) / ▶
        .branch => .{ .ascii7 = ">", .cp437 = "\xe2\x96\xba", .unicode = "\xe2\x96\xb6" }, // submenu marker, same forms as arrow_right
        .thumb_v => .{ .ascii7 = "#", .cp437 = "\xe2\x96\x88", .unicode = "\xe2\x96\x88" }, // █
        .thumb_h => .{ .ascii7 = "=", .cp437 = "\xe2\x96\x88", .unicode = "\xe2\x96\x88" },
        .image_placeholder => .{ .ascii7 = "[?]", .cp437 = "[?]", .unicode = "\xe2\x96\xa6" }, // ▦ is not in CP437
    };
}

/// The form of `role` for the current tier.
pub fn set(role: Role) []const u8 {
    const f = forms(role);
    return switch (current()) {
        .ascii7 => f.ascii7,
        .cp437 => f.cp437,
        .unicode => f.unicode,
    };
}

/// Spinner frames for the current tier: braille on `.unicode` (not in CP437), the ASCII cycle otherwise.
pub fn spinnerFrames() []const []const u8 {
    return switch (current()) {
        .ascii7, .cp437 => &.{ "|", "/", "-", "\\" },
        .unicode => &.{
            "\xe2\xa0\x8b", "\xe2\xa0\x99", "\xe2\xa0\xb9", "\xe2\xa0\xb8", "\xe2\xa0\xbc",
            "\xe2\xa0\xb4", "\xe2\xa0\xa6", "\xe2\xa0\xa7", "\xe2\xa0\x87", "\xe2\xa0\x8f",
        },
    };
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

test "glyphs: every .cp437 form encodes != '?', every .ascii7 form is ASCII, for every role and spinner frame" {
    const cp437 = @import("../text/cp437.zig");
    defer mode = .auto;
    const tiers = [_]Tier{ .ascii7, .cp437 };
    for (tiers) |t| {
        const r = force(t);
        defer r.restore();
        var strs: [64][]const u8 = undefined;
        var n: usize = 0;
        for (std.enums.values(Role)) |role| {
            strs[n] = set(role);
            n += 1;
        }
        for (spinnerFrames()) |fr| {
            strs[n] = fr;
            n += 1;
        }
        for (strs[0..n]) |str| {
            var i: usize = 0;
            while (i < str.len) {
                const len = try std.unicode.utf8ByteSequenceLength(str[i]);
                if (t == .ascii7) try std.testing.expect(len == 1);
                const cp = try std.unicode.utf8Decode(str[i..][0..len]);
                if (t == .cp437) try std.testing.expect(cp437.encode(cp) != '?' or cp == '?');
                i += len;
            }
        }
    }
}
