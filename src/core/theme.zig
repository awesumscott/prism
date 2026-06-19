//! `Theme` — appearance as a user-held contract: a function from semantic role/token to rendering
//! tokens. Held PER-WINDOW (carried on `Surface`, not shipped by each control), so one theme governs a
//! whole tree and the user — not the app or the toolkit — owns appearance. See `docs/design/theming.md`.
//!
//! Independent lifetime is the load-bearing property (themes outlive toolkits outlive apps), so the
//! token vocabulary is deliberately NARROW and versionable from its first draft: start with exactly the
//! roles the controls implement, grow by recurrence. The cell backend resolves COLORS now; the pixel/
//! native backend will read `font`/elevation/density and derive its LayoutContext metrics FROM the theme
//! (composition at the convergence point — NOT a merge into LayoutContext, which carries per-projection
//! measurement mechanism, a different authority + lifetime). Fonts/atlas are deferred.

const cell = @import("cell.zig");
const Color = cell.Color;

/// The narrow color token set — semantic roles, not stylistic names. A control reads the token its
/// role calls for (focus cue → `accent`, a destructive button → `danger`, a frame → `border`); the
/// user's theme resolves it. Mirrors theming.md's ruled vocabulary, kept small.
pub const ColorToken = enum {
    bg, // surface background
    fg, // default foreground (body text, default control ink)
    accent, // active/focus indicator (the "this is selected/focused" cue)
    danger, // destructive/warning role (a close button, a delete action)
    hover, // pointer-hover indication (compositor-rendered for its own chrome; toolkit hover too)
    border, // frame/grouping lines
    bevel_light, // elevation: the lit edge of a raised bevel (affordance, not ornament)
    bevel_dark, // elevation: the shadowed edge of a raised bevel
};

/// Density: the default padding/gap a theme sets, which a control/panel may consult. The ruled default
/// is MINIMAL (maximize the 1024×600 real estate); a theme may relax it. Carried whole from the first
/// draft so the contract is versionable even before panels consume it.
pub const Density = struct {
    pad: u16 = 0, // default interior padding (cells now; the pixel backend scales by font)
    gap: u16 = 0, // default inter-child gap
};

pub const Theme = struct {
    bg: Color,
    fg: Color,
    accent: Color,
    danger: Color,
    hover: Color,
    border: Color,
    bevel_light: Color,
    bevel_dark: Color,
    density: Density = .{},

    /// Resolve a semantic color token to a concrete `Color`. Controls call this during render so the
    /// mapping stays in one place (a token gains a fallback here, not at every call site).
    pub fn color(self: *const Theme, token: ColorToken) Color {
        return switch (token) {
            .bg => self.bg,
            .fg => self.fg,
            .accent => self.accent,
            .danger => self.danger,
            .hover => self.hover,
            .border => self.border,
            .bevel_light => self.bevel_light,
            .bevel_dark => self.bevel_dark,
        };
    }
};

/// The ruled default: a black/green minimalist-hacker identity — black bg, green fg, visible borders,
/// minimal density (theming.md, user-ruled 2026-06-12). The defaults are themselves just a theme, the
/// first proof the contract works and overridable like any other. On the 4-bit palette: green ink on a
/// black field, a yellow accent for focus (diff-visible, the existing focus cue), red for danger, and
/// white/black bevel edges hinting raised affordance.
pub const default = Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .white,
    .bevel_dark = .black,
    .density = .{ .pad = 0, .gap = 0 },
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const std = @import("std");
const testing = std.testing;

test "default theme: the ruled black/green hacker identity resolves expected tokens" {
    try testing.expectEqual(Color.black, default.color(.bg));
    try testing.expectEqual(Color.green, default.color(.fg));
    try testing.expectEqual(Color.yellow, default.color(.accent)); // focus cue
    try testing.expectEqual(Color.red, default.color(.danger));
    try testing.expectEqual(Color.green, default.color(.border)); // visible green frames
    try testing.expectEqual(@as(u16, 0), default.density.pad); // minimal density
}

test "Theme: a custom theme resolves its own tokens (the seam is data, not policy)" {
    const custom = Theme{
        .bg = .blue,
        .fg = .white,
        .accent = .magenta,
        .danger = .red,
        .hover = .cyan,
        .border = .white,
        .bevel_light = .white,
        .bevel_dark = .blue,
        .density = .{ .pad = 1, .gap = 2 },
    };
    try testing.expectEqual(Color.magenta, custom.color(.accent));
    try testing.expectEqual(Color.white, custom.color(.border));
    try testing.expectEqual(@as(u16, 1), custom.density.pad);
}
