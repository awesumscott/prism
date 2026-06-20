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

/// Chrome geometry — the pixel dimensions of a compositor title bar (the SSD bar drawn by
/// `user/theme.zig`'s `renderBar`/`renderTabs`, and the owning-mode CSD bar in `chrome.zig`).
/// Kept here so both consumers — the compositor's pixel bar renderer AND any prism pixel-
/// projection that needs to reserve bar headroom — share ONE authoritative constant set
/// (the `earn-binding-status` geometry contract with two consumers). A host-unit test in each
/// side's suite pins both sides to this constant (compile-time guard against drift).
/// `bar_h`: title-bar height in pixels. `pad`: top inset before glyph rows start.
pub const ChromeGeometry = struct {
    bar_h: u32,
    pad: u32,
};

/// The default chrome geometry — matches `user/theme.default.bar_h` / `.pad`. Pinned once here;
/// `user/theme_bridge.zig` comptime-asserts these match the compositor's literal constants.
pub const default_chrome_geometry: ChromeGeometry = .{ .bar_h = 20, .pad = 2 };

/// Elevation — the affordance a bevel-drawing control requests of the theme. `flat` draws no bevel (a
/// plain border in the `border` token, today's look); `raised` lights the top/left edge and shadows the
/// bottom/right (a control that pops toward you — an unpressed button); `recessed` inverts that (a sunken
/// input field, a pressed button). On a cell grid a "bevel" is the frame edges INKED in the bevel_light
/// vs bevel_dark tokens (no half-cell shading), so the affordance reads on a 4-bit palette too. This is
/// a PER-CONTROL field, not a Control-base one: only the bevel-drawers (Border/Button/GroupBox) have a
/// frame to light — carrying it on every control would waste a field the way `child_attrs` would have.
pub const Elevation = enum { flat, raised, recessed };

/// The two edge colors a bevel paints, resolved from the theme's elevation tokens for an `Elevation`.
/// `light` inks the lit edge (top/left for raised, bottom/right for recessed), `dark` the shadowed one.
/// `flat` returns the plain `border` color for both edges (caller may just draw the border instead).
pub const Bevel = struct { light: Color, dark: Color };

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

    /// Resolve an `Elevation` to the two edge colors a bevel-drawing control inks. `raised` lights the
    /// top/left (caller paints `light` there, `dark` on bottom/right); `recessed` swaps them; `flat`
    /// returns the plain `border` for both (no affordance). The caller owns WHICH edge is which — the
    /// theme only owns WHICH COLORS read as lit vs shadowed.
    pub fn bevel(self: *const Theme, e: Elevation) Bevel {
        return switch (e) {
            .flat => .{ .light = self.border, .dark = self.border },
            .raised => .{ .light = self.bevel_light, .dark = self.bevel_dark },
            .recessed => .{ .light = self.bevel_dark, .dark = self.bevel_light },
        };
    }

    /// Fill a rectangular span of a Surface with this theme's `bg` (a blank cell on the bg). A panel/
    /// region calls this to paint its background before its children render — the `bg` token's consumer.
    pub fn fillBackground(self: *const Theme, s: anytype, r: anytype) void {
        var y: u16 = r.y;
        const y_end = r.y +| r.h;
        const x_end = r.x +| r.w;
        while (y < y_end) : (y += 1) {
            var x: u16 = r.x;
            while (x < x_end) : (x += 1) s.putCluster(x, y, " ", 1, self.fg, self.bg);
        }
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

/// `light` — a conventional light scheme: white field, black ink, blue accent. The proof the contract
/// isn't wedded to the hacker identity (defaults are just a theme). Bevels are gray/black for a subtle
/// raised edge on a light field.
pub const light = Theme{
    .bg = .white,
    .fg = .black,
    .accent = .blue,
    .danger = .red,
    .hover = .cyan,
    .border = .black,
    .bevel_light = .white,
    .bevel_dark = .black,
    .density = .{ .pad = 0, .gap = 0 },
};

/// `high_contrast` — the accessibility litmus (theming.md): maximum contrast for low-vision use. Black
/// field, bright white ink + borders, a bold yellow accent that pops against both. Bevels are white/black
/// (the extremes of the 4-bit palette) so elevation reads at the highest possible separation.
pub const high_contrast = Theme{
    .bg = .black,
    .fg = .white,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .white,
    .bevel_light = .white,
    .bevel_dark = .black,
    .density = .{ .pad = 0, .gap = 0 },
};

/// `classic` — a Win9x-ish gray "btnface" scheme: gray field, black ink, raised gray bevels (white lit
/// edge, black shadow) — the look bevels were invented for. The accent is blue (the classic selection
/// highlight). A theme can relax density; the classic look pads by one cell.
pub const classic = Theme{
    .bg = .white, // 4-bit palette has no mid-gray; white reads as the lightest "btnface" field
    .fg = .black,
    .accent = .blue,
    .danger = .red,
    .hover = .cyan,
    .border = .black,
    .bevel_light = .white,
    .bevel_dark = .black,
    .density = .{ .pad = 1, .gap = 1 },
};

/// Look a preset up by name (the user-facing handle a config string carries). Returns `null` for an
/// unknown name so the caller picks its own fallback (typically `default`). Cheap: a comptime string
/// match, no table allocation.
pub fn presetByName(name: []const u8) ?Theme {
    const std_ = @import("std");
    const map = .{
        .{ "default", default },
        .{ "light", light },
        .{ "high_contrast", high_contrast },
        .{ "classic", classic },
    };
    inline for (map) |entry| {
        if (std_.mem.eql(u8, name, entry[0])) return entry[1];
    }
    return null;
}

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

test "presets: each resolves its identity's key colors (defaults are just a theme)" {
    // light: white field, black ink, blue accent
    try testing.expectEqual(Color.white, light.color(.bg));
    try testing.expectEqual(Color.black, light.color(.fg));
    try testing.expectEqual(Color.blue, light.color(.accent));
    // high_contrast: the accessibility litmus — black field, bright white ink + borders
    try testing.expectEqual(Color.black, high_contrast.color(.bg));
    try testing.expectEqual(Color.white, high_contrast.color(.fg));
    try testing.expectEqual(Color.white, high_contrast.color(.border)); // borders pop at max contrast
    try testing.expectEqual(Color.yellow, high_contrast.color(.accent));
    // classic: black ink, raised gray bevels, padded density
    try testing.expectEqual(Color.black, classic.color(.fg));
    try testing.expectEqual(Color.white, classic.color(.bevel_light));
    try testing.expectEqual(Color.black, classic.color(.bevel_dark));
    try testing.expectEqual(@as(u16, 1), classic.density.pad); // classic relaxes density
}

test "Theme.bevel: raised lights light-edge, recessed inverts, flat is the plain border" {
    const raised = default.bevel(.raised);
    try testing.expectEqual(default.bevel_light, raised.light); // lit edge = bevel_light (white)
    try testing.expectEqual(default.bevel_dark, raised.dark); //  shadow   = bevel_dark (black)
    const recessed = default.bevel(.recessed);
    try testing.expectEqual(default.bevel_dark, recessed.light); // inverted: lit edge inks the dark token
    try testing.expectEqual(default.bevel_light, recessed.dark);
    const flat = default.bevel(.flat);
    try testing.expectEqual(default.border, flat.light); // no affordance ⇒ both edges the plain border
    try testing.expectEqual(default.border, flat.dark);
}

test "presetByName: resolves the named presets, null for an unknown" {
    try testing.expectEqual(Color.green, presetByName("default").?.color(.fg));
    try testing.expectEqual(Color.black, presetByName("light").?.color(.fg));
    try testing.expectEqual(Color.white, presetByName("high_contrast").?.color(.fg));
    try testing.expectEqual(Color.blue, presetByName("classic").?.color(.accent));
    try testing.expect(presetByName("nonesuch") == null);
}

test "ChromeGeometry: default constants are the ruled bar height + glyph inset" {
    // Pin the default chrome geometry to the values the compositor's renderBar + chrome.zig
    // hardcode — a compile-time-visible contract between prism and the compositor side.
    // user/theme_bridge.zig comptime-asserts that user/theme.default matches these same values.
    try testing.expectEqual(@as(u32, 20), default_chrome_geometry.bar_h);
    try testing.expectEqual(@as(u32, 2), default_chrome_geometry.pad);
}
