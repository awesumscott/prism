//! `Theme` — appearance as a user-held contract: a function from semantic role/token to rendering
//! tokens. Held PER-WINDOW (carried on `Surface`, not shipped by each control), so one theme governs a
//! whole tree and the user — not the app or the toolkit — owns appearance. See Enix's `theming.md`.
//!
//! Independent lifetime is the load-bearing property (themes outlive toolkits outlive apps), so the
//! token vocabulary is deliberately NARROW and versionable from its first draft: start with exactly the
//! roles the controls implement, grow by recurrence. The cell backend resolves COLORS now; the pixel/
//! native backend reads `Theme.pixel` (a `?PixelMetrics`) alongside the cell tokens — both modes are
//! first-class, both always present in a `Theme`; `pixel = null` means cell-only (the default for all
//! existing themes). See Enix's `theming.md` and `rendering-projections.md §The native-widget arc`.

const cell = @import("cell.zig");
const Color = cell.Color;

/// The narrow color token set — semantic roles, not stylistic names. A control reads the token its
/// role calls for (focus cue → `accent`, a destructive button → `danger`, a frame → `border`); the
/// user's theme resolves it. Mirrors Enix's theming.md's ruled vocabulary, kept small.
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

/// The eight colour tokens alone: what a `Themed` scope replaces. Everything else a theme carries
/// (`density`, `pixel`) is not a colour and is inherited from the outer theme (`over`).
pub const Palette = struct {
    bg: Color,
    fg: Color,
    accent: Color,
    danger: Color,
    hover: Color,
    border: Color,
    bevel_light: Color,
    bevel_dark: Color,

    /// `outer` with these colours; `density`, `pixel` and any other non-colour field stay `outer`'s.
    pub fn over(self: Palette, outer: *const Theme) Theme {
        var t = outer.*;
        inline for (@typeInfo(Palette).@"struct".field_names) |name| @field(t, name) = @field(self, name);
        return t;
    }
};

/// Density: the default padding/gap a theme sets, which a control/panel may consult. The ruled default
/// is MINIMAL (maximize the 1024×600 real estate); a theme may relax it. Carried whole from the first
/// draft so the contract is versionable even before panels consume it.
pub const Density = struct {
    pad: u16 = 0, // default interior padding (cells now; the pixel backend scales by font)
    gap: u16 = 0, // default inter-child gap
};

/// Chrome geometry — the pixel dimensions of a compositor title bar (the SSD bar drawn by
/// `user/lib/theme.zig`'s `renderBar`/`renderTabs`, and the owning-mode CSD bar in `chrome.zig`).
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
/// `user/win/theme_bridge.zig` comptime-asserts these match the compositor's literal constants.
pub const default_chrome_geometry: ChromeGeometry = .{ .bar_h = 20, .pad = 2 };

// ── chrome bar LAYOUT (the convergence: where the regions are, computed in ONE place) ─────────────
// The chrome-convergence point. `user/lib/theme.zig`'s `renderBar`/`renderBarH`/`renderTabs` (the SSD
// title bar + tab strip the compositor draws) and the owning-mode CSD bar in `chrome.zig` USED to
// hand-roll their region maths from raw constants (`xbtn_x0 = w - bar_h`, `tab_w = area/ntabs`,
// `gx0 = pad + 1`). That math is now derived HERE, from `ChromeGeometry`, so the geometry decisions —
// where the ✕ button sits, how wide a tab is, where a title's glyphs start — live in prism and are
// shared with the compositor (the `earn-binding-status` SECOND consumer of the geometry contract,
// the win32-gallery lesson: a marker reserving space goes through the layout ctx, not raw counts).
// The pixel PACKING + glyph blit stay on the renderer side (native `display.Info` format + font8x16,
// behavior-preserving); only the REGIONS converge here. `glyph_inset` is the ✕-glyph box inset
// inside the close button (theme.zig's old local `inset = 6`), carried so the diagonal-draw box is a
// layout decision too.
pub const chrome_glyph_inset: u32 = 6;

/// One title-bar's regions for a screen-wide single-window bar (`renderBar`/`renderBarH`). All in
/// pixel coordinates. `close` is the ✕ button square at the right; `glyph_inset` insets the ✕ glyph
/// box inside it; `title_x0` is the first title-glyph column (clear of the left bevel). Pure.
pub const BarLayout = struct {
    bar_h: u32, // the bar height (rows 0..bar_h)
    close_x0: u32, // left edge of the ✕ button (button spans [close_x0, width))
    close_w: u32, // the ✕ button width (a bar_h-square; 0 only if the screen is narrower than bar_h)
    glyph_inset: u32, // ✕-glyph box inset inside the button
    title_x0: u32, // first title-glyph column
    title_top: u32, // first title-glyph row (= pad)

    /// Is pixel `(x,y)` inside the ✕ button? Matches `theme.closeHit`/`chrome.hitClose`.
    pub fn closeHit(self: BarLayout, x: u32, y: u32) bool {
        return self.close_w != 0 and y < self.bar_h and x >= self.close_x0;
    }
};

/// Compute the single-window title-bar regions for a `width`-px screen through `g`. The ✕ button is
/// a `bar_h`-square at the top-right (degrading to width-0 when the screen is narrower than `bar_h`,
/// exactly as `renderBarH` did). The title starts one px right of the left bevel (`pad + 1`).
pub fn barLayout(g: ChromeGeometry, width: u32) BarLayout {
    const btn_w: u32 = g.bar_h; // square button
    const close_x0: u32 = width -| btn_w;
    const close_w: u32 = if (width > btn_w) btn_w else 0;
    return .{
        .bar_h = g.bar_h,
        .close_x0 = close_x0,
        .close_w = close_w,
        .glyph_inset = chrome_glyph_inset,
        .title_x0 = g.pad + 1,
        .title_top = g.pad,
    };
}

/// A single tab's box within the tab strip (`renderTabs`). `x0` is its left edge, `w` its width,
/// `glyph_x0` the first label-glyph column inside it. `separator` is true when a left-edge separator
/// rule should be drawn (every tab but the first).
pub const TabBox = struct {
    x0: u32,
    w: u32,
    glyph_x0: u32,
    separator: bool,
};

/// The tab strip's regions for `ntabs` equal-width tabs left of a `bar_h`-square ✕ button on a
/// `width`-px screen, through `g`. Mirrors `renderTabs`'s old maths exactly: the tab AREA is
/// everything left of the ✕ button; `tab_w = area/ntabs` (clamped to ≥1, and to 1 if the area can't
/// hold one column per tab); the integer-division remainder rides the LAST tab (`tabIndex` clamps).
/// `close` is the same `BarLayout.close*`. Pure — host-pinned beside `barLayout`.
pub const TabStripLayout = struct {
    bar_h: u32,
    ntabs: u32,
    tab_w: u32, // each tab's nominal width (the last tab absorbs the remainder)
    area_w: u32, // the tab area width (left of the ✕ button) = close_x0
    close_x0: u32,
    close_w: u32,
    glyph_inset: u32,
    title_top: u32,
    pad: u32,

    /// Which tab covers column `x` (clamped to the last tab so the integer-division remainder, and
    /// the ✕ button's columns if mis-queried, ride the last tab — matching `renderTabs`).
    pub fn tabIndex(self: TabStripLayout, x: u32) u32 {
        if (self.ntabs == 0) return 0;
        const ti = x / self.tab_w;
        return if (ti >= self.ntabs) self.ntabs - 1 else ti;
    }

    /// The box for tab `i` (`i < ntabs`). `glyph_x0 = x0 + pad + 1`; `separator` for every tab but 0.
    pub fn tabBox(self: TabStripLayout, i: u32) TabBox {
        const x0 = i * self.tab_w;
        return .{ .x0 = x0, .w = self.tab_w, .glyph_x0 = x0 + self.pad + 1, .separator = i > 0 };
    }
};

pub fn tabStripLayout(g: ChromeGeometry, width: u32, ntabs: u32) TabStripLayout {
    const bl = barLayout(g, width);
    const area: u32 = bl.close_x0; // the tab area is everything left of the ✕ button
    const tab_w: u32 = if (area >= ntabs and ntabs > 0) area / ntabs else 1;
    return .{
        .bar_h = g.bar_h,
        .ntabs = ntabs,
        .tab_w = tab_w,
        .area_w = area,
        .close_x0 = bl.close_x0,
        .close_w = bl.close_w,
        .glyph_inset = chrome_glyph_inset,
        .title_top = g.pad,
        .pad = g.pad,
    };
}

/// Elevation — the affordance a bevel-drawing control requests of the theme. `flat` draws no bevel (a
/// plain border in the `border` token, today's look); `raised` lights the top/left edge and shadows the
/// bottom/right (a control that pops toward you — an unpressed button); `recessed` inverts that (a sunken
/// input field, a pressed button). On a cell grid a "bevel" is the frame edges INKED in the bevel_light
/// vs bevel_dark tokens (no half-cell shading), so the affordance reads on a 4-bit palette too. This is
/// per-control-TYPE default, overridden per instance by `Control.style.elevation` (`Style.elevationOr`);
/// it cannot ride the effective theme because each bevel-drawer has its own default.
pub const Elevation = enum { flat, raised, recessed };

/// The two edge colors a bevel paints, resolved from the theme's elevation tokens for an `Elevation`.
/// `light` inks the lit edge (top/left for raised, bottom/right for recessed), `dark` the shadowed one.
/// `flat` returns the plain `border` color for both edges (caller may just draw the border instead).
pub const Bevel = struct { light: Color, dark: Color };

/// The inset of a native tab control's display rect. See `PixelMetrics.tab_display_inset`.
pub const TabDisplayInset = struct { left: u16, top: u16, right: u16, bottom: u16 };

/// The smallest size a native month calendar draws one month in, in device px. See `PixelMetrics.calendar_min`.
pub const CalendarMin = struct { w: u16, h: u16 };

/// The size a native date or time picker draws its one line in, in device px. See `PixelMetrics.date_picker_min`.
pub const DateTimeMin = struct { w: u16, h: u16 };

/// How a bevel edge is inked: a single colour, or a highlight/shadow gradient. A MODE, not a length, so
/// `PixelMetrics.scaledFor` carries it through unscaled.
pub const BevelDepth = enum(u8) { solid, gradient };

/// Native-widget pixel metrics — the dimensional side of the proportional box model that the pixel paint
/// projection (`paint(*PixelPainter, Rect, *Theme)`) needs but the cell projection does not. A `Theme`
/// carries these alongside the existing cell tokens as `?PixelMetrics`; `null` means cell-only (the
/// default for all terminal/cell themes — NO effect on any cell-mode path). A theme that opts into the
/// pixel projection sets a non-null `PixelMetrics`; the active backend reads only the half it uses.
///
/// All measurements are in **pixels at the theme's reference density** (typically 96 dpi / 1× scale).
/// The pixel LayoutContext scales them by the actual DPI ratio at measure time.
///
/// Rationale per field:
///   `control_pad`     — interior padding inside a button, textbox, etc. (like CSS padding). Keeps
///                       the label text away from the border edge. Default 4 px each side — tight but
///                       readable at 96 dpi; the Win9x / classic USER32 look.
///   `control_gap`     — gap between sibling controls in a panel (like CSS gap). Default 4 px —
///                       matches the classic dialog grid.
///   `bevel_width`     — the stroke width of a raised/recessed bevel border, in pixels. Default 2 px
///                       (2-pixel border = the Win9x "3D" look; 1-px = flat modern). The COLOR of
///                       each edge is resolved by `Theme.bevel(elevation)`, already built.
///   `bevel_depth`     — the bevel MODE (`BevelDepth`): `.solid` = one-color edge (2 colors, no
///                       gradient); `.gradient` = highlight/shadow gradient (reserved for a future
///                       gradient pass). Default `.solid` (matches the binary bevel_light/bevel_dark
///                       approach `Theme.bevel` already uses).
///   `border_radius`   — corner radius for rounded controls (textboxes, cards). Default 0 px (square
///                       corners, the Win9x / classic look; a theme may raise this for a modern look).
///   `focus_ring_inset`— inset (in pixels) from the control's outer edge to the focus ring's inner
///                       edge. Default 1 px — places the ring just inside the border so it doesn't
///                       collide with the bevel stroke.
///   `focus_ring_width`— stroke width of the focus ring, in pixels. Default 2 px — visible but not
///                       overwhelming; matches accessibility guidance (≥2 px CSS outline).
///   `button_pad_h`    — extra horizontal padding inside a Button (in addition to `control_pad`).
///                       Default 8 px — widens the clickable label area; matches USER32's button look.
///   `button_pad_v`    — extra vertical padding inside a Button. Default 4 px.
///   `checkbox_box_px` — the pixel size of the checkbox/radio indicator square. Default 13 px —
///                       the Win9x literal (13×13 px checkbox box at 96 dpi).
///   `scrollbar_thick` — width of a vertical (or height of a horizontal) scrollbar track, in pixels.
///                       Default 16 px — the Win9x / WinXP literal; a modern theme might use 8–12 px.
pub const PixelMetrics = struct {
    // ── box model ──────────────────────────────────────────────────────────────────────────────
    control_pad: u16 = 4, // interior padding per side (px) — keeps label text off the border edge
    control_gap: u16 = 4, // gap between siblings in a panel (px)

    // ── bevel ──────────────────────────────────────────────────────────────────────────────────
    // Colors come from Theme.bevel(elevation); PixelMetrics adds the DIMENSIONAL side.
    bevel_width: u16 = 2, // stroke width of the raised/recessed bevel border (px)
    bevel_depth: BevelDepth = .solid, // .gradient is reserved; ignored today

    // ── border / corner ────────────────────────────────────────────────────────────────────────
    border_radius: u16 = 0, // corner radius in px (0 = square; classic USER32 is 0)

    // ── focus ring ─────────────────────────────────────────────────────────────────────────────
    focus_ring_inset: u16 = 1, // inset from control outer edge to focus ring inner edge (px)
    focus_ring_width: u16 = 2, // focus ring stroke width (px); ≥2 for accessibility

    // ── control-specific spacing ───────────────────────────────────────────────────────────────
    button_pad_h: u16 = 8, // extra horizontal padding inside a Button (px, in addition to control_pad)
    button_pad_v: u16 = 4, // extra vertical padding inside a Button (px)
    checkbox_box_px: u16 = 13, // checkbox/radio indicator square side (px); Win9x literal at 96 dpi
    scrollbar_thick: u16 = 16, // scrollbar track width/height (px); Win9x literal
    tab_page_pad: u16 = 4, // breathing room (px) between a native tab control's frame and its page content, per side
    /// A native tab control's display-rect inset as the OS reports it (win32: `TCM_ADJUSTRECT` on a probe tab with the
    /// window's font), in DEVICE px, so `scaledFor` leaves it alone: the host sets it after scaling. `top` is the strip
    /// plus the frame's top edge. Null (the default, and every drawn projection) = `TabControl` estimates it from
    /// `line_height + control_pad` and a 3 px frame.
    tab_display_inset: ?TabDisplayInset = null,
    /// A native month calendar's own minimum size (win32: `MCM_GETMINREQRECT` on a probe calendar with the window's font), in DEVICE px, so
    /// `scaledFor` leaves it alone: the host sets it after scaling. Null (the default, and every drawn projection) = `Calendar` measures its
    /// own text grid.
    calendar_min: ?CalendarMin = null,
    /// A native date picker's and time picker's own size (win32: `DTM_GETIDEALSIZE` on a probe picker with the window's font), in DEVICE px, set by
    /// the host after scaling like `calendar_min`. Null (the default, and every drawn projection) = the control measures its own text grid.
    date_picker_min: ?DateTimeMin = null,
    time_picker_min: ?DateTimeMin = null,
    /// A native separator's thickness across its axis (win32: `SM_CYEDGE` for a horizontal rule, `SM_CXEDGE` for a vertical one, at the window's DPI), in
    /// DEVICE px, set by the host after scaling like `calendar_min`. Null (the default, and every drawn projection) = `Separator` measures its own rule.
    separator_thick_h: ?u16 = null,
    separator_thick_v: ?u16 = null,

    // ── hover face ─────────────────────────────────────────────────────────────────────────────
    /// How far a hovered Button / Checkbox / RadioButton's face (the lit gradient stop; the indicator box
    /// fill for the toggles) is mixed toward the theme's `hover` role, over 255. 0 = no hover face. A MODE
    /// weight, not a length, so `scaledFor` leaves it alone. See `pixel_surface.hoverFace`.
    hover_mix: u8 = 64,

    /// The reference DPI every literal above is written at. Windows' own Win9x-era control metrics
    /// (checkbox_box_px=13, scrollbar_thick=16) are defined at exactly this DPI, which is why the
    /// defaults can be transcribed from USER32 unchanged.
    pub const reference_dpi: u16 = 96;

    /// `u16` fields that are NOT reference-dpi lengths and so stay as written. Empty today: every `u16`
    /// here is a length, and the non-length fields (`bevel_depth`, `hover_mix`, `tab_display_inset`, `calendar_min`, `date_picker_min`, `time_picker_min`, `separator_thick_h`, `separator_thick_v`) are
    /// other types, which `scaledFor` skips by type. A future `u16` that is not a length is listed here.
    const unscaled = [_][]const u8{};

    fn isUnscaled(comptime name: []const u8) bool {
        inline for (unscaled) |u| if (std.mem.eql(u8, u, name)) return true;
        return false;
    }

    /// Per-side room a bevel-framed field keeps between its edge and its content: `bevel_width + control_pad`.
    pub inline fn fieldInset(self: PixelMetrics) u16 {
        return self.bevel_width +| self.control_pad;
    }

    /// This metric set rescaled to `dpi`. EVERY `u16` field here is a device-pixel length written at
    /// `reference_dpi`, so on a scaled display they are all wrong by the scale factor — a 13 px
    /// checkbox indicator is 29 px at 225%, and a backend that budgets 13 measures a control the OS
    /// then draws too big for. A DPI-aware backend calls this once per window per DPI and lays out
    /// against the result (`win32.zig`'s `Window.pixel_metrics`, re-primed on WM_DPICHANGED).
    ///
    /// Rounds to nearest rather than truncating, and never lets a NONZERO length round away to 0: a
    /// 1 px focus-ring inset that vanishes is a control with no inset, not a control with a small
    /// one. `bevel_depth` is a MODE (0=solid, 1=gradient), not a length, so it is carried through
    /// unscaled — scaling an enum is how a gradient silently becomes something else. `hover_mix` is a
    /// weight, likewise carried through.
    pub fn scaledFor(self: PixelMetrics, dpi: u16) PixelMetrics {
        if (dpi == reference_dpi) return self;
        var out = self;
        inline for (@typeInfo(PixelMetrics).@"struct".field_names) |name| {
            if (@FieldType(PixelMetrics, name) != u16) continue; // modes, weights and optionals are not lengths
            if (comptime isUnscaled(name)) continue;
            @field(out, name) = scaleLen(@field(self, name), dpi);
        }
        return out;
    }
};

/// One reference-DPI length in device pixels at `dpi`, rounded to nearest. Zero stays zero (an
/// absent feature stays absent); anything nonzero stays at least 1.
fn scaleLen(v: u16, dpi: u16) u16 {
    if (v == 0) return 0;
    const scaled = (@as(u32, v) * @as(u32, dpi) + PixelMetrics.reference_dpi / 2) / PixelMetrics.reference_dpi;
    return @intCast(@max(1, @min(scaled, std.math.maxInt(u16))));
}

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
    /// Native-widget pixel metrics for the self-pixel projection (Projection 2). `null` means
    /// cell-only — NO effect on any cell-mode render path. The pixel backend checks `theme.pixel`
    /// before painting; if null it falls back to the CellAdapter path. All existing terminal/cell
    /// themes leave this null; a "native" theme sets it to a `PixelMetrics` value. The dual-mode
    /// invariant: the CELL token fields above are UNCHANGED by the presence or absence of `pixel`.
    pixel: ?PixelMetrics = null,
    /// What a native target's own controls are told beside the colours (`NativeHints`). Cell and prism-drawn renders ignore it.
    native_hints: NativeHints = .{},

    /// Which cues a content ink answers to; see `ink`.
    pub const InkCue = struct { lit: bool = false, hovered: bool = false };

    /// The ONE content-ink precedence: accent when `lit`; else the `hover` token when `hovered`; else `fg`
    /// (which is the control's style override when the theme was derived by `Style.themed`).
    pub fn ink(self: *const Theme, cue: InkCue) Color {
        if (cue.lit) return self.accent;
        if (cue.hovered) return self.hover;
        return self.fg;
    }

    /// True when a role is a host colour (a `sys_*` member): the theme is the system theme, or a copy of it adjusted. `.default`
    /// alone does not make it so: under any other theme it keeps its palette meaning.
    pub fn isSystem(self: *const Theme) bool {
        inline for (@typeInfo(ColorToken).@"enum".field_names) |tok_name| {
            if (@backingInt(@field(self, tok_name)) > @backingInt(Color.white)) return true;
        }
        return false;
    }

    /// Light or dark: `native_hints.scheme` when the author fixed it, else dark when `bg` is darker than `fg` (luminance of the
    /// default palette, `.default` as background black and as foreground light grey). A system theme (`isSystem`) names no
    /// palette colour to measure: it is `.light` here, and the host's own report (`SystemColors.scheme`) says which it is.
    pub fn scheme(self: *const Theme) Scheme {
        switch (self.native_hints.scheme) {
            .light => return .light,
            .dark => return .dark,
            .auto => {},
        }
        if (self.isSystem()) return .light;
        return if (ansiLuma(self.bg, true) < ansiLuma(self.fg, false)) .dark else .light;
    }

    /// Resolve a semantic color token to a concrete `Color`. Controls call this during render so the
    /// mapping stays in one place (a token gains a fallback here, not at every call site).
    pub fn color(self: *const Theme, token: ColorToken) Color {
        return switch (token) {
            inline else => |t| @field(self, @tagName(t)),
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

    /// The uniform color the CELL/ASCII projection inks BRACKET-bevel chrome in (Button/Checkbox `[`/`]`).
    /// Elevation light/dark shading is a PIXEL-projection affordance (real beveled edges); on an ASCII cell
    /// grid a two-tone `[`/`]` only ever reads as a bug, and the old `]`=`bevel_dark`(==`bg`) vanished
    /// entirely. So bracket chrome collapses to ONE color: `bevel_light`, the lit token — already the
    /// visible bracket, so the `[` is unchanged and the `]` becomes visible to match. (FRAME controls —
    /// Border/GroupBox/Card — instead collapse to their `.flat` identity, the `border` token; they don't
    /// use this.) `bevel()` stays for a future pixel-native renderer; VB-for-DOS drop-shadows are a
    /// separate later ASCII nicety.
    pub fn bevelCell(self: *const Theme) Color {
        return self.bevel_light;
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
/// minimal density (Enix's theming.md, user-ruled 2026-06-12). The defaults are themselves just a theme, the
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

/// Light or dark: the one scheme fact a host reports beside its colours.
pub const Scheme = enum { light, dark };

/// What a native target's own controls are asked beside a theme's colours: the one thing a toolkit asks that a universal theme does
/// not state outright (a theme's colours are applied where the target allows; nothing else here has a native lever to map to).
pub const NativeHints = struct {
    /// Which of a platform's own light and dark looks its native controls take. `.auto`: dark when `bg` is darker than `fg`
    /// (`Theme.scheme`).
    scheme: enum { auto, light, dark } = .auto,
};

/// A palette colour's luminance in 0..255000 (Rec. 601 weights) through the eight-colour default palette the cell look rasterizes with
/// (`framebuffer.default_palette`, pinned by a test in `win32_theme.zig`). `.default` is the background black or the foreground grey.
fn ansiLuma(c: Color, is_bg: bool) u32 {
    const rgb: u32 = switch (c) {
        .default => if (is_bg) 0x000000 else 0xAAAAAA,
        .black => 0x000000,
        .red => 0xAA0000,
        .green => 0x00AA00,
        .yellow => 0xAA5500,
        .blue => 0x0000AA,
        .magenta => 0xAA00AA,
        .cyan => 0x00AAAA,
        .white => 0xAAAAAA,
        // A host colour is not in the palette; the system theme never gets here (`scheme` answers it first).
        else => if (is_bg) 0x000000 else 0xAAAAAA,
    };
    return 299 * ((rgb >> 16) & 0xFF) + 587 * ((rgb >> 8) & 0xFF) + 114 * (rgb & 0xFF);
}

/// What a host reports as its own colours, `0x00RRGGBB`: the values the `sys_*` cell colours (and `.default`, under
/// `system`) resolve to. The host owns one and rewrites it in place; the surface holds a pointer and is told with
/// `PixelSession.systemColorsChanged()`. `classic_system_colors` is the built-in set used when no host reports one.
pub const SystemColors = struct {
    bg: u32,
    fg: u32,
    accent: u32,
    danger: u32,
    hover: u32,
    border: u32,
    bevel_light: u32,
    bevel_dark: u32,
    scheme: Scheme = .light,
    high_contrast: bool = false,
};

/// The built-in set a surface uses until a host supplies its own: the classic light Windows palette
/// (BTNFACE, BTNTEXT, HIGHLIGHT, a fixed red, HOTLIGHT, WINDOWFRAME, 3DHIGHLIGHT, 3DSHADOW).
pub const classic_system_colors = SystemColors{
    .bg = 0xF0F0F0,
    .fg = 0x000000,
    .accent = 0x0078D7,
    .danger = 0xC00000,
    .hover = 0x0066CC,
    .border = 0x646464,
    .bevel_light = 0xFFFFFF,
    .bevel_dark = 0xA0A0A0,
};

/// `system` — the theme a program gets when its author writes none: the host's own colours (the OS's, a terminal's,
/// the page's), as a VB form takes the desktop's. Every role is a "host colour" cell colour, so it holds no palette
/// value; the surface that rasterizes the cell supplies it (`SystemColors`; a terminal's SGR default / ANSI roles).
/// Cell-only, density 0. `theme.default` (black/green) stays available by name and is not this.
pub const system = Theme{
    .bg = .default,
    .fg = .default,
    .accent = .sys_accent,
    .danger = .sys_danger,
    .hover = .sys_hover,
    .border = .sys_border,
    .bevel_light = .sys_bevel_light,
    .bevel_dark = .sys_bevel_dark,
};

/// `system_native` — `system` for the pixel hosts: the same colours with the Win9x box metrics and the classic
/// density (what `native` is to `classic`), so a program with no theme keeps the native look and takes the host's
/// colours.
pub const system_native = blk: {
    var t = nativeFrom(system);
    t.density = classic.density;
    break :blk t;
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

/// `high_contrast` — the accessibility litmus (Enix's theming.md): maximum contrast for low-vision use. Black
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

/// `native` — the Win9x-ish "classic" color identity PLUS pixel metrics. A program opting into
/// Projection 2 (self-rendered pixel widgets) selects this theme (or any theme with a non-null
/// `pixel` field). Cell tokens are identical to `classic`; `pixel` carries the stock Win9x/USER32
/// dimensional values (2 px bevel, 13 px checkbox, 16 px scrollbar, etc.) so a first-pass pixel
/// paint body looks like a credible native dialog without tuning. A user may supply custom
/// `PixelMetrics` for a modern look while keeping the same color palette.
pub const native = nativeFrom(classic);

fn nativeFrom(base: Theme) Theme {
    var t = base;
    t.pixel = .{}; // all PixelMetrics fields at their defaults (the Win9x/USER32 literals)
    return t;
}

/// Look a preset up by name (the user-facing handle a config string carries). Returns `null` for an
/// unknown name so the caller picks its own fallback (typically `default`). Cheap: a comptime string
/// match, no table allocation.
pub fn presetByName(name: []const u8) ?Theme {
    const map = .{
        .{ "default", default },
        .{ "light", light },
        .{ "high_contrast", high_contrast },
        .{ "classic", classic },
        .{ "native", native },
    };
    inline for (map) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return entry[1];
    }
    return null;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const std = @import("std");
const testing = std.testing;
const Surface = @import("surface.zig").Surface;
const geometry = @import("geometry.zig");

test "default theme: the ruled black/green hacker identity resolves expected tokens" {
    try testing.expectEqual(Color.black, default.color(.bg));
    try testing.expectEqual(Color.green, default.color(.fg));
    try testing.expectEqual(Color.yellow, default.color(.accent)); // focus cue
    try testing.expectEqual(Color.red, default.color(.danger));
    try testing.expectEqual(Color.green, default.color(.border)); // visible green frames
    try testing.expectEqual(@as(u16, 0), default.density.pad); // minimal density
}

test "Theme.ink: lit beats hovered beats fg (the override)" {
    const t = (@import("style.zig").Style{ .fg = .red }).themed(&default);
    try testing.expectEqual(t.accent, t.ink(.{ .lit = true, .hovered = true }));
    try testing.expectEqual(t.hover, t.ink(.{ .hovered = true }));
    try testing.expectEqual(Color.red, t.ink(.{}));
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
    // user/win/theme_bridge.zig comptime-asserts that user/theme.default matches these same values.
    try testing.expectEqual(@as(u32, 20), default_chrome_geometry.bar_h);
    try testing.expectEqual(@as(u32, 2), default_chrome_geometry.pad);
}

test "barLayout: the ✕ button is a bar_h-square at the right; the title clears the left bevel" {
    const g = default_chrome_geometry; // bar_h=20, pad=2
    const bl = barLayout(g, 1024);
    try testing.expectEqual(@as(u32, 20), bl.bar_h);
    try testing.expectEqual(@as(u32, 1024 - 20), bl.close_x0); // ✕ at the right, bar_h wide
    try testing.expectEqual(@as(u32, 20), bl.close_w);
    try testing.expectEqual(@as(u32, 6), bl.glyph_inset);
    try testing.expectEqual(@as(u32, 3), bl.title_x0); // pad + 1
    try testing.expectEqual(@as(u32, 2), bl.title_top); // pad
    // closeHit matches the old theme.closeHit / chrome.hitClose region exactly.
    try testing.expect(bl.closeHit(1023, 0)); // top-right corner
    try testing.expect(bl.closeHit(1024 - 20, 0)); // left edge of the button (inclusive)
    try testing.expect(bl.closeHit(1023, 19)); // bottom-right inside
    try testing.expect(!bl.closeHit(1024 - 21, 0)); // one px left of the button
    try testing.expect(!bl.closeHit(1023, 20)); // first row below the bar
}

test "barLayout: a screen narrower than bar_h degrades to a width-0 button (no underflow)" {
    const bl = barLayout(default_chrome_geometry, 10); // 10 < bar_h 20
    try testing.expectEqual(@as(u32, 0), bl.close_x0);
    try testing.expectEqual(@as(u32, 0), bl.close_w);
    try testing.expect(!bl.closeHit(9, 0)); // no button at all
}

test "tabStripLayout: equal-width tabs left of the ✕; the remainder rides the last tab" {
    // width=64, bar_h=20 → area=44; ntabs=2 → tab_w=22 (mirrors theme.renderTabs's host case).
    const ts = tabStripLayout(default_chrome_geometry, 64, 2);
    try testing.expectEqual(@as(u32, 2), ts.ntabs);
    try testing.expectEqual(@as(u32, 22), ts.tab_w);
    try testing.expectEqual(@as(u32, 44), ts.area_w);
    try testing.expectEqual(@as(u32, 64 - 20), ts.close_x0);
    const t0 = ts.tabBox(0);
    try testing.expectEqual(@as(u32, 0), t0.x0);
    try testing.expectEqual(@as(u32, 3), t0.glyph_x0); // x0 + pad + 1
    try testing.expect(!t0.separator); // no separator before the first tab
    const t1 = ts.tabBox(1);
    try testing.expectEqual(@as(u32, 22), t1.x0);
    try testing.expectEqual(@as(u32, 25), t1.glyph_x0);
    try testing.expect(t1.separator); // a separator before every tab but the first
    // tabIndex: mid of tab0 = 11 → 0, mid of tab1 = 33 → 1; the remainder column (43) clamps to 1.
    try testing.expectEqual(@as(u32, 0), ts.tabIndex(11));
    try testing.expectEqual(@as(u32, 1), ts.tabIndex(33));
    try testing.expectEqual(@as(u32, 1), ts.tabIndex(43)); // remainder rides the last tab
}

test "tabStripLayout: degenerate area (more tabs than columns) falls to tab_w=1" {
    const ts = tabStripLayout(default_chrome_geometry, 64, 100); // area 44 < ntabs 100
    try testing.expectEqual(@as(u32, 1), ts.tab_w);
}

// ── PixelMetrics + native-widget metrics tests ─────────────────────────────────────────────────
// Dual-mode invariant: the presence or absence of Theme.pixel MUST NOT change any cell-token
// resolution. These tests assert that invariant (the revert-proof guard) and verify PixelMetrics
// sane defaults.

test "PixelMetrics: default values are the Win9x/USER32 literals" {
    // The reference dimensional values are pinned here so a future edit to the defaults is visible.
    const m = PixelMetrics{};
    try testing.expectEqual(@as(u16, 4), m.control_pad);
    try testing.expectEqual(@as(u16, 4), m.control_gap);
    try testing.expectEqual(@as(u16, 2), m.bevel_width);
    try testing.expectEqual(BevelDepth.solid, m.bevel_depth);
    try testing.expectEqual(@as(u16, 0), m.border_radius);
    try testing.expectEqual(@as(u16, 1), m.focus_ring_inset);
    try testing.expectEqual(@as(u16, 2), m.focus_ring_width); // ≥2 for accessibility
    try testing.expectEqual(@as(u16, 8), m.button_pad_h);
    try testing.expectEqual(@as(u16, 4), m.button_pad_v);
    try testing.expectEqual(@as(u16, 13), m.checkbox_box_px); // Win9x 13×13 checkbox
    try testing.expectEqual(@as(u16, 16), m.scrollbar_thick); // Win9x 16-px scrollbar
}

test "dual-mode invariant: cell tokens are UNCHANGED regardless of pixel field" {
    // A theme with pixel=null (cell-only) and pixel=.{} (native enabled) must resolve the SAME
    // cell tokens. This is the revert-proof guard for the hard constraint.
    const cell_only = Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
        .pixel = null, // cell-only
    };
    const native_too = Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
        .pixel = .{}, // pixel metrics present — must NOT affect cell tokens
    };
    // Cell tokens identical in both modes:
    try testing.expectEqual(cell_only.color(.bg), native_too.color(.bg));
    try testing.expectEqual(cell_only.color(.fg), native_too.color(.fg));
    try testing.expectEqual(cell_only.color(.accent), native_too.color(.accent));
    try testing.expectEqual(cell_only.color(.border), native_too.color(.border));
    try testing.expectEqual(cell_only.color(.bevel_light), native_too.color(.bevel_light));
    try testing.expectEqual(cell_only.color(.bevel_dark), native_too.color(.bevel_dark));
    // bevel() unchanged:
    const bv_cell = cell_only.bevel(.raised);
    const bv_native = native_too.bevel(.raised);
    try testing.expectEqual(bv_cell.light, bv_native.light);
    try testing.expectEqual(bv_cell.dark, bv_native.dark);
    // bevelCell() unchanged:
    try testing.expectEqual(cell_only.bevelCell(), native_too.bevelCell());
    // density unchanged:
    try testing.expectEqual(cell_only.density.pad, native_too.density.pad);
}

test "native preset: cell tokens identical to classic; pixel field is non-null with sane defaults" {
    // The native preset is classic-colored with pixel metrics added.
    try testing.expectEqual(classic.color(.bg), native.color(.bg));
    try testing.expectEqual(classic.color(.fg), native.color(.fg));
    try testing.expectEqual(classic.color(.accent), native.color(.accent));
    try testing.expectEqual(classic.density.pad, native.density.pad);
    // classic has null pixel; native has non-null:
    try testing.expect(classic.pixel == null);
    try testing.expect(native.pixel != null);
    // The native preset's pixel metrics are the defaults:
    const m = native.pixel.?;
    try testing.expectEqual(@as(u16, 2), m.bevel_width);
    try testing.expectEqual(@as(u16, 13), m.checkbox_box_px);
    try testing.expectEqual(@as(u16, 16), m.scrollbar_thick);
}

test "cell-only themes: all existing presets have pixel=null (no accidental pixel activation)" {
    // Existing terminal themes must NOT gain pixel metrics without an explicit opt-in.
    try testing.expect(default.pixel == null);
    try testing.expect(light.pixel == null);
    try testing.expect(high_contrast.pixel == null);
    try testing.expect(classic.pixel == null);
}

test "presetByName: native resolves correctly" {
    const n = presetByName("native");
    try testing.expect(n != null);
    try testing.expectEqual(Color.black, n.?.color(.fg));
    try testing.expect(n.?.pixel != null);
}

test "PixelMetrics: bevel_width > 0; focus_ring_width ≥ 2 (accessibility floor)" {
    // Sanity check the constraints that make native rendering work.
    const m = PixelMetrics{};
    try testing.expect(m.bevel_width > 0);
    try testing.expect(m.focus_ring_width >= 2);
    try testing.expect(m.checkbox_box_px > 0);
    try testing.expect(m.scrollbar_thick > 0);
}

test "PixelMetrics.scaledFor: scales every length, leaves the reference DPI alone, and never rounds a nonzero length to 0" {
    const base = PixelMetrics{};
    try testing.expectEqual(@as(u16, 96), PixelMetrics.reference_dpi);

    // IDENTITY at the reference DPI — the early-out must return the metrics unchanged, not a rounded
    // round-trip of them.
    const same = base.scaledFor(96);
    try testing.expectEqual(base.checkbox_box_px, same.checkbox_box_px);
    try testing.expectEqual(base.bevel_width, same.bevel_width);

    // POSITIVE: 225% (216 dpi) — the scale factor the 2026-09-14 real-Windows session actually ran at.
    // Hand-computed round-half-up: 13*2.25=29.25→29, 16*2.25=36, 2*2.25=4.5→5, 1*2.25=2.25→2,
    // 4*2.25=9, 8*2.25=18, 14*2.25=31.5→32.
    const big = base.scaledFor(216);
    try testing.expectEqual(@as(u16, 29), big.checkbox_box_px);
    try testing.expectEqual(@as(u16, 36), big.scrollbar_thick);
    try testing.expectEqual(@as(u16, 5), big.bevel_width);
    try testing.expectEqual(@as(u16, 2), big.focus_ring_inset);
    try testing.expectEqual(@as(u16, 9), big.control_pad);
    try testing.expectEqual(@as(u16, 9), big.control_gap);
    try testing.expectEqual(@as(u16, 18), big.button_pad_h);
    try testing.expectEqual(@as(u16, 9), big.button_pad_v);

    // 150% (144 dpi), the other common step: 13*1.5=19.5 must round UP, not truncate to 19.
    try testing.expectEqual(@as(u16, 20), base.scaledFor(144).checkbox_box_px);

    // ZERO STAYS ZERO — border_radius defaults to 0 (classic USER32 squares corners). A scale that
    // invents a 1 px radius would round every corner on a high-DPI display.
    try testing.expectEqual(@as(u16, 0), base.border_radius);
    try testing.expectEqual(@as(u16, 0), big.border_radius);
    try testing.expectEqual(@as(u16, 0), base.scaledFor(48).border_radius);

    // NONZERO NEVER VANISHES when scaling DOWN. At 48 dpi a 1 px inset is 0.5 px; truncation would
    // delete the focus ring's inset entirely rather than making it small.
    const small = base.scaledFor(48);
    try testing.expect(small.focus_ring_inset >= 1);
    try testing.expect(small.bevel_width >= 1);
    try testing.expect(small.checkbox_box_px >= 1);

    // bevel_depth is a MODE, not a length — it must survive both directions untouched.
    var gradient = PixelMetrics{ .bevel_depth = .gradient };
    try testing.expectEqual(BevelDepth.gradient, gradient.scaledFor(216).bevel_depth);
    try testing.expectEqual(BevelDepth.gradient, gradient.scaledFor(48).bevel_depth);
    gradient.bevel_depth = .solid;
    try testing.expectEqual(BevelDepth.solid, gradient.scaledFor(216).bevel_depth);
}

test "PixelMetrics.scaledFor: every u16 field is scaled (a new length needs no edit here), non-lengths are not" {
    var m = PixelMetrics{};
    inline for (@typeInfo(PixelMetrics).@"struct".field_names) |name| {
        if (@FieldType(PixelMetrics, name) == u16) @field(m, name) = 10;
    }
    m.hover_mix = 77;
    m.bevel_depth = .gradient;
    const s = m.scaledFor(192); // 200%
    inline for (@typeInfo(PixelMetrics).@"struct".field_names) |name| {
        if (@FieldType(PixelMetrics, name) == u16) try testing.expectEqual(@as(u16, 20), @field(s, name));
    }
    try testing.expectEqual(@as(u8, 77), s.hover_mix);
    try testing.expectEqual(BevelDepth.gradient, s.bevel_depth);
}

test "Theme.color: every token resolves to the field of the same name" {
    const t = Theme{ .bg = .red, .fg = .green, .accent = .yellow, .danger = .blue, .hover = .magenta, .border = .cyan, .bevel_light = .white, .bevel_dark = .black };
    inline for (@typeInfo(ColorToken).@"enum".field_names) |name| {
        try testing.expectEqual(@field(t, name), t.color(@field(ColorToken, name)));
    }
}

test "PixelMetrics.hover_mix: defaults to 64 (the presets' hover face) and scaledFor leaves it alone" {
    try testing.expectEqual(@as(u8, 64), (PixelMetrics{}).hover_mix);
    try testing.expectEqual(@as(u8, 64), (PixelMetrics{}).scaledFor(240).hover_mix);
    try testing.expectEqual(@as(u8, 0), (PixelMetrics{ .hover_mix = 0 }).scaledFor(240).hover_mix);
}

test "fillBackground: paints a region in the theme's bg token (the bg consumer)" {
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    // a theme whose bg ≠ .default so the fill is observable
    const t = Theme{
        .bg = .blue,
        .fg = .white,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .white,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    t.fillBackground(&s, geometry.Rect{ .x = 1, .y = 1, .w = 2, .h = 1 });
    try testing.expectEqual(Color.blue, s.at(1, 1).bg); // inside the rect ⇒ theme bg
    try testing.expectEqual(Color.blue, s.at(2, 1).bg);
    try testing.expectEqual(Color.default, s.at(0, 0).bg); // outside ⇒ untouched (blank default)
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), " ")); // a blank cell on the bg
}

test "Theme.scheme: auto follows bg against fg for each preset, and both overrides win" {
    try testing.expectEqual(Scheme.dark, default.scheme()); // green on black
    try testing.expectEqual(Scheme.dark, high_contrast.scheme()); // white on black
    try testing.expectEqual(Scheme.light, light.scheme());
    try testing.expectEqual(Scheme.light, classic.scheme());
    try testing.expectEqual(Scheme.light, native.scheme());
    // The system theme names no palette colour: the host's own report says dark or light, so the theme says light.
    try testing.expectEqual(Scheme.light, system.scheme());
    try testing.expectEqual(Scheme.light, system_native.scheme());
    var forced_light = default;
    forced_light.native_hints.scheme = .light;
    try testing.expectEqual(Scheme.light, forced_light.scheme());
    var forced_dark = light;
    forced_dark.native_hints.scheme = .dark;
    try testing.expectEqual(Scheme.dark, forced_dark.scheme());
    var sys_dark = system;
    sys_dark.native_hints.scheme = .dark;
    try testing.expectEqual(Scheme.dark, sys_dark.scheme());
    // Equal luminance is light; a copy of a preset with `.default` roles keeps its palette meaning (not a system theme).
    var flat = light;
    flat.fg = light.bg;
    try testing.expectEqual(Scheme.light, flat.scheme());
    try testing.expect(!default.isSystem() and system.isSystem() and system_native.isSystem());
}
