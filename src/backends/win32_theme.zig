//! Win32 theme helpers — platform-free mapping from `prism.Theme` color tokens to GDI COLORREFs.
//! These are the pure portions of the win32 backend (no externs, no GDI calls, no `@compileError`
//! guard), extracted so their host-unit tests run under `zig build test` on any host and so this
//! logic is reusable without pulling in the full win32 module.
//!
//! `win32.zig` re-exports everything here, so callers that already import `prism_win32` see no API
//! change. Only the test wiring is new: `build.zig` adds this file as a separate test root.

const std = @import("std");
const prism = @import("prism");

// ── Themed owner-draw helpers ─────────────────────────────────────────────────────────────────────

/// The resolved paint colors for one themed button draw call. Pure (no GDI), host-testable.
/// `fill`/`text`/`border_light`/`border_dark` are GDI `0x00BBGGRR` values (NOT `0x00RRGGBB`):
/// GDI's COLORREF byte order is B, G, R from low to high — the INVERSE of framebuffer `0x00RRGGBB`.
/// The `colorToGdiRgb` helper does the swap; callers pass theme tokens, receive GDI-ready values.
pub const ThemedButtonColors = struct {
    fill: u32, // the fill color for FillRect (GDI COLORREF: 0x00BBGGRR)
    text: u32, // the text color for SetTextColor (GDI COLORREF)
    border_light: u32, // the top/left bevel edge (GDI COLORREF)
    border_dark: u32, // the bottom/right bevel edge (GDI COLORREF)
};

/// What a token is painted AS: `.default` resolves to the terminal's light-grey ink as a foreground and to black as a
/// background (`framebuffer.paletteIndex`'s `is_bg`), so a fill, a row background or a button face passes `.bg`.
pub const ColorRole = enum { fg, bg };

/// Map a prism `Color` to a GDI `COLORREF` (`0x00BBGGRR`). Uses the same `default_palette` the
/// owner-draw DIB path uses, but swaps R and B to match GDI's byte order. Pure; host-testable.
pub fn colorToGdiRgb(c: prism.Color, role: ColorRole) u32 {
    // `default_palette` is `0x00RRGGBB`; GDI COLORREF is `0x00BBGGRR` — swap R and B.
    const rgb = prism.framebuffer.default_palette[prism.framebuffer.paletteIndex(c, role == .bg)];
    const r: u32 = (rgb >> 16) & 0xFF;
    const g: u32 = (rgb >> 8) & 0xFF;
    const b: u32 = (rgb) & 0xFF;
    return (b << 16) | (g << 8) | r; // GDI COLORREF: B in the top byte, R in the low byte
}

/// Derive the four GDI paint colors for a themed button from a `Theme` and item state. Pure function
/// — no GDI calls, no win32 — so it is directly host-testable. The state fields mirror WM_DRAWITEM's
/// `itemState` flags: `pressed` = ODS_SELECTED, `disabled` = ODS_DISABLED. ODS_FOCUS is not an input: the focus cue is drawn
/// separately (DrawFocusRect) and does not affect the fill/text colors.
///
/// Color policy (the theme→button mapping contract):
///   • fill: `theme.bg` normally; swapped to `theme.accent` when pressed (a pressed button inverts
///     the accent — the selection highlight reads as "active/engaged" and draws the eye).
///   • text: `theme.fg` normally; `theme.bg` when pressed (invert fg/bg for pressed state so the
///     label stays readable against the accent fill); `disabledInk` when disabled (dimmed look).
///   • border_light (top/left bevel):
///     `theme.bevel_dark` when pressed (the bevel inverts — a pressed button reads as recessed);
///     `theme.bevel_light` otherwise (the default raised look).
///   • border_dark (bottom/right bevel): the inverse of border_light (recessed inverts raised).
///
/// This mapping is intentionally close to the `Theme.bevel(Elevation)` + color token semantics the
/// cell render uses for the bracket chrome — owner-draw is the pixel projection of the same contract.
pub fn themedButtonColors(theme: *const prism.Theme, pressed: bool, disabled: bool) ThemedButtonColors {
    const fill_token: prism.Color = if (pressed) theme.accent else theme.bg;
    const fill = colorToGdiRgb(fill_token, .bg);
    const text: u32 = if (disabled) disabledInk(theme, fill) else colorToGdiRgb(if (pressed) theme.bg else theme.fg, if (pressed) .bg else .fg);
    // Bevel: pressed → recessed (dark on top-left, light on bottom-right); normal → raised (light on top-left).
    const bv = theme.bevel(if (pressed) .recessed else .raised);
    return .{
        .fill = fill,
        .text = text,
        .border_light = colorToGdiRgb(bv.light, .fg),
        .border_dark = colorToGdiRgb(bv.dark, .fg),
    };
}

/// The ink of a disabled themed control, as a GDI `COLORREF`, drawn on `fill`: the first of `bevel_dark`, `bevel_light` and
/// `border` that differs from BOTH the theme's `fg` and the fill (so it neither reads as enabled nor vanishes); when none
/// does (a two-colour theme such as `light`), `fg` blended 50% toward the fill. Derived from existing tokens on purpose: no
/// `disabled` Theme role for one backend.
pub fn disabledInk(theme: *const prism.Theme, fill: u32) u32 {
    const fg = colorToGdiRgb(theme.fg, .fg);
    const candidates = [_]prism.Color{ theme.bevel_dark, theme.bevel_light, theme.border };
    for (candidates) |c| {
        const v = colorToGdiRgb(c, .fg);
        if (v != fg and v != fill) return v;
    }
    const f_r = (fg & 0xFF) + (fill & 0xFF);
    const f_g = ((fg >> 8) & 0xFF) + ((fill >> 8) & 0xFF);
    const f_b = ((fg >> 16) & 0xFF) + ((fill >> 16) & 0xFF);
    return (f_b / 2 << 16) | (f_g / 2 << 8) | (f_r / 2);
}

// ── Themed NM_CUSTOMDRAW item helpers ─────────────────────────────────────────────────────────────

/// The resolved item colors for one themed common-control (tree/list) NM_CUSTOMDRAW item paint.
/// Both fields are GDI `COLORREF` (`0x00BBGGRR`) values, ready to write into NM{TV,LV}CUSTOMDRAW.
pub const ThemedItemColors = struct {
    text: u32, // clrText  — the item's foreground text color
    text_bk: u32, // clrTextBk — the item's row background
};

/// Derive the GDI item colors for a themed tree/list row from a `Theme` and selection state. Pure —
/// no GDI, no win32 — so it is directly host-testable. The mapping mirrors `themedButtonColors`'
/// pressed-state inversion so the native projection is visually consistent across control kinds:
///   • normal row: `theme.fg` text on `theme.bg` background.
///   • selected row: the selection inverts — `theme.bg` text on a `theme.accent` fill (the row reads
///     as "active/engaged", the same cue a pressed button gives).
pub fn themedItemColors(theme: *const prism.Theme, selected: bool) ThemedItemColors {
    const text_token: prism.Color = if (selected) theme.bg else theme.fg;
    const bk_token: prism.Color = if (selected) theme.accent else theme.bg;
    return .{
        .text = colorToGdiRgb(text_token, if (selected) .bg else .fg),
        .text_bk = colorToGdiRgb(bk_token, .bg),
    };
}

// ── Themed NM_CUSTOMDRAW toolbar helpers (NMTBCUSTOMDRAW) ──────────────────────────────────────────

/// The resolved colors for a themed `ToolbarWindow32` custom-draw item paint. All four are GDI
/// `COLORREF` (`0x00BBGGRR`) values, written into the NMTBCUSTOMDRAW payload at CDDS_ITEMPREPAINT (the
/// toolbar honors them only when the parent also returns `TBCDRF_USECDCOLORS`).
pub const ThemedToolbarColors = struct {
    text: u32, // clrText — the button label text
    btn_face: u32, // clrBtnFace — the button face fill (the normal, un-hot button background)
    btn_highlight: u32, // clrBtnHighlight — the pressed/checked button fill
    hot_track: u32, // clrHighlightHotTrack — the hovered (hot-tracked) button fill
};

/// Derive the GDI colors for a themed toolbar from a `Theme`. Pure — no GDI, no win32 — host-testable.
/// The mapping mirrors the item/button contract so the toolbar reads as the same themed surface:
/// label text = `theme.fg`, the button face = `theme.bg`, a pressed button = `theme.accent` (the same
/// "engaged" cue a pressed button / selected row gives), and the hover highlight = `theme.hover`.
pub fn themedToolbarColors(theme: *const prism.Theme) ThemedToolbarColors {
    return .{
        .text = colorToGdiRgb(theme.fg, .fg),
        .btn_face = colorToGdiRgb(theme.bg, .bg),
        .btn_highlight = colorToGdiRgb(theme.accent, .bg),
        .hot_track = colorToGdiRgb(theme.hover, .bg),
    };
}

// ── Themed NM_CUSTOMDRAW trackbar helpers (the channel + thumb, painted via GDI) ──────────────────

/// The resolved colors for a themed `msctls_trackbar32` custom-draw paint. A trackbar's custom-draw
/// payload is the bare NMCUSTOMDRAW (no color fields), so the parent paints the channel + thumb itself
/// with `FillRect`; these two GDI `COLORREF`s are the brush colors.
pub const ThemedTrackbarColors = struct {
    channel: u32, // the groove the thumb slides in (a recessed surface — the `theme.border` tone)
    thumb: u32, // the draggable thumb (the `theme.accent` cue, like a pressed button / selected row)
};

/// Derive the GDI colors for a themed trackbar from a `Theme`. Pure — host-testable. The channel reads
/// as a recessed groove (`theme.border`); the thumb carries the accent (the "engaged/active" cue).
pub fn themedTrackbarColors(theme: *const prism.Theme) ThemedTrackbarColors {
    return .{
        .channel = colorToGdiRgb(theme.border, .bg), // both are brush fills
        .thumb = colorToGdiRgb(theme.accent, .bg),
    };
}

// ── tests (host-side, pure logic only — no GDI calls) ────────────────────────────────────────────
// Covers: theme→draw-color mapping (themedButtonColors/themedItemColors/themedToolbarColors/
// themedTrackbarColors), Color→GDI RGB conversion (colorToGdiRgb), and vtable propagation of theme
// pointers in prism controls (Button/TreeView/TableView). Extracted from win32.zig so these run
// under `zig build test` on the host.
//
// HOST-TEST RULING — paintThemedButton (task 01KWJDMS, 2026-07-05):
//   The semantic/mapping logic (state → fill/text/bevel colors) is this file: themedButtonColors.
//   The GDI draw sequence in paintThemedButton (FillRect/CreatePen/LineTo/DrawTextW/DrawFocusRect)
//   is win32-only. The rect arithmetic (right-1, bottom-1, 2-px bevel segments, focus-rect inset-3)
//   is too trivial to extract into a separate pure helper. DRAWITEMSTRUCT ABI is comptime-guarded
//   (size/offsets) in win32.zig and runtime-tested there ("DRAWITEMSTRUCT:" test) for real Windows.
//   Nothing further is extractable to this file — the GDI paint is the documented real-Windows item.
const testing = std.testing;

test "colorToGdiRgb: swaps R and B from the 0x00RRGGBB palette to GDI's 0x00BBGGRR COLORREF" {
    // The classic VGA palette:
    //   .black   = 0x000000 → GDI 0x000000
    //   .red     = 0xAA0000 → GDI 0x0000AA  (R=0xAA → low byte; B=0x00 → high byte)
    //   .green   = 0x00AA00 → GDI 0x00AA00  (G unchanged in the middle)
    //   .blue    = 0x0000AA → GDI 0xAA0000  (B=0xAA → high byte; R=0x00 → low byte)
    //   .white   = 0xAAAAAA → GDI 0xAAAAAA  (all channels the same)
    try testing.expectEqual(@as(u32, 0x000000), colorToGdiRgb(.black, .fg));
    try testing.expectEqual(@as(u32, 0x0000AA), colorToGdiRgb(.red, .fg)); // R=AA in low byte; B=00 in high
    try testing.expectEqual(@as(u32, 0x00AA00), colorToGdiRgb(.green, .fg)); // G unchanged
    try testing.expectEqual(@as(u32, 0xAA0000), colorToGdiRgb(.blue, .fg)); // B=AA in high byte; R=00 in low
    try testing.expectEqual(@as(u32, 0xAAAAAA), colorToGdiRgb(.white, .fg)); // symmetric
}

test "themedButtonColors: default theme, normal state → bg fill, fg text, bevel_light top-left, bevel_dark bottom-right" {
    // The default theme: bg=.black, fg=.green, bevel_light=.white, bevel_dark=.black, accent=.yellow.
    // Normal (not pressed, not focused, not disabled): fill=bg, text=fg, bevel=raised (light on top-left).
    const colors = themedButtonColors(&prism.theme.default, false, false);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bg, .bg), colors.fill); // fill = bg token
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.fg, .fg), colors.text); // text = fg token
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bevel_light, .fg), colors.border_light); // lit top-left
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bevel_dark, .fg), colors.border_dark); // shadow btm-right
}

test "themedButtonColors: pressed state → accent fill, bg text, bevel RECESSED (dark on top-left)" {
    // Pressed: fill=accent, text=bg (inverted for contrast), bevel inverts to recessed.
    // default theme: accent=.yellow, bg=.black; recessed = bevel_dark on top-left, bevel_light on btm-right.
    const colors = themedButtonColors(&prism.theme.default, true, false);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.accent, .bg), colors.fill); // fill = accent (engaged)
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bg, .bg), colors.text); // text = bg (inverted)
    // Recessed bevel: bevel_dark on top-left, bevel_light on bottom-right (inverted vs raised).
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bevel_dark, .fg), colors.border_light); // recessed top-left
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bevel_light, .fg), colors.border_dark); // recessed btm-right
}

test "themedButtonColors: disabled state → fill=bg, dimmed ink that is neither fg nor the fill, bevel=raised" {
    // The default theme's first candidate that is neither fg nor the fill is bevel_light; its disabled ink must NOT be its enabled ink
    // (the old `theme.border` equalled `fg` in every preset, so a disabled button looked enabled).
    const colors = themedButtonColors(&prism.theme.default, false, true);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bg, .bg), colors.fill); // fill unchanged
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bevel_light, .fg), colors.text);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bevel_light, .fg), colors.border_light); // raised
}

test "themedButtonColors: disabled ink differs from the enabled ink and the fill in every preset" {
    const presets = [_]*const prism.Theme{ &prism.theme.default, &prism.theme.light, &prism.theme.high_contrast, &prism.theme.classic, &prism.theme.native };
    for (presets) |th| {
        const on = themedButtonColors(th, false, false);
        const off = themedButtonColors(th, false, true);
        try testing.expect(off.text != on.text);
        try testing.expect(off.text != off.fill);
        try testing.expectEqual(on.fill, off.fill);
    }
}

test "disabledInk: a two-colour theme blends fg 50% toward the fill; a free bevel/border token is used as is" {
    // light: bevels are white/black, border black; fg black on white: nothing is free, so the blend (black + white)/2.
    const fill = colorToGdiRgb(prism.theme.light.bg, .bg);
    try testing.expectEqual(@as(u32, 0x555555), disabledInk(&prism.theme.light, fill)); // white is 0xAA per channel in the 8-colour palette
    // A theme whose border is its own colour: bevel_dark = black (the fill), bevel_light = white (fg), border = red is the first free token.
    var th = prism.theme.high_contrast;
    th.border = .red;
    try testing.expectEqual(colorToGdiRgb(.red, .fg), disabledInk(&th, colorToGdiRgb(th.bg, .bg)));
}

test "colorToGdiRgb: .default is light-grey ink as a foreground and black as a background" {
    try testing.expectEqual(@as(u32, 0xAAAAAA), colorToGdiRgb(.default, .fg));
    try testing.expectEqual(@as(u32, 0x000000), colorToGdiRgb(.default, .bg));
    // a button fill / row background / toolbar face of `.default` is black, not grey
    var th = prism.theme.default;
    th.bg = .default;
    try testing.expectEqual(@as(u32, 0), themedButtonColors(&th, false, false).fill);
    try testing.expectEqual(@as(u32, 0), themedItemColors(&th, false).text_bk);
    try testing.expectEqual(@as(u32, 0), themedToolbarColors(&th).btn_face);
}

test "themedButtonColors: light theme → white fill, black text, white/black bevel (normal state)" {
    // light theme: bg=.white, fg=.black, bevel_light=.white, bevel_dark=.black
    const colors = themedButtonColors(&prism.theme.light, false, false);
    try testing.expectEqual(colorToGdiRgb(prism.theme.light.bg, .bg), colors.fill);
    try testing.expectEqual(colorToGdiRgb(prism.theme.light.fg, .fg), colors.text);
    try testing.expectEqual(colorToGdiRgb(prism.theme.light.bevel_light, .fg), colors.border_light);
    try testing.expectEqual(colorToGdiRgb(prism.theme.light.bevel_dark, .fg), colors.border_dark);
}

test "themedButtonColors: classic theme pressed → blue accent fill, bevel recessed" {
    // classic: accent=.blue; pressed = accent fill + recessed bevel.
    const colors = themedButtonColors(&prism.theme.classic, true, false);
    try testing.expectEqual(colorToGdiRgb(prism.theme.classic.accent, .bg), colors.fill);
    try testing.expectEqual(colorToGdiRgb(prism.theme.classic.bg, .bg), colors.text); // bg ink on accent fill
}

test "Button: widgetFn propagates theme pointer when set" {
    // When a Button.theme is non-null, the NativeWidget descriptor must carry the same pointer
    // so the win32 realize path knows to use BS_OWNERDRAW + the themed draw path.
    const th = &prism.theme.default;
    var b = prism.Button.init("OK", &.{});
    b.theme = th;
    const wgt = b.control.nativeWidget().?;
    try testing.expectEqual(th, wgt.theme);
    // A button with no theme override carries null (the default OS-visual-style path).
    var b2 = prism.Button.init("Cancel", &.{});
    const wgt2 = b2.control.nativeWidget().?;
    try testing.expectEqual(@as(?*const prism.Theme, null), wgt2.theme);
}

// ── NM_CUSTOMDRAW themed common-control (tree/list) path ─────────────────────────────────────────
// These cover `themedItemColors` (the theme→row-color mapping) and the descriptor propagation that
// lets the realize path flag a tree/list for the NM_CUSTOMDRAW theming. The GDI write-back itself
// (NM{TV,LV}CUSTOMDRAW.clrText/clrTextBk + the CDRF_* return values) is win32-only and verified on metal.

test "themedItemColors: default theme, unselected row → fg text on bg background" {
    // default theme: bg=.black, fg=.green, accent=.yellow. A normal row is fg ink on the bg field.
    const colors = themedItemColors(&prism.theme.default, false);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.fg, .fg), colors.text); // text = fg token
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bg, .bg), colors.text_bk); // bg   = bg token
}

test "themedItemColors: default theme, selected row → bg text inverted on accent fill" {
    // A selected row inverts like a pressed button: bg ink on an accent fill (the "engaged" cue).
    const colors = themedItemColors(&prism.theme.default, true);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bg, .bg), colors.text); // text = bg (inverted)
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.accent, .bg), colors.text_bk); // bg   = accent fill
}

test "themedItemColors: light theme selected → black ink on a blue accent fill" {
    // light theme: bg=.white, fg=.black, accent=.blue. Proves the mapping tracks the active theme.
    const colors = themedItemColors(&prism.theme.light, true);
    try testing.expectEqual(colorToGdiRgb(prism.theme.light.bg, .bg), colors.text); // black ink
    try testing.expectEqual(colorToGdiRgb(prism.theme.light.accent, .bg), colors.text_bk); // blue fill
}

test "TreeView/TableView: widgetFn propagates theme pointer for the NM_CUSTOMDRAW path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const th = &prism.theme.default;

    var nodes = [_]prism.TreeNode{.{ .label = "root" }};
    var tv = try prism.TreeView.init(a, &nodes);
    tv.theme = th;
    const twgt = tv.control.nativeWidget().?;
    try testing.expectEqual(th, twgt.theme);
    try testing.expectEqual(prism.WidgetKind.tree, twgt.kind());

    const cols = [_]prism.Column{.{ .title = "A", .width = 4 }};
    const rows = [_][]const []const u8{&.{"x"}};
    var tbl = try prism.TableView.init(a, &cols, &rows);
    tbl.theme = th;
    const lwgt = tbl.control.nativeWidget().?;
    try testing.expectEqual(th, lwgt.theme);
    try testing.expectEqual(prism.WidgetKind.table, lwgt.kind());

    // No-theme controls carry null → the OS-visual-style path (realize won't flag themed_customdraw).
    var tv2 = try prism.TreeView.init(a, &nodes);
    const twgt2 = tv2.control.nativeWidget().?;
    try testing.expectEqual(@as(?*const prism.Theme, null), twgt2.theme);
}

// ── NM_CUSTOMDRAW trackbar/toolbar/header theme-color mapping (the 01KW49SRZ uniform-surface pass) ──
// Cover the pure theme→GDI-color helpers for the new control kinds. The GDI write-back / FillRect paint
// itself (NMTBCUSTOMDRAW.clr* fields, the trackbar channel/thumb FillRect, the header HDC paint) is
// win32-only and verified on real Windows — those are the documented guess-list items.

test "themedToolbarColors: default theme → fg text, bg face, accent pressed, hover hot-track" {
    // default theme: bg=.black, fg=.green, accent=.yellow, hover=<theme.hover>. The toolbar mirrors the
    // button/item contract: label=fg, face=bg, pressed=accent, hovered=hover.
    const colors = themedToolbarColors(&prism.theme.default);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.fg, .fg), colors.text);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.bg, .bg), colors.btn_face);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.accent, .bg), colors.btn_highlight);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.hover, .bg), colors.hot_track);
}

test "themedToolbarColors: light theme tracks the active theme tokens" {
    const colors = themedToolbarColors(&prism.theme.light);
    try testing.expectEqual(colorToGdiRgb(prism.theme.light.fg, .fg), colors.text);
    try testing.expectEqual(colorToGdiRgb(prism.theme.light.bg, .bg), colors.btn_face);
    try testing.expectEqual(colorToGdiRgb(prism.theme.light.accent, .bg), colors.btn_highlight);
}

test "themedTrackbarColors: default theme → border channel, accent thumb" {
    // The groove reads as a recessed surface (border token); the thumb carries the accent "engaged" cue.
    const colors = themedTrackbarColors(&prism.theme.default);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.border, .fg), colors.channel);
    try testing.expectEqual(colorToGdiRgb(prism.theme.default.accent, .bg), colors.thumb);
}

test "themedTrackbarColors: classic theme → blue accent thumb" {
    // classic: accent=.blue — proves the thumb tracks the active theme's accent.
    const colors = themedTrackbarColors(&prism.theme.classic);
    try testing.expectEqual(colorToGdiRgb(prism.theme.classic.border, .fg), colors.channel);
    try testing.expectEqual(colorToGdiRgb(prism.theme.classic.accent, .bg), colors.thumb);
}

// ── The system theme on Windows (W1, 01M9V871Q): SystemColors from GetSysColor, dark app mode, high contrast ──────────
// Pure: the table lookup is a parameter, so the host tests run it over a fake `GetSysColor`.

/// The `GetSysColor` indices the system theme reads (winuser.h).
pub const sys_index = struct {
    pub const window_frame: i32 = 6;
    pub const window_text: i32 = 8;
    pub const highlight: i32 = 13;
    pub const btn_face: i32 = 15;
    pub const btn_shadow: i32 = 16;
    pub const btn_text: i32 = 18;
    pub const btn_highlight: i32 = 20; // COLOR_3DHIGHLIGHT
    pub const hot_light: i32 = 26;
};

/// A `COLORREF` (`0x00BBGGRR`) as the `0x00RRGGBB` every pixel surface uses.
pub fn rgbFromColorref(c: u32) u32 {
    return ((c & 0xFF) << 16) | (c & 0xFF00) | ((c >> 16) & 0xFF);
}

/// The inverse of `rgbFromColorref`.
pub fn colorrefFromRgb(c: u32) u32 {
    return rgbFromColorref(c);
}

/// The fixed dark set a window takes when the user's apps mode is dark and high contrast is off: prism's own values, chosen to sit
/// with `DarkMode_Explorer` (the OS reports no colours for dark mode: `GetSysColor` does not change).
pub const dark_system_colors = prism.SystemColors{
    .bg = 0x202020,
    .fg = 0xFFFFFF,
    .accent = 0x0078D7,
    .danger = 0xFF6B6B,
    .hover = 0x4CC2FF,
    .border = 0x6B6B6B,
    .bevel_light = 0x4D4D4D,
    .bevel_dark = 0x101010,
    .scheme = .dark,
};

/// `danger` has no Windows system role: a fixed red (the classic set's), `COLOR_WINDOWTEXT` in high contrast.
pub const danger_red: u32 = 0xC00000;

/// The system theme's colours. `get(index)` is `GetSysColor`. `apps_dark` is the user's dark apps setting
/// (`win32_darkmode.shouldAppsUseDark()`); high contrast wins over it (Windows draws its own palette, which `GetSysColor` then holds).
pub fn systemColorsFrom(get: anytype, high_contrast: bool, apps_dark: bool) prism.SystemColors {
    if (apps_dark and !high_contrast) return dark_system_colors;
    var out = prism.SystemColors{
        .bg = rgbFromColorref(get(sys_index.btn_face)),
        .fg = rgbFromColorref(get(sys_index.btn_text)),
        .accent = rgbFromColorref(get(sys_index.highlight)),
        .danger = if (high_contrast) rgbFromColorref(get(sys_index.window_text)) else danger_red,
        .hover = rgbFromColorref(get(sys_index.hot_light)),
        .border = rgbFromColorref(get(sys_index.window_frame)),
        .bevel_light = rgbFromColorref(get(sys_index.btn_highlight)),
        .bevel_dark = rgbFromColorref(get(sys_index.btn_shadow)),
        .high_contrast = high_contrast,
    };
    // A high-contrast theme can be light or dark: ask the face against the ink.
    if (high_contrast) out.scheme = if (luma(out.bg) < luma(out.fg)) .dark else .light;
    return out;
}

fn luma(rgb: u32) u32 {
    return 299 * ((rgb >> 16) & 0xFF) + 587 * ((rgb >> 8) & 0xFF) + 114 * (rgb & 0xFF);
}

/// Light or dark for a window: its theme's own answer, except a system theme (`isSystem`) with no author override, which is the
/// host's (`SystemColors.scheme`).
pub fn windowScheme(theme: *const prism.Theme, sys: *const prism.SystemColors) prism.Scheme {
    if (theme.native_hints.scheme == .auto and theme.isSystem()) return sys.scheme;
    return theme.scheme();
}

/// The theme a window paints with: its own, except under high contrast, where the system colours win (an accessibility setting is
/// not the author's to override), as for the native controls.
pub fn paintTheme(theme: *const prism.Theme, sys: *const prism.SystemColors) *const prism.Theme {
    return if (sys.high_contrast) &prism.theme.system else theme;
}

/// An island's DIB: `surface` rasterized with the colours `theme` resolves to against `sys` (`pixelThemeFromSys`): `.default` and
/// the `sys_*` roles are the host's colours under the system theme, the palette's under any other. `0x00RRGGBB` per pixel.
pub fn rasterizeIsland(surface: *const prism.Surface, pixels: []u32, w_px: u32, h_px: u32, font: prism.framebuffer.BitmapFont, theme: *const prism.Theme, sys: *const prism.SystemColors) usize {
    const pt = prism.pixel_surface.pixelThemeFromSys(theme, sys);
    return prism.framebuffer.rasterizeToDibThemed(surface, pixels, w_px, h_px, font, &pt);
}

/// The colour a window's background is: the theme's `bg` as pixels.
pub fn backgroundRgb(theme: *const prism.Theme, sys: *const prism.SystemColors) u32 {
    return prism.pixel_surface.pixelThemeFromSys(theme, sys).bg;
}

// ── tests ────────────────────────────────────────────────────────────────────────────────────────

/// A fake `GetSysColor`: a distinct COLORREF per index, so a swapped mapping is seen.
const FakeSys = struct {
    var table: [32]u32 = @splat(0);
    fn get(i: i32) u32 {
        return table[@intCast(i)];
    }
    fn load(face: u32, text: u32, hi: u32, hot: u32, frame: u32, hi3d: u32, shadow: u32, wtext: u32) void {
        table[@intCast(sys_index.btn_face)] = face;
        table[@intCast(sys_index.btn_text)] = text;
        table[@intCast(sys_index.highlight)] = hi;
        table[@intCast(sys_index.hot_light)] = hot;
        table[@intCast(sys_index.window_frame)] = frame;
        table[@intCast(sys_index.btn_highlight)] = hi3d;
        table[@intCast(sys_index.btn_shadow)] = shadow;
        table[@intCast(sys_index.window_text)] = wtext;
    }
};

test "systemColorsFrom: light maps each role to its GetSysColor index, COLORREF to RGB, danger a fixed red" {
    // COLORREF 0x00BBGGRR: 0x112233 is R=0x33 G=0x22 B=0x11.
    FakeSys.load(0x112233, 0x445566, 0x778899, 0xAABBCC, 0xDDEEFF, 0x010203, 0x040506, 0x070809);
    const s = systemColorsFrom(FakeSys.get, false, false);
    try testing.expectEqual(@as(u32, 0x332211), s.bg);
    try testing.expectEqual(@as(u32, 0x665544), s.fg);
    try testing.expectEqual(@as(u32, 0x998877), s.accent);
    try testing.expectEqual(@as(u32, 0xCCBBAA), s.hover);
    try testing.expectEqual(@as(u32, 0xFFEEDD), s.border);
    try testing.expectEqual(@as(u32, 0x030201), s.bevel_light);
    try testing.expectEqual(@as(u32, 0x060504), s.bevel_dark);
    try testing.expectEqual(danger_red, s.danger);
    try testing.expectEqual(prism.Scheme.light, s.scheme);
    try testing.expect(!s.high_contrast);
}

test "systemColorsFrom: dark apps mode is the fixed dark set whatever GetSysColor says; high contrast wins over it" {
    FakeSys.load(0xF0F0F0, 0, 0xD77800, 0xCC6600, 0x646464, 0xFFFFFF, 0xA0A0A0, 0);
    const dark = systemColorsFrom(FakeSys.get, false, true);
    try testing.expectEqual(dark_system_colors.bg, dark.bg);
    try testing.expectEqual(prism.Scheme.dark, dark.scheme);
    try testing.expect(!dark.high_contrast);
    // High contrast on and the apps mode dark: the OS palette, not the dark set.
    FakeSys.load(0x000000, 0xFFFFFF, 0x00FFFF, 0x00FF00, 0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 0x00FFFF); // a black-on-white-ink contrast theme
    const hc = systemColorsFrom(FakeSys.get, true, true);
    try testing.expect(hc.high_contrast);
    try testing.expectEqual(@as(u32, 0x000000), hc.bg);
    try testing.expectEqual(@as(u32, 0xFFFF00), hc.danger); // COLOR_WINDOWTEXT (0x00FFFF as a COLORREF is yellow), not the fixed red
    try testing.expectEqual(prism.Scheme.dark, hc.scheme); // the face is darker than the ink
    // A light contrast theme reads light.
    FakeSys.load(0xFFFFFF, 0x000000, 0x800000, 0x800000, 0, 0, 0, 0);
    try testing.expectEqual(prism.Scheme.light, systemColorsFrom(FakeSys.get, true, false).scheme);
}

test "windowScheme: a system theme is the host's, a set theme its own, and an author override beats the host" {
    var host = dark_system_colors;
    try testing.expectEqual(prism.Scheme.dark, windowScheme(&prism.theme.system, &host));
    host.scheme = .light;
    try testing.expectEqual(prism.Scheme.light, windowScheme(&prism.theme.system, &host));
    try testing.expectEqual(prism.Scheme.dark, windowScheme(&prism.theme.default, &host)); // the host's light does not touch a set theme
    var forced = prism.theme.system;
    forced.native_hints.scheme = .dark;
    try testing.expectEqual(prism.Scheme.dark, windowScheme(&forced, &host));
}

test "Theme.scheme's luminance table is the default palette's" {
    // `core/theme.zig` keeps its own copy of the eight colours (core imports no renderer): every pair agrees with the palette's order.
    const all = [_]prism.Color{ .default, .black, .red, .green, .yellow, .blue, .magenta, .cyan, .white };
    for (all) |bgc| for (all) |fgc| {
        var t = prism.theme.light;
        t.bg = bgc;
        t.fg = fgc;
        const pb = luma(prism.framebuffer.default_palette[prism.framebuffer.paletteIndex(bgc, true)]);
        const pf = luma(prism.framebuffer.default_palette[prism.framebuffer.paletteIndex(fgc, false)]);
        try testing.expectEqual(if (pb < pf) prism.Scheme.dark else .light, t.scheme());
    };
}

test "paintTheme: high contrast replaces a set theme with the system theme" {
    var sys = prism.theme.classic_system_colors;
    try testing.expect(paintTheme(&prism.theme.default, &sys) == &prism.theme.default);
    sys.high_contrast = true;
    try testing.expect(paintTheme(&prism.theme.default, &sys) == &prism.theme.system);
}

test "rasterizeIsland: a cell on the system theme is the host's colour, and the same cell on a set theme is the palette's" {
    var s = try prism.Surface.init(testing.allocator, 2, 1);
    defer s.deinit(testing.allocator);
    // A blank cell on `.default` / `.default` (the system theme's bg and fg), and a blank cell on the accent role.
    s.putCluster(0, 0, " ", 1, .default, .default);
    s.putCluster(1, 0, " ", 1, .default, .sys_accent);
    var host = prism.theme.classic_system_colors;
    host.bg = 0x123456;
    host.accent = 0x654321;
    const font = prism.framebuffer.font8x8;
    var px: [16 * 8]u32 = undefined;
    _ = rasterizeIsland(&s, &px, 16, 8, font, &prism.theme.system, &host);
    try testing.expectEqual(@as(u32, 0x123456), px[0]);
    try testing.expectEqual(@as(u32, 0x654321), px[8]);
    // Change the host table in place and rasterize again: the pixels follow with no other input.
    host.bg = 0x0A0B0C;
    _ = rasterizeIsland(&s, &px, 16, 8, font, &prism.theme.system, &host);
    try testing.expectEqual(@as(u32, 0x0A0B0C), px[0]);
    // A set theme: `.default` is the palette's black, whatever the host says; a named colour is the palette's.
    _ = rasterizeIsland(&s, &px, 16, 8, font, &prism.theme.default, &host);
    try testing.expectEqual(@as(u32, 0x000000), px[0]);
    try testing.expectEqual(@as(u32, 0x654321), px[8]); // a sys_* cell colour is the host's on any theme (cells keep the role)
}

test "backgroundRgb: the system theme's bg is the host's, a set theme's is its own" {
    var host = prism.theme.classic_system_colors;
    host.bg = 0x222222;
    try testing.expectEqual(@as(u32, 0x222222), backgroundRgb(&prism.theme.system, &host));
    try testing.expectEqual(@as(u32, 0xAAAAAA), backgroundRgb(&prism.theme.light, &host)); // white is palette index 7
}
