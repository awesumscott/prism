//! Win32 theme helpers: the platform-free decisions behind what a native control is handed. The system colours the window reads
//! (`systemColorsFrom`), the window's scheme and paint theme, and, for each native control, what its `Style` over the window's theme asks of it:
//! the `WM_CTLCOLOR*` answer (`ctlAnswer`), the list / tree / progress colours (`inkFor`), the custom-draw item colours (`itemDraw`), the classic
//! lever (`wantsClassic`, `rangeClassic`) and the table of what each kind refuses (`dropped`). No extern, no GDI: `build.zig` adds this file as a
//! host test root, so these run under `zig build test` on any platform; `win32.zig` makes the calls.

const std = @import("std");
const prism = @import("prism");
const testing = std.testing;
const w32 = @import("win32_consts.zig");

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

// ── What a native control is handed (W2, 01M9V871R) ──────────────────────────────────────────────────
// The line (design 2026-12-14 §1): prism hands a native control VALUES it paints itself with; it never paints in its place.

/// The colours a native control takes, `0x00RRGGBB`; null leaves the OS's own for that role.
pub const Ink = struct { fg: ?u32 = null, bg: ?u32 = null };

/// What `style` over the window's look asks of a native control. High contrast: nothing, whatever is set (Windows draws its own
/// palette, and an accessibility setting is not the author's to override). A set theme, or the system theme in the dark set (whose
/// colours the OS does not paint in), supplies both roles; the system theme in the light set supplies none, so only a style's own
/// fields leave the OS's colours.
pub fn inkFor(theme: *const prism.Theme, sys: *const prism.SystemColors, style: prism.Style) Ink {
    if (sys.high_contrast) return .{};
    const active = !theme.isSystem() or sys.scheme == .dark;
    if (!active and !style.hasColors()) return .{};
    const eff = style.themed(theme);
    const px = prism.pixel_surface.pixelThemeFromSys(&eff, sys);
    return .{
        .fg = if (active or style.fg != null) px.fg else null,
        .bg = if (active or style.bg != null) px.bg else null,
    };
}

/// The OS's own colours a hook falls back on for the role a style left alone, `0x00RRGGBB` (`GetSysColor`).
pub const OsColors = struct { window: u32, window_text: u32, btn_face: u32, btn_text: u32 };

/// An answer to a `WM_CTLCOLOR*`: the text colour and the background, both `COLORREF`s.
pub const CtlAnswer = struct { fg: u32, bg: u32 };

/// Whether the control of `kind` takes `msg` as its colour hook, and whether it is a field (an EDIT or LISTBOX: the OS's own
/// background is the window colour) or a face (the surface behind it is the window's).
const CtlClass = enum { face, field };
fn ctlClass(kind: prism.WidgetKind, msg: u32) ?CtlClass {
    return switch (kind) {
        .label, .checkbox, .radio, .group, .slider => if (msg == w32.WM_CTLCOLORSTATIC) .face else null,
        // A read-only or disabled EDIT asks as a STATIC.
        .edit, .textarea, .numericupdown => if (msg == w32.WM_CTLCOLOREDIT or msg == w32.WM_CTLCOLORSTATIC) .field else null,
        .listbox => if (msg == w32.WM_CTLCOLORLISTBOX) .field else null,
        else => null,
    };
}

/// The `WM_CTLCOLOR*` answer for a control of `kind` asked with `msg`, or null for the OS's own. `window_rgb` is the window's
/// background (what a face's role falls back on).
pub fn ctlAnswer(kind: prism.WidgetKind, msg: u32, ink: Ink, window_rgb: u32, os: OsColors) ?CtlAnswer {
    const class = ctlClass(kind, msg) orelse return null;
    if (ink.fg == null and ink.bg == null) return null;
    const field = class == .field;
    return .{
        .fg = colorrefFromRgb(ink.fg orelse if (field) os.window_text else os.btn_text),
        .bg = colorrefFromRgb(ink.bg orelse if (field) os.window else window_rgb),
    };
}

/// A check box, radio button or group box has its text inked by the visual style whatever the hook says, so under a hook whose ink or
/// face differs from what the style draws it is realized without one (`SetWindowTheme(hwnd, "", "")`), where the control honours the
/// hook. The control is still the OS's own.
pub fn wantsClassic(kind: prism.WidgetKind, answer: ?CtlAnswer, os: OsColors, window_rgb: u32) bool {
    switch (kind) {
        .checkbox, .radio, .group => {},
        else => return false,
    }
    const a = answer orelse return false;
    return a.fg != colorrefFromRgb(os.btn_text) or a.bg != colorrefFromRgb(window_rgb);
}

/// What a custom-draw item stage writes: the two COLORREFs it changes (null: leave the control's own) and whether it asks for the new
/// colours (`CDRF_NEWFONT`). It never draws and never skips the default: `skip_default` does not exist. A selected row keeps the OS's selection
/// colours.
pub const ItemDraw = struct { clr_text: ?u32 = null, clr_text_bk: ?u32 = null, newfont: bool = false };

pub fn itemDraw(ink: Ink, selected: bool) ItemDraw {
    if (selected or (ink.fg == null and ink.bg == null)) return .{};
    return .{
        .clr_text = if (ink.fg) |f| colorrefFromRgb(f) else null,
        .clr_text_bk = if (ink.bg) |b| colorrefFromRgb(b) else null,
        .newfont = true,
    };
}

/// A trackbar, progress bar or month calendar draws its channel, track and fill from its visual style whatever the window colours are, so on a dark window
/// (`dark`) or under a `style` that sets a colour it is realized without one, where the trackbar takes its background from the hook
/// (`WM_CTLCOLORSTATIC`), the progress bar its colours from `PBM_SETBARCOLOR` / `PBM_SETBKCOLOR` and the month calendar its from `MCM_SETCOLOR`. A light window with no style keeps the
/// visual style. `ink` is what the control is asked for (empty under high contrast).
pub fn rangeClassic(kind: prism.WidgetKind, ink: Ink, dark: bool, style: prism.Style) bool {
    const asked = switch (kind) {
        .slider => ink.bg != null,
        .progress, .calendar => ink.fg != null or ink.bg != null,
        else => return false,
    };
    return asked and (dark or style.hasColors());
}

/// The appearance requests a control can carry: its own `Style` fields and the part styles (`row_style`, `Column.style`, `header_style`,
/// `selected_tab_style`). One bit each, so a set of them is a value.
pub const StyleSet = packed struct {
    fg: bool = false,
    bg: bool = false,
    elevation: bool = false,
    row_style: bool = false,
    column_style: bool = false,
    header_style: bool = false,
    selected_tab_style: bool = false,
};

/// The colour halfway between `a` and `b` (`0x00RRGGBB`): a month calendar's trailing days, which are neither the ink nor the face.
pub fn mixRgb(a: u32, b: u32) u32 {
    var out: u32 = 0;
    inline for ([_]u5{ 16, 8, 0 }) |sh| {
        const ca: u32 = (a >> sh) & 0xFF;
        const cb: u32 = (b >> sh) & 0xFF;
        out |= ((ca + cb) / 2) << sh;
    }
    return out;
}

/// What a native control of `kind` takes of `want`, and what it refuses (the same table `rendering-projections.md` prints for Win32). A
/// field the OS control has no way to colour is not drawn over (the allowed line): it is dropped, and `PRISM_WIN32_DEBUG_STYLE=1` says so.
pub fn dropped(kind: prism.WidgetKind, want: StyleSet) StyleSet {
    const ink_fg = switch (kind) {
        .label, .edit, .textarea, .numericupdown, .listbox, .table, .tree, .checkbox, .radio, .group, .progress, .calendar => true,
        else => false,
    };
    const ink_bg = ink_fg or kind == .slider;
    return .{
        .fg = want.fg and !ink_fg,
        .bg = want.bg and !ink_bg,
        .elevation = want.elevation, // no native control takes it
        .row_style = want.row_style and !(kind == .table or kind == .tree), // a LISTBOX would need owner-draw
        .column_style = want.column_style and kind != .table,
        .header_style = want.header_style, // the ListView header has no colour hook
        .selected_tab_style = want.selected_tab_style, // nor has the tab strip
    };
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

test "mixRgb: halfway per channel" {
    try testing.expectEqual(@as(u32, 0x808080), mixRgb(0xFFFFFF, 0x010101));
    try testing.expectEqual(@as(u32, 0x204060), mixRgb(0x204060, 0x204060));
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

// ── W2 (01M9V871R): what a native control is handed ──────────────────────────────────────────────────

const light_os = OsColors{ .window = 0xFFFFFF, .window_text = 0x000000, .btn_face = 0xF0F0F0, .btn_text = 0x000000 };

fn answerFor(kind: prism.WidgetKind, msg: u32, theme: *const prism.Theme, sys: *const prism.SystemColors, style: prism.Style) ?CtlAnswer {
    return ctlAnswer(kind, msg, inkFor(theme, sys, style), backgroundRgb(paintTheme(theme, sys), sys), light_os);
}

test "W2 WM_CTLCOLOR: a set theme answers fg and bg for STATIC, EDIT and LISTBOX kinds, as COLORREFs" {
    const sys = prism.theme.classic_system_colors;
    const th = prism.theme.light; // white field, black ink
    const label = answerFor(.label, w32.WM_CTLCOLORSTATIC, &th, &sys, .{}).?;
    try testing.expectEqual(colorrefFromRgb(prism.pixel_surface.pixelThemeFromSys(&th, &sys).fg), label.fg);
    try testing.expectEqual(colorrefFromRgb(prism.pixel_surface.pixelThemeFromSys(&th, &sys).bg), label.bg);
    const dark = prism.theme.default; // black field, green ink
    const dpx = prism.pixel_surface.pixelThemeFromSys(&dark, &sys);
    for ([_]struct { k: prism.WidgetKind, m: u32 }{
        .{ .k = .label, .m = w32.WM_CTLCOLORSTATIC },
        .{ .k = .edit, .m = w32.WM_CTLCOLOREDIT },
        .{ .k = .textarea, .m = w32.WM_CTLCOLOREDIT },
        .{ .k = .numericupdown, .m = w32.WM_CTLCOLOREDIT },
        .{ .k = .edit, .m = w32.WM_CTLCOLORSTATIC }, // a read-only or disabled EDIT asks as a STATIC
        .{ .k = .listbox, .m = w32.WM_CTLCOLORLISTBOX },
        .{ .k = .checkbox, .m = w32.WM_CTLCOLORSTATIC },
        .{ .k = .radio, .m = w32.WM_CTLCOLORSTATIC },
        .{ .k = .group, .m = w32.WM_CTLCOLORSTATIC },
        .{ .k = .slider, .m = w32.WM_CTLCOLORSTATIC },
    }) |c| {
        const a = answerFor(c.k, c.m, &dark, &sys, .{}) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(colorrefFromRgb(dpx.fg), a.fg);
        try testing.expectEqual(colorrefFromRgb(dpx.bg), a.bg);
    }
}

test "W2 WM_CTLCOLOR: a kind or message that has no hook is never answered" {
    const sys = prism.theme.classic_system_colors;
    const th = prism.theme.default;
    // A kind the hook does not reach: the OS draws it (push button, combo face, progress, status bar, tab, toolbar, scrollbar).
    for ([_]prism.WidgetKind{ .button, .combo, .progress, .statusbar, .tab, .toolbar, .scrollbar, .tree, .table, .rebar }) |k| {
        for ([_]u32{ w32.WM_CTLCOLORSTATIC, w32.WM_CTLCOLOREDIT, w32.WM_CTLCOLORLISTBOX, w32.WM_CTLCOLORBTN }) |m|
            try testing.expect(answerFor(k, m, &th, &sys, .{ .fg = .red }) == null);
    }
    // The right kind, the wrong message: a LISTBOX is asked as a LISTBOX, an EDIT as an EDIT (or a STATIC), a label only as a STATIC.
    try testing.expect(answerFor(.listbox, w32.WM_CTLCOLORSTATIC, &th, &sys, .{}) == null);
    try testing.expect(answerFor(.label, w32.WM_CTLCOLOREDIT, &th, &sys, .{}) == null);
    try testing.expect(answerFor(.label, w32.WM_CTLCOLORBTN, &th, &sys, .{}) == null);
}

test "W2 WM_CTLCOLOR: a style over a theme answers its fields and the theme's the rest, both ways" {
    const sys = prism.theme.classic_system_colors;
    const th = prism.theme.light;
    const base = prism.pixel_surface.pixelThemeFromSys(&th, &sys);
    const red = prism.pixel_surface.pixelThemeFromSys(&prism.Style.themed(.{ .fg = .red }, &th), &sys).fg;
    const only_fg = answerFor(.label, w32.WM_CTLCOLORSTATIC, &th, &sys, .{ .fg = .red }).?;
    try testing.expectEqual(colorrefFromRgb(red), only_fg.fg);
    try testing.expectEqual(colorrefFromRgb(base.bg), only_fg.bg); // the theme's bg stays
    const blue = prism.pixel_surface.pixelThemeFromSys(&prism.Style.themed(.{ .bg = .blue }, &th), &sys).bg;
    const only_bg = answerFor(.edit, w32.WM_CTLCOLOREDIT, &th, &sys, .{ .bg = .blue }).?;
    try testing.expectEqual(colorrefFromRgb(base.fg), only_bg.fg);
    try testing.expectEqual(colorrefFromRgb(blue), only_bg.bg);
    const both = answerFor(.listbox, w32.WM_CTLCOLORLISTBOX, &th, &sys, .{ .fg = .red, .bg = .blue }).?;
    try testing.expectEqual(colorrefFromRgb(red), both.fg);
    try testing.expectEqual(colorrefFromRgb(blue), both.bg);
}

test "W2 WM_CTLCOLOR: the system theme answers nothing, except the fields a style sets, over the OS's own for the rest" {
    const sys = prism.theme.classic_system_colors;
    const th = prism.theme.system;
    for ([_]prism.WidgetKind{ .label, .edit, .listbox, .checkbox }) |k| {
        const m: u32 = switch (k) {
            .edit => w32.WM_CTLCOLOREDIT,
            .listbox => w32.WM_CTLCOLORLISTBOX,
            else => w32.WM_CTLCOLORSTATIC,
        };
        try testing.expect(answerFor(k, m, &th, &sys, .{}) == null);
    }
    const red = prism.pixel_surface.pixelThemeFromSys(&prism.Style.themed(.{ .fg = .red }, &th), &sys).fg;
    // An EDIT with only fg set keeps the OS's own field colour behind it, a label the window's face.
    const e = answerFor(.edit, w32.WM_CTLCOLOREDIT, &th, &sys, .{ .fg = .red }).?;
    try testing.expectEqual(colorrefFromRgb(red), e.fg);
    try testing.expectEqual(colorrefFromRgb(light_os.window), e.bg);
    const l = answerFor(.label, w32.WM_CTLCOLORSTATIC, &th, &sys, .{ .fg = .red }).?;
    try testing.expectEqual(colorrefFromRgb(sys.bg), l.bg);
}

test "W2 WM_CTLCOLOR: the dark system set answers, so a label on a dark window is light on dark" {
    const sys = dark_system_colors;
    const a = answerFor(.label, w32.WM_CTLCOLORSTATIC, &prism.theme.system, &sys, .{}).?;
    try testing.expectEqual(colorrefFromRgb(sys.fg), a.fg);
    try testing.expectEqual(colorrefFromRgb(sys.bg), a.bg);
    const e = answerFor(.edit, w32.WM_CTLCOLOREDIT, &prism.theme.system, &sys, .{}).?;
    try testing.expectEqual(colorrefFromRgb(sys.bg), e.bg);
}

test "W2 WM_CTLCOLOR: high contrast answers nothing, whatever the theme and the style say" {
    var sys = prism.theme.classic_system_colors;
    sys.high_contrast = true;
    for ([_]prism.Theme{ prism.theme.default, prism.theme.system, prism.theme.light }) |th| {
        try testing.expect(answerFor(.label, w32.WM_CTLCOLORSTATIC, &th, &sys, .{}) == null);
        try testing.expect(answerFor(.edit, w32.WM_CTLCOLOREDIT, &th, &sys, .{ .fg = .red, .bg = .blue }) == null);
        try testing.expectEqual(Ink{}, inkFor(&th, &sys, .{ .fg = .red }));
    }
}

test "W2 classic lever: a check box, radio or group box leaves the visual style only when the answer's ink or face differs from the system's" {
    const sys = prism.theme.classic_system_colors;
    const win = backgroundRgb(&prism.theme.light, &sys);
    const light = answerFor(.checkbox, w32.WM_CTLCOLORSTATIC, &prism.theme.light, &sys, .{}).?;
    try testing.expect(!wantsClassic(.checkbox, light, light_os, win)); // black on the window's own colour: what the style draws anyway
    const green = answerFor(.checkbox, w32.WM_CTLCOLORSTATIC, &prism.theme.default, &sys, .{}).?;
    try testing.expect(wantsClassic(.checkbox, green, light_os, win));
    try testing.expect(wantsClassic(.radio, green, light_os, win));
    try testing.expect(wantsClassic(.group, green, light_os, win));
    const red = answerFor(.radio, w32.WM_CTLCOLORSTATIC, &prism.theme.light, &sys, .{ .fg = .red }).?;
    try testing.expect(wantsClassic(.radio, red, light_os, win)); // a style fg over a light theme
    const blue_face = answerFor(.group, w32.WM_CTLCOLORSTATIC, &prism.theme.light, &sys, .{ .bg = .blue }).?;
    try testing.expect(wantsClassic(.group, blue_face, light_os, win));
    try testing.expect(!wantsClassic(.label, green, light_os, win)); // only the three the visual style inks
    try testing.expect(!wantsClassic(.checkbox, null, light_os, win)); // no hook, no change
}

test "W2 LVM_/TVM_ colours: the ink a list or tree takes is the style over the window look, nothing under the system theme" {
    const sys = prism.theme.classic_system_colors;
    const none = inkFor(&prism.theme.system, &sys, .{});
    try testing.expect(none.fg == null and none.bg == null);
    const th = prism.theme.default;
    const px = prism.pixel_surface.pixelThemeFromSys(&th, &sys);
    const set = inkFor(&th, &sys, .{});
    try testing.expectEqual(@as(?u32, px.fg), set.fg);
    try testing.expectEqual(@as(?u32, px.bg), set.bg);
    const styled = inkFor(&prism.theme.system, &sys, .{ .bg = .blue });
    try testing.expect(styled.fg == null);
    try testing.expectEqual(@as(?u32, prism.pixel_surface.pixelThemeFromSys(&prism.Style.themed(.{ .bg = .blue }, &prism.theme.system), &sys).bg), styled.bg);
}

test "W2 classic lever: a trackbar or progress bar leaves the visual style on a dark window or under a style colour, never on a light unstyled one" {
    const sys = prism.theme.classic_system_colors;
    const lit = inkFor(&prism.theme.light, &sys, .{});
    const dim = inkFor(&prism.theme.default, &sys, .{});
    try testing.expect(!rangeClassic(.slider, lit, false, .{}));
    try testing.expect(!rangeClassic(.progress, lit, false, .{}));
    try testing.expect(rangeClassic(.slider, dim, true, .{}));
    try testing.expect(rangeClassic(.progress, dim, true, .{}));
    const styled = prism.Style{ .bg = .blue };
    try testing.expect(rangeClassic(.slider, inkFor(&prism.theme.system, &sys, styled), false, styled));
    // A trackbar takes no ink: only a style fg leaves it alone; a progress bar takes the fg for its fill.
    const fg_only = prism.Style{ .fg = .red };
    try testing.expect(!rangeClassic(.slider, inkFor(&prism.theme.system, &sys, fg_only), false, fg_only));
    try testing.expect(rangeClassic(.progress, inkFor(&prism.theme.system, &sys, fg_only), false, fg_only));
    // High contrast asks nothing, so nothing changes.
    var hc = sys;
    hc.high_contrast = true;
    try testing.expect(!rangeClassic(.progress, inkFor(&prism.theme.default, &hc, styled), true, styled));
    try testing.expect(!rangeClassic(.label, dim, true, styled));
}

test "W2 dropped: what each native kind refuses of a style request, the table the docs print" {
    const all = StyleSet{ .fg = true, .bg = true, .elevation = true, .row_style = true, .column_style = true, .header_style = true, .selected_tab_style = true };
    // Takes fg and bg: the colour hooks and the list / tree messages.
    for ([_]prism.WidgetKind{ .label, .edit, .textarea, .numericupdown, .listbox, .checkbox, .radio, .group, .table, .tree }) |k| {
        const d = dropped(k, all);
        try testing.expect(!d.fg and !d.bg);
        try testing.expect(d.elevation); // no native control takes elevation
    }
    // A trackbar takes only its background, a progress bar its fill and track.
    try testing.expect(dropped(.slider, all).fg and !dropped(.slider, all).bg);
    try testing.expect(!dropped(.progress, all).fg and !dropped(.progress, all).bg);
    // Refused: ink and face of the controls the OS draws wholly itself.
    for ([_]prism.WidgetKind{ .button, .combo, .tab, .statusbar, .toolbar, .scrollbar, .rebar, .scrollviewer }) |k| {
        const d = dropped(k, all);
        try testing.expect(d.fg and d.bg and d.elevation);
    }
    // Part styles: rows and columns on a table, rows on a tree, nothing on a list, a header or a tab strip.
    try testing.expect(!dropped(.table, all).row_style and !dropped(.table, all).column_style);
    try testing.expect(dropped(.table, all).header_style);
    try testing.expect(!dropped(.tree, all).row_style and dropped(.tree, all).column_style);
    try testing.expect(dropped(.listbox, all).row_style);
    try testing.expect(dropped(.tab, all).selected_tab_style);
    // Nothing requested, nothing dropped.
    try testing.expectEqual(StyleSet{}, dropped(.button, .{}));
}

test "W2 custom draw: a styled row writes its colours and asks for them, a selected or unstyled one writes nothing" {
    const sys = prism.theme.classic_system_colors;
    const sys_theme = prism.theme.system;
    const red = inkFor(&sys_theme, &sys, .{ .fg = .red });
    const d = itemDraw(red, false);
    try testing.expect(d.newfont and d.clr_text != null and d.clr_text_bk == null);
    try testing.expectEqual(colorrefFromRgb(red.fg.?), d.clr_text.?);
    const both = itemDraw(inkFor(&sys_theme, &sys, .{ .fg = .red, .bg = .blue }), false);
    try testing.expect(both.newfont and both.clr_text != null and both.clr_text_bk != null);
    try testing.expectEqual(ItemDraw{}, itemDraw(red, true)); // the OS's selection colours
    try testing.expectEqual(ItemDraw{}, itemDraw(inkFor(&sys_theme, &sys, .{}), false)); // the system theme, no style: nothing
    var hc = sys;
    hc.high_contrast = true;
    try testing.expectEqual(ItemDraw{}, itemDraw(inkFor(&sys_theme, &hc, .{ .fg = .red }), false)); // high contrast: nothing
}

test "W2 custom draw: a table cell's style is the row over the column over the table's, in display order under a sort; a tree row's is its own over the tree's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]prism.Column{ .{ .title = "A", .width = 4, .style = .{ .fg = .green, .bg = .blue } }, .{ .title = "B", .width = 4 } };
    const rows = [_][]const []const u8{ &.{ "z", "1" }, &.{ "a", "2" }, &.{ "m", "3" } };
    var tbl = try prism.TableView.init(a, &cols, &rows);
    tbl.control.style = .{ .bg = .white };
    try testing.expect(tbl.hasPartStyles()); // a column style
    // No row style: the column over the table.
    const c0 = tbl.nativeCellStyle(.at(1), 0);
    try testing.expectEqual(@as(?prism.Color, .green), c0.fg);
    try testing.expectEqual(@as(?prism.Color, .blue), c0.bg);
    try testing.expectEqual(@as(?prism.Color, .white), tbl.nativeCellStyle(.at(1), 1).bg); // column B: only the table's
    // A row style lies over both, for the DATA row at that display position.
    const Pick = struct {
        fn second(_: *const prism.TableView, row: prism.DataRow, _: ?*anyopaque) prism.Style {
            return if (row.index() == 1) .{ .fg = .red } else .{};
        }
    };
    tbl.row_style = Pick.second;
    try testing.expectEqual(@as(?prism.Color, .red), tbl.nativeCellStyle(.at(1), 0).fg); // identity order: display 1 is data 1
    try testing.expectEqual(@as(?prism.Color, .blue), tbl.nativeCellStyle(.at(1), 0).bg); // the column's bg still shows through
    try testing.expectEqual(@as(?prism.Color, .green), tbl.nativeCellStyle(.at(0), 0).fg);
    // A tree: the row's own over the tree's.
    var nodes = [_]prism.TreeNode{ .{ .label = "r0" }, .{ .label = "r1" } };
    var tv = try prism.TreeView.init(a, &nodes);
    tv.control.style = .{ .bg = .white };
    const TPick = struct {
        fn second(_: *const prism.TreeView, node: *const prism.TreeNode, _: ?*anyopaque) prism.Style {
            return if (std.mem.eql(u8, node.label, "r1")) .{ .fg = .red } else .{};
        }
    };
    tv.row_style = TPick.second;
    try testing.expectEqual(@as(?prism.Color, .red), tv.nativeRowStyle(1).fg);
    try testing.expectEqual(@as(?prism.Color, .white), tv.nativeRowStyle(1).bg);
    try testing.expectEqual(@as(?prism.Color, null), tv.nativeRowStyle(0).fg);
    try testing.expectEqual(@as(?prism.Color, .white), tv.nativeRowStyle(99).bg); // past the end: the tree's own
}
