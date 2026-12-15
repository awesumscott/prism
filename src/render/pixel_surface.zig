//! `PixelSurface` — a pixel-native render target for prism controls. Controls measure via a
//! pixel `LayoutContext` (font-metric-based) and draw into this surface at pixel fidelity —
//! no cell grid, no cell→pixel font blit at present time. The companion to `framebuffer.zig`
//! (which converts a CELL surface to pixels); this is the OTHER direction: controls draw INTO
//! pixels directly, for full-fidelity graphical rendering.
//!
//! Format: linear 32-bit `0x00RRGGBB`, pitch pixels per row (stride ≥ width). Same format as
//! `Framebuffer` in `framebuffer.zig` so the two can share palettes and DIB contracts.
//!
//! **Font-metrics hook.** `FontMetrics` is the seam for a TTF/atlas rasterizer: its `face` is a union,
//! `.bitmap` (a fixed-cell `BitmapFont`, the default `font8x8_metrics`) or `.atlas` (a baked `GlyphAtlas`,
//! proportional and kerned). `drawTextPixel` switches on the tag, so no control code changes. Use
//! `glyph_atlas.atlasMetrics(ctx)` to build an atlas-faced `FontMetrics`.
//!
//! **Atlas integration.** `atlasLayoutContext(atlas, ctx)` builds a `core.LayoutContext` whose
//! `textWidth` uses the atlas's proportional advances and `line_height` comes from the atlas —
//! the pixel LayoutContext for the native-widget arc (rendering-projections.md §2). Pair with
//! `PixelSurface.drawTextAtlas` for proportional text rendering that respects per-glyph `v_start`
//! (multi-row atlas support). The atlas must remain alive for the lifetime of the LayoutContext.
//!
//! **`LayoutContext` factory.** `layoutContext(metrics)` returns a `core.LayoutContext` whose
//! `textWidth` and `line_height` are pixel-based. Pass this into `control.measure()` to get
//! pixel-unit desired sizes; `Rect` coordinates from `arrange()` are then pixel coordinates, the unit a control's
//! `paint` body draws in (`paintControl*`). A control's CELL `render` writes cell coordinates instead, so it needs the
//! cell context: see `CellAdapter`'s coordinate contract.
//!
//! **Render adapter.** The existing control `render` vtable takes a `*Surface` (the cell
//! surface). To drive controls into a `PixelSurface`, use `CellAdapter`: it wraps a cell
//! `Surface` that controls write into normally, then `flush()` rasterizes each cell into the
//! pixel buffer through the bitmap face (`PixelSurface.cellMetrics`; an atlas face has no cell glyphs, so
//! an atlas surface keeps a bitmap face for its grid). This keeps all control render bodies
//! untouched (surface.zig's promise: "the same controls render into a pixel Surface instead").
//!
//! A control with an optional `paint` body draws natively instead (stroked frames, proportional text) through
//! `PixelPainter` — `paintControl` / `paintControlPolicy`, rendering-projections.md §2 "Self-rendered pixel".
//!
//! See `rendering-projections.md` + Enix's `theming.md` for the design context.

const std = @import("std");
const core = @import("../core/core.zig");
const fb = @import("framebuffer.zig");
const ga = @import("glyph_atlas.zig");
const unicode = @import("../text/unicode.zig");
const mnemonic = @import("../core/mnemonic.zig");

const BitmapFont = fb.BitmapFont;
pub const font8x8 = fb.font8x8;
pub const font8x16 = fb.font8x16;
pub const default_palette = fb.default_palette;
pub const paletteIndex = fb.paletteIndex;

// Re-export atlas types so callers can use `pixel_surface.GlyphAtlas` without a separate import.
pub const GlyphAtlas = ga.GlyphAtlas;
pub const GlyphEntry = ga.GlyphEntry;
pub const AtlasContext = ga.AtlasContext;
pub const OwnedAtlas = ga.OwnedAtlas;
pub const atlasMetrics = ga.atlasMetrics;
pub const drawTextPixelAtlas = ga.drawTextPixelAtlas;

// ── Rgba ────────────────────────────────────────────────────────────────────────────────────────

/// A 32-bit `0x00RRGGBB` pixel value (the format `PixelSurface` and `Framebuffer` both use).
pub const Rgba = u32;

/// Build an `Rgba` from 8-bit channels.
pub inline fn rgba(r: u8, g: u8, b: u8) Rgba {
    return (@as(u32, r) << 16) | (@as(u32, g) << 8) | @as(u32, b);
}

/// Darken (`pct < 0`) or lighten (`pct > 0`) an `Rgba` by a signed percentage in `[-100, 100]`, scaling
/// each RGB channel toward black (darken) or toward white (lighten). `pct == 0` is identity. The high
/// (alpha) byte is preserved. Pure; integer-only (freestanding-safe, no libm) and clamped to `[0, 255]`.
/// This is the primitive behind the calculated-offset bevel: a theme names the LIT edge, the SHADOW is a
/// fixed darken of it (`bevel_shadow_pct`), so a 3D bevel reads on ANY background.
pub fn shade(c: Rgba, pct: i32) Rgba {
    const p = std.math.clamp(pct, -100, 100);
    const ch = struct {
        fn f(v: u32, q: i32) u32 {
            const iv: i32 = @intCast(v);
            const out: i32 = if (q < 0)
                @divTrunc(iv * (100 + q), 100) // toward black (darken)
            else
                iv + @divTrunc((255 - iv) * q, 100); // toward white (lighten)
            return @intCast(std.math.clamp(out, 0, 255));
        }
    }.f;
    const r = ch((c >> 16) & 0xFF, p);
    const g = ch((c >> 8) & 0xFF, p);
    const b = ch(c & 0xFF, p);
    return (c & 0xFF000000) | (r << 16) | (g << 8) | b;
}

/// The fixed darken applied to the LIT bevel edge to derive the SHADOW edge (Scott's calculated-offset
/// bevel): the shadow is `shade(bevel_light, bevel_shadow_pct)`. ~45% darker reads clearly on both a
/// black field (the Enix hacker green) and a light field (the Win9x "btnface" gray), WITHOUT relying on
/// a separate `bevel_dark` token (which, inherited ~black on the hacker theme, vanished on the black bg —
/// the one-sided "missing left line" frame the metal pass found). Tune here; every bevel site follows.
pub const bevel_shadow_pct: i32 = -45;

/// The two pixel bevel edge colors for an `Elevation` — see `PixelPainter.bevelPairPx`.
pub const BevelPair = struct { light: Rgba, dark: Rgba };

// ── PixelTheme ──────────────────────────────────────────────────────────────────────────────────

/// A pixel-resolution theme: maps the same semantic `ColorToken` vocabulary to `Rgba` values so
/// controls drawn into a `PixelSurface` respect the user's appearance contract. The 8-color ANSI
/// theme palette is the default convergence (same visual identity, full-fidelity pixels). Users
/// may supply any truecolor values.
pub const PixelTheme = struct {
    bg: Rgba,
    fg: Rgba,
    accent: Rgba,
    danger: Rgba,
    hover: Rgba,
    border: Rgba,
    bevel_light: Rgba,
    bevel_dark: Rgba,
    /// Optional per-theme 8-colour palette for the NON-`.default` cell `Color`s (indexed by
    /// `paletteIndex`). `null` (the default) keeps the classic dim-ANSI `default_palette` — so every
    /// existing PixelTheme is byte-unchanged. A caller that needs the cell tilemap in a SPECIFIC
    /// truecolor identity (e.g. the compositor's Enix black/green chrome tokens, which differ from the
    /// dim-ANSI set) supplies its own 8-entry palette here; `resolveCell` then routes `.red`/`.green`/…
    /// through it. This is the cell-mode analog of the `bg`/`fg` fields (which only customize
    /// `.default`): with a palette the WHOLE cell vocabulary is theme-controlled, which is what lets
    /// cell-mode chrome render its exact theme tokens through the cell→tilemap path (Enix's render-mode.md
    /// decision (A)) rather than the dim-ANSI approximation.
    palette: ?*const [8]Rgba = null,
    /// The host's own colours, which a `sys_*` cell colour resolves to (`theme.system`). The host owns the
    /// struct and may rewrite it in place, then tell the session (`PixelSession.systemColorsChanged`). The
    /// default is the built-in classic light set. Under the system theme the role fields above hold these
    /// same values (`pixelThemeFromSys`), so `.default` resolves from them too.
    system: *const core.SystemColors = &core.theme.classic_system_colors,

    pub fn color(self: *const PixelTheme, token: core.ColorToken) Rgba {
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

    /// Resolve a cell `Color` through this pixel theme's palette. `.default` resolves as `fg`
    /// for foreground positions and `bg` for background positions (same semantics as the cell
    /// backend's `paletteIndex`).
    pub fn resolveCell(self: *const PixelTheme, c: core.Color, is_bg: bool) Rgba {
        return switch (c) {
            .default => if (is_bg) self.bg else self.fg,
            .sys_accent => self.system.accent,
            .sys_danger => self.system.danger,
            .sys_hover => self.system.hover,
            .sys_border => self.system.border,
            .sys_bevel_light => self.system.bevel_light,
            .sys_bevel_dark => self.system.bevel_dark,
            .sys_bg => self.system.bg,
            .sys_fg => self.system.fg,
            // A per-theme palette overrides the dim-ANSI default for the named colors; null → default.
            else => (self.palette orelse &default_palette)[paletteIndex(c, is_bg)],
        };
    }
};

// ── PixelTheme field-list convergence guard ────────────────────────────────────────────────────
// `PixelTheme`'s 8 role fields above hand-mirror `core.ColorToken`'s tag set (`Rgba`-valued here vs.
// `Color`-valued on `core.Theme`) rather than being generated from it: Zig's `@Struct` can build a
// struct's FIELD list from a comptime loop, but not attach the `color()`/`resolveCell()` methods
// above to the result (declarations are not among `@Struct`'s parameters — there is no comptime
// way to hand a generated type its own methods), so a full derivation fights the same wall
// `theme_bridge.zig`'s mirror hits for a different reason (Enix's `theming.md`
// §"Convergence-Guarded Geometry"). This is exactly the fallback the audit anticipated: a comptime
// assertion that the two field sets agree. Both `Theme.color()` and `PixelTheme.color()` are already
// exhaustive `switch`es over `ColorToken` (a new tag is a compile error in both), but exhaustiveness
// alone does NOT force a real field to back each switch arm — a lazy `.newrole => 0` (or a reused
// existing field) would satisfy the switch without ever declaring `newrole` on the struct. This block
// closes that gap: for every `ColorToken` tag, both `PixelTheme` and `core.Theme` must carry an
// actual field of that name, of the right value type. A role added to one side and not the other is
// now a `@compileError` here, not a silent gap.
comptime {
    for (@typeInfo(core.ColorToken).@"enum".field_names) |tok_name| {
        if (!@hasField(PixelTheme, tok_name)) @compileError(
            "core.ColorToken." ++ tok_name ++ " has no matching PixelTheme field — add `" ++
                tok_name ++ ": Rgba` to PixelTheme (pixel_surface.zig)",
        );
        if (@FieldType(PixelTheme, tok_name) != Rgba) @compileError(
            "PixelTheme." ++ tok_name ++ " must be Rgba (u32), like every other role field",
        );
        if (!@hasField(core.Theme, tok_name)) @compileError(
            "core.ColorToken." ++ tok_name ++ " has no matching core.Theme field — the cell-mode Theme is missing a role too",
        );
        if (@FieldType(core.Theme, tok_name) != core.Color) @compileError(
            "core.Theme." ++ tok_name ++ " must be Color, like every other role field",
        );
    }
}

/// The truecolor twin of ANY cell `Theme` — each of the eight role tokens resolved through the SAME
/// `default_palette` lookup `default_pixel_theme` was hand-derived with. A pixel projection of a tree
/// authored against a cell theme (the C ABI's host-embed seam, `c-abi.md` §9c) needs the palette that
/// theme names, not a second, independently-chosen one: without this, `theme.light` (white field, black
/// ink) would paint on `default_pixel_theme`'s black field and the host would see the wrong program.
/// `bg` resolves with `is_bg = true` so a theme that names `.default` as its background (none of the
/// presets does; a caller's theme may) gets the background half of the `.default` split rather than the
/// foreground one. Pure; the `comptime` block below pins it against the hand-typed `default_pixel_theme`,
/// so the two derivations can never disagree.
pub fn pixelThemeFrom(t: *const core.Theme) PixelTheme {
    return pixelThemeFromSys(t, &core.theme.classic_system_colors);
}

/// `pixelThemeFrom` with the host's `SystemColors`: a role that is `.default` (`bg`, `fg`) or a `sys_*` colour
/// takes the host's value; every other colour goes through `default_palette` as before. The result points at `sys`.
pub fn pixelThemeFromSys(t: *const core.Theme, sys: *const core.SystemColors) PixelTheme {
    // Start from the ruled default so every NON-token field (`palette`, and anything added beside it)
    // keeps its documented default instead of riding `undefined`; the loop then overwrites exactly the
    // role fields. Driven by `ColorToken` itself — the comptime block above already proves each tag has
    // a field of the right type on BOTH structs, so a role added to the vocabulary is carried here with
    // no edit, and one that is not is a compile error there rather than a silently unthemed color.
    var out: PixelTheme = default_pixel_theme;
    // `.default` is the host's colour only under the system theme (a theme holding a `sys_*` role); under any
    // other theme it keeps its palette meaning (black field, light-grey ink).
    const is_system = inline for (@typeInfo(core.ColorToken).@"enum".field_names) |tok_name| {
        if (@backingInt(@field(t, tok_name)) > @backingInt(core.Color.white)) break true;
    } else false;
    inline for (@typeInfo(core.ColorToken).@"enum".field_names) |tok_name| {
        const is_bg = comptime std.mem.eql(u8, tok_name, "bg");
        const c = @field(t, tok_name);
        @field(out, tok_name) = switch (c) {
            .default => if (!is_system) default_palette[paletteIndex(c, is_bg)] else if (is_bg) sys.bg else sys.fg,
            .sys_accent => sys.accent,
            .sys_danger => sys.danger,
            .sys_hover => sys.hover,
            .sys_border => sys.border,
            .sys_bevel_light => sys.bevel_light,
            .sys_bevel_dark => sys.bevel_dark,
            .sys_bg => sys.bg,
            .sys_fg => sys.fg,
            else => default_palette[paletteIndex(c, is_bg)],
        };
    }
    out.system = sys;
    return out;
}

/// The ruled default pixel theme — black/green hacker identity, same as `theme.default` but
/// in truecolor. Derived from the `default_palette` (the classic dim 8-colour ANSI set) so the
/// visual identity matches the cell projection exactly.
pub const default_pixel_theme = PixelTheme{
    .bg = 0x000000, // black
    .fg = 0x00AA00, // green (ANSI 2)
    .accent = 0xAA5500, // yellow (ANSI 3)
    .danger = 0xAA0000, // red (ANSI 1)
    .hover = 0x00AAAA, // cyan (ANSI 6)
    .border = 0x00AA00, // green
    .bevel_light = 0xAAAAAA, // white (ANSI 7)
    .bevel_dark = 0x000000, // black
};

// ── default_pixel_theme convergence guard ──────────────────────────────────────────────────────
// `default_pixel_theme` is a hand-typed literal; the claim that it is the `default_palette` truecolor
// of `theme.default` is checked here against `pixelThemeFrom` (the one derivation), so any role that
// drifts from the cell theme fails to compile.
comptime {
    const want = core.default_theme;
    // …and the GENERAL derivation (`pixelThemeFrom`, the C ABI host-embed seam's theme resolver) must
    // reproduce the hand-typed literal exactly for the one theme both describe. Two derivations of the
    // same palette is the drift this whole block exists to prevent; a field added to `PixelTheme` that
    // `pixelThemeFrom` forgets fails HERE rather than shipping a silently half-themed pixel surface.
    if (!std.meta.eql(pixelThemeFrom(want), default_pixel_theme)) @compileError(
        "pixelThemeFrom(theme.default) disagrees with default_pixel_theme — one of the two derivations is wrong",
    );
}

// ── FontMetrics ─────────────────────────────────────────────────────────────────────────────────

/// What a `FontMetrics` draws glyphs with.
pub const Face = union(enum) {
    /// A fixed-cell bitmap font: every codepoint advances `cellW()` pixels. The only face the cell grid
    /// (`CellAdapter`) can draw.
    bitmap: BitmapFont,
    /// A baked proportional atlas (`drawTextPixelAtlas`). It must outlive the metrics.
    atlas: *const GlyphAtlas,
};

/// The font-metrics seam: how wide text is, how tall a line is, and which face draws it. A `.bitmap` face is
/// built by `bitmapMetrics`; an `.atlas` face by `glyph_atlas.atlasMetrics`.
pub const FontMetrics = struct {
    /// Width of `str` in pixels (for the pixel `LayoutContext`). A bitmap face sums its fixed cell width; an
    /// atlas face does kerned per-glyph advances. The first argument is the opaque `text_ctx`
    /// (null for stateless impls).
    textWidthFn: *const fn (ctx: ?*const anyopaque, str: []const u8) u16,
    /// The opaque context `textWidthFn` receives (null for stateless impls; the atlas face carries its
    /// `AtlasContext` here). Always measure through `textWidth`, which supplies it, so no call site can
    /// pass the wrong one.
    text_ctx: ?*const anyopaque = null,
    /// Height of one text line in pixels.
    line_height: u16,
    /// What draws the glyphs.
    face: Face,

    /// Width of `str` in pixels, measured with this face's own context. The only way to measure through a
    /// `FontMetrics`: the raw `textWidthFn` takes an opaque context an atlas face dereferences, so a caller
    /// cannot supply the wrong one.
    pub fn textWidth(self: FontMetrics, str: []const u8) u16 {
        return self.textWidthFn(self.text_ctx, str);
    }

    /// The bitmap font, or null for an atlas face.
    pub fn bitmapFont(self: FontMetrics) ?BitmapFont {
        return switch (self.face) {
            .bitmap => |f| f,
            .atlas => null,
        };
    }

    /// The width of one text cell in pixels, at least 1: a bitmap face's cell width, an atlas face's space
    /// advance (the unit a control uses for a column-like gap). Never 0, so it is safe to divide by.
    pub fn cellW(self: FontMetrics) u16 {
        return switch (self.face) {
            .bitmap => |f| @max(1, f.cellW()),
            .atlas => |a| @max(1, a.space_advance),
        };
    }
};

/// Generic fixed-cell text width: count Unicode codepoints × `cell_w` pixels. The `cell_w` is a
/// comptime parameter so each font's `textWidth` is a distinct, monomorphized function pointer.
/// Reports in PIXELS (the pixel LayoutContext unit).
fn fixedTextWidth(comptime cell_w: u16) *const fn (?*const anyopaque, []const u8) u16 {
    return struct {
        fn f(_: ?*const anyopaque, str: []const u8) u16 {
            var n: u16 = 0;
            var walk = unicode.LossyCodepoints.init(str);
            while (walk.next()) |_| n +|= cell_w;
            return n;
        }
    }.f;
}

/// Draw one codepoint of a bitmap face at pixel `(dx, dy)` into `pixels` (stride `pitch`), clipped to
/// `clip_w × clip_h` from the draw origin (the cell boundary). `bg` null paints only the lit pixels and
/// leaves the rest as they are.
pub fn bitmapGlyphDraw(
    pixels: []u32,
    pitch: u32,
    dx: u32,
    dy: u32,
    clip_w: u32,
    clip_h: u32,
    cp: u21,
    fg: Rgba,
    bg: ?Rgba,
    font: BitmapFont,
) void {
    // The blit inner loop itself lives on `framebuffer.zig` (shared with `present`'s cell→framebuffer
    // path — reuse-sweep 2026-08-11, Enix's prism-core-render.md finding 1); `clip_w`/`clip_h` here are
    // already the caller's own clip rect (not derived from a fixed surface bound the way `present`'s
    // `fb.width -| base_x` is), so they pass straight through as `max_w`/`max_h`.
    fb.blitBitmapGlyph(pixels, pitch, dx, dy, clip_w, clip_h, font.glyph(cp), font.cellW(), font.cellH(), fg, bg, font.scale);
}

/// The `FontMetrics` of a bitmap font: the line height and the fixed advance both follow the font's cell, so
/// they cannot drift from it. `f` is comptime because `textWidth` monomorphizes on the cell width.
pub fn bitmapMetrics(comptime f: BitmapFont) FontMetrics {
    comptime if (!f.valid()) @compileError("bitmapMetrics: the font's source box must be 1..8 wide, 1..16 tall, scale >= 1");
    return .{
        .textWidthFn = fixedTextWidth(f.cellW()),
        .line_height = f.cellH(),
        .face = .{ .bitmap = f },
    };
}

/// Default font metrics wrapping `font8x8` (the 8×8 bitmap font from `framebuffer.zig`).
/// Cell width = 8 px; line height = 8 px. Identical to the cell→framebuffer present path's
/// glyph rendering — same visual result, different entry point.
pub const font8x8_metrics = bitmapMetrics(font8x8);

/// Font metrics wrapping `font8x16` (the larger 8×16 bitmap font from `framebuffer.zig`) — the
/// legibility upgrade: same 8-px advance, DOUBLE the line height (16 px). A selectable drop-in for
/// `font8x8_metrics` at any `PixelSurface`/`LayoutContext` seam.
pub const font8x16_metrics = bitmapMetrics(font8x16);

/// The largest integer replication `scaledBitmapMetrics` will instantiate. Each factor monomorphizes
/// its own `textWidth` (below), so the set is closed at comptime; 4x of the 8x16 face is a 32x64 cell,
/// already past any density a 1-bit bitmap face reads well at.
pub const max_font_scale: u8 = 4;

/// `base` at integer pixel replication `k` — `BitmapFont.scaled`'s FontMetrics twin, and the whole
/// answer to "make the text bigger" for a bitmap face: there is no higher-resolution asset to switch
/// to, so the cell is replicated by an integer factor (the same honest magnification `win32.zig`'s
/// `odFontFor` does for an owner-draw island — integer-only, so glyph edges stay crisp rather than
/// resampled to mush).
///
/// `k <= 1` returns `base` untouched; above `max_font_scale` it clamps. `base` is COMPTIME because
/// `textWidth` must report the SCALED advance and `fixedTextWidth` monomorphizes on the cell width —
/// so the scaled instantiation is selected from a comptime table rather than smuggling a runtime width
/// through `LayoutContext.text_ctx`. The scale COMPOSES with the base's own (`BitmapFont.scaled`).
///
/// `base` must carry a bitmap face (`font8x8_metrics` / `font8x16_metrics`); an atlas face has per-glyph
/// advances and is a compile error here rather than silently measured as if it were fixed-cell.
pub fn scaledBitmapMetrics(comptime base: FontMetrics, k: u8) FontMetrics {
    const base_font = comptime switch (base.face) {
        .bitmap => |f| f,
        .atlas => @compileError("scaledBitmapMetrics: base is not a bitmap FontMetrics (an atlas face has no fixed cell)"),
    };
    if (k <= 1) return base;
    const kk = @min(k, max_font_scale);
    var out = base;
    inline for (2..max_font_scale + 1) |n_usize| {
        const n: u8 = @intCast(n_usize);
        if (kk == n) out = bitmapMetrics(base_font.scaled(n));
    }
    return out;
}

/// Build a pixel `LayoutContext` from `FontMetrics`. Thread this into `control.measure()` so
/// the control tree produces pixel-coordinate desired sizes and arrange rects.
///
/// Example:
/// ```zig
/// const pctx = pixel_surface.layoutContext(pixel_surface.font8x8_metrics);
/// const desired = root.measure(avail_px, pctx);
/// root.arrange(.{ .x = 0, .y = 0, .w = desired.w, .h = desired.h });
/// var adapter = try CellAdapter.init(alloc, &ps);
/// root.render(&adapter.surface);
/// adapter.flush(); // rasterizes cells → pixel buffer
/// ```
pub fn layoutContext(metrics: FontMetrics) core.LayoutContext {
    return .{
        .textWidthFn = metrics.textWidthFn,
        .text_ctx = metrics.text_ctx,
        .line_height = metrics.line_height,
        // unit_w / unit_h: abstract layout units map 1:1 to pixels for the pixel projection.
        // A Grid.Track.fixed of N means N pixels with this context.
        .unit_w = 1,
        .unit_h = 1,
        // pixel: null — use layoutContextNative to inject PixelMetrics for chrome-aware measure.
        .pixel = null,
    };
}

/// Build a pixel `core.LayoutContext` that carries `PixelMetrics` for chrome-aware measure.
/// Controls call `ctx.nativeControlH(avail_h)` / `ctx.nativeIndicatorH(avail_h)` to get the
/// bevel+pad-inclusive row height instead of `ctx.line_height` alone — fixing the "sliver button"
/// that results when a bevel frame eats into the text area of a `line_height`-tall row
/// (rendering-projections.md §"The native-widget arc", the measure pivot task).
///
/// Use `layoutContext` when you only need text metrics without the chrome budget; use this when
/// the tree contains native-paint controls that draw bevel frames or indicator boxes.
pub fn layoutContextNative(metrics: FontMetrics, pixel: *const core.PixelMetrics) core.LayoutContext {
    return .{
        .textWidthFn = metrics.textWidthFn,
        .text_ctx = metrics.text_ctx,
        .line_height = metrics.line_height,
        .unit_w = 1,
        .unit_h = 1,
        .pixel = pixel,
        // A SplitView divider is the grip the paint draws: the gap, the hit zone and the paint share one width.
        .sash_px = core.layout.sashGripPx(pixel.bevel_width),
    };
}

/// Build a pixel `core.LayoutContext` driven by a `GlyphAtlas`. This is the proportional-text
/// path for the native-widget arc (rendering-projections.md §2): the `LayoutContext` returned
/// here uses the atlas's per-glyph advances for `textWidth` and the atlas's `line_height` for
/// the line metric — producing pixel-unit desired sizes that honour variable-width glyphs.
///
/// `ctx` must be a `*const AtlasContext` pointing at `atlas` (or any atlas you want to measure
/// with). The `AtlasContext` and the `GlyphAtlas` must both outlive the returned `LayoutContext`.
///
/// To render proportional text into a `PixelSurface` using the same atlas, call
/// `ps.drawTextAtlas(atlas, x, y, clip_x1, clip_y1, str, fg, bg)`.
///
/// Example:
/// ```zig
/// var atlas_ctx = pixel_surface.AtlasContext{ .atlas = &my_atlas };
/// const pctx = pixel_surface.atlasLayoutContext(&my_atlas, &atlas_ctx);
/// const desired = root.measure(avail_px, pctx);
/// root.arrange(.{ .x = 0, .y = 0, .w = desired.w, .h = desired.h });
/// ps.drawTextAtlas(&my_atlas, 0, 0, ps.width, ps.height, "Hello", theme.fg, theme.bg);
/// ```
pub fn atlasLayoutContext(atlas: *const GlyphAtlas, ctx: *const AtlasContext) core.LayoutContext {
    _ = atlas; // the atlas is indirected through ctx.atlas; passed for clarity at call sites
    return .{
        .textWidthFn = ga.atlasTextWidthFn,
        .text_ctx = ctx,
        .line_height = ctx.atlas.line_height,
        .unit_w = 1,
        .unit_h = 1,
    };
}

// ── PixelRect ───────────────────────────────────────────────────────────────────────────────────

/// A pixel-coordinate rectangle (half-open: `[x, x+w) × [y, y+h)`). Uses `u32` coordinates so `x + w`, scrolled
/// offsets and the 8× glyph scale never wrap (a 4K surface is 3840 px wide, which fits `u16`; its sums need not).
pub const PixelRect = struct {
    x: u32 = 0,
    y: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,

    /// Does the rect cover pixel `(px, py)`? Half-open: `[x, x+w) × [y, y+h)`. Saturating
    /// bounds so a rect at the u32 ceiling can't wrap.
    pub fn contains(self: PixelRect, px: u32, py: u32) bool {
        return px >= self.x and px < self.x +| self.w and
            py >= self.y and py < self.y +| self.h;
    }
};

// ── PixelSurface ────────────────────────────────────────────────────────────────────────────────

/// A pixel-native render surface. Direct draw primitives (`fillRect`, `blit`, `drawTextPixel`)
/// work on the raw pixel buffer. Controls render through `CellAdapter` (rasterize-per-flush).
pub const PixelSurface = struct {
    pixels: []u32,
    width: u32,
    height: u32,
    /// Stride in pixels per row (≥ width). Supports sub-rect views into a larger buffer.
    pitch: u32,
    /// The pixel theme governing this surface.
    theme: *const PixelTheme = &default_pixel_theme,
    /// The face `drawTextPixel` draws text with and every control measures through. A `.bitmap` face is the
    /// fixed-cell monospace path (cell/terminal and the bitmap pixel path stay first-class); an `.atlas` face
    /// makes `drawTextPixel` render variable-advance, kerned, antialiased text (the native-widget proportional
    /// path, rendering-projections.md §2 "the TTF convergence"). The tree must be arranged on a layout context
    /// built from the SAME metrics so measure and draw agree on advances.
    metrics: FontMetrics = font8x8_metrics,
    /// The bitmap face the cell grid is tiled and drawn with when `metrics` is an atlas (an atlas has no cell
    /// glyphs): a paint-less control, or a cell-look surface, still rasterizes through `CellAdapter`. Ignored
    /// when `metrics` is itself a bitmap face. Must carry a bitmap face.
    cell_metrics: FontMetrics = font8x8_metrics,
    /// The per-surface render-backend policy (arc S7): theme-default + a program-override (`override`).
    /// `.{}` (the default) follows the theme default — native on a pixel theme, cell otherwise. A program
    /// sets `.backend_policy = .{ .override = .cell }` (or `.native`) to force a backend; `paintSurface`
    /// resolves it. Per-surface, never global (multi-window mixed-mode — the purity rule).
    backend_policy: BackendPolicy = .{},
    /// Vertical scroll-origin offset in PIXELS — the pixel twin of `core.Surface.origin_y`
    /// (`rendering-projections.md` §"The pixel scroll-origin primitive"). When non-zero, EVERY
    /// write/read (`put`/`get`/`fillRect`/`blit`/`drawTextPixel`/`drawTextAtlas`) and
    /// `CellAdapter.flushRegion` translate the absolute pixel row `y` to buffer row `y − origin_y`; rows
    /// outside `[origin_y, origin_y + height)` fold to huge values and are clipped by the bounds check. This
    /// lets a `ScrollViewer` render a tall child into a VIEWPORT-sized pixel scratch (h ≈ viewport, not
    /// `child_h`): set `origin_y = ⌊scroll_y/line_h⌋·line_h` (cell-aligned — the cell-adapter grid is
    /// indivisible) and the child's naturally-placed pixels `[origin_y, origin_y + height)` land in the band;
    /// the sub-cell remainder is applied by the ScrollViewer's blit read-offset. Default 0 = no translation
    /// (byte-identical to every existing surface — the translate is a wrapping-subtract of 0 and the fold
    /// range spans the whole buffer). A fixed-cell glyph whose TOP straddles the band edge (`y < origin_y`)
    /// is skipped whole (the bitmap glyph blit can't start mid-glyph); the ScrollViewer's cell-aligned
    /// origin makes this a no-op for line-based content — fills/shapes/blits fold per-pixel regardless.
    origin_y: u32 = 0,
    /// Set by a clipped paint (`paintSurfaceClipped`) that met a draw it cannot cut to the clip: text from
    /// a proportional atlas whose origin lies before the clip's leading edge. The draw is skipped and the
    /// caller must repaint the whole surface, because the clip would otherwise be missing ink.
    clip_unsafe: bool = false,
    /// The pixel twin of `core.Surface.host_focused` (focus-model.md; tracker 01KZTV4VN/01KZTV1BY): does
    /// the window presenting this surface currently hold the keyboard? A native-paint focus-ring ink site
    /// reads `control.focused and painter.ps.host_focused`, never the raw bit, so a backgrounded window
    /// never paints a lit focus ring. Defaults `true` (a standalone/unmanaged surface IS the focus owner).
    host_focused: bool = true,
    /// The pixel twin of `core.Surface.mnemonic_cues`: underline a marked label's mnemonic character.
    mnemonic_cues: bool = true,

    /// Allocate a new `PixelSurface` with its own pixel buffer (`pitch = width`).
    pub fn init(alloc: std.mem.Allocator, width: u32, height: u32) !PixelSurface {
        const pixels = try alloc.alloc(u32, @as(usize, width) * @as(usize, height));
        @memset(pixels, 0);
        return .{ .pixels = pixels, .width = width, .height = height, .pitch = width };
    }

    pub const WrapError = fb.Framebuffer.InitError;

    pub const WrapOptions = struct {
        theme: *const PixelTheme = &default_pixel_theme,
        metrics: FontMetrics = font8x8_metrics,
        cell_metrics: FontMetrics = font8x8_metrics,
    };

    /// Wrap a caller-owned pixel buffer (`pitch` pixels per row). Checks the geometry once, with the same
    /// rule as `Framebuffer.init` (`pitch >= width`, `pixels.len >= pitch·(height−1) + width`), so a
    /// mismatched buffer is an error here instead of an out-of-bounds index in every primitive. Every
    /// construction of a surface over foreign memory should go through this.
    pub fn wrap(pixels: []u32, width: u32, height: u32, pitch: u32, opts: WrapOptions) WrapError!PixelSurface {
        const f = try fb.Framebuffer.init(pixels, width, height, pitch);
        return .{ .pixels = f.pixels, .width = f.width, .height = f.height, .pitch = f.pitch, .theme = opts.theme, .metrics = opts.metrics, .cell_metrics = opts.cell_metrics };
    }

    pub fn deinit(self: *PixelSurface, alloc: std.mem.Allocator) void {
        alloc.free(self.pixels);
    }

    /// The metrics of the bitmap face the cell grid uses: `metrics` itself for a bitmap surface, `cell_metrics`
    /// for an atlas surface.
    pub fn cellMetrics(self: *const PixelSurface) FontMetrics {
        return switch (self.metrics.face) {
            .bitmap => self.metrics,
            .atlas => self.cell_metrics,
        };
    }

    /// The bitmap font the `CellAdapter` tiles with (`cellMetrics`'s face). A `cell_metrics` that wrongly
    /// carries an atlas face falls back to `font8x8` rather than drawing nothing.
    pub fn cellFont(self: *const PixelSurface) BitmapFont {
        return self.cellMetrics().bitmapFont() orelse font8x8;
    }

    /// Write one pixel at `(x, y)`. No-op if out of bounds (the universal clip floor). Respects
    /// `origin_y`: the absolute row `y` folds to buffer row `y −% origin_y` (rows above the band wrap
    /// huge ⇒ clipped) — the pixel twin of `core.Surface.set`'s translate.
    pub fn put(self: *PixelSurface, x: u32, y: u32, color: Rgba) void {
        const ty = y -% self.origin_y;
        if (x >= self.width or ty >= self.height) return;
        self.pixels[ty * self.pitch + x] = color;
    }

    /// Read one pixel at `(x, y)`. Returns 0 if out of bounds. Applies the same `origin_y` translate as
    /// `put` (the pixel twin of `core.Surface.at`).
    pub fn get(self: *const PixelSurface, x: u32, y: u32) Rgba {
        const ty = y -% self.origin_y;
        if (x >= self.width or ty >= self.height) return 0;
        return self.pixels[ty * self.pitch + x];
    }

    /// Fill the rectangle `r` (pixel coords, half-open) with `color`. Clips to surface bounds.
    /// Saturating arithmetic prevents wrap-around when `r.x + r.w` overflows u32. Respects `origin_y`:
    /// the rows are folded into the band `[origin_y, origin_y + height)` (a rect straddling the band edge
    /// fills only its visible sub-range, per-pixel) — the fill twin of the `put` translate.
    pub fn fillRect(self: *PixelSurface, r: PixelRect, color: Rgba) void {
        const oy = self.origin_y;
        const x0 = r.x;
        const x1 = @min(x0 +| r.w, self.width);
        // Intersect the rect's absolute row span with the band's absolute window, then fold to buffer rows.
        const ay0 = @max(r.y, oy);
        const ay1 = @min(r.y +| r.h, oy +| self.height);
        if (x0 >= x1 or ay0 >= ay1) return;
        var y = ay0;
        while (y < ay1) : (y += 1) {
            const row_start = (y - oy) * self.pitch;
            @memset(self.pixels[row_start + x0 .. row_start + x1], color);
        }
    }

    /// Blit a source pixel slice into this surface at `(dx, dy)`. `src_pitch` is the source
    /// stride (pixels per row). Clips source and destination — no OOB writes. Respects `origin_y`:
    /// destination rows fold into the band `[origin_y, origin_y + height)`, so a blit straddling the band
    /// edge copies only its visible rows (the correct source rows preserved).
    pub fn blit(
        self: *PixelSurface,
        dx: u32,
        dy: u32,
        src: []const u32,
        src_w: u32,
        src_h: u32,
        src_pitch: u32,
    ) void {
        if (dx >= self.width) return;
        const oy = self.origin_y;
        // Absolute destination row span, intersected with the band window.
        const ay0 = @max(dy, oy);
        const ay1 = @min(dy +| src_h, oy +| self.height);
        if (ay0 >= ay1) return;
        const copy_w = @min(src_w, self.width - dx);
        var y = ay0;
        while (y < ay1) : (y += 1) {
            const src_off = (y - dy) * src_pitch; // y ≥ dy (ay0 ≥ dy)
            if (src_off + copy_w > src.len) break; // guard undersized src
            const dst_start = (y - oy) * self.pitch + dx;
            @memcpy(self.pixels[dst_start..][0..copy_w], src[src_off..][0..copy_w]);
        }
    }

    /// Draw a UTF-8 string at pixel position `(x, y)`, right-clipped at `clip_x1`, bottom-clipped
    /// at `clip_y1`, through `self.metrics.face`: a `.bitmap` face puts each codepoint in a `cellW()`-wide
    /// block; an `.atlas` face delegates to the proportional `drawTextAtlas` (variable-advance, kerned,
    /// antialiased). Clips mid-glyph at the clip boundary. This is the single seam every control paint body
    /// reaches text through (`PixelPainter.drawText` → here), so the face flips the whole surface between
    /// monospace and proportional text without touching any control code.
    ///
    /// `bg` non-null fills the glyph blocks (or the run's advance extent, for an atlas) with that colour; null
    /// draws only the ink over whatever is there (text over a gradient or a hover face).
    pub fn drawTextPixel(
        self: *PixelSurface,
        x: u32,
        y: u32,
        clip_x1: u32,
        clip_y1: u32,
        str: []const u8,
        fg: Rgba,
        bg: ?Rgba,
    ) void {
        const font = switch (self.metrics.face) {
            .atlas => |atl| return self.drawTextAtlas(atl, x, y, clip_x1, clip_y1, str, fg, bg),
            .bitmap => |f| f,
        };
        // origin_y fold: a glyph whose TOP straddles the band edge (y < origin_y) can't be started
        // mid-row by the fixed-cell glyph blit, so it is skipped whole (see the field doc); the caller's
        // cell-aligned origin makes this a no-op for line-based content. Bottom straddle is clipped via
        // avail_h. `ty` is the buffer row the line's top folds to.
        if (y < self.origin_y) return;
        const ty = y - self.origin_y;
        if (ty >= self.height) return;
        const cw = @as(u32, font.cellW());
        const ch = @as(u32, font.cellH());
        // clip_y1 is an ABSOLUTE bottom edge; `clip_y1 - y` is a height delta (origin-invariant), capped
        // by the remaining band rows below `ty`.
        const avail_h = if (clip_y1 > y)
            @min(clip_y1 - y, self.height - ty)
        else
            return;
        if (avail_h == 0) return;
        var cx = x;
        var walk = unicode.LossyCodepoints.init(str);
        while (cx < clip_x1 and cx < self.width) {
            const cp = (walk.next() orelse break).cp;
            const avail_w = @min(clip_x1 - cx, self.width - cx);
            bitmapGlyphDraw(self.pixels, self.pitch, cx, ty, avail_w, @min(ch, avail_h), cp, fg, bg, font);
            cx +|= cw;
        }
    }

    /// The most pixels one cell block may hold for `drawTextPixelLead` to cut it (a stack scratch).
    pub const lead_scratch_px = 64 * 128;

    /// `drawTextPixel` for a run whose origin `(x, y)` lies before `clip`'s leading (left or top) edge, so
    /// a glyph block straddles it. A fixed-cell glyph cannot start mid-row, so each block is drawn whole
    /// into a scratch and only the part inside `clip` (and the surface) is copied. The right and bottom
    /// edges clip as in `drawTextPixel`: `clip`'s far edges. A proportional atlas cannot be cut this way:
    /// the run is skipped and `clip_unsafe` is set. Needs `origin_y == 0` and a block within
    /// `lead_scratch_px`, else the same.
    pub fn drawTextPixelLead(self: *PixelSurface, x: u32, y: u32, clip: PixelRect, str: []const u8, fg: Rgba, bg: ?Rgba) void {
        const font = switch (self.metrics.face) {
            .bitmap => |f| f,
            .atlas => {
                self.clip_unsafe = true;
                return;
            },
        };
        const cw = @as(u32, font.cellW());
        const ch = @as(u32, font.cellH());
        if (self.origin_y != 0 or cw * ch > lead_scratch_px) {
            self.clip_unsafe = true;
            return;
        }
        const clip_x1 = @min(clip.x +| clip.w, self.width);
        const clip_y1 = @min(clip.y +| clip.h, self.height);
        if (y >= clip_y1 or ch == 0 or cw == 0) return;
        const bh = @min(ch, clip_y1 - y);
        var scratch: [lead_scratch_px]u32 = undefined;
        var cx = x;
        var walk = unicode.LossyCodepoints.init(str);
        while (cx < clip_x1) {
            const cp = (walk.next() orelse break).cp;
            const bw = @min(cw, clip_x1 - cx);
            defer cx +|= cw;
            // The block's visible part: inside the clip on every side.
            const vx0 = @max(cx, clip.x);
            const vy0 = @max(y, clip.y);
            const vx1 = cx + bw;
            const vy1 = y + bh;
            if (vx0 >= vx1 or vy0 >= vy1) continue;
            // The block is composed in the scratch, then the visible part copied out. A transparent run
            // (`bg` null) starts from what the surface already holds there, so the copy leaves the pixels
            // the glyph does not light as they were; an opaque one starts from `bg`. Either way every
            // scratch pixel the copy reads has been written first.
            if (bg) |b| {
                @memset(scratch[0 .. bw * bh], b);
            } else {
                var py = vy0;
                while (py < vy1) : (py += 1) {
                    const dst = scratch[(py - y) * bw + (vx0 - cx) ..][0 .. vx1 - vx0];
                    @memcpy(dst, self.pixels[py * self.pitch + vx0 ..][0..dst.len]);
                }
            }
            bitmapGlyphDraw(&scratch, bw, 0, 0, bw, bh, cp, fg, bg, font);
            var py = vy0;
            while (py < vy1) : (py += 1) {
                const src = scratch[(py - y) * bw + (vx0 - cx) ..][0 .. vx1 - vx0];
                @memcpy(self.pixels[py * self.pitch + vx0 ..][0..src.len], src);
            }
        }
    }

    /// Draw a UTF-8 string using a `GlyphAtlas` for proportional, multi-row-safe rendering.
    /// This is the preferred path for atlas text — it uses `glyph_atlas.drawTextPixelAtlas`
    /// directly, honouring each glyph's `v_start` (multi-row atlas) and variable `advance`.
    ///
    /// `clip_x1` / `clip_y1` are the exclusive right/bottom clip edges (same contract as
    /// `drawTextPixel`). The draw is clipped to `self.width × self.height` as well.
    pub fn drawTextAtlas(
        self: *PixelSurface,
        atlas: *const GlyphAtlas,
        x: u32,
        y: u32,
        clip_x1: u32,
        clip_y1: u32,
        str: []const u8,
        fg: Rgba,
        bg: ?Rgba,
    ) void {
        // origin_y fold (see `drawTextPixel`): fold `y` and the absolute bottom clip `clip_y1` into buffer rows.
        // Unlike a bitmap cell, an atlas run can start mid-row, so a line whose top straddles the band edge is
        // drawn cut at it (its folded top is negative). A clip that ends at or above the line's top draws
        // nothing (a wrapping subtract would turn it into a huge bottom edge). `drawGlyph` carries its own
        // `< pixels.len` guards, so the folded-and-clamped `cy1` fully bounds the write.
        if (clip_y1 <= y) return;
        const top: i64 = @as(i64, y) - self.origin_y;
        if (top >= self.height) return;
        const cy1: i64 = @min(@as(i64, clip_y1) - self.origin_y, self.height);
        if (cy1 <= 0) return;
        const cx1 = @min(clip_x1, self.width);
        ga.drawTextPixelAtlasAt(self.pixels, self.pitch, atlas, x, top, cx1, @intCast(cy1), str, fg, bg);
    }
};

// ── PixelPainter ────────────────────────────────────────────────────────────────────────────────

/// `PixelPainter` — the native-draw API a control's optional `paint` vtable draws through (rendering
/// Projection 2: self-rendered native-looking widgets). It wraps a `*PixelSurface` plus the control's
/// arranged pixel `clip` rect, and re-exposes the surface primitives clipped to that rect, so a control
/// paints in surface-absolute pixel coordinates and never escapes its arranged bounds.
///
/// The base primitives (`fillRect`, `drawText`, `blit`, `put`) re-expose the surface ops clipped to the
/// rect (arc S1). The native-draw primitives proper — `bevelFrame`/`sunkenFrame`/`etchedFrame`,
/// `gradientFill`, `focusRing`, `drawTextProportional` (arc S2, `rendering-projections.md` §"The
/// native-widget arc") — compose the USER32/AppKit *look* and are what a per-control `paint` body (S4+)
/// draws through. A control's `paint` body should restore the `*anyopaque` handed to the vtable via
/// `PixelPainter.from`.
/// Direction of `PixelPainter.arrowIn`.
pub const ArrowDir = enum { up, down };

/// A field and the button beside it (`PixelPainter.spinSplit` / `dropSplit`).
pub const FieldSplit = struct { field: PixelRect, button: PixelRect };

pub const PixelPainter = struct {
    ps: *PixelSurface,
    /// The control's arranged pixel rect — every draw is clipped to this (a control may not paint
    /// outside its own bounds). Surface-absolute coordinates.
    clip: PixelRect,
    /// The clip before a repaint region cut it: where a text run's origin must lie to be drawn at all (a
    /// run that starts left of or above it was scrolled away). Equal to `clip` unless `clip` was cut by a
    /// damage region, in which case a run may begin before `clip` and still show inside it.
    text_clip: PixelRect,

    /// Wrap a `PixelSurface` + the control's arranged pixel `clip` rect.
    pub fn init(ps: *PixelSurface, clip: PixelRect) PixelPainter {
        return .{ .ps = ps, .clip = clip, .text_clip = clip };
    }

    /// `init` for a paint cut to a damage region: `clip` is what may be written, `text_clip` the clip
    /// without the cut.
    pub fn initCut(ps: *PixelSurface, clip: PixelRect, text_clip: PixelRect) PixelPainter {
        return .{ .ps = ps, .clip = clip, .text_clip = text_clip };
    }

    /// Restore a `*PixelPainter` from the `*anyopaque` the `Control.paint` vtable is handed (the
    /// `core`↔`render` import break — `core` can't name this type). Use at the top of a `paint` body.
    pub fn from(opaque_ptr: *anyopaque) *PixelPainter {
        return @ptrCast(@alignCast(opaque_ptr));
    }

    /// Intersect `r` with this painter's clip rect (surface-absolute pixel coords). All draws route
    /// through this so a control's paint can never write outside its arranged bounds.
    fn clamp(self: *const PixelPainter, r: PixelRect) PixelRect {
        return intersectRect(r, self.clip);
    }

    /// Fill `r` with `color`, clipped to the painter's bounds (and the surface's).
    pub fn fillRect(self: *PixelPainter, r: PixelRect, color: Rgba) void {
        self.ps.fillRect(self.clamp(r), color);
    }

    /// Write one pixel at `(x, y)` if inside the painter's clip rect.
    pub fn put(self: *PixelPainter, x: u32, y: u32, color: Rgba) void {
        if (!self.clip.contains(x, y)) return;
        self.ps.put(x, y, color);
    }

    /// Blit a `src_w` x `src_h` source (`0x00RRGGBB` words, row-major, no padding) with its top-left at
    /// `(dst.x, dst.y)`, each source pixel a `scale` x `scale` block (nearest). `dst.w`/`dst.h` bound the
    /// region written (a smaller rect crops the scaled image); writes are further clipped to the painter's
    /// clip and the surface, and honour `origin_y` like every other primitive. A zero extent or scale, or a
    /// `src` shorter than `src_w * src_h`, draws nothing.
    pub fn blitScaled(self: *PixelPainter, dst: PixelRect, src: []const u32, src_w: u32, src_h: u32, scale: u32) void {
        if (src_w == 0 or src_h == 0 or scale == 0) return;
        if (src.len < @as(u64, src_w) * src_h) return;
        const full_w = @as(u64, src_w) * scale;
        const full_h = @as(u64, src_h) * scale;
        const ps = self.ps;
        // The drawn region: dst ∩ the scaled image ∩ painter clip ∩ the surface band.
        const x0 = @max(dst.x, self.clip.x);
        const x1: u32 = @intCast(@min(@min(@as(u64, dst.x) + dst.w, @as(u64, dst.x) + full_w), @min(@as(u64, self.clip.x) + self.clip.w, ps.width)));
        const y0 = @max(@max(dst.y, self.clip.y), ps.origin_y);
        const y1: u32 = @intCast(@min(@min(@as(u64, dst.y) + dst.h, @as(u64, dst.y) + full_h), @min(@as(u64, self.clip.y) + self.clip.h, @as(u64, ps.origin_y) + ps.height)));
        if (x0 >= x1 or y0 >= y1) return;
        var y = y0;
        while (y < y1) : (y += 1) {
            const src_row = src[((y - dst.y) / scale) * src_w ..][0..src_w];
            const drow = ps.pixels[(y - ps.origin_y) * ps.pitch ..];
            var x = x0;
            while (x < x1) : (x += 1) drow[x] = src_row[(x - dst.x) / scale];
        }
    }

    /// Draw a UTF-8 string at `(x, y)`, right/bottom-clipped to the painter's clip rect (and surface). `bg`
    /// null is the transparent path: only the ink is drawn, over whatever the surface holds (a gradient face,
    /// a hover fill); non-null paints each glyph block (an atlas run's advance extent) in `bg` first.
    pub fn drawText(self: *PixelPainter, x: u32, y: u32, str: []const u8, fg: Rgba, bg: ?Rgba) void {
        const clip_x1 = self.clip.x +| self.clip.w;
        const clip_y1 = self.clip.y +| self.clip.h;
        if (x < self.text_clip.x or y < self.text_clip.y) return;
        if (x < self.clip.x or y < self.clip.y) return self.ps.drawTextPixelLead(x, y, self.clip, str, fg, bg);
        self.ps.drawTextPixel(x, y, clip_x1, clip_y1, str, fg, bg);
    }

    /// `drawText` of a label that may carry `&` mnemonic markers (`marked`): the stripped text, with a 1 px line in
    /// `fg` along the bottom row of the line box under the mnemonic's glyph while `ps.mnemonic_cues`.
    pub fn drawLabel(self: *PixelPainter, x: u32, y: u32, raw: []const u8, marked: bool, fg: Rgba, bg: ?Rgba) void {
        if (!mnemonic.Spans.applies(raw, marked)) return self.drawText(x, y, raw, fg, bg);
        var it = mnemonic.Spans.init(raw);
        var px = x;
        while (it.next()) |sp| px +|= self.drawPiece(px, y, sp.text, sp.mark, fg, bg);
    }

    /// One span of a label: `drawText`, plus the 1 px mnemonic line under it when `mark` and `ps.mnemonic_cues`.
    /// Returns its width, the advance to the next piece.
    pub fn drawPiece(self: *PixelPainter, x: u32, y: u32, bytes: []const u8, mark: bool, fg: Rgba, bg: ?Rgba) u16 {
        self.drawText(x, y, bytes, fg, bg);
        const font = self.ps.metrics;
        const w = font.textWidth(bytes);
        if (mark and self.ps.mnemonic_cues) {
            const uy = y +| (@as(u32, font.line_height) -| 1);
            self.fillRect(.{ .x = x, .y = uy, .w = w, .h = 1 }, fg);
        }
        return w;
    }

    /// Width of the label as drawn (`mnemonic.display` text), in this painter's face.
    pub fn labelWidth(self: *const PixelPainter, raw: []const u8, marked: bool) u16 {
        return mnemonic.labelWidth(self.ps.metrics, raw, marked);
    }

    /// `drawText`, additionally clipped on the right at pixel column `right` (exclusive): the run is cut at that
    /// edge by display width (a whole glyph or a clipped one), never by byte count, so a multi-byte label or a
    /// proportional atlas clips correctly. The painter's own clip is restored on return.
    pub fn drawTextTo(self: *PixelPainter, x: u32, y: u32, right: u32, str: []const u8, fg: Rgba, bg: ?Rgba) void {
        const saved = self.clip;
        defer self.clip = saved;
        self.clip.w = @min(saved.w, right -| saved.x);
        self.drawText(x, y, str, fg, bg);
    }

    /// Resolve a semantic cell `Color` to an `Rgba` through the surface's pixel theme.
    pub fn resolveColor(self: *const PixelPainter, c: core.Color, is_bg: bool) Rgba {
        return self.ps.theme.resolveCell(c, is_bg);
    }

    /// The content ink for `cue` under `theme` (accent when lit, hover when hovered, else the override or
    /// theme `fg`): `resolveColor(theme.ink(cue), false)`, the one precedence rule.
    pub fn contentInk(self: *const PixelPainter, theme: *const core.Theme, cue: core.Theme.InkCue) Rgba {
        return self.resolveColor(theme.ink(cue), false);
    }

    /// Resolve a theme `ColorToken` as a FOREGROUND ink (text, edges, dividers) through the pixel
    /// theme — the named-intent spelling of `resolveColor(theme.color(token), false)`, the form a
    /// paint body repeats for `.fg`/`.accent`/`.border` (and `.bg` as the selected-row ink).
    pub fn ink(self: *const PixelPainter, theme: *const core.Theme, token: core.ColorToken) Rgba {
        return self.resolveColor(theme.color(token), false);
    }

    /// Resolve a theme `ColorToken` as a BACKGROUND fill through the pixel theme — the named-intent
    /// spelling of `resolveColor(theme.color(token), true)` (`.bg` field fill, `.accent` highlight band).
    pub fn fill(self: *const PixelPainter, theme: *const core.Theme, token: core.ColorToken) Rgba {
        return self.resolveColor(theme.color(token), true);
    }

    // ── S2 native-draw primitives (rendering-projections.md §"The native-widget arc") ─────────────
    //
    // The primitives a per-control `paint` body (S4+) composes a native-looking widget from: beveled /
    // etched / sunken frames, solid + gradient fills, a focus ring, and proportional (atlas) text. Each
    // routes its writes through the painter's clip (the S1 contract — a control never paints outside its
    // arranged rect) and assumes NO fixed cell grid (frames stroke at pixel granularity, text uses atlas
    // advances). Colours are `Rgba`: a paint body resolves `theme.bevel(elevation)`'s cell `Color` edges
    // through `resolveColor` first, keeping these primitives pure-pixel and theme-agnostic.

    /// The centralized calculated-offset bevel pair (Scott's design). The LIT edge resolves from the
    /// theme's `bevel_light` token; the SHADOW is a CALCULATED darken of it (`shade(lit, bevel_shadow_pct)`)
    /// — so the 3D affordance reads on ANY background and the inherited `bevel_dark` token is no longer
    /// consulted in PIXEL mode (it was ~bg on the hacker theme → an invisible, one-sided frame; the cell
    /// projection is unaffected — it already collapses to `bevel_light` only via `Theme.bevelCell`).
    ///
    /// `.raised` returns `{ light = lit, dark = shadow }` — the RAW pair, ready for `bevelFrame` (lit on
    /// top/left) AND directly usable by `sunkenFrame`/`etchedFrame`, which apply their OWN placement (so a
    /// sunken/etched control passes `.raised` and lets the primitive flip). `.recessed` swaps the pair so a
    /// plain `bevelFrame` reads concave (for a control whose elevation is data-driven). `.flat` returns the
    /// plain `border` token on both edges (no affordance).
    pub fn bevelPairPx(self: *const PixelPainter, theme: *const core.Theme, e: core.Elevation) BevelPair {
        if (e == .flat) {
            const b = self.ink(theme, .border);
            return .{ .light = b, .dark = b };
        }
        const lit = self.ink(theme, .bevel_light);
        const shadow = shade(lit, bevel_shadow_pct);
        return switch (e) {
            .raised => .{ .light = lit, .dark = shadow },
            .recessed => .{ .light = shadow, .dark = lit },
            .flat => unreachable,
        };
    }

    /// Stroke a raised beveled frame around `r`: the lit edge (`light`) on the TOP and LEFT, the shadow
    /// edge (`dark`) on the BOTTOM and RIGHT — the convex "button face" affordance. `thickness` is the
    /// edge width in pixels (≥1). The interior is left untouched (fill it separately). All four edges
    /// clip to the painter's rect.
    pub fn bevelFrame(self: *PixelPainter, r: PixelRect, light: Rgba, dark: Rgba, thickness: u32) void {
        self.bevelEdges(r, light, dark, thickness);
    }

    /// Stroke a SUNKEN (recessed) beveled frame: the inverse of `bevelFrame` — shadow (`dark`) on TOP and
    /// LEFT, lit (`light`) on BOTTOM and RIGHT — the concave "pressed / input-field" affordance. (A control
    /// equivalently calls `bevelFrame` with the edge colours swapped, or resolves `theme.bevel(.recessed)`;
    /// this is the named-intent spelling.)
    pub fn sunkenFrame(self: *PixelPainter, r: PixelRect, light: Rgba, dark: Rgba, thickness: u32) void {
        self.bevelEdges(r, dark, light, thickness);
    }

    /// The shared bevel stroker: `tl` inks the top + left edges, `br` the bottom + right. Saturating
    /// geometry; each edge band fills via `fillRect` (clipped to the painter rect). When `thickness`
    /// exceeds half the rect size there is no interior, and the shadow bands are clamped so they do not
    /// overwrite the lit edge — the lit edge has priority at narrow widths. A rect narrower than
    /// `thickness` shows only the lit edge (shadow is absent); this preserves visible chrome at any width.
    fn bevelEdges(self: *PixelPainter, r: PixelRect, tl: Rgba, br: Rgba, thickness: u32) void {
        const t = @max(thickness, 1);
        if (r.w == 0 or r.h == 0) return;
        // Top band (full width) and left band (full height) in the lit colour.
        self.fillRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = @min(t, r.h) }, tl);
        self.fillRect(.{ .x = r.x, .y = r.y, .w = @min(t, r.w), .h = r.h }, tl);
        // Shadow bands: use saturating subtraction so the shadow starts only AFTER the lit band.
        // Without this, at narrow widths (r.w < 2*t) the old `@min(t, r.h/r.w)` position places the
        // shadow on top of the lit band, making the lit edge invisible (the "chrome invisible" bug).
        const bh = @min(t, r.h -| t);
        const bw = @min(t, r.w -| t);
        if (bh > 0) self.fillRect(.{ .x = r.x, .y = r.y +| r.h -| bh, .w = r.w, .h = bh }, br);
        if (bw > 0) self.fillRect(.{ .x = r.x +| r.w -| bw, .y = r.y, .w = bw, .h = r.h }, br);
    }

    /// Stroke an ETCHED frame around `r` — the Win9x GroupBox look: a 1px shadow (`dark`) line traced just
    /// INSIDE a 1px lit (`light`) line, so the border reads as a thin engraved groove. Outer rect inked in
    /// `dark` (top/left) + `light` (bottom/right); the 1px-inset rect inked inverted — together a symmetric
    /// etch. Needs `r` at least 2px in each axis to show both lines; smaller degrades gracefully (clipped).
    pub fn etchedFrame(self: *PixelPainter, r: PixelRect, light: Rgba, dark: Rgba) void {
        if (r.w == 0 or r.h == 0) return;
        // Outer 1px line: dark top/left, light bottom/right (recessed).
        self.bevelEdges(r, dark, light, 1);
        // Inner 1px line, inset by 1px, inverted (light top/left, dark bottom/right) → the raised groove wall.
        if (r.w > 2 and r.h > 2) {
            const inner = PixelRect{ .x = r.x +| 1, .y = r.y +| 1, .w = r.w -| 2, .h = r.h -| 2 };
            self.bevelEdges(inner, light, dark, 1);
        }
    }

    /// `r` inset by `m.fieldInset()` on every side (zero-sized once the insets meet), the content rect of a field.
    fn insetField(r: PixelRect, m: core.PixelMetrics) PixelRect {
        const pad = @as(u32, m.fieldInset());
        const ix = r.x +| pad;
        const iy = r.y +| pad;
        const iright = r.x +| r.w -| pad;
        const ibottom = r.y +| r.h -| pad;
        return .{ .x = ix, .y = iy, .w = iright -| ix, .h = ibottom -| iy };
    }

    /// The recessed input-field idiom shared by List / TableView / StatusBar: fill `r` with the `.bg`
    /// token, stroke a bevel frame at `m.bevel_width` for `elevation` (a field's default is `.recessed`, sunken: shadow top-left),
    /// and return the CONTENT rect inset by `bevel_width + control_pad` on every side. The returned
    /// rect's far edges (`x +| w`, `y +| h`) ARE the field's inner-right / inner-bottom — bit-identical
    /// to the per-side `r.x +| pad` / `r.x +| r.w -| pad` math these controls previously open-coded.
    /// (ProgressBar is intentionally NOT a caller: it strokes the frame LAST, over the fill, and insets
    /// the trough by `bevel_width` alone — a different sequence, so forcing it here would change pixels.)
    pub fn sunkenField(self: *PixelPainter, r: PixelRect, theme: *const core.Theme, m: core.PixelMetrics, elevation: core.Elevation) PixelRect {
        self.fillRect(r, self.fill(theme, .bg));
        const bevel = self.bevelPairPx(theme, elevation);
        self.bevelFrame(r, bevel.light, bevel.dark, m.bevel_width);
        return PixelPainter.insetField(r, m);
    }

    /// Fill a triangular arrow (▲ / ▼) centred in `box`, sized to it: `max(h/3, 2)` tall (never past `h - 2`),
    /// half-width capped by the box's. The one arrow every spin button, drop-down button and scrollbar gutter
    /// draws; a box too small for it (under 3px wide or no room for 2px) draws nothing.
    pub fn arrowIn(self: *PixelPainter, box: PixelRect, dir: ArrowDir, color: Rgba) void {
        const n: u32 = @min(@max(box.h / 3, 2), box.h -| 2);
        if (n == 0 or box.w < 3) return;
        const cx = box.x +| box.w / 2;
        const half_w = @min(n, box.w / 2 -| 1);
        const top = box.y +| (box.h -| n) / 2;
        const bot = top +| n;
        switch (dir) {
            // apex at top-centre, base along the bottom
            .up => self.fillTriangle(cx, top, cx -| half_w, bot, cx +| half_w, bot, color),
            // base along the top, apex at bottom-centre
            .down => self.fillTriangle(cx -| half_w, top, cx +| half_w, top, cx, bot, color),
        }
    }

    /// Split `r` into a value field (left) and a spin column (right), the column `min(max(line_height, 6), w/3)` wide.
    pub fn spinSplit(self: *const PixelPainter, r: PixelRect) FieldSplit {
        const lh = @as(u32, self.ps.metrics.line_height);
        const w = @min(@max(lh, 6), r.w / 3);
        return .{ .field = .{ .x = r.x, .y = r.y, .w = r.w -| w, .h = r.h }, .button = .{ .x = r.x +| (r.w -| w), .y = r.y, .w = w, .h = r.h } };
    }

    /// Split `r` into a value field (left) and a drop-down button (right), the button a square on the field
    /// height, at least a scrollbar thick (and never wider than `r`).
    pub fn dropSplit(r: PixelRect, m: core.PixelMetrics) FieldSplit {
        const w: u32 = @min(@max(@as(u32, m.scrollbar_thick), r.h), r.w);
        return .{ .field = .{ .x = r.x, .y = r.y, .w = r.w -| w, .h = r.h }, .button = .{ .x = r.x +| (r.w -| w), .y = r.y, .w = w, .h = r.h } };
    }

    /// The spin affordance of NumericUpDown and TimePicker: two RAISED buttons stacked in `r` (up over down),
    /// `.border`-faced, each carrying an `arrowIn` in `arrow`.
    pub fn spinAffordance(self: *PixelPainter, r: PixelRect, theme: *const core.Theme, m: core.PixelMetrics, arrow: Rgba) void {
        const bevel = self.bevelPairPx(theme, .raised);
        const face = self.fill(theme, .border);
        const up_h = r.h / 2;
        const parts = [2]struct { rect: PixelRect, dir: ArrowDir }{
            .{ .rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = up_h }, .dir = .up },
            .{ .rect = .{ .x = r.x, .y = r.y +| up_h, .w = r.w, .h = r.h -| up_h }, .dir = .down },
        };
        for (parts) |p| {
            if (p.rect.w == 0 or p.rect.h == 0) continue;
            self.fillRect(p.rect, face);
            self.bevelFrame(p.rect, bevel.light, bevel.dark, m.bevel_width);
            self.arrowIn(p.rect, p.dir, arrow);
        }
    }

    /// The drop affordance of ComboBox and DatePicker: one RAISED `.bg`-faced button over `r` carrying a down
    /// `arrowIn` in `arrow`.
    pub fn dropAffordance(self: *PixelPainter, r: PixelRect, theme: *const core.Theme, m: core.PixelMetrics, arrow: Rgba) void {
        const bevel = self.bevelPairPx(theme, .raised);
        self.fillRect(r, self.fill(theme, .bg));
        self.bevelFrame(r, bevel.light, bevel.dark, m.bevel_width);
        self.arrowIn(r, .down, arrow);
    }

    /// The raised-panel idiom shared by Popup / Tooltip / ContextMenu: fill `r` with the `.bg` token, stroke a
    /// bevel frame for `elevation` (a panel's default is `.raised`) at `m.bevel_width`, and return the CONTENT rect inset by `bevel_width + control_pad`
    /// on every side (the twin of `sunkenField`).
    pub fn raisedPanel(self: *PixelPainter, r: PixelRect, theme: *const core.Theme, m: core.PixelMetrics, elevation: core.Elevation) PixelRect {
        self.fillRect(r, self.fill(theme, .bg));
        const bevel = self.bevelPairPx(theme, elevation);
        self.bevelFrame(r, bevel.light, bevel.dark, m.bevel_width);
        return PixelPainter.insetField(r, m);
    }

    /// Draw one list/table/tree/popup row's text for `cue`: fg over bg (plain), accent ink over bg (selected,
    /// unfocused), bg ink over the accent fill (selected_focused). The accent FILL itself is `rowBand`, which the
    /// caller paints first (List fills per row, TableView per row across the cells), so text draws over it.
    pub fn rowText(self: *PixelPainter, theme: *const core.Theme, x: u32, y: u32, str: []const u8, cue: core.RowCue) void {
        const bg = switch (cue) {
            .selected_focused => self.fill(theme, .accent),
            else => self.fill(theme, .bg),
        };
        self.drawText(x, y, str, self.resolveColor(cue.ink(theme), false), bg);
    }

    /// The accent fill band behind a `.selected_focused` row; a no-op for the other cues.
    pub fn rowBand(self: *PixelPainter, theme: *const core.Theme, r: PixelRect, cue: core.RowCue) void {
        if (cue == .selected_focused) self.fillRect(r, self.fill(theme, .accent));
    }

    /// Fill `r` with a linear gradient from `c0` (start edge) to `c1` (end edge). `dir` selects the axis:
    /// `.vertical` ramps top→bottom, `.horizontal` ramps left→right. Per-row/col colour is a linear blend
    /// of the endpoints. Clipped to the painter's rect; the ramp parameter is computed over the FULL `r`
    /// (so a clipped gradient shows the correct sub-range, not a re-based one).
    pub fn gradientFill(self: *PixelPainter, r: PixelRect, c0: Rgba, c1: Rgba, dir: Gradient) void {
        if (r.w == 0 or r.h == 0) return;
        switch (dir) {
            .vertical => {
                const span = r.h;
                var i: u32 = 0;
                while (i < span) : (i += 1) {
                    const c = lerpRgba(c0, c1, i, span);
                    self.fillRect(.{ .x = r.x, .y = r.y +| i, .w = r.w, .h = 1 }, c);
                }
            },
            .horizontal => {
                const span = r.w;
                var i: u32 = 0;
                while (i < span) : (i += 1) {
                    const c = lerpRgba(c0, c1, i, span);
                    self.fillRect(.{ .x = r.x +| i, .y = r.y, .w = 1, .h = r.h }, c);
                }
            },
        }
    }

    /// Draw a dotted focus ring just INSIDE `r`, inset by `inset` pixels on every side — the keyboard-focus
    /// affordance (every other pixel inked, the classic Win32 dotted rectangle). `color` is the ring ink.
    /// Inset 0 hugs the rect edge. If the inset collapses the inner rect to <1px in an axis, nothing draws.
    pub fn focusRing(self: *PixelPainter, r: PixelRect, color: Rgba, inset: u32) void {
        if (r.w <= 2 *| inset or r.h <= 2 *| inset) return;
        const x0 = r.x +| inset;
        const y0 = r.y +| inset;
        const w = r.w -| (2 *| inset);
        const h = r.h -| (2 *| inset);
        const x1 = x0 +| w -| 1; // inclusive far edges
        const y1 = y0 +| h -| 1;
        // Top + bottom edges: every other column.
        var x: u32 = x0;
        while (x <= x1) : (x += 2) {
            self.put(x, y0, color);
            self.put(x, y1, color);
        }
        // Left + right edges: every other row.
        var y: u32 = y0;
        while (y <= y1) : (y += 2) {
            self.put(x0, y, color);
            self.put(x1, y, color);
        }
    }

    /// The keyboard-focus cue every focusable control paints: the dotted accent `focusRing` over `r`, inset by
    /// the theme's `focus_ring_inset`, when `c` is focus-lit (`Control.focusLit`: focused AND the host
    /// window owns focus). A no-op otherwise. Draw it LAST so it sits above the face. Pass the inner focused
    /// element's rect (a tab, a day, a page) rather than the whole control where there is one.
    pub fn focusCue(self: *PixelPainter, c: *const core.Control, theme: *const core.Theme, r: PixelRect, m: core.PixelMetrics) void {
        self.focusCueInk(c, theme, r, m, .accent);
    }

    /// `focusCue` with the ring inked in `token`: for an element already filled with the accent (a selected
    /// day, page or row), where an accent ring would vanish, pass `.bg`.
    pub fn focusCueInk(self: *PixelPainter, c: *const core.Control, theme: *const core.Theme, r: PixelRect, m: core.PixelMetrics, token: core.ColorToken) void {
        if (!c.focusLit(self.ps.host_focused)) return;
        self.focusRing(r, self.ink(theme, token), m.focus_ring_inset);
    }

    // ── S10 geometric primitives (arc 01KW17S / task 01KW1FGEK) ─────────────────────────────────────
    //
    // fillTriangle / strokeLine / fillCircle / strokeCircle — the building blocks that let S5/S9 controls
    // replace `fillRect` approximations with proper shapes: ▾/▴ drop-arrows, × glyphs, expander chevrons,
    // Radio/avatar discs, indent guides. All route every pixel through `put()`, which checks both the
    // painter clip AND the surface bounds, so no OOB write can occur regardless of the input geometry.
    //
    // Integer-only arithmetic throughout — no libm, freestanding-safe. No allocation.

    /// Fill a triangle defined by three vertices `(x0,y0)`, `(x1,y1)`, `(x2,y2)` in surface-absolute
    /// pixel coordinates. The rasterizer scans the Y extent row by row, computing the X intercept span
    /// of the triangle edges with each scanline via a half-space / sorted-vertex approach. All pixel
    /// writes are routed through `put()` → painter clip ∩ surface bounds — no OOB write is possible.
    ///
    /// Degenerate inputs (all three vertices on one row, collinear, zero-area) draw nothing or at most
    /// a single pixel / line — they never write out-of-bounds.
    pub fn fillTriangle(
        self: *PixelPainter,
        x0: u32,
        y0: u32,
        x1: u32,
        y1: u32,
        x2: u32,
        y2: u32,
        color: Rgba,
    ) void {
        // Sort vertices by Y ascending (bubble sort on 3 elements).
        var ax = x0;
        var ay = y0;
        var bx = x1;
        var by = y1;
        var cx = x2;
        var cy = y2;
        if (ay > by) {
            std.mem.swap(u32, &ax, &bx);
            std.mem.swap(u32, &ay, &by);
        }
        if (ay > cy) {
            std.mem.swap(u32, &ax, &cx);
            std.mem.swap(u32, &ay, &cy);
        }
        if (by > cy) {
            std.mem.swap(u32, &bx, &cx);
            std.mem.swap(u32, &by, &cy);
        }
        // ay <= by <= cy. Scan row by row from ay to cy (inclusive).
        if (ay == cy) {
            // All three on the same row — draw a horizontal segment.
            const lx = @min(ax, @min(bx, cx));
            const rx = @max(ax, @max(bx, cx));
            var x = lx;
            while (x <= rx) : (x += 1) self.put(x, ay, color);
            return;
        }
        // Use integer fixed-point for edge walk: scale = 65536 (16.16).
        // We have three edges: A→C (the "long" edge), A→B (upper half), B→C (lower half).
        const scale: i64 = 65536;
        // Long edge A→C slope in x per row: dx_ac / dy_ac.
        const dy_ac: i64 = @as(i64, cy) - @as(i64, ay);
        const dx_ac: i64 = @as(i64, cx) - @as(i64, ax);
        const step_ac: i64 = if (dy_ac != 0) @divTrunc(dx_ac * scale, dy_ac) else 0;

        // Upper half: A→B.
        if (ay < by) {
            const dy_ab: i64 = @as(i64, by) - @as(i64, ay);
            const dx_ab: i64 = @as(i64, bx) - @as(i64, ax);
            const step_ab: i64 = @divTrunc(dx_ab * scale, dy_ab);
            var row: u32 = ay;
            while (row <= by) : (row += 1) {
                const offset: i64 = @as(i64, row) - @as(i64, ay);
                const xac: i64 = @as(i64, ax) * scale + step_ac * offset;
                const xab: i64 = @as(i64, ax) * scale + step_ab * offset;
                const lx: i64 = @divTrunc(@min(xac, xab), scale);
                const rx: i64 = @divTrunc(@max(xac, xab), scale);
                var x: i64 = lx;
                while (x <= rx) : (x += 1) {
                    if (x >= 0) self.put(@intCast(x), row, color);
                }
            }
        }
        // Lower half: B→C.
        if (by < cy) {
            const dy_bc: i64 = @as(i64, cy) - @as(i64, by);
            const dx_bc: i64 = @as(i64, cx) - @as(i64, bx);
            const step_bc: i64 = @divTrunc(dx_bc * scale, dy_bc);
            // Start one row past by (the 'by' row was covered in the upper half or is degenerate).
            const start_row: u32 = if (ay < by) by + 1 else by;
            var row: u32 = start_row;
            while (row <= cy) : (row += 1) {
                const offset_ac: i64 = @as(i64, row) - @as(i64, ay);
                const offset_bc: i64 = @as(i64, row) - @as(i64, by);
                const xac: i64 = @as(i64, ax) * scale + step_ac * offset_ac;
                const xbc: i64 = @as(i64, bx) * scale + step_bc * offset_bc;
                const lx: i64 = @divTrunc(@min(xac, xbc), scale);
                const rx: i64 = @divTrunc(@max(xac, xbc), scale);
                var x: i64 = lx;
                while (x <= rx) : (x += 1) {
                    if (x >= 0) self.put(@intCast(x), row, color);
                }
            }
        }
    }

    /// Draw a straight line from `(x0, y0)` to `(x1, y1)` using Bresenham's algorithm. `thickness`
    /// is the stroke width in pixels (≥1); thickness >1 is implemented as parallel offset lines (suitable
    /// for the hairline-to-2px strokes controls need; for thick diagonal strokes, `fillRect`-based caps
    /// are not attempted — the goal is crisp single/double-pixel lines for × glyphs, arrows, guides).
    /// All pixel writes route through `put()` → painter clip ∩ surface bounds.
    pub fn strokeLine(
        self: *PixelPainter,
        x0: u32,
        y0: u32,
        x1: u32,
        y1: u32,
        color: Rgba,
        thickness: u32,
    ) void {
        const t = @max(thickness, 1);
        // For thickness == 1 use plain Bresenham. For t > 1, shift the start/end by half-t and stroke
        // t parallel lines. We compute offsets in the axis perpendicular to the line.
        const dx_abs: u64 = @abs(@as(i64, x1) - @as(i64, x0));
        const dy_abs: u64 = @abs(@as(i64, y1) - @as(i64, y0));
        const steep = dy_abs > dx_abs;
        var i: u32 = 0;
        while (i < t) : (i += 1) {
            // Compute signed pixel offset in the perpendicular axis.
            const half: i64 = @divTrunc(@as(i64, t), 2);
            const off: i64 = @as(i64, i) - half; // ranges roughly -t/2 .. +t/2
            // For steep lines (dy > dx): offset is in the X direction.
            // For shallow lines: offset is in the Y direction.
            const ox: i64 = if (steep) off else 0;
            const oy: i64 = if (steep) 0 else off;
            // Clamp offset endpoints to u32 range (saturate on underflow).
            const sx: i64 = @as(i64, x0) + ox;
            const sy: i64 = @as(i64, y0) + oy;
            const ex: i64 = @as(i64, x1) + ox;
            const ey: i64 = @as(i64, y1) + oy;
            // Draw this offset line via Bresenham (on signed i64, write only non-negative coords).
            bresenham(self, sx, sy, ex, ey, color);
        }
    }

    /// Fill a circle centred at `(cx, cy)` with radius `r` (in pixels) in `color`. Uses the midpoint
    /// circle algorithm to iterate the perimeter, then fills each row segment between the left and right
    /// edge (scanline fill). `r == 0` draws a single pixel; `r == 1` draws a 3×3 disc minus corners.
    /// All writes route through `put()` → painter clip ∩ surface bounds.
    pub fn fillCircle(self: *PixelPainter, cx: u32, cy: u32, r: u32, color: Rgba) void {
        // Scanline fill using the midpoint algorithm: accumulate x-extent per row offset.
        // For each dy in [0, r] we know the x half-span from the circle equation.
        // We paint rows at cy-dy and cy+dy symmetrically.
        var x: i32 = @intCast(r);
        var y: i32 = 0;
        var err: i32 = 1 - @as(i32, @intCast(r));
        const icx: i32 = @intCast(cx);
        const icy: i32 = @intCast(cy);
        // Fill horizontal spans. We iterate the full perimeter and for each Y, the current x gives the span.
        // Simple approach: fill the horizontal span at (cy ± y, x-extent x) and (cy ± x, x-extent y)
        // every step — the midpoint updates keep it correct.
        while (x >= y) {
            // Rows at cy±y: span is ±x.
            hSpan(self, icx, icy, x, y, color);
            // Rows at cy±x: span is ±y.
            hSpan(self, icx, icy, y, x, color);
            y += 1;
            if (err < 0) {
                err += 2 * y + 1;
            } else {
                x -= 1;
                err += 2 * (y - x) + 1;
            }
        }
    }

    /// Stroke (outline only) a circle centred at `(cx, cy)` with radius `r`. Uses the midpoint
    /// algorithm; each of the eight octant points routes through `put()`. `r == 0` draws one pixel.
    pub fn strokeCircle(self: *PixelPainter, cx: u32, cy: u32, r: u32, color: Rgba) void {
        var x: i32 = @intCast(r);
        var y: i32 = 0;
        var err: i32 = 1 - @as(i32, @intCast(r));
        const icx: i32 = @intCast(cx);
        const icy: i32 = @intCast(cy);
        while (x >= y) {
            circleOct(self, icx, icy, x, y, color);
            y += 1;
            if (err < 0) {
                err += 2 * y + 1;
            } else {
                x -= 1;
                err += 2 * (y - x) + 1;
            }
        }
    }

    /// Draw proportional theme-font text via a `GlyphAtlas` (variable advances + per-glyph `v_start`), the
    /// native-widget text path — the analogue of `drawText` (fixed-cell) for a paint body that wants the
    /// proportional look. Clipped to the painter's rect (right/bottom) AND the surface. Pair the same atlas
    /// with `atlasLayoutContext` so the control measured its text at these advances.
    pub fn drawTextProportional(
        self: *PixelPainter,
        atlas: *const GlyphAtlas,
        x: u32,
        y: u32,
        str: []const u8,
        fg: Rgba,
        bg: ?Rgba,
    ) void {
        if (x < self.text_clip.x or y < self.text_clip.y) return;
        if (x < self.clip.x or y < self.clip.y) {
            self.ps.clip_unsafe = true; // an atlas run cannot start mid-glyph
            return;
        }
        const clip_x1 = self.clip.x +| self.clip.w;
        const clip_y1 = self.clip.y +| self.clip.h;
        self.ps.drawTextAtlas(atlas, x, y, clip_x1, clip_y1, str, fg, bg);
    }
};

// ── Native-paint preamble + small shared helpers ───────────────────────────────────────────────────

/// What `beginPaint` hands back to a control's `paintFn`: the restored painter, the arranged rect in
/// pixel coordinates, and the theme's unwrapped `PixelMetrics`.
pub const PaintCtx = struct {
    painter: *PixelPainter,
    r: PixelRect,
    m: core.PixelMetrics,
};

/// The shared native-paint preamble every control `paintFn` opens with. Returns `null` when paint does
/// NOT engage (cell-only theme / opt-out — the caller `return`s, leaving the CellAdapter cell-render
/// fallback intact) OR the arranged rect is zero-area. On engage it restores the `*PixelPainter` from the
/// vtable's `*anyopaque`, converts the cell-unit `Rect` to a pixel `PixelRect` (1:1 on the pixel backend,
/// `unit_w/unit_h = 1`), and unwraps `theme.pixel`. The control still does its own `@fieldParentPtr` to
/// recover `self` (the concrete type a generic helper can't name). Replaces the identical preamble +
/// `paintEngages`-or-return + `PixelRect`-from-`rect` + zero-size guard the controls open-coded.
pub fn beginPaint(
    c: *const core.Control,
    painter_opaque: *anyopaque,
    rect: core.Rect,
    theme: *const core.Theme,
) ?PaintCtx {
    if (!c.paintEngages(theme)) return null;
    const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
    if (r.w == 0 or r.h == 0) return null;
    return .{ .painter = PixelPainter.from(painter_opaque), .r = r, .m = theme.pixel.? };
}

/// The face color a hover-aware control paints: `base` mixed toward the theme's `hover` role by
/// `m.hover_mix` (over 255) when the control is hovered, enabled, and not `suppress`ed (the caller's
/// stronger face, e.g. Button's pressed look: precedence is pressed > hovered > rest). Otherwise `base`
/// unchanged. Shared by Button (lit gradient stop), Checkbox and RadioButton (indicator fill).
pub fn hoverFace(c: *const core.Control, painter: *const PixelPainter, theme: *const core.Theme, m: core.PixelMetrics, base: Rgba, suppress: bool) Rgba {
    if (suppress or m.hover_mix == 0 or !c.sem_state.hovered or c.sem_state.disabled) return base;
    return ga.blendRgba(base, painter.ink(theme, .hover), m.hover_mix);
}

/// Centre an `inner` extent within an `outer` extent: the offset positioning an `inner`-wide (or -tall)
/// item in the middle of `outer`, `0` when it doesn't fit. The bevel-inclusive text centring Button (both
/// axes) and TableView (the row's vertical text inset) both compute by hand.
pub fn centerOffset(outer: u32, inner: u32) u32 {
    return if (outer > inner) (outer - inner) / 2 else 0;
}

/// Where Checkbox / RadioButton put their indicator and label inside `r`: a `checkbox_box_px` square at the left,
/// vertically centred, and the label one `control_gap` right of it, its line centred on `r`.
pub const IndicatorLayout = struct { box: u32, box_y: u32, label_x: u32, label_y: u32 };

pub fn indicatorLayout(r: PixelRect, m: core.PixelMetrics, lh: u32) IndicatorLayout {
    const box: u32 = @min(@as(u32, m.checkbox_box_px), r.h);
    return .{
        .box = box,
        .box_y = r.y +| centerOffset(r.h, box),
        .label_x = r.x +| box +| @as(u32, m.control_gap),
        .label_y = r.y +| centerOffset(r.h, lh),
    };
}

/// Draw an indicator control's label at its `indicatorLayout` position.
pub fn paintIndicatorLabel(painter: *PixelPainter, lay: IndicatorLayout, label: []const u8, marked: bool, ink: Rgba, bg: Rgba) void {
    painter.drawLabel(lay.label_x, lay.label_y, label, marked, ink, bg);
}

// ── PixelPainter geometric-primitive helpers (not pub — only called by the primitives above) ────────

/// Bresenham line from signed `(sx, sy)` to `(ex, ey)`. Skips pixels with negative coordinates
/// (keeps the coordinate-clamped writes in unsigned range for `put()`). All actual boundary
/// enforcement is done by `put()` → painter clip ∩ surface bounds.
fn bresenham(painter: *PixelPainter, sx: i64, sy: i64, ex: i64, ey: i64, color: Rgba) void {
    var x0 = sx;
    var y0 = sy;
    const x1 = ex;
    const y1 = ey;
    const dx: i64 = @intCast(@abs(x1 - x0));
    const dy: i64 = @intCast(@abs(y1 - y0));
    const sx_step: i64 = if (x1 >= x0) 1 else -1;
    const sy_step: i64 = if (y1 >= y0) 1 else -1;
    var err: i64 = dx - dy;
    while (true) {
        if (x0 >= 0 and y0 >= 0) {
            painter.put(@intCast(x0), @intCast(y0), color);
        }
        if (x0 == x1 and y0 == y1) break;
        const e2 = 2 * err;
        if (e2 > -dy) {
            err -= dy;
            x0 += sx_step;
        }
        if (e2 < dx) {
            err += dx;
            y0 += sy_step;
        }
    }
}

/// Fill a horizontal span at `(icx ± span_x, icy ± span_y)` — the scanline pair for
/// `fillCircle`. The row is `icy + span_y` (and `icy - span_y`); the x extent is `icx ± span_x`.
fn hSpan(painter: *PixelPainter, icx: i32, icy: i32, span_x: i32, span_y: i32, color: Rgba) void {
    // Upper row: icy - span_y
    // Lower row: icy + span_y
    const rows = [_]i32{ icy - span_y, icy + span_y };
    for (rows) |row| {
        if (row < 0) continue;
        const ry: u32 = @intCast(row);
        const lx: i32 = icx - span_x;
        const rx: i32 = icx + span_x;
        var col: i32 = lx;
        while (col <= rx) : (col += 1) {
            if (col >= 0) painter.put(@intCast(col), ry, color);
        }
    }
}

/// Plot the 8 symmetry points of a circle at centre `(icx, icy)`, offsets `(x, y)`.
fn circleOct(painter: *PixelPainter, icx: i32, icy: i32, x: i32, y: i32, color: Rgba) void {
    const pts = [8][2]i32{
        .{ icx + x, icy + y }, .{ icx - x, icy + y },
        .{ icx + x, icy - y }, .{ icx - x, icy - y },
        .{ icx + y, icy + x }, .{ icx - y, icy + x },
        .{ icx + y, icy - x }, .{ icx - y, icy - x },
    };
    for (pts) |pt| {
        if (pt[0] >= 0 and pt[1] >= 0) {
            painter.put(@intCast(pt[0]), @intCast(pt[1]), color);
        }
    }
}

/// Linear-gradient axis for `PixelPainter.gradientFill`.
pub const Gradient = enum { vertical, horizontal };

/// Linear-blend two `Rgba` colours per channel: returns `c0` at `i == 0` and approaches `c1` as `i → span`.
/// `span` is the total ramp length (rows/cols); `i` the current step. `span == 0`/`1` returns `c0`. Each
/// 8-bit channel is blended independently and re-packed — no premultiply (the surface is opaque 0x00RRGGBB).
pub fn lerpRgba(c0: Rgba, c1: Rgba, i: u32, span: u32) Rgba {
    if (span <= 1) return c0;
    const denom = span - 1; // so the last step (i == span-1) lands exactly on c1
    return ga.mixRgba(c0, c1, @min(i, denom), denom);
}

/// The session's `0x00RRGGBB` words as the bytes R, G, B, opaque-alpha of an `rgba8` surface (read as
/// little-endian words: `0xFFBBGGRR`). `dst` is `src` word for word; both host backends upload through it.
pub fn toRgbaWords(dst: []u32, src: []const u32) void {
    for (dst, src) |*d, s| d.* = 0xFF00_0000 | ((s & 0xFF) << 16) | (s & 0xFF00) | ((s >> 16) & 0xFF);
}

test "toRgbaWords swaps red and blue, keeps green, makes the word opaque" {
    const src = [_]u32{ 0x00112233, 0x00FF0000, 0x000000FF, 0 };
    var dst: [4]u32 = undefined;
    toRgbaWords(&dst, &src);
    try std.testing.expectEqualSlices(u32, &.{ 0xFF332211, 0xFF0000FF, 0xFFFF0000, 0xFF000000 }, &dst);
    // On a little-endian host the bytes are R, G, B, A.
    if (@import("builtin").cpu.arch.endian() == .little)
        try std.testing.expectEqualSlices(u8, &.{ 0x11, 0x22, 0x33, 0xFF }, std.mem.sliceAsBytes(dst[0..1]));
}

// ── Backend selection — theme-default + program-override, per-surface (arc S7) ─────────────────────

/// The two render backends a `PixelSurface` can drive a control through (rendering-projections.md §"The
/// native-widget arc", "Backend selection"). `.cell` rasterizes the control's cell `render` body to pixels
/// (the `CellAdapter` path — the terminal look, first-class); `.native` dispatches the control's optional
/// `paint` body (the self-rendered graphical widget). This is the EFFECTIVE backend a `BackendPolicy`
/// resolves to for a given theme. A paint-capable control has no per-instance opt-in: once `.native` is chosen
/// for the surface, its `paint` body runs, and `paintEngages` is just `theme.pixel != null`.
pub const Backend = enum { cell, native };

/// `BackendPolicy` — the per-surface render-backend selection (arc S7). It LAYERS two inputs:
///
///   1. **theme-default**: a pixel-capable theme (`Theme.pixel != null`) defaults to `.native`; a cell-only
///      theme (`pixel == null`) is ALWAYS `.cell` (it has no pixel metrics to paint with — a force-native
///      override on a cell theme can't manufacture them, so it still resolves `.cell`, falling back cleanly).
///   2. **program-override** (`override`): a program may force a backend for a surface independent of the
///      theme default — `.cell` to keep a terminal look on a native theme, or `.native` to request the
///      graphical look. The override NEVER beats the cell-theme veto (see #1): selection can't conjure
///      pixel metrics a theme doesn't carry.
///
/// Per-surface, never global (multi-window mixed-mode — the purity rule, rendering-projections.md). The
/// default policy (`.{}` — no override) reproduces the theme-default: native on a pixel theme, cell otherwise.
/// The policy picks the surface's MODE for every node at once; no control can opt out of a `.native` surface
/// (a paint-capable node on one always paints natively, see `Control.paintEngages`).
pub const BackendPolicy = struct {
    /// Program-override: `null` = follow the theme default; otherwise force this backend (subject to the
    /// cell-theme veto in `resolve`).
    override: ?Backend = null,

    /// Resolve the effective backend for `theme`. A cell-only theme (`pixel == null`) is ALWAYS `.cell`
    /// regardless of the override (no pixel metrics to paint with). Otherwise the override wins; absent an
    /// override, a pixel-capable theme defaults to `.native`.
    pub fn resolve(self: BackendPolicy, theme: *const core.Theme) Backend {
        if (theme.pixel == null) return .cell; // cell theme: no pixel metrics ⇒ cell, always (the veto)
        return self.override orelse .native; // pixel theme: override wins, else default native
    }
};

// ── paintControl — the Projection-2 dispatch (paint-if-present, else CellAdapter) ─────────────────

/// Render `root` into `ps` on the PIXEL backend, the dual-mode seam (rendering-projections.md §"The
/// native-widget arc"): if `root` implements the optional `paint` vtable it is drawn as a native widget
/// (via `PixelPainter`, clipped to its arranged pixel `rect`); otherwise it falls back to the existing
/// `CellAdapter` cell→pixel rasterization (`adapter` must already hold `root`'s rendered cells — the
/// caller renders the cell tree into `adapter.surface` first).
///
/// This is the PURE SEAM (arc S1): it applies no backend policy: a node paints natively only when it
/// `hasPaint()` AND its paint engages `theme` (`paintEngages`, a pixel-capable theme); otherwise its cells flush
/// (a paint-bodied node on a pixel-less theme is rasterized from its cells, never left blank). For the S7 LAYERED selection (theme-default +
/// per-surface program-override), call `paintControlPolicy` instead: it resolves a `BackendPolicy` to an
/// effective `Backend` first, so a force-cell surface (or a cell theme) flushes the adapter EVEN for a
/// paint-capable control. `theme` is the cell appearance theme (`PixelTheme` colors live on `ps`; `theme`
/// supplies the semantic tokens + `bevel(elevation)` an S2 paint body reads).
pub fn paintControl(
    root: *core.Control,
    ps: *PixelSurface,
    theme: *const core.Theme,
    adapter: *CellAdapter,
) void {
    if (root.hasPaint()) {
        // Native root: paint its frame, THEN descend the MIXED subtree (a native container's cell or
        // native children each render independently — `paintNode`). The PURE seam ignores the backend
        // policy entirely (S1 contract: no backend policy; a node paints iff `hasPaint()` and its paint engages), so the walk
        // runs in `.pure` mode — each node paints iff it `hasPaint()` and engages, else its cells rasterize per-region.
        // The root's own rect is the initial clip.
        paintNode(root, ps, theme, adapter, .pure, pixelRectOf(root.rect), pixelRectOf(root.rect), false);
    } else {
        // Fallback: the control rendered its cells into `adapter.surface`; rasterize them to pixels.
        // Whole-surface flush — byte-identical to the pre-recursion behaviour (the dual-mode invariant).
        adapter.flush();
    }
}

/// Convert a layout `Rect` (the arrange unit — PIXEL coords on the pixel backend) to a `PixelRect`.
fn pixelRectOf(r: core.Rect) PixelRect {
    return .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
}

/// How the recursive walk decides a node's backend. `.pure` is the S1 seam — paint iff `hasPaint()`,
/// and engages (`paintEngages`), with no backend policy (the no-policy `paintControl` entry). `.policy` resolves the S7
/// `BackendPolicy` against the theme per node (the `paintControlPolicy` entry); within a `.native`
/// surface this still defers to `hasPaint()`, but a force-cell/cell-theme surface never reaches the
/// recursion (it whole-flushes up front), so a `.policy` node here is always on a `.native` surface.
const Dispatch = union(enum) {
    pure,
    policy: BackendPolicy,

    /// Does `node` paint natively under this dispatch + theme? The node must `hasPaint()` AND its paint must
    /// engage (`paintEngages`): a node whose body would no-op (pixel-less theme) takes the cell branch, so its
    /// cells are flushed rather than left blank. `.policy` additionally needs the resolved backend `.native`.
    fn paintsNative(self: Dispatch, node: *const core.Control, theme: *const core.Theme) bool {
        if (!node.hasPaint() or !node.paintEngages(theme)) return false;
        return switch (self) {
            .pure => true,
            .policy => |p| p.resolve(theme) == .native,
        };
    }
};

/// The recursive mixed-subtree painter (the S1-gap closer flagged by S6/S9): walk the control tree
/// drawing each node through its resolved backend, interleaving native frames and cell rasterization
/// correctly. Invariants:
///
///   * **clip nesting** — every node is clipped to `clip` (its ancestor chain's intersected rects); a
///     child clips to `clip ∩ child.rect`, so a child can never paint outside its parent.
///   * **no double-flush** — a cell region is flushed by exactly the TOPMOST cell node covering it.
///     `ancestor_flushed` carries "an ancestor already rasterized my cells": a cell node with it set
///     SKIPS its own flush but still recurses, so a NATIVE descendant under a cell parent can overpaint
///     its pixels (native > cell > native composites). A native node paints only its OWN frame (not its
///     children's cells), so it clears the flag for its children — they flush/paint afresh.
///   * **dual-mode** — in the `.cell` backend (cell theme or force-cell surface) the backend resolves
///     `.cell` for EVERY node (policy is per-surface), so the root flushes the whole surface once and
///     no recursion runs: byte-identical to the legacy flat flush.
fn paintNode(
    node: *core.Control,
    ps: *PixelSurface,
    theme: *const core.Theme,
    adapter: *CellAdapter,
    dispatch: Dispatch,
    clip: PixelRect,
    outer: PixelRect,
    ancestor_flushed: bool,
) void {
    const node_clip = intersectRect(clip, pixelRectOf(node.rect));
    if (node_clip.w == 0 or node_clip.h == 0) return; // fully clipped away — nothing of this node shows
    const node_outer = intersectRect(outer, pixelRectOf(node.rect));
    // A theme scope (`VTable.scope_theme`) replaces the theme for this node's children; any other node passes it on.
    const scoped: ?core.Theme = if (node.vtable.scope_theme) |f| f(node, theme) else null;
    const child_theme: *const core.Theme = if (scoped) |*t| t else theme;

    if (dispatch.paintsNative(node, theme)) {
        // A set `style.bg` fills the node's rect before its paint body draws (the body engages: `paintsNative`
        // requires it). A cell node needs no prefill: its `render` already put the bg in its cells
        // (`Surface.fillDefaultBg`), and the flush below would overwrite one. Children get `theme` as given (never the node's styled one): no cascade; only a `scope_theme` node swaps it.
        if (node.style.bg) |bg| if (!node.vtable.paints_own_bg) ps.fillRect(node_clip, ps.theme.resolveCell(bg, true));
        // Native node: paint its OWN frame clipped to its rect, then descend. It painted no child cells,
        // so children start with ancestor_flushed = false (they rasterize/paint themselves).
        var painter = PixelPainter.initCut(ps, node_clip, node_outer);
        node.paint(&painter, node.rect, theme);
        // A CONTENT-OWNING paint leaf (List/TableView) drew its ENTIRE subtree itself — every row + the
        // selection/cursor feedback. Do NOT recurse into its children, or each row would be painted a
        // SECOND time at its arranged rect over the container's self-drawn rows (the metal "doubled-list"
        // bug). The children remain real controls for hit-test/semantics; only the paint recursion stops.
        if (node.paintsSubtree()) return;
        for (node.vtable.children(node)) |child| {
            // A semantic stub is a leaf only the projections walk: it renders nothing, so its rect must never flush cells.
            if (child.vtable == &core.semantic_stub_vtable) continue;
            paintNode(child, ps, child_theme, adapter, dispatch, node_clip, node_outer, false);
        }
    } else {
        // Cell node/subtree. Its cell `render` already painted this whole subtree's cells into
        // `adapter.surface` (the caller's up-front render). Flush THIS node's region unless an ancestor
        // already covered it — then recurse so any NATIVE descendant can overpaint its pixels.
        if (!ancestor_flushed) adapter.flushRegion(node_clip);
        for (node.vtable.children(node)) |child| {
            if (child.vtable == &core.semantic_stub_vtable) continue;
            paintNode(child, ps, child_theme, adapter, dispatch, node_clip, node_outer, true);
        }
    }
}

/// Intersect two pixel rects (saturating; empty result has w or h == 0).
pub fn intersectRect(a: PixelRect, b: PixelRect) PixelRect {
    const x0 = @max(a.x, b.x);
    const y0 = @max(a.y, b.y);
    const x1 = @min(a.x +| a.w, b.x +| b.w);
    const y1 = @min(a.y +| a.h, b.y +| b.h);
    if (x0 >= x1 or y0 >= y1) return .{ .x = x0, .y = y0, .w = 0, .h = 0 };
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

/// Render `root` into `ps` under an explicit S7 `BackendPolicy` — the LAYERED dual-mode dispatch
/// (rendering-projections.md §"The native-widget arc", "Backend selection"). Resolves `policy` against
/// `theme` to an effective `Backend`, then:
///
///   * `.native` AND `root.hasPaint()` ⇒ dispatch the control's `paint` body (the graphical widget). The
///     control's own `paintEngages` (`theme.pixel != null`) is the gate inside that body, already
///     true here because `.native` resolves only on a pixel-capable theme.
///   * otherwise ⇒ `adapter.flush()` (the CellAdapter rasterization — the first-class cell look). This is the
///     path a force-cell surface, a cell theme, OR a paintless control takes.
///
/// **Why this closes the gap the pure `paintControl` left:** `paintControl` paints whenever `hasPaint()`,
/// so a paint-capable control whose `paintEngages` is false (cell theme / opt-out) would no-op its `paint`
/// body AND skip the flush — drawing NOTHING. Routing the cell decision through the policy here flushes the
/// adapter for that control instead, so the cell render always lands. The dual-mode invariant (a cell theme
/// or a force-cell surface renders IDENTICALLY to the cell path) holds at the dispatch, not just per control.
///
/// The caller must have rendered `root`'s cell tree into `adapter.surface` BEFORE calling (same contract as
/// `paintControl`'s fallback) so the cell branch has cells to flush.
pub fn paintControlPolicy(
    root: *core.Control,
    ps: *PixelSurface,
    theme: *const core.Theme,
    adapter: *CellAdapter,
    policy: BackendPolicy,
) void {
    paintControlPolicyClipped(root, ps, theme, adapter, policy, null);
}

/// `paintControlPolicy` confined to `clip` (surface pixels; null = unclipped). The clip is the starting
/// clip of the recursion: a node outside it is skipped, every draw is cut to it, and a cell flush emits
/// only the cells overlapping it — so a caller that cleared `clip` to the background first and passes it
/// here gets, inside `clip`, the pixels a whole-surface paint would, and leaves every pixel outside it
/// untouched. That holds only when `clip` lies on the cell grid (`PixelSession` snaps its damage to it): a cell flush
/// emits whole cells, and one straddling the clip's edge would write outside it.
pub fn paintControlPolicyClipped(
    root: *core.Control,
    ps: *PixelSurface,
    theme: *const core.Theme,
    adapter: *CellAdapter,
    policy: BackendPolicy,
    clip: ?PixelRect,
) void {
    const backend = policy.resolve(theme);
    if (backend == .cell) {
        // Force-cell surface / cell theme: EVERY node resolves cell (the policy is per-surface), so the
        // whole tree is one cell flush — byte-identical to the legacy flat path (the dual-mode invariant).
        if (clip) |c| adapter.flushRegion(c) else adapter.flush();
        return;
    }
    // `.native` backend: recurse the MIXED subtree under the policy. The root's rect (cut to the clip) is
    // the initial clip; nothing above has flushed it yet (ancestor_flushed = false).
    const whole = pixelRectOf(root.rect);
    const start = if (clip) |c| intersectRect(whole, c) else whole;
    paintNode(root, ps, theme, adapter, .{ .policy = policy }, start, whole, false);
}

/// `paintControlPolicy` driving the SURFACE's own `backend_policy` field — the ergonomic entry point for a
/// program that set its backend choice on the surface once (rather than threading a policy per call). Equal
/// to `paintControlPolicy(root, ps, theme, adapter, ps.backend_policy)`.
pub fn paintSurface(
    root: *core.Control,
    ps: *PixelSurface,
    theme: *const core.Theme,
    adapter: *CellAdapter,
) void {
    paintControlPolicy(root, ps, theme, adapter, ps.backend_policy);
}

/// `paintSurface` confined to `clip` (see `paintControlPolicyClipped`).
pub fn paintSurfaceClipped(
    root: *core.Control,
    ps: *PixelSurface,
    theme: *const core.Theme,
    adapter: *CellAdapter,
    clip: PixelRect,
) void {
    paintControlPolicyClipped(root, ps, theme, adapter, ps.backend_policy, clip);
}

// ── CellAdapter ─────────────────────────────────────────────────────────────────────────────────

/// `CellAdapter` — bridge between the existing control `render(*Surface)` vtable and a
/// `PixelSurface`. Initialize one, pass `&adapter.surface` to `control.render()`, then call
/// `flush()` to rasterize each cell into the pixel buffer.
///
/// Coordinates: cell `(cx, cy)` maps to pixel `(cx * cell_w, cy * cell_h)` where `cell_w` and
/// `cell_h` come from the surface's bitmap face (`PixelSurface.cellFont`: `metrics` when it is a bitmap, else
/// `cell_metrics`; an atlas face has no cell glyphs). The cell `Surface` is sized to tile the pixel surface
/// (ceiling division so a partial last row/col still has a cell slot).
///
/// This is the zero-change-to-controls approach: no new render vtable, no second render body
/// per control. Cost: a cell→pixel transcription per glyph at `flush()` — fine for a fixed
/// bitmap font. Proportional text with advance widths requires a control's own `paint` body
/// (rendering-projections.md §2 "Self-rendered pixel").
pub const CellAdapter = struct {
    ps: *PixelSurface,
    surface: core.Surface,

    /// Initialize a `CellAdapter` targeting `ps`. Allocates the cell buffer (sized to tile the
    /// pixel surface: ceiling `ps.width / cell_w` cols, `ps.height / cell_h` rows).
    ///
    /// **Coordinate contract:** use the **cell `LayoutContext`** (`core.layout.cell`) when
    /// measuring + arranging the control tree. Cell coordinates from `arrange()` are then cell
    /// coordinates, and `flush()` maps cell `(cx, cy)` → pixel `(cx * cell_w, cy * cell_h)`.
    /// This is the same coordinate space as `framebuffer.present()` — the CellAdapter is a
    /// buffered version of that path.
    ///
    /// The pixel `LayoutContext` (`layoutContext(metrics)`) produces PIXEL-unit desired sizes
    /// and is intended for a future per-control pixel render vtable (rendering-projections.md §2).
    /// It is NOT compatible with `CellAdapter` (pixel positions written to a cell Surface at
    /// cell-stride offsets would alias). Use `drawTextPixel`/`fillRect`/`blit` directly if you
    /// need pixel-coordinate drawing today.
    pub fn init(alloc: std.mem.Allocator, ps: *PixelSurface) !CellAdapter {
        const font = ps.cellFont();
        // A zero-size cell cannot tile (a division by it); clamp so the grid stays well formed.
        const cw = @max(@as(u32, font.cellW()), 1);
        const ch = @max(@as(u32, font.cellH()), 1);
        // Ceiling division: a partial last cell still needs a cell slot.
        const cols: u16 = @intCast(@min(@divCeil(ps.width, cw), std.math.maxInt(u16)));
        const rows: u16 = @intCast(@min(@divCeil(ps.height, ch), std.math.maxInt(u16)));
        const s = try core.Surface.init(alloc, cols, rows);
        return .{ .ps = ps, .surface = s };
    }

    /// Set the vertical scroll origin of BOTH the pixel buffer (`ps.origin_y`) and the cell grid
    /// (`surface.origin_y`, in rows) so they cannot disagree. The grid is indivisible, so `px` is snapped
    /// DOWN to a multiple of the cell height; the origin actually set is returned.
    pub fn setOriginY(self: *CellAdapter, px: u32) u32 {
        const ch: u32 = @max(@as(u32, self.ps.cellFont().cellH()), 1);
        const rows: u32 = @min(px / ch, std.math.maxInt(u16));
        self.surface.origin_y = @intCast(rows);
        self.ps.origin_y = rows * ch;
        return self.ps.origin_y;
    }

    pub fn deinit(self: *CellAdapter, alloc: std.mem.Allocator) void {
        self.surface.deinit(alloc);
    }

    /// Flush the cell buffer to the pixel surface. Call AFTER `control.render(&adapter.surface)`.
    ///
    /// Cell `(cx, cy)` maps to pixel origin `(cx * cell_w, cy * cell_h)` where `cell_w` and
    /// `cell_h` come from the bitmap face (`PixelSurface.cellFont`). The glyph blit rasterizes the glyph into
    /// a `cell_w × cell_h` pixel block from that origin, painting both lit and background pixels.
    pub fn flush(self: *CellAdapter) void {
        // The whole-surface flush is `flushRegion` over the surface's full pixel extent. Keeping it a
        // thin wrapper means the recursive mixed-subtree dispatch (`paintNode`) and the flat fallback
        // share ONE rasterizer — a fully-cell tree flushed via `flushRegion` is byte-identical to this
        // (the dual-mode invariant): the region just spans every cell.
        self.flushRegion(.{ .x = 0, .y = 0, .w = self.ps.width, .h = self.ps.height });
    }

    /// Flush ONLY the cells whose pixel cell-block intersects `region` (surface-absolute pixel coords)
    /// — the cell-subtree rasterizer for the mixed native/cell recursion (`paintNode`). A cell-only
    /// node/subtree under a native parent has already rendered its cells into `surface` (the caller's
    /// up-front `root.render(&adapter.surface)`); this paints exactly the cells covering that node's
    /// arranged pixel rect into the pixel buffer, leaving the rest for siblings/native nodes.
    ///
    /// Cell granularity: a cell whose `cell_w × cell_h` block overlaps `region` at all is emitted whole
    /// (the adapter is a cell grid — it cannot paint a partial glyph). `region` is therefore snapped
    /// OUTWARD to cell boundaries. The glyph blit clips each block to the surface, never `region`, so a
    /// glyph at the edge still draws fully — acceptable because arrange places a control's cells inside
    /// its own rect, and abutting siblings tile the same grid (no overlap to corrupt).
    pub fn flushRegion(self: *CellAdapter, region: PixelRect) void {
        const ps = self.ps;
        const font = ps.cellFont();
        const cw = @max(@as(u32, font.cellW()), 1);
        const ch_px = @max(@as(u32, font.cellH()), 1);
        if (region.w == 0 or region.h == 0) return;
        // Snap the pixel region to the covering cell range (outward): first cell = floor(start/size),
        // last cell = ceil(end/size). Half-open in cells.
        const rx1 = region.x +| region.w;
        const ry1 = region.y +| region.h;
        // origin_y fold (band rendering): `self.surface` folds absolute cell rows via its OWN
        // `surface.origin_y` (= ps.origin_y/ch_px, set by the ScrollViewer), so `at(cx, absolute_cy)`
        // reads the band-local cell; the WRITE is folded to `ps` buffer rows below. Bound the cell-row
        // scan to the band's absolute window so a full-child region does NOT iterate O(child_h) — it
        // touches only the ≈viewport rows actually present. When origin_y == 0 (the common path) the band
        // window is `[0, ceil(height/ch_px)) == [0, surface.h)`, so this is byte-identical to the legacy
        // scan (`cy_hi` was clamped to `surface.h`).
        const band_cy_lo = ps.origin_y / ch_px;
        const band_cy_hi = (ps.origin_y +| ps.height +| (ch_px - 1)) / ch_px; // ceil((origin+height)/ch)
        // 01M0WYPJQ: the outward snap above decides which cells to CONSULT; it must never decide how many
        // PIXELS get painted. Every write below is clipped back to `region`, or a node whose rect is not a
        // whole multiple of the cell size repaints up to (cell-1) pixels OUTSIDE itself, over whatever the
        // paint order put there. Metal-found on the 1000HA: progman's non-cell-aligned TabControl region
        // (h=548, cell_h=16) spilled 16-(548%16)=12 rows over the bottom-docked StatusBar, erasing the
        // bar's own frame edges and the top of every glyph ("Tab: switch" read "lab. switch").
        const reg_x1 = region.x +| region.w;
        const reg_y1 = region.y +| region.h;
        const cx_lo: u16 = @intCast(@min(region.x / cw, std.math.maxInt(u16)));
        const cy_lo: u16 = @intCast(@min(@max(region.y / ch_px, band_cy_lo), std.math.maxInt(u16)));
        const cx_hi: u16 = @intCast(@min(@divCeil(rx1, cw), self.surface.w));
        const cy_hi: u16 = @intCast(@min(@divCeil(ry1, ch_px), band_cy_hi));
        var cy: u16 = cy_lo;
        while (cy < cy_hi) : (cy += 1) {
            const py = @as(u32, cy) * ch_px; // absolute pixel row of this cell's top
            const ty = py -% ps.origin_y; // fold to the ps buffer band row
            if (ty >= ps.height) continue; // above/below the band ⇒ nothing of this cell shows
            var cx: u16 = cx_lo;
            while (cx < cx_hi) : (cx += 1) {
                const cell = self.surface.at(cx, cy);
                const px = @as(u32, cx) * cw;
                if (px >= ps.width) continue;
                const bg = ps.theme.resolveCell(cell.bg, true);
                // Clip this cell's WRITE to `region` (see the note above the snap).
                if (px >= reg_x1 or py >= reg_y1) continue;
                const cell_x1 = @min(px +| cw, reg_x1);
                const cell_y1 = @min(py +| ch_px, reg_y1);
                if (px < region.x or py < region.y) {
                    // Straddles the region's TOP/LEFT edge: the glyph belongs to the cell's own origin,
                    // which lies outside this region, so painting it here would draw a neighbour's cell.
                    // Paint only the in-region background — never the glyph.
                    const ix = @max(px, region.x);
                    const iy = @max(py, region.y);
                    ps.fillRect(.{ .x = ix, .y = iy, .w = cell_x1 -| ix, .h = cell_y1 -| iy }, bg);
                    continue;
                }
                const clip_w = cell_x1 -| px;
                const clip_h = cell_y1 -| py;
                if (cell.cont) {
                    // Wide-glyph continuation cell: the glyph was drawn by the primary (left) cell's
                    // glyph blit (which draws exactly cell_w pixels wide). Paint background here so
                    // no prior-frame bytes leak through — mirrors framebuffer.present's all-zero-row path
                    // for cont cells. fillRect folds `origin_y` + clips to the surface (absolute `py`).
                    ps.fillRect(.{ .x = px, .y = py, .w = clip_w, .h = clip_h }, bg);
                    if (cell.underline and clip_h == ch_px) ps.fillRect(.{ .x = px, .y = py + clip_h - 1, .w = clip_w, .h = 1 }, ps.theme.resolveCell(cell.fg, false));
                    continue;
                }
                // Resolve cell colors through the pixel theme (bridges ANSI enum → truecolor)
                const fg = ps.theme.resolveCell(cell.fg, false);
                // Decode the first codepoint from the cluster
                const glyph_bytes = cell.glyph();
                const cp = unicode.firstCodepoint(glyph_bytes);
                const avail_w = @min(clip_w, ps.width - px);
                // The blit writes directly to ps.pixels (bypassing put), so hand it the ALREADY-folded
                // band row `ty` and the band-relative height budget.
                const avail_h = @min(clip_h, ps.height - ty);
                bitmapGlyphDraw(ps.pixels, ps.pitch, px, ty, avail_w, avail_h, cp, fg, bg, font);
                if (cell.underline and clip_h == ch_px) ps.fillRect(.{ .x = px, .y = py + clip_h - 1, .w = avail_w, .h = 1 }, fg);
            }
        }
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────────
const theme_presets = @import("../core/theme.zig");

test "pixelThemeFrom: a NON-default theme resolves to ITS palette, not the default's" {
    // The comptime block above pins `pixelThemeFrom(theme.default)` against `default_pixel_theme`; that
    // is the only theme it can reach. The case that matters for the C ABI host-embed seam (c-abi.md §9c)
    // is a DIFFERENT theme — if the derivation ignored its argument, `light` would come back as the
    // black/green hacker identity and a host would paint the wrong program. POSITIVE: light's white
    // field / black ink resolve to the palette's white and black. NEGATIVE (the paired half that makes
    // the positive mean something): they DIFFER from default's, so a stubbed-out derivation fails here.
    const light = pixelThemeFrom(&theme_presets.light);
    try std.testing.expectEqual(@as(Rgba, 0xAAAAAA), light.bg); // .white → palette index 7
    try std.testing.expectEqual(@as(Rgba, 0x000000), light.fg); // .black → palette index 0
    try std.testing.expectEqual(@as(Rgba, 0x0000AA), light.accent); // .blue  → palette index 4
    try std.testing.expect(light.bg != default_pixel_theme.bg); // …and it is NOT the default's black field
    try std.testing.expect(light.fg != default_pixel_theme.fg);

    // `bg` is the one field resolved with `is_bg = true`: a theme naming `.default` as its background
    // takes the BACKGROUND half of the `.default` split (index 0, black), while a `.default` foreground
    // takes index 7. Without the split both would land on the same color and a `.default`/`.default`
    // theme would render invisible text.
    var both_default = theme_presets.default;
    both_default.bg = .default;
    both_default.fg = .default;
    const bd = pixelThemeFrom(&both_default);
    try std.testing.expectEqual(@as(Rgba, 0x000000), bd.bg);
    try std.testing.expectEqual(@as(Rgba, 0xAAAAAA), bd.fg);
    try std.testing.expect(bd.bg != bd.fg);
}

// ── origin_y — the pixel scroll-origin primitive (rendering-projections.md) ─────────────────────────

test "PixelSurface.origin_y: put/get fold absolute rows into the band; out-of-band clipped" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4); // band buffer = 4 rows
    defer ps.deinit(std.testing.allocator);
    ps.origin_y = 10; // band covers absolute rows [10, 14)
    ps.put(1, 10, 0xAA); // absolute row 10 → buffer row 0
    ps.put(2, 13, 0xBB); // absolute row 13 → buffer row 3
    ps.put(3, 9, 0xCC); // above the band → clipped (no-op)
    ps.put(3, 14, 0xDD); // below the band → clipped (no-op)
    // get applies the SAME fold.
    try std.testing.expectEqual(@as(Rgba, 0xAA), ps.get(1, 10));
    try std.testing.expectEqual(@as(Rgba, 0xBB), ps.get(2, 13));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 9)); // never written (clipped)
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 14));
    // Raw buffer: the folded rows landed at buffer rows 0 and 3.
    try std.testing.expectEqual(@as(Rgba, 0xAA), ps.pixels[0 * ps.pitch + 1]);
    try std.testing.expectEqual(@as(Rgba, 0xBB), ps.pixels[3 * ps.pitch + 2]);
}

test "PixelSurface.origin_y: fillRect folds and per-pixel-clips a rect straddling the band top" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    ps.origin_y = 8; // band = absolute rows [8, 12)
    // A rect over absolute rows 6..9 straddles the band top: only rows 8,9 are visible → buffer rows 0,1.
    ps.fillRect(.{ .x = 0, .y = 6, .w = 4, .h = 4 }, 0x77);
    try std.testing.expectEqual(@as(Rgba, 0x77), ps.pixels[0 * ps.pitch + 0]); // abs row 8 → buffer 0
    try std.testing.expectEqual(@as(Rgba, 0x77), ps.pixels[1 * ps.pitch + 0]); // abs row 9 → buffer 1
    try std.testing.expectEqual(@as(Rgba, 0), ps.pixels[2 * ps.pitch + 0]); // abs row 10 not in the rect
    // Absolute rows 6,7 (above the band) were dropped with NO OOB write — the buffer above stayed intact.
}

test "PixelSurface.origin_y: drawTextPixel folds a line to the band; a straddling-top line is skipped" {
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps.deinit(std.testing.allocator); // font8x8 metrics ⇒ line_height 8
    ps.origin_y = 8; // band covers absolute rows [8, 24) → buffer [0, 16)
    // A line whose TOP is above the band (absolute row 4 < origin 8) is skipped whole (the fixed-cell
    // the bitmap blit can't start mid-glyph) — the buffer stays untouched (and no OOB write occurs).
    ps.drawTextPixel(0, 4, 16, 24, "A", 0xFFFFFF, 0x111111);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0), p);
    // A line AT the band origin folds to buffer row 0 — its glyph cell rasterizes there (bg fills the cell).
    ps.drawTextPixel(0, 8, 16, 24, "A", 0xFFFFFF, 0x111111);
    var any: bool = false;
    for (0..8) |col| {
        if (ps.pixels[0 * ps.pitch + col] != 0) any = true;
    }
    try std.testing.expect(any); // the 'A' cell landed at the band top (folded from absolute row 8)
}

test "PixelSurface.origin_y: CellAdapter.flushRegion folds cell rows into the band" {
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16); // band buffer 16 tall (2 cell rows)
    defer ps.deinit(std.testing.allocator);
    ps.origin_y = 8; // absolute pixel origin (cell row 1, cell_h = 8)
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    adapter.surface.origin_y = 1; // cell-row origin (== ps.origin_y / cell_h) — the two folds must agree
    // Store an 'A' at ABSOLUTE cell (0,1); the cell surface folds it to band cell row 0.
    adapter.surface.putCluster(0, 1, "A", 1, .white, .black);
    adapter.flushRegion(.{ .x = 0, .y = 0, .w = 16, .h = 16 });
    // The glyph ink landed in the band's TOP cell (buffer pixel rows [0,8)) — folded from cell row 1.
    const ink = default_pixel_theme.resolveCell(.white, false); // the 'A' foreground through the theme
    var any: bool = false;
    for (0..8) |row| for (0..8) |col| {
        if (ps.pixels[row * ps.pitch + col] == ink) any = true;
    };
    try std.testing.expect(any);
    // The band's SECOND cell (buffer rows [8,16), absolute cell row 2) is untouched — nothing was stored there.
    for (8..16) |row| for (0..8) |col| {
        try std.testing.expectEqual(@as(Rgba, 0), ps.pixels[row * ps.pitch + col]);
    };
}

test "fillRect: fills the rect, clips to surface bounds, no OOB write" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);

    // Fill a 4×2 rect at (2, 3) with red
    ps.fillRect(.{ .x = 2, .y = 3, .w = 4, .h = 2 }, 0xFF0000);
    // Inside the rect
    try std.testing.expectEqual(@as(Rgba, 0xFF0000), ps.get(2, 3));
    try std.testing.expectEqual(@as(Rgba, 0xFF0000), ps.get(5, 3)); // x=5: last column (2+4-1=5)
    try std.testing.expectEqual(@as(Rgba, 0xFF0000), ps.get(2, 4));
    try std.testing.expectEqual(@as(Rgba, 0xFF0000), ps.get(5, 4));
    // Outside: above the rect
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 2));
    // Outside: one column past the right edge
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(6, 3));
    // Outside: below the rect
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 5));
}

test "fillRect: clips when the rect extends past the surface edge" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);

    // Rect wider/taller than the surface — must clip, not write past bounds
    ps.fillRect(.{ .x = 2, .y = 2, .w = 10, .h = 10 }, 0x00FF00);
    try std.testing.expectEqual(@as(Rgba, 0x00FF00), ps.get(2, 2));
    try std.testing.expectEqual(@as(Rgba, 0x00FF00), ps.get(3, 3)); // last valid pixel
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0)); // outside the rect, untouched
}

test "fillRect: a zero-extent rect writes nothing" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    ps.fillRect(.{ .x = 1, .y = 1, .w = 0, .h = 2 }, 0xFF0000);
    ps.fillRect(.{ .x = 1, .y = 1, .w = 2, .h = 0 }, 0xFF0000);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0), p);
}

test "fillRect: saturating bounds — a rect at u32 max doesn't wrap" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    // x=3, w=maxInt(u32) — x+w saturates, clamped to surface width (4), so only col 3 written
    ps.fillRect(.{ .x = 3, .y = 0, .w = std.math.maxInt(u32), .h = 1 }, 0x0000FF);
    try std.testing.expectEqual(@as(Rgba, 0x0000FF), ps.get(3, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0)); // untouched
}

test "blit: copies a source buffer into the destination, clipped correctly" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 4);
    defer ps.deinit(std.testing.allocator);

    // 3×2 source (pitch=3)
    const src = [_]u32{
        0xAA0000, 0xAA0000, 0xAA0000,
        0xBB0000, 0xBB0000, 0xBB0000,
    };
    ps.blit(2, 1, &src, 3, 2, 3);

    try std.testing.expectEqual(@as(Rgba, 0xAA0000), ps.get(2, 1));
    try std.testing.expectEqual(@as(Rgba, 0xAA0000), ps.get(4, 1)); // x=2+2
    try std.testing.expectEqual(@as(Rgba, 0xBB0000), ps.get(2, 2));
    // Untouched: row 0 and column 5+
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(5, 1));
}

test "blit: clips when source would extend past destination edge" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);

    // 6×1 source at (2, 0) — only first 2 columns fit (surface width 4 - dx 2 = 2)
    const src = [_]u32{ 0x111111, 0x222222, 0x333333, 0x444444, 0x555555, 0x666666 };
    ps.blit(2, 0, &src, 6, 1, 6);
    try std.testing.expectEqual(@as(Rgba, 0x111111), ps.get(2, 0));
    try std.testing.expectEqual(@as(Rgba, 0x222222), ps.get(3, 0));
    // Columns 0..1 untouched
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(1, 0));
}

test "blit: out-of-bounds origin is a no-op" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    const src: [4]u32 = @splat(0xDEADBEEF);
    ps.blit(4, 0, &src, 1, 1, 1); // dx == width → skip
    ps.blit(0, 4, &src, 1, 1, 1); // dy == height → skip
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0), p);
}

test "put/get: single pixel write + read, out-of-bounds is a no-op" {
    var ps = try PixelSurface.init(std.testing.allocator, 2, 2);
    defer ps.deinit(std.testing.allocator);
    ps.put(1, 1, 0xCAFEBA);
    try std.testing.expectEqual(@as(Rgba, 0xCAFEBA), ps.get(1, 1));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0)); // untouched
    // OOB writes must not crash
    ps.put(2, 0, 0xDEAD);
    ps.put(0, 2, 0xDEAD);
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0)); // still untouched
}

test "drawTextPixel: paints glyphs at the expected pixel columns" {
    // 24×8 surface fits 3 glyphs of font8x8 (8px × 3 = 24)
    var ps = try PixelSurface.init(std.testing.allocator, 24, 8);
    defer ps.deinit(std.testing.allocator);

    const green: Rgba = 0x00AA00;
    const black: Rgba = 0x000000;
    // Draw "AB" at (0, 0); each glyph 8 px wide
    ps.drawTextPixel(0, 0, 24, 8, "AB", green, black);

    // 'A' (0x41) row 0 = 0x30 (MSB-first): bit 2 and bit 3 from the left are set → cols 2 and 3
    // (bit 7 = col 0, bit 6 = col 1, bit 5 = col 2, bit 4 = col 3)
    // 0x30 = 0b00110000: bit 5 (col 2) and bit 4 (col 3) set → pixel cols 2 and 3 are green
    try std.testing.expectEqual(green, ps.get(2, 0)); // 'A' col 2 (bit 5 of 0x30)
    try std.testing.expectEqual(green, ps.get(3, 0)); // 'A' col 3 (bit 4 of 0x30)
    try std.testing.expectEqual(black, ps.get(0, 0)); // 'A' col 0 = background (bit 7 unset)
    // 'B' starts at pixel col 8 — its row 0 = 0xFC = 0b11111100: cols 0..5 lit
    try std.testing.expectEqual(green, ps.get(8, 0)); // 'B' col 0 = lit (bit 7 set in 0xFC)
}

test "drawTextPixel / drawTextPixelLead / flush: an invalid sequence draws as '?', not as its decoded value" {
    // "\xc1\x81" is an overlong 'A': a lax decoder draws 'A'; the strict one draws '?'.
    const bad = "\xc1\x81";
    var want = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer want.deinit(std.testing.allocator);
    var got = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer got.deinit(std.testing.allocator);
    var a_ref = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer a_ref.deinit(std.testing.allocator);
    a_ref.drawTextPixel(0, 0, 8, 8, "A", 0xFFFFFF, 0x000000);
    want.drawTextPixel(0, 0, 8, 8, "?", 0xFFFFFF, 0x000000);
    try std.testing.expect(!std.mem.eql(Rgba, want.pixels, a_ref.pixels));

    got.drawTextPixel(0, 0, 8, 8, bad, 0xFFFFFF, 0x000000);
    try std.testing.expectEqualSlices(Rgba, want.pixels, got.pixels);

    @memset(got.pixels, 0);
    got.drawTextPixelLead(0, 0, .{ .x = 0, .y = 0, .w = 8, .h = 8 }, bad, 0xFFFFFF, 0x000000);
    try std.testing.expectEqualSlices(Rgba, want.pixels, got.pixels);

    // The cell-flush path decodes the cluster's first code point too.
    @memset(got.pixels, 0);
    got.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &got);
    defer adapter.deinit(std.testing.allocator);
    adapter.surface.putCluster(0, 0, bad, 1, .default, .default);
    adapter.flush();
    var ref2 = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ref2.deinit(std.testing.allocator);
    ref2.theme = &default_pixel_theme;
    var adapter2 = try CellAdapter.init(std.testing.allocator, &ref2);
    defer adapter2.deinit(std.testing.allocator);
    adapter2.surface.putCluster(0, 0, "?", 1, .default, .default);
    adapter2.flush();
    try std.testing.expectEqualSlices(Rgba, ref2.pixels, got.pixels);
}

test "drawTextPixel: clips at clip_x1" {
    // Surface 8×8; draw '─' (row 3 = 0xFF) with clip_x1=4 → only cols 0..3 written
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    ps.drawTextPixel(0, 0, 4, 8, "─", 0xFFFFFF, 0x000000);
    // Columns 0..3 on row 3 should be white (the '─' mid-line)
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(0, 3));
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(3, 3));
    // Columns 4..7 must be 0 (unwritten — past the clip, the surface was zeroed at init)
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(4, 3));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(7, 3));
}

test "CellAdapter: flush rasterizes a cell surface into the pixel buffer" {
    // 16×8 pixel surface = 2×1 cell grid at 8×8
    var ps = try PixelSurface.init(std.testing.allocator, 16, 8);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    // Render a red '─' into cell (0, 0); blank space in cell (1, 0)
    adapter.surface.putCluster(0, 0, "─", 1, .red, .default);
    adapter.flush();

    // '─' row 3 = 0xFF → all 8 columns at y=3 are red (ANSI red = 0xAA0000)
    const red = default_palette[paletteIndex(.red, false)]; // 0xAA0000
    var x: u32 = 0;
    while (x < 8) : (x += 1) {
        try std.testing.expectEqual(red, ps.get(x, 3)); // cell 0, row 3
    }
    // '─' row 0 = 0x00 → background (black) on row 0
    x = 0;
    while (x < 8) : (x += 1) {
        try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(x, 0));
    }
    // Cell 1 (x=8..15): blank ' ' → all background (black)
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(8, 0));
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(15, 7));
}

test "CellAdapter.flushRegion: a NON-cell-aligned region never writes outside itself" {
    // METAL-FOUND on the 1000HA. `flushRegion` snaps the pixel region OUTWARD to whole cells to decide
    // which cells to CONSULT -- correct -- but used to paint each cell in FULL, so a region whose height
    // is not a multiple of cell_h repainted up to (cell_h - 1) rows BELOW itself. In progman that was the
    // TabControl's fill region (h=548, cell_h=16) spilling 16-(548%16)=12 rows over the bottom-docked
    // StatusBar -- erasing the bar's own frame edges and the top of every glyph, so "Tab: switch" read
    // "lab. switch". The paint order made the fill child land last, so the bar always lost.
    //
    // The contract: the cell snap chooses cells, `region` bounds the PIXELS.
    var ps = try PixelSurface.init(std.testing.allocator, 16, 32); // 2x4 cells at 8x8
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    // Every cell carries a FULL-BLOCK glyph, so any cell that paints writes non-background pixels --
    // a blank cell surface would make this pass vacuously (rule 5: the probe must be able to fail).
    var cy: u16 = 0;
    while (cy < adapter.surface.h) : (cy += 1) {
        var cx: u16 = 0;
        while (cx < adapter.surface.w) : (cx += 1) adapter.surface.putCluster(cx, cy, "█", 1, .red, .default);
    }

    // Paint a SENTINEL below the region: this stands in for the status bar's pixels.
    const sentinel: Rgba = 0x00FF00;
    var x: u32 = 0;
    while (x < 16) : (x += 1) {
        var y: u32 = 20;
        while (y < 32) : (y += 1) ps.put(x, y, sentinel);
    }

    // Region height 20 is NOT a multiple of cell_h (8): it ends mid-cell-row-2 (rows 16..23).
    adapter.flushRegion(.{ .x = 0, .y = 0, .w = 16, .h = 20 });

    // Rows 0..19 belong to the region and may be painted.
    try std.testing.expect(ps.get(0, 19) != sentinel); // the partial cell row DID paint its in-region part

    // Rows 20..31 are OUTSIDE the region: the sentinel must survive untouched. Before the fix, cell row 2
    // painted rows 16..23 in full and clobbered 20..23.
    var y: u32 = 20;
    while (y < 32) : (y += 1) {
        x = 0;
        while (x < 16) : (x += 1) try std.testing.expectEqual(sentinel, ps.get(x, y));
    }
}

test "CellAdapter.flushRegion: a region starting mid-cell never writes ABOVE itself" {
    // The same outward snap applies at the TOP edge (cy_lo = floor), so a region whose origin is not
    // cell-aligned could repaint rows above itself. Paired with the test above so neither edge is
    // covered only in one direction.
    var ps = try PixelSurface.init(std.testing.allocator, 16, 32);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    var cy: u16 = 0;
    while (cy < adapter.surface.h) : (cy += 1) {
        var cx: u16 = 0;
        while (cx < adapter.surface.w) : (cx += 1) adapter.surface.putCluster(cx, cy, "█", 1, .red, .default);
    }

    const sentinel: Rgba = 0x0000FF;
    var x: u32 = 0;
    while (x < 16) : (x += 1) {
        var y: u32 = 0;
        while (y < 12) : (y += 1) ps.put(x, y, sentinel);
    }

    adapter.flushRegion(.{ .x = 0, .y = 12, .w = 16, .h = 20 }); // starts mid cell row 1 (rows 8..15)

    var y: u32 = 0;
    while (y < 12) : (y += 1) {
        x = 0;
        while (x < 16) : (x += 1) try std.testing.expectEqual(sentinel, ps.get(x, y));
    }
}

test "CellAdapter + Border + TextBlock: pixel render of a framed label (cell layout)" {
    // End-to-end path: measure with the CELL LayoutContext → arrange → render → flush → pixel.
    // CellAdapter uses cell coordinates; flush maps cell (cx,cy) → pixel (cx*8, cy*8).
    const ctrls = @import("../controls/controls.zig");
    const deco = @import("../controls/decorators/decorators.zig");
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    var label = ctrls.TextBlock.init("hi");
    var bd = deco.Border.init(&label.control);

    // Cell LayoutContext: "hi" = 2 cols, border = 1 cell inset each side ⇒ 4 wide × 3 tall cells
    const desired = bd.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try std.testing.expectEqual(@as(u16, 4), desired.w); // 2 text + 2 border
    try std.testing.expectEqual(@as(u16, 3), desired.h); // 1 text + 2 border
    bd.control.arrange(.{ .x = 0, .y = 0, .w = desired.w, .h = desired.h });

    // Pixel surface: 4 cells × 8px = 32px wide, 3 cells × 8px = 24px tall
    var ps = try PixelSurface.init(std.testing.allocator, 32, 24);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    bd.control.render(&adapter.surface);
    adapter.flush();

    // Border top-left corner '┌' at cell (0,0) → pixel (0,0).
    // '┌' glyph: rows 0–2 = 0x00; row 3 = 0x1F = 0b00011111 → cols 3..7 lit (green border).
    const green = default_pixel_theme.border; // 0x00AA00
    // pixel (3, 3): glyph col 3 (bit 4 of 0x1F set) at pixel row 3 of cell (0,0)
    try std.testing.expectEqual(green, ps.get(3, 3)); // '┌' join pixel

    // '┌' row 0 = 0x00 → all background (black) at pixel row 0 of the cell
    const black: Rgba = 0x000000;
    try std.testing.expectEqual(black, ps.get(0, 0));
    try std.testing.expectEqual(black, ps.get(7, 0));

    // Text 'h' is at cell (1, 1) → pixel origin (8, 8).
    // 'h' row 0 = 0xE0 = 0b11100000: cols 0, 1, 2 lit (bits 7,6,5 set) → pixels (8,8),(9,8),(10,8) = fg.
    const fg_color = default_pixel_theme.fg; // 0x00AA00 (green — theme fg resolves via resolveCell(.green, false))
    try std.testing.expectEqual(fg_color, ps.get(8, 8)); // 'h' col 0 of row 0 = lit
    try std.testing.expectEqual(fg_color, ps.get(9, 8)); // 'h' col 1 of row 0 = lit
    try std.testing.expectEqual(fg_color, ps.get(10, 8)); // 'h' col 2 of row 0 = lit
    // 'h' col 3 of row 0: 0xE0 = 0b11100000, bit 4 (col 3 from MSB) = 0 → background
    try std.testing.expectEqual(black, ps.get(11, 8)); // 'h' col 3 of row 0 = background
}

test "CellAdapter present path: a StackPanel scene (the prismdemo -w tree) rasterizes to pixels" {
    // The M1-A windowed PIXEL present, host-exercised: the same tree shape prismdemo's `-w` builds —
    // a StackPanel of (TextBlock, Checkbox) inside a Border — laid out on a CELL LayoutContext, rendered
    // into a CellAdapter-backed cell surface, then flushed into a truecolor PixelSurface. Asserts the
    // border frame + the label glyphs land where the cell layout puts them (the convergence the Enix
    // present relies on). This is the present path prismdemo `-Dpixel` drives via `presentPixel`.
    const ctrls = @import("../controls/controls.zig");
    const deco = @import("../controls/decorators/decorators.zig");
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();

    var title = ctrls.TextBlock.init("hi");
    var chk = ctrls.Checkbox.init("ok", true);
    var kids = [_]*core.Control{ &title.control, &chk.control };
    var panel = ctrls.StackPanel.init(&kids);
    var frame = deco.Border.init(&panel.control);

    // Cell layout: StackPanel stacks 2 rows; "hi"=2, "[x] ok"=6 wide ⇒ content 6×2, +border ⇒ 8×4 cells.
    const desired = frame.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    frame.control.arrange(.{ .x = 0, .y = 0, .w = desired.w, .h = desired.h });

    // Pixel surface tiles the cell grid at 8px/cell.
    const pw: u32 = @as(u32, desired.w) * 8;
    const ph: u32 = @as(u32, desired.h) * 8;
    var ps = try PixelSurface.init(std.testing.allocator, pw, ph);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    frame.control.render(&adapter.surface);
    adapter.flush();

    // Border top-left '┌' at cell (0,0): row 3 = 0x1F → cols 3..7 lit (border green). Pixel (3,3) lit.
    const green = default_pixel_theme.border; // 0x00AA00
    try std.testing.expectEqual(green, ps.get(3, 3));
    // Cell (0,0) row 0 is all background (the '┌' glyph's top rows are blank).
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(0, 0));
    // The interior (below the top border, inside the frame) has at least one lit label pixel — the
    // StackPanel's first child "hi" rendered at cell (1,1) → pixel origin (8,8); 'h' row 0 = 0xE0, col 0 lit.
    try std.testing.expectEqual(default_pixel_theme.fg, ps.get(8, 8));
}

test "CellAdapter: wide-glyph continuation cell gets background fill, not stale prior-frame bytes" {
    // 16×8 surface = 2×1 cells at 8×8. Pre-poison the canvas with a non-zero sentinel — simulating prior-
    // frame stale bytes. A width-2 cluster at (0,0) sets cont=true at (1,0); flush must paint the cont
    // cell's pixel block (cols 8..15) with bg, not the poison. Regresses the flushRegion cont-skip bug
    // (seam audit 2026-07-02): the old `if (cell.cont) continue` left stale 8px blocks on the pixel path.
    var ps = try PixelSurface.init(std.testing.allocator, 16, 8);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    // Pre-poison: any prior-frame leftover (0xDEADBEEF). flush() must overwrite this.
    @memset(ps.pixels, 0xDEADBEEF);

    // Width-2 cluster at cell (0,0) with .default bg → theme bg (black). cont cell at (1,0) shares bg.
    adapter.surface.putCluster(0, 0, "A", 2, .default, .default);
    adapter.flush();

    // Cont cell block (pixel cols 8..15, rows 0..7) must be bg (black) — NOT the 0xDEADBEEF sentinel.
    const bg = default_pixel_theme.bg; // 0x000000
    var y: u32 = 0;
    while (y < 8) : (y += 1) {
        var x: u32 = 8;
        while (x < 16) : (x += 1) {
            try std.testing.expectEqual(bg, ps.get(x, y));
        }
    }
}

test "layoutContext: pixel metrics produce pixel-coordinate desired sizes" {
    const ctrls = @import("../controls/controls.zig");
    var tb = ctrls.TextBlock.init("hello");
    const pctx = layoutContext(font8x8_metrics);
    const d = tb.control.measure(.{ .w = 200, .h = 200 }, pctx);
    try std.testing.expectEqual(@as(u16, 40), d.w); // 5 chars × 8px
    try std.testing.expectEqual(@as(u16, 8), d.h); // 1 × 8px line_height
}

test "layoutContextNative: carries PixelMetrics — Button.measureFn returns chrome-inclusive height" {
    // layoutContextNative injects PixelMetrics so bevel-framed controls request their full height.
    // Default metrics: bevel_width=2, control_pad=4, line_height=8 → 8 + 2*(2+4) = 20 px.
    const ctrls = @import("../controls/controls.zig");
    const m = core.PixelMetrics{};
    const pctx = layoutContextNative(font8x8_metrics, &m);
    var btn = ctrls.Button.init("OK", &.{});
    const d = btn.control.measure(.{ .w = 200, .h = 200 }, pctx);
    try std.testing.expectEqual(@as(u16, 20), d.h); // 8 + 2*(2+4) = 20 — NOT a sliver
}

test "layoutContextNative: pixel=null path (layoutContext) still gives line_height only" {
    // Regression guard: layoutContext (no pixel) leaves h=line_height for the same button.
    const ctrls = @import("../controls/controls.zig");
    const pctx = layoutContext(font8x8_metrics); // pixel=null
    var btn = ctrls.Button.init("OK", &.{});
    const d = btn.control.measure(.{ .w = 200, .h = 200 }, pctx);
    try std.testing.expectEqual(@as(u16, 8), d.h); // just the font line height, no chrome budget
}

test "PixelTheme: resolveCell maps ANSI colors to palette Rgba values" {
    const pt = default_pixel_theme;
    // .red → ANSI palette index 1 = 0xAA0000
    try std.testing.expectEqual(@as(Rgba, 0xAA0000), pt.resolveCell(.red, false));
    // .default foreground → theme.fg (green = 0x00AA00)
    try std.testing.expectEqual(pt.fg, pt.resolveCell(.default, false));
    // .default background → theme.bg (black = 0x000000)
    try std.testing.expectEqual(pt.bg, pt.resolveCell(.default, true));
    // .blue → ANSI palette index 4 = 0x0000AA
    try std.testing.expectEqual(@as(Rgba, 0x0000AA), pt.resolveCell(.blue, false));
}

test "PixelTheme.palette: a per-theme palette overrides the dim-ANSI default for named colors" {
    // The cell-mode chrome case (Enix's render-mode.md decision (A)): a theme supplies its OWN 8-entry
    // palette so `.green`/`.red`/… resolve to EXACT theme tokens (here the Enix black/green chrome
    // colors) through the cell→tilemap path, not the dim-ANSI approximation.
    const enix = [8]Rgba{
        0x001800, // 0 black/default-bg  → Enix bar_bg  {0,24,0}
        0x600000, // 1 red               → Enix close_bg {96,0,0}
        0x00FF50, // 2 green             → Enix focus/title_fg {0,255,80}
        0x00FF50, // 3 yellow            → focus
        0x001800, // 4 blue              → bar_bg
        0x001800, // 5 magenta           → bar_bg
        0x004018, // 6 cyan              → hover_bg
        0xFF7878, // 7 white             → Enix close_fg {255,120,120}
    };
    var pt = default_pixel_theme;
    pt.palette = &enix;
    // Named colors now route through the Enix palette (NOT 0xAA0000 / 0x00AA00).
    try std.testing.expectEqual(@as(Rgba, 0x00FF50), pt.resolveCell(.green, false)); // focus/title ink
    try std.testing.expectEqual(@as(Rgba, 0x00FF50), pt.resolveCell(.green, true)); // focused-tab fill
    try std.testing.expectEqual(@as(Rgba, 0x600000), pt.resolveCell(.red, true)); // close-button fill
    try std.testing.expectEqual(@as(Rgba, 0xFF7878), pt.resolveCell(.white, false)); // [X] glyph ink
    // `.default` still uses the bg/fg fields (palette is ONLY for the named colors).
    try std.testing.expectEqual(pt.bg, pt.resolveCell(.default, true));
    // Revert-proof: with no palette, the same theme falls back to the dim-ANSI default.
    pt.palette = null;
    try std.testing.expectEqual(@as(Rgba, 0x00AA00), pt.resolveCell(.green, false));
}

test "rgba: builds a packed pixel from channels" {
    try std.testing.expectEqual(@as(Rgba, 0xFF8000), rgba(0xFF, 0x80, 0x00));
    try std.testing.expectEqual(@as(Rgba, 0x000000), rgba(0, 0, 0));
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), rgba(0xFF, 0xFF, 0xFF));
}

test "font8x16_metrics: a selectable larger FontMetrics (8-px advance, 16-px line)" {
    // Same width seam (8 px/glyph) but DOUBLE the line height — the legibility upgrade. textWidth
    // counts codepoints × 8; line_height is 16; the backing font is the 8×16 BitmapFont.
    try std.testing.expectEqual(@as(u16, 16), font8x16_metrics.line_height);
    try std.testing.expectEqual(@as(u16, 16), font8x16_metrics.face.bitmap.cellH());
    try std.testing.expectEqual(@as(u16, 8), font8x16_metrics.face.bitmap.cellW());
    // "hello" → 5 × 8 = 40 px wide (advance matches font8x8; only height grew).
    try std.testing.expectEqual(@as(u16, 40), font8x16_metrics.textWidth("hello"));
    // Multibyte codepoints still count as one cell each (a box glyph is 3 UTF-8 bytes).
    try std.testing.expectEqual(@as(u16, 8), font8x16_metrics.textWidth("─"));
}

test "font8x16_metrics: layoutContext yields a 16-px line height" {
    const ctrls = @import("../controls/controls.zig");
    var tb = ctrls.TextBlock.init("hi");
    const pctx = layoutContext(font8x16_metrics);
    const d = tb.control.measure(.{ .w = 200, .h = 200 }, pctx);
    try std.testing.expectEqual(@as(u16, 16), d.w); // 2 chars × 8 px
    try std.testing.expectEqual(@as(u16, 16), d.h); // 1 line × 16-px line_height
}

test "font8x16_metrics: PixelSurface draws the taller glyph pattern" {
    // Select the larger metrics on the surface and draw '─'. The mid row (7) of the 16-tall cell is
    // lit across all 8 columns; the same glyph under font8x8 lights row 3 of an 8-tall cell — so this
    // both proves selection works AND that the pattern is the LARGER one.
    var ps = try PixelSurface.init(std.testing.allocator, 8, 16);
    defer ps.deinit(std.testing.allocator);
    ps.metrics = font8x16_metrics;

    const white: Rgba = 0xFFFFFF;
    const black: Rgba = 0x000000;
    ps.drawTextPixel(0, 0, 8, 16, "─", white, black);

    // Mid row (7) lit across all columns; the 8×8 font's row 3 is NOT specially lit here.
    var x: u32 = 0;
    while (x < 8) : (x += 1) try std.testing.expectEqual(white, ps.get(x, 7));
    try std.testing.expectEqual(black, ps.get(0, 0)); // top row background
    try std.testing.expectEqual(black, ps.get(0, 15)); // bottom row background
}

test "font8x16_metrics: CellAdapter tiles cells at the 16-tall pitch" {
    // A 16×32 px surface = 2×2 cell grid at 8×16. Render a glyph into cell (1,1) → pixel origin (8,16),
    // confirming the adapter uses the metrics' 16-px cell height (not 8).
    var ps = try PixelSurface.init(std.testing.allocator, 16, 32);
    defer ps.deinit(std.testing.allocator);
    ps.metrics = font8x16_metrics;
    ps.theme = &default_pixel_theme;

    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    // 16/8 = 2 cols, 32/16 = 2 rows
    try std.testing.expectEqual(@as(u16, 2), adapter.surface.w);
    try std.testing.expectEqual(@as(u16, 2), adapter.surface.h);

    adapter.surface.putCluster(1, 1, "█", 1, .red, .default); // full block in the bottom-right cell
    adapter.flush();

    const red = default_palette[paletteIndex(.red, false)];
    // Cell (1,1) origin = (8,16); the full block fills it — check a pixel well inside it.
    try std.testing.expectEqual(red, ps.get(12, 24));
    try std.testing.expectEqual(red, ps.get(8, 16)); // top-left of that cell
    try std.testing.expectEqual(red, ps.get(15, 31)); // bottom-right corner of the surface
    // Cell (0,0) is blank → background.
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(0, 0));
}

test "scaledBitmapMetrics: every metric scales together -- cell, line height AND the measured advance" {
    // The failure this is written against is a PARTIAL scale: a bigger glyph cell whose `textWidth`
    // still reports the 1x advance lays every label out at a third of its drawn width. So all three
    // are asserted, and against the 1x values (the negative half) rather than against literals alone.
    const one = font8x16_metrics;
    const two = scaledBitmapMetrics(font8x16_metrics, 2);
    try std.testing.expectEqual(@as(u16, 16), two.face.bitmap.cellW()); // 8 -> 16
    try std.testing.expectEqual(@as(u16, 32), two.face.bitmap.cellH()); // 16 -> 32
    try std.testing.expectEqual(@as(u8, 2), two.face.bitmap.scale); // the blit replicates
    try std.testing.expectEqual(@as(u16, 32), two.line_height);
    try std.testing.expectEqual(@as(u16, 2) * one.textWidth("hello"), two.textWidth("hello"));
    try std.testing.expectEqual(@as(u16, 80), two.textWidth("hello")); // 5 glyphs x 16 px

    // …and the 1x half: a scale of 0 or 1 is the base value UNCHANGED, not a silently different one.
    // (`fn` pointers compare by identity, which is exactly the "same instantiation" claim here.)
    const same = scaledBitmapMetrics(font8x16_metrics, 1);
    try std.testing.expectEqual(one.line_height, same.line_height);
    try std.testing.expectEqual(one.face.bitmap.cellW(), same.face.bitmap.cellW());
    try std.testing.expect(one.textWidthFn == same.textWidthFn);
    try std.testing.expect(one.textWidthFn != two.textWidthFn); // a DIFFERENT monomorphization, not a shared one
    try std.testing.expectEqual(one.face.bitmap.cellH(), scaledBitmapMetrics(font8x16_metrics, 0).face.bitmap.cellH());

    // Above the closed set it CLAMPS rather than falling through the table and returning a 1x value
    // with a scaled cell (the shape a plain `if` chain gets wrong): 255 must land exactly on max.
    const big = scaledBitmapMetrics(font8x16_metrics, 255);
    const top = scaledBitmapMetrics(font8x16_metrics, max_font_scale);
    try std.testing.expectEqual(top.face.bitmap.cellW(), big.face.bitmap.cellW());
    try std.testing.expectEqual(top.line_height, big.line_height);
    try std.testing.expect(top.textWidthFn == big.textWidthFn);
    try std.testing.expectEqual(@as(u16, 16 * max_font_scale), top.line_height);

    // The 8x8 face scales on the same rule (the helper is not hardwired to one base).
    const small2 = scaledBitmapMetrics(font8x8_metrics, 2);
    try std.testing.expectEqual(@as(u16, 16), small2.line_height);
    try std.testing.expectEqual(@as(u16, 16), small2.face.bitmap.cellW());
    // line height and advance FOLLOW the font's cell: a metrics value cannot disagree with its own face.
    inline for (.{ font8x8_metrics, font8x16_metrics, small2, top }) |m| {
        try std.testing.expectEqual(m.face.bitmap.cellH(), m.line_height);
        try std.testing.expectEqual(m.face.bitmap.cellW(), m.textWidth("a"));
    }
}

test "scaledBitmapMetrics: a scaled face really draws a taller glyph than the 1x face" {
    // The metric numbers above are a claim about MEASUREMENT; this is the claim about INK. Same glyph,
    // same origin, two faces: the 2x face must put ink on a row the 1x face never reaches.
    var ps = try PixelSurface.init(std.testing.allocator, 32, 64);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    const fg: Rgba = 0x00AA00;
    const bg: Rgba = 0x000000;
    const one = font8x16_metrics;
    const two = scaledBitmapMetrics(font8x16_metrics, 2);

    // Row 20 is inside the 2x cell (0..32) and past the 1x cell (0..16).
    @memset(ps.pixels, bg);
    bitmapGlyphDraw(ps.pixels, 32, 0, 0, 32, 64, '█', fg, bg, one.face.bitmap);
    try std.testing.expectEqual(fg, ps.get(0, 8)); // 1x DOES ink its own rows
    try std.testing.expectEqual(bg, ps.get(0, 20)); // …and cannot reach row 20

    @memset(ps.pixels, bg);
    bitmapGlyphDraw(ps.pixels, 32, 0, 0, 32, 64, '█', fg, bg, two.face.bitmap);
    try std.testing.expectEqual(fg, ps.get(0, 20)); // the 2x face does
    try std.testing.expectEqual(fg, ps.get(12, 20)); // …and is twice as wide, too
}

// ── PixelPainter + paintControl dispatch (arc S1: the seam + paint-if-present-else-CellAdapter) ───

/// A minimal control implementing the OPTIONAL `paint` vtable: it fills its arranged rect with `accent`
/// (resolved through the painter's pixel theme) and flips `painted`, proving the pixel backend dispatched
/// to `paint` and handed it a usable `PixelPainter` + `Theme`. Its CELL `render` paints a sentinel cluster
/// so a test can prove the two paths are independent (the cell path is never reached on the pixel backend
/// when `paint` exists).
const PaintStub = struct {
    control: core.Control,
    painted: bool = false,
    rendered_cells: bool = false,

    const vtable = core.Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
    };

    fn init() PaintStub {
        return .{ .control = .{ .vtable = &vtable } };
    }
    fn measureFn(c: *core.Control, avail: core.Size, _: core.LayoutContext) core.Size {
        _ = c;
        return .{ .w = avail.w, .h = avail.h };
    }
    fn arrangeFn(_: *core.Control, _: core.Rect) void {}
    fn childrenFn(_: *const core.Control) []const *core.Control {
        return &.{};
    }
    fn renderFn(c: *const core.Control, s: *core.Surface) void {
        // Mark that the CELL path ran (it must NOT, on the pixel backend, when paint exists).
        const self: *PaintStub = @constCast(@fieldParentPtr("control", c));
        self.rendered_cells = true;
        s.putCluster(0, 0, "X", 1, .red, .default);
    }
    fn paintFn(c: *const core.Control, painter_op: *anyopaque, rect: core.Rect, theme: *const core.Theme) void {
        const self: *PaintStub = @constCast(@fieldParentPtr("control", c));
        self.painted = true;
        const painter = PixelPainter.from(painter_op);
        // Fill the arranged rect with the theme's accent color (resolved to pixels via the surface theme).
        const accent_px = painter.ink(theme, .accent);
        painter.fillRect(.{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h }, accent_px);
    }
};

test "paintControl: a control WITH paint() is dispatched to paint (not the CellAdapter fallback)" {
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var stub = PaintStub.init();
    stub.control.arrange(.{ .x = 2, .y = 3, .w = 10, .h = 8 }); // arranged PIXEL rect

    paintControl(&stub.control, &ps, &s7_native_theme, &adapter);

    // paint() ran; the CELL render body was NOT reached via this path.
    try std.testing.expect(stub.painted);
    try std.testing.expect(!stub.rendered_cells);

    // The painter filled the arranged rect with accent. default_pixel_theme.accent = 0xAA5500.
    const accent = default_pixel_theme.color(.accent);
    try std.testing.expectEqual(accent, ps.get(2, 3)); // top-left of the rect
    try std.testing.expectEqual(accent, ps.get(11, 10)); // bottom-right (2+10-1, 3+8-1)
    // Outside the rect: untouched (zeroed at init).
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(1, 3)); // one col left
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(12, 3)); // one col right
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 2)); // one row above
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 11)); // one row below
}

/// A paintless control: renders an 'h' cell, implements NO `paint` vtable. Used to exercise the
/// CellAdapter fallback branch of `paintControl` (the property the fallback hinges on). A local stub
/// keeps the test independent of any concrete control's paint-capability — the staple controls now all
/// carry an optional `paint` body (S5), so the fallback must be probed with a control that has none.
const NoPaintStub = struct {
    control: core.Control,
    const vtable = core.Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // no .paint ⇒ hasPaint() is false
    };
    fn init() NoPaintStub {
        return .{ .control = .{ .vtable = &vtable } };
    }
    fn measureFn(_: *core.Control, avail: core.Size, _: core.LayoutContext) core.Size {
        return .{ .w = avail.w, .h = avail.h };
    }
    fn arrangeFn(_: *core.Control, _: core.Rect) void {}
    fn childrenFn(_: *const core.Control) []const *core.Control {
        return &.{};
    }
    fn renderFn(_: *const core.Control, s: *core.Surface) void {
        s.putCluster(0, 0, "h", 1, .default, .default);
    }
};

test "paintControl: a control WITHOUT paint() falls back through CellAdapter" {
    // A paintless control → the dispatcher must rasterize its rendered cells via the adapter.
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();

    var ps = try PixelSurface.init(std.testing.allocator, 16, 8); // 2×1 cell grid at 8×8
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var tb = NoPaintStub.init();
    // Confirm it does NOT implement paint (the property the fallback hinges on).
    try std.testing.expect(!tb.control.hasPaint());

    // The caller renders the cell tree into the adapter; the dispatcher (fallback branch) flushes it.
    const d = tb.control.measure(.{ .w = 2, .h = 1 }, core.layout.cell);
    tb.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    tb.control.render(&adapter.surface);

    paintControl(&tb.control, &ps, core.default_theme, &adapter);

    // 'h' (0x68) row 0 = 0xE0 → cols 0,1,2 lit at pixel row 0. Proves the CellAdapter rasterized.
    const fg = default_pixel_theme.fg;
    try std.testing.expectEqual(fg, ps.get(0, 0));
    try std.testing.expectEqual(fg, ps.get(1, 0));
    try std.testing.expectEqual(fg, ps.get(2, 0));
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(3, 0)); // 'h' col 3 background
}

test "paint seam: the CELL backend is unaffected — a control with paint() still renders cells normally" {
    // HARD CONSTRAINT: cell/terminal stays first-class. A control carrying the optional `paint` vtable
    // must render IDENTICAL cells through the existing cell `render` path (paint is a SECOND body, never
    // a replacement). Render PaintStub into a plain cell Surface and assert its sentinel cell landed.
    var s = try core.Surface.init(std.testing.allocator, 4, 2);
    defer s.deinit(std.testing.allocator);

    var stub = PaintStub.init();
    stub.control.render(&s);

    // The cell render body ran and wrote its sentinel 'X' at (0,0) — the cell path is intact.
    try std.testing.expect(stub.rendered_cells);
    try std.testing.expectEqualStrings("X", s.at(0, 0).glyph());
    try std.testing.expectEqual(core.Color.red, s.at(0, 0).fg);
    // And `hasPaint` is true (the dual-mode control really does carry both bodies).
    try std.testing.expect(stub.control.hasPaint());
}

// ── S7 backend selection: theme-default + program-override, per-surface ───────────────────────────

/// A native (pixel-capable) theme for the S7 tests: a `Theme` whose `pixel` is non-null, so
/// `BackendPolicy.resolve` defaults it to `.native`. Cell tokens mirror `theme.default` so a cell render of
/// the same control is identical to the cell-theme case (the dual-mode invariant rests on this).
const s7_native_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .white,
    .bevel_dark = .black,
    .pixel = .{}, // non-null ⇒ pixel-capable ⇒ theme default is .native
};
/// A cell-only theme (the same cell tokens, `pixel == null`) — `resolve` ALWAYS yields `.cell` for it.
const s7_cell_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .green,
    .bevel_light = .white,
    .bevel_dark = .black,
    // .pixel left null ⇒ cell-only.
};

test "BackendPolicy.resolve: theme-default — pixel theme → native, cell theme → cell" {
    // No override: a pixel-capable theme defaults to native; a cell theme is always cell.
    const p = BackendPolicy{};
    try std.testing.expectEqual(Backend.native, p.resolve(&s7_native_theme));
    try std.testing.expectEqual(Backend.cell, p.resolve(&s7_cell_theme));
}

test "BackendPolicy.resolve: program-override — force-cell on a native theme yields cell" {
    // A program forces the terminal look on a pixel theme.
    const p = BackendPolicy{ .override = .cell };
    try std.testing.expectEqual(Backend.cell, p.resolve(&s7_native_theme));
}

test "BackendPolicy.resolve: force-native on a cell theme STILL resolves cell (the veto)" {
    // The cell-theme veto: no pixel metrics to paint with ⇒ force-native can't conjure them ⇒ cell.
    const p = BackendPolicy{ .override = .native };
    try std.testing.expectEqual(Backend.cell, p.resolve(&s7_cell_theme));
    // And force-native on a pixel theme of course resolves native.
    try std.testing.expectEqual(Backend.native, p.resolve(&s7_native_theme));
}

test "paintControlPolicy: theme-default native engages native paint (paint body ran, not the adapter)" {
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var stub = PaintStub.init();
    stub.control.arrange(.{ .x = 2, .y = 3, .w = 10, .h = 8 });

    // Native theme + default policy (no override) ⇒ resolve native ⇒ paint() runs (PaintStub fills accent).
    paintControlPolicy(&stub.control, &ps, &s7_native_theme, &adapter, .{});

    try std.testing.expect(stub.painted);
    try std.testing.expect(!stub.rendered_cells); // the cell path was NOT reached via the dispatch
    const accent = default_pixel_theme.color(.accent);
    try std.testing.expectEqual(accent, ps.get(2, 3)); // the paint body filled the rect
}

test "paintControlPolicy: force-cell override yields cell even on a native theme + paint-capable control" {
    // The program forces .cell on a pixel theme; a paint-capable control must NOT paint — its cells flush.
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    var ps = try PixelSurface.init(std.testing.allocator, 16, 8); // 2×1 cell grid at 8×8
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    // PaintStub's cell render writes 'X' (red) at (0,0); render it into the adapter first (caller contract).
    var stub = PaintStub.init();
    stub.control.arrange(.{ .x = 0, .y = 0, .w = 2, .h = 1 });
    stub.control.render(&adapter.surface);

    paintControlPolicy(&stub.control, &ps, &s7_native_theme, &adapter, .{ .override = .cell });

    // The dispatch chose cell: the adapter flushed the 'X' cell; paint() never ran.
    try std.testing.expect(!stub.painted);
    // 'X' (0x58) row 0 = 0x7C = 0b01111100: cols 1..5 lit. Red ANSI = 0xAA0000. Proves the cell flush landed.
    const red = default_palette[paletteIndex(.red, false)];
    try std.testing.expectEqual(red, ps.get(1, 0)); // 'X' col 1 lit
}

test "paintControlPolicy: force-native + cell theme can't paint (no theme.pixel) → cell fallback, no crash" {
    // The hardest cell-theme case: force-native, but the theme has no pixel metrics. resolve() vetoes to
    // .cell, so the adapter flushes the control's cells — clean fallback, never a paint into a null-pixel theme.
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    var ps = try PixelSurface.init(std.testing.allocator, 16, 8);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var stub = PaintStub.init();
    stub.control.arrange(.{ .x = 0, .y = 0, .w = 2, .h = 1 });
    stub.control.render(&adapter.surface);

    paintControlPolicy(&stub.control, &ps, &s7_cell_theme, &adapter, .{ .override = .native });

    try std.testing.expect(!stub.painted); // the cell-theme veto blocked native dispatch
    const red = default_palette[paletteIndex(.red, false)];
    try std.testing.expectEqual(red, ps.get(1, 0)); // the cells flushed (clean fallback)
}

test "paintControlPolicy: a paintless control always flushes the adapter (any policy)" {
    // A control with NO paint vtable: even a native theme + force-native resolves to the adapter (hasPaint
    // is false). Proves the dispatch never tries to paint a control that can't.
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    var ps = try PixelSurface.init(std.testing.allocator, 16, 8);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var tb = NoPaintStub.init(); // 'h' cell, no paint vtable
    tb.control.arrange(.{ .x = 0, .y = 0, .w = 2, .h = 1 });
    tb.control.render(&adapter.surface);

    paintControlPolicy(&tb.control, &ps, &s7_native_theme, &adapter, .{ .override = .native });

    // 'h' (0x68) row 0 = 0xE0 → cols 0,1,2 lit. Proves the adapter flushed.
    const fg = default_pixel_theme.fg;
    try std.testing.expectEqual(fg, ps.get(0, 0));
}

test "paintSurface: drives the surface's own backend_policy field" {
    // The ergonomic entry point: a program sets `ps.backend_policy` once; paintSurface resolves it.
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var stub = PaintStub.init();
    stub.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 8 });

    // Default field (.{}) on a native theme ⇒ native ⇒ paint runs.
    ps.backend_policy = .{};
    paintSurface(&stub.control, &ps, &s7_native_theme, &adapter);
    try std.testing.expect(stub.painted);
}

test "S7 dual-mode invariant: a force-cell surface produces IDENTICAL pixels to a cell theme (real Button)" {
    // The self-red-team case end-to-end with a REAL paint-capable control. A native-capable Button on a
    // pixel theme but a force-cell surface MUST yield the exact pixels as the same Button on a cell theme
    // (default policy). Both must equal the pure CellAdapter rasterization — no control loses its cell render.
    const ctrls = @import("../controls/controls.zig");
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();

    // ── A) native theme, FORCE-CELL override ──
    var a = ctrls.Button.init("Go", &.{});
    a.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 1 }); // "[ Go ]" = 6 cols
    var ps_a = try PixelSurface.init(std.testing.allocator, 48, 8); // 6×1 cells at 8px
    defer ps_a.deinit(std.testing.allocator);
    ps_a.theme = &default_pixel_theme;
    var adapter_a = try CellAdapter.init(std.testing.allocator, &ps_a);
    defer adapter_a.deinit(std.testing.allocator);
    a.control.render(&adapter_a.surface);
    paintControlPolicy(&a.control, &ps_a, &s7_native_theme, &adapter_a, .{ .override = .cell });

    // ── B) cell theme, default policy (no override) ──
    var b = ctrls.Button.init("Go", &.{});
    b.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 1 });
    var ps_b = try PixelSurface.init(std.testing.allocator, 48, 8);
    defer ps_b.deinit(std.testing.allocator);
    ps_b.theme = &default_pixel_theme;
    var adapter_b = try CellAdapter.init(std.testing.allocator, &ps_b);
    defer adapter_b.deinit(std.testing.allocator);
    b.control.render(&adapter_b.surface);
    paintControlPolicy(&b.control, &ps_b, &s7_cell_theme, &adapter_b, .{});

    // Pixel-for-pixel identical — the force-cell native surface == the cell-theme surface.
    try std.testing.expectEqualSlices(u32, ps_b.pixels, ps_a.pixels);

    // And both equal the pure CellAdapter rasterization (no native paint slipped in anywhere).
    var c = ctrls.Button.init("Go", &.{}); // a plain cell button
    c.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 1 });
    var ps_c = try PixelSurface.init(std.testing.allocator, 48, 8);
    defer ps_c.deinit(std.testing.allocator);
    ps_c.theme = &default_pixel_theme;
    var adapter_c = try CellAdapter.init(std.testing.allocator, &ps_c);
    defer adapter_c.deinit(std.testing.allocator);
    c.control.render(&adapter_c.surface);
    adapter_c.flush();
    try std.testing.expectEqualSlices(u32, ps_c.pixels, ps_a.pixels);
}

test "PixelPainter: draws are clipped to the control's arranged rect" {
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;

    var painter = PixelPainter.init(&ps, .{ .x = 4, .y = 4, .w = 4, .h = 4 });
    // A fill larger than the clip rect must be clamped to [4,8)×[4,8).
    painter.fillRect(.{ .x = 0, .y = 0, .w = 16, .h = 16 }, 0x00FF00);
    try std.testing.expectEqual(@as(Rgba, 0x00FF00), ps.get(4, 4)); // inside clip
    try std.testing.expectEqual(@as(Rgba, 0x00FF00), ps.get(7, 7)); // last clipped pixel
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 4)); // outside clip (left)
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(8, 4)); // outside clip (right)
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0)); // far outside
    // put() outside the clip is a no-op.
    painter.put(0, 0, 0xFF0000);
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
}

// ── S2 native-draw primitive tests ────────────────────────────────────────────────────────────────

test "lerpRgba: endpoints exact, midpoint interpolates per channel" {
    // i=0 → c0; i=span-1 → c1 (exact); a span<=1 returns c0.
    try std.testing.expectEqual(@as(Rgba, 0x000000), lerpRgba(0x000000, 0xFFFFFF, 0, 4));
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), lerpRgba(0x000000, 0xFFFFFF, 3, 4)); // last step lands on c1
    try std.testing.expectEqual(@as(Rgba, 0x102030), lerpRgba(0x102030, 0x405060, 0, 1)); // span<=1 → c0
    // Midpoint of black→white over span 3 (denom 2): i=1 → 0xFF*1/2 = 0x7F each channel.
    try std.testing.expectEqual(@as(Rgba, 0x7F7F7F), lerpRgba(0x000000, 0xFFFFFF, 1, 3));
    // Descending channel (c0 brighter than c1) keeps sign — red 0xFF, i=1/denom=2 → 0xFF-127 = 0x80.
    try std.testing.expectEqual(@as(Rgba, 0x800000), lerpRgba(0xFF0000, 0x000000, 1, 3));
}

test "shade: darken scales each channel toward black; lighten toward white; identity at 0" {
    // Darken by 45% (the bevel shadow factor): each channel × 55/100.
    try std.testing.expectEqual(@as(Rgba, 0x005D00), shade(0x00AA00, -45)); // 0xAA=170 → 170*55/100 = 93 = 0x5D
    try std.testing.expectEqual(@as(Rgba, 0x5D5D5D), shade(0xAAAAAA, -45)); // classic white-ish lit → gray shadow
    // Identity.
    try std.testing.expectEqual(@as(Rgba, 0x123456), shade(0x123456, 0));
    // Lighten by 50% toward white: v + (255-v)*50/100.
    try std.testing.expectEqual(@as(Rgba, 0x7F7F7F), shade(0x000000, 50)); // 0 + 255*50/100 = 127 = 0x7F
    // Edge cases: black darkens to black; white stays white when lightened.
    try std.testing.expectEqual(@as(Rgba, 0x000000), shade(0x000000, -45));
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), shade(0xFFFFFF, 50));
    // White darkened: 0xFF=255 → 255*55/100 = 140 = 0x8C.
    try std.testing.expectEqual(@as(Rgba, 0x8C8C8C), shade(0xFFFFFF, -45));
    // The alpha (high) byte is preserved.
    try std.testing.expectEqual(@as(Rgba, 0xFF000000), shade(0xFF000000, -45) & 0xFF000000);
    // Clamp: out-of-range pct saturates (treated as ±100).
    try std.testing.expectEqual(@as(Rgba, 0x000000), shade(0xAAAAAA, -200)); // -100 ⇒ full black
}

test "bevelPairPx: lit from bevel_light, shadow is the calculated darken; recessed swaps; flat = border" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    // default_pixel_theme: bevel_light = 0xAAAAAA, border = 0x00AA00 (green).
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 4, .h = 4 });
    // cell tokens: bevel_light=.white → resolveCell → 0xAAAAAA, border=.green → 0x00AA00.
    const t = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    const lit = painter.ink(&t, .bevel_light);
    const shadow = shade(lit, bevel_shadow_pct);
    const raised = painter.bevelPairPx(&t, .raised);
    try std.testing.expectEqual(lit, raised.light); // lit edge = the bevel_light token
    try std.testing.expectEqual(shadow, raised.dark); // shadow = calculated darken (NOT the bevel_dark token)
    try std.testing.expect(raised.light != raised.dark); // visibly distinct on any bg
    const recessed = painter.bevelPairPx(&t, .recessed);
    try std.testing.expectEqual(shadow, recessed.light); // swapped for the concave look
    try std.testing.expectEqual(lit, recessed.dark);
    const flat = painter.bevelPairPx(&t, .flat);
    const border = painter.ink(&t, .border);
    try std.testing.expectEqual(border, flat.light);
    try std.testing.expectEqual(border, flat.dark);
}

test "bevelFrame: raised — light top/left, dark bottom/right edges (1px)" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 1, .y = 1, .w = 6, .h = 6 });
    const light: Rgba = 0xCCCCCC;
    const dark: Rgba = 0x222222;
    painter.bevelFrame(.{ .x = 1, .y = 1, .w = 6, .h = 6 }, light, dark, 1);
    // Top edge (y=1) and left edge (x=1) = light.
    try std.testing.expectEqual(light, ps.get(1, 1)); // top-left corner
    try std.testing.expectEqual(light, ps.get(4, 1)); // top edge interior
    try std.testing.expectEqual(light, ps.get(1, 4)); // left edge interior
    // Bottom edge (y=6) and right edge (x=6) = dark.
    try std.testing.expectEqual(dark, ps.get(4, 6)); // bottom edge interior
    try std.testing.expectEqual(dark, ps.get(6, 4)); // right edge interior
    try std.testing.expectEqual(dark, ps.get(6, 6)); // bottom-right corner (br wins overlap)
    // Interior untouched (zeroed at init).
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 3));
}

test "sunkenFrame: recessed — dark top/left, light bottom/right (inverse of raised)" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 8, .h = 8 });
    const light: Rgba = 0xCCCCCC;
    const dark: Rgba = 0x222222;
    painter.sunkenFrame(.{ .x = 0, .y = 0, .w = 8, .h = 8 }, light, dark, 1);
    // Top/left = dark (the recess shadow); bottom/right = light.
    try std.testing.expectEqual(dark, ps.get(3, 0)); // top edge
    try std.testing.expectEqual(dark, ps.get(0, 3)); // left edge
    try std.testing.expectEqual(light, ps.get(3, 7)); // bottom edge
    try std.testing.expectEqual(light, ps.get(7, 3)); // right edge
}

test "bevelFrame: edges clip to the painter rect (never escapes arranged bounds)" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    // Clip rect is the inner 4×4 at (2,2). A frame whose OWN rect is the same 4×4: its top/left edges sit
    // at the clip origin and its bottom/right edges at the clip's far edge — fully inside, nothing escapes.
    var painter = PixelPainter.init(&ps, .{ .x = 2, .y = 2, .w = 4, .h = 4 });
    painter.bevelFrame(.{ .x = 2, .y = 2, .w = 4, .h = 4 }, 0xCCCCCC, 0x222222, 1);
    // Light top/left at the clip origin.
    try std.testing.expectEqual(@as(Rgba, 0xCCCCCC), ps.get(2, 2));
    // Dark bottom/right at the clip's far edge (2+4-1 = 5).
    try std.testing.expectEqual(@as(Rgba, 0x222222), ps.get(5, 5));
    // Nothing outside the clip (e.g. (0,0), (1,1), (6,6), (7,7)) is written — the S1 containment contract.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(1, 1));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(6, 6));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(7, 7));
}

test "bevelFrame: a frame larger than the clip is clamped to the clip (no OOB)" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    // The frame's OWN rect spans the full surface but the painter clip is the inner 4×4: the frame's own
    // edges (rows/cols 0 and 7) lie OUTSIDE the clip, so the clip stays empty — the containment floor.
    var painter = PixelPainter.init(&ps, .{ .x = 2, .y = 2, .w = 4, .h = 4 });
    painter.bevelFrame(.{ .x = 0, .y = 0, .w = 8, .h = 8 }, 0xCCCCCC, 0x222222, 1);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0), p); // nothing of the frame intersects the clip
}

test "bevelFrame: thicker edge bands (thickness=2)" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 8, .h = 8 });
    const light: Rgba = 0xCCCCCC;
    const dark: Rgba = 0x222222;
    painter.bevelFrame(.{ .x = 0, .y = 0, .w = 8, .h = 8 }, light, dark, 2);
    // Top 2 rows light at the left-ish; both rows of the top band.
    try std.testing.expectEqual(light, ps.get(3, 0));
    try std.testing.expectEqual(light, ps.get(3, 1)); // second row of the band
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 2)); // below the 2px band, interior
    // Bottom 2 rows dark.
    try std.testing.expectEqual(dark, ps.get(3, 7));
    try std.testing.expectEqual(dark, ps.get(3, 6));
}

test "bevelFrame: narrow rect — shadow does not overwrite lit edge (w < 2×thickness)" {
    // At w=3, thickness=2: without the fix the right-shadow band (width 2) starts at x=1,
    // overwriting the lit left-band at x=1 and leaving only x=0 lit. With the fix the shadow
    // is clamped to width 1 at x=2, so x=0..1 remain lit.
    var ps = try PixelSurface.init(std.testing.allocator, 10, 10);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 10, .h = 10 });
    const light: Rgba = 0xCCCCCC;
    const dark: Rgba = 0x111111;
    painter.bevelFrame(.{ .x = 0, .y = 0, .w = 3, .h = 8 }, light, dark, 2);
    try std.testing.expectEqual(light, ps.get(0, 0)); // top-left corner: lit
    try std.testing.expectEqual(light, ps.get(1, 0)); // x=1, y=0: lit (left-band width=2; shadow must not reach here)
    try std.testing.expectEqual(dark, ps.get(2, 0)); // x=2, y=0: shadow right-edge (clamped 1px at x=2)
}

test "etchedFrame: outer recessed + inner raised → engraved groove" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 8, .h = 8 });
    const light: Rgba = 0xCCCCCC;
    const dark: Rgba = 0x222222;
    painter.etchedFrame(.{ .x = 0, .y = 0, .w = 8, .h = 8 }, light, dark);
    // Outer top/left = dark (recessed); outer bottom/right = light.
    try std.testing.expectEqual(dark, ps.get(4, 0)); // outer top
    try std.testing.expectEqual(dark, ps.get(0, 4)); // outer left
    try std.testing.expectEqual(light, ps.get(4, 7)); // outer bottom
    try std.testing.expectEqual(light, ps.get(7, 4)); // outer right
    // Inner line (inset 1) is inverted: top/left = light, bottom/right = dark.
    try std.testing.expectEqual(light, ps.get(4, 1)); // inner top
    try std.testing.expectEqual(light, ps.get(1, 4)); // inner left
    try std.testing.expectEqual(dark, ps.get(4, 6)); // inner bottom
    try std.testing.expectEqual(dark, ps.get(6, 4)); // inner right
}

test "gradientFill: vertical ramp — endpoints land on first/last row" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 4, .h = 4 });
    painter.gradientFill(.{ .x = 0, .y = 0, .w = 4, .h = 4 }, 0x000000, 0xFFFFFF, .vertical);
    // Row 0 = c0 (black), row 3 (last) = c1 (white), full width.
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(0, 0));
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(3, 0));
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(0, 3));
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(3, 3));
    // A middle row is strictly between (monotone ramp).
    const mid = ps.get(0, 1);
    try std.testing.expect(mid > 0x000000 and mid < 0xFFFFFF);
    // Within a row the colour is constant (vertical gradient).
    try std.testing.expectEqual(ps.get(0, 1), ps.get(3, 1));
}

test "gradientFill: horizontal ramp — endpoints land on first/last column" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 4, .h = 4 });
    painter.gradientFill(.{ .x = 0, .y = 0, .w = 4, .h = 4 }, 0x000000, 0xFFFFFF, .horizontal);
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(0, 0)); // col 0 = c0
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(3, 0)); // col 3 = c1
    // Within a column the colour is constant (horizontal gradient).
    try std.testing.expectEqual(ps.get(1, 0), ps.get(1, 3));
}

test "gradientFill: clips to the painter rect" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 2, .y = 2, .w = 4, .h = 4 });
    painter.gradientFill(.{ .x = 2, .y = 2, .w = 4, .h = 4 }, 0x000000, 0xFFFFFF, .vertical);
    // Outside the clip untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(6, 6));
    // First row of the gradient = c0 at the clip origin.
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(2, 2));
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 5)); // last row of the 4-tall ramp
}

test "focusRing: dotted inset rectangle (every other pixel)" {
    var ps = try PixelSurface.init(std.testing.allocator, 10, 10);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 10, .h = 10 });
    const ink: Rgba = 0x00FF00;
    // Inset 1 → ring rect is [1,9)×[1,9), i.e. x0=1,y0=1,x1=8,y1=8.
    painter.focusRing(.{ .x = 0, .y = 0, .w = 10, .h = 10 }, ink, 1);
    // The inset moved the ring off the rect edge: the outer edge (row 0 / col 0) is untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
    // Top-left dot of the ring at (1,1) is inked.
    try std.testing.expectEqual(ink, ps.get(1, 1));
    // Dotted: (2,1) is the gap (every OTHER column), (3,1) inked.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 1));
    try std.testing.expectEqual(ink, ps.get(3, 1));
    // Far edges: x1=8, y1=8 inked at the corner.
    try std.testing.expectEqual(ink, ps.get(8, 1)); // top edge reaches the far column
    try std.testing.expectEqual(ink, ps.get(1, 8)); // left edge reaches the far row
}

test "focusRing: collapsed inner rect draws nothing" {
    var ps = try PixelSurface.init(std.testing.allocator, 6, 6);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 6, .h = 6 });
    // Inset 3 on a 6-wide rect: 6 <= 2*3 → nothing drawn.
    painter.focusRing(.{ .x = 0, .y = 0, .w = 6, .h = 6 }, 0x00FF00, 3);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0), p);
}

test "drawTextProportional: draws atlas text clipped to the painter rect" {
    // 13×8 surface; clip rect is the full surface. Same atlas geometry as the drawTextAtlas test.
    var ps = try PixelSurface.init(std.testing.allocator, 13, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 13, .h = 8 });
    painter.drawTextProportional(&ga.test_atlas, 0, 0, "iW", 0xFFFFFF, 0x000000);
    // 'i' ink at (2,2), 'W' first-row ink at (4,2) — proportional advance ('W' at pen_x=4, not 8).
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 2));
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(4, 2));
}

test "drawTextProportional: clipped to a narrow painter rect (proportional advance honoured)" {
    // A clip rect narrower than the full string: the 'W' (pen_x=4) is past clip_x1=3 → not drawn.
    var ps = try PixelSurface.init(std.testing.allocator, 13, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 3, .h = 8 });
    painter.drawTextProportional(&ga.test_atlas, 0, 0, "iW", 0xFFFFFF, 0x000000);
    // 'i' ink at (2,2) is inside the clip → drawn.
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 2));
    // 'W' ink at (4,2) is past clip_x1=3 → NOT drawn.
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(4, 2));
}

test "drawTextProportional: a draw origin left/above the clip is a no-op" {
    var ps = try PixelSurface.init(std.testing.allocator, 13, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 5, .y = 0, .w = 8, .h = 8 });
    // Origin x=0 is left of clip.x=5 → nothing drawn.
    painter.drawTextProportional(&ga.test_atlas, 0, 0, "iW", 0xFFFFFF, 0x000000);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0), p);
}

// ── Atlas integration tests ──────────────────────────────────────────────────────────────────────

test "atlasLayoutContext: textWidth uses atlas advances, line_height from atlas" {
    // atlasLayoutContext builds a pixel LayoutContext whose textWidth uses the atlas proportional
    // advances. This is the font-metric seam for the native-widget arc (proportional text).
    var ctx = AtlasContext{ .atlas = &ga.test_atlas };
    const lctx = atlasLayoutContext(&ga.test_atlas, &ctx);
    // "iW" = 4 + 9 = 13 px (atlas advances) — narrower than 2 × 8 = 16 px fixed-cell.
    try std.testing.expectEqual(@as(u16, 13), lctx.textWidth("iW"));
    try std.testing.expectEqual(@as(u16, 0), lctx.textWidth(""));
    // line_height comes from test_atlas.line_height = 8.
    try std.testing.expectEqual(@as(u16, 8), lctx.line_height);
    // unit_w / unit_h must be 1 (pixel LayoutContext).
    try std.testing.expectEqual(@as(u16, 1), lctx.unit_w);
    try std.testing.expectEqual(@as(u16, 1), lctx.unit_h);
}

test "atlasLayoutContext: measures proportionally narrower than font8x8_metrics" {
    // Load-bearing: the atlas LayoutContext must produce narrower measures than fixed-cell for
    // strings with narrow glyphs. Proves proportional width is wired through to layout.
    const ctrls = @import("../controls/controls.zig");
    var tb = ctrls.TextBlock.init("iW");

    var ctx = AtlasContext{ .atlas = &ga.test_atlas };
    const atlas_ctx = atlasLayoutContext(&ga.test_atlas, &ctx);
    const fixed_ctx = layoutContext(font8x8_metrics);

    const d_atlas = tb.control.measure(.{ .w = 200, .h = 200 }, atlas_ctx);
    const d_fixed = tb.control.measure(.{ .w = 200, .h = 200 }, fixed_ctx);
    // "iW": atlas = 13px, fixed-cell = 16px. Atlas desired_w < fixed desired_w.
    try std.testing.expect(d_atlas.w < d_fixed.w);
    try std.testing.expectEqual(@as(u16, 13), d_atlas.w);
    try std.testing.expectEqual(@as(u16, 16), d_fixed.w);
}

test "PixelSurface.drawTextAtlas: draws into surface using atlas proportional advances" {
    // Draw "iW" via drawTextAtlas. 'i' is at atlas u_start=0, v_start=0, bearing_x=1.
    // With bearing_y=6 and line_height=8: ink_dy = 0 + (8 - 6) = 2. Ink at col ink_dx+gx:
    // ink_dx = 0 + bearing_x(1) = 1; 'i' glyph has ink at gx=1 → pixel col = 1+1 = 2, row 2.
    // 'W' starts at pen_x=4 (advance of 'i'). 'W' has bearing_y=6 → ink_dy=2. First ink row
    // of 'W' (u_start=6, gx=0 in sheet → sheet col 6, row 0 = 255) lands at px=4, py=2.
    const W = 13;
    const H = 8;
    var ps = try PixelSurface.init(std.testing.allocator, W, H);
    defer ps.deinit(std.testing.allocator);

    ps.drawTextAtlas(&ga.test_atlas, 0, 0, W, H, "iW", 0xFFFFFF, 0x000000);

    // 'i' ink at (col=2, row=2) must be fg=white.
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 2));
    // 'W' first-row ink at (col=4, row=2) must be fg=white.
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(4, 2));
    // Col=3 (gap between 'i' and 'W' backgrounds) must be bg=black.
    try std.testing.expectEqual(@as(Rgba, 0x000000), ps.get(3, 2));
}

test "PixelSurface.metrics: an atlas face routes drawTextPixel through the atlas (present-path wiring)" {
    // The present-path wiring: with an atlas face on `ps.metrics`, the generic drawTextPixel (which every control
    // paint body reaches via PixelPainter.drawText) must produce the SAME pixels as an explicit
    // drawTextAtlas — i.e. proportional, atlas-driven text — without any control code change.
    const W = 13;
    const H = 8;
    var ref = try PixelSurface.init(std.testing.allocator, W, H);
    defer ref.deinit(std.testing.allocator);
    var via = try PixelSurface.init(std.testing.allocator, W, H);
    defer via.deinit(std.testing.allocator);

    ref.drawTextAtlas(&ga.test_atlas, 0, 0, W, H, "iW", 0xFFFFFF, 0x000000);
    var actx = AtlasContext{ .atlas = &ga.test_atlas };
    via.metrics = atlasMetrics(&actx); // an atlas face → drawTextPixel now delegates
    via.drawTextPixel(0, 0, W, H, "iW", 0xFFFFFF, 0x000000);

    try std.testing.expectEqualSlices(u32, ref.pixels, via.pixels);
    // And the atlas path is genuinely proportional: 'W' begins at pen col 4 (the advance of 'i'=4),
    // NOT at the fixed 8-px bitmap cell — so col 4 row 2 is inked, distinguishing it from the bitmap path.
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), via.get(4, 2));
}

test "PixelSurface.metrics: a bitmap face keeps the monospace path — the two faces diverge (coexistence)" {
    // Coexistence proof: the SAME drawTextPixel call renders differently under the two faces —
    // the monospace bitmap path (the default) is preserved, the proportional path is opt-in.
    const W = 20;
    const H = 8;
    var mono = try PixelSurface.init(std.testing.allocator, W, H);
    defer mono.deinit(std.testing.allocator);
    var prop = try PixelSurface.init(std.testing.allocator, W, H);
    defer prop.deinit(std.testing.allocator);

    try std.testing.expect(mono.metrics.face == .bitmap); // default is the bitmap path
    mono.drawTextPixel(0, 0, W, H, "iW", 0xFFFFFF, 0x000000); // fixed 8-px cells → 'W' at col 8

    var pctx = AtlasContext{ .atlas = &ga.test_atlas };
    prop.metrics = atlasMetrics(&pctx);
    prop.drawTextPixel(0, 0, W, H, "iW", 0xFFFFFF, 0x000000); // proportional → 'W' at col 4

    // The buffers must differ: monospace vs proportional place 'W' at different columns.
    try std.testing.expect(!std.mem.eql(u32, mono.pixels, prop.pixels));
}

test "PixelSurface.drawTextAtlas: clips at surface boundary and clip args" {
    // Surface 6×8. drawTextAtlas with clip_x1=6, clip_y1=8 → surface bounds = effective clip.
    var ps = try PixelSurface.init(std.testing.allocator, 6, 8);
    defer ps.deinit(std.testing.allocator);
    // No panic, no OOB write.
    ps.drawTextAtlas(&ga.test_atlas, 0, 0, 6, 8, "iWAi", 0xFFFFFF, 0x000000);
    // clip_x1 > surface width is clamped to surface width — no OOB.
    ps.drawTextAtlas(&ga.test_atlas, 0, 0, 9999, 9999, "iW", 0xFFFFFF, 0x000000);
}

// ── paintNode recursion — mixed native/cell subtrees (the S1-gap closer: S6/S9 flagged) ────────────
//
// Stubs that let a test compose an ARBITRARY native↑/cell↓ tree with controllable arranged rects. The
// real controls' measure/arrange bake cell insets; here a test sets `control.rect` directly (PIXEL
// coords, cell-grid-aligned where a cell leaf must land) so the geometry is exact and the assertions
// pin specific pixels. The frame stub paints only its 1px border ring (interior untouched, so a child
// shows through); the cell leaf renders a known glyph cell; both report whether their body ran.

/// A native container: paints a 1px border ring in `accent` (resolved), leaves the interior untouched,
/// and exposes `kids` as children so the dispatcher descends. Mirrors a real Border/GroupBox/Card frame.
const FrameStub = struct {
    control: core.Control,
    kids: []const *core.Control,
    painted: bool = false,

    const vtable = core.Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
    };
    fn init(kids: []const *core.Control) FrameStub {
        return .{ .control = .{ .vtable = &vtable }, .kids = kids };
    }
    fn measureFn(_: *core.Control, avail: core.Size, _: core.LayoutContext) core.Size {
        return avail;
    }
    fn arrangeFn(_: *core.Control, _: core.Rect) void {}
    fn renderFn(_: *const core.Control, _: *core.Surface) void {}
    fn childrenFn(c: *const core.Control) []const *core.Control {
        const self: *const FrameStub = @fieldParentPtr("control", c);
        return self.kids;
    }
    fn paintFn(c: *const core.Control, painter_op: *anyopaque, rect: core.Rect, theme: *const core.Theme) void {
        const self: *FrameStub = @constCast(@fieldParentPtr("control", c));
        self.painted = true;
        const painter = PixelPainter.from(painter_op);
        const ink = painter.ink(theme, .accent);
        const r = PixelRect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
        // 1px ring: top/left/right/bottom edges only (interior left for the child to show through).
        painter.fillRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = 1 }, ink);
        painter.fillRect(.{ .x = r.x, .y = r.y +| r.h -| 1, .w = r.w, .h = 1 }, ink);
        painter.fillRect(.{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, ink);
        painter.fillRect(.{ .x = r.x +| r.w -| 1, .y = r.y, .w = 1, .h = r.h }, ink);
    }
};

/// A native leaf: fills its WHOLE arranged rect with `danger` (resolved). Used to prove a native child
/// of a native parent paints directly to pixels AND is clipped inside the parent.
const FillStub = struct {
    control: core.Control,
    painted: bool = false,
    const vtable = core.Control.VTable{
        .measure = mFn,
        .arrange = aFn,
        .render = rFn,
        .children = cFn,
        .paint = pFn,
    };
    fn init() FillStub {
        return .{ .control = .{ .vtable = &vtable } };
    }
    fn mFn(_: *core.Control, avail: core.Size, _: core.LayoutContext) core.Size {
        return avail;
    }
    fn aFn(_: *core.Control, _: core.Rect) void {}
    fn rFn(_: *const core.Control, _: *core.Surface) void {}
    fn cFn(_: *const core.Control) []const *core.Control {
        return &.{};
    }
    fn pFn(c: *const core.Control, painter_op: *anyopaque, rect: core.Rect, theme: *const core.Theme) void {
        const self: *FillStub = @constCast(@fieldParentPtr("control", c));
        self.painted = true;
        const painter = PixelPainter.from(painter_op);
        const ink = painter.ink(theme, .danger);
        painter.fillRect(.{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h }, ink);
    }
};

/// A paintless cell leaf rendering a glyph cell at a given cell coordinate — its `render` writes into the
/// CellAdapter surface (the caller's up-front render), and the dispatcher rasterizes its region. `cell_x`/
/// `cell_y` are where it draws so the test can place it under a frame's interior.
const CellLeafStub = struct {
    control: core.Control,
    cell_x: u16,
    cell_y: u16,
    glyph: []const u8,
    const vtable = core.Control.VTable{
        .measure = mFn,
        .arrange = aFn,
        .render = rFn,
        .children = cFn,
        // no .paint ⇒ always cell
    };
    fn init(cx: u16, cy: u16, glyph: []const u8) CellLeafStub {
        return .{ .control = .{ .vtable = &vtable }, .cell_x = cx, .cell_y = cy, .glyph = glyph };
    }
    fn mFn(_: *core.Control, avail: core.Size, _: core.LayoutContext) core.Size {
        return avail;
    }
    fn aFn(_: *core.Control, _: core.Rect) void {}
    fn cFn(_: *const core.Control) []const *core.Control {
        return &.{};
    }
    fn rFn(c: *const core.Control, s: *core.Surface) void {
        const self: *const CellLeafStub = @fieldParentPtr("control", c);
        s.putCluster(self.cell_x, self.cell_y, self.glyph, 1, .default, .default);
    }
};

test "paintNode (a): native frame containing a CELL leaf — frame native AND the text rasterized inside" {
    // The headline gap: a native container that paints its frame AND descends into a cell child. Frame
    // at (0,0) 24×24 px (3×3 cells at 8px); the cell leaf 'h' lands at cell (1,1) = pixel (8,8), inside.
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    var ps = try PixelSurface.init(std.testing.allocator, 24, 24);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var leaf = CellLeafStub.init(1, 1, "h"); // cell (1,1) = the frame interior
    leaf.control.rect = .{ .x = 8, .y = 8, .w = 8, .h = 8 };
    var kids = [_]*core.Control{&leaf.control};
    var frame = FrameStub.init(&kids);
    frame.control.rect = .{ .x = 0, .y = 0, .w = 24, .h = 24 };

    // Caller contract: render the cell tree into the adapter first (the leaf writes its 'h' cell).
    leaf.control.render(&adapter.surface);

    paintControl(&frame.control, &ps, &s7_native_theme, &adapter);

    try std.testing.expect(frame.painted); // the frame painted natively
    const accent = default_pixel_theme.color(.accent);
    // Frame ring present (native): top-left corner + a top-edge pixel.
    try std.testing.expectEqual(accent, ps.get(0, 0));
    try std.testing.expectEqual(accent, ps.get(12, 0));
    try std.testing.expectEqual(accent, ps.get(23, 23)); // bottom-right corner
    // Interior just inside the ring is NOT inked by the frame (left for the child).
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(4, 4));
    // The CELL leaf 'h' rasterized at cell (1,1): 'h' (0x68) row 0 = 0xE0 → cols 0,1,2 lit at px (8,9,10), y=8.
    const fg = default_pixel_theme.fg;
    try std.testing.expectEqual(fg, ps.get(8, 8));
    try std.testing.expectEqual(fg, ps.get(9, 8));
    try std.testing.expectEqual(fg, ps.get(10, 8));
}

test "paintNode (b): native frame with a NATIVE child — both native, child clipped inside the parent" {
    var ps = try PixelSurface.init(std.testing.allocator, 24, 24);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var child = FillStub.init();
    child.control.rect = .{ .x = 8, .y = 8, .w = 8, .h = 8 }; // interior block
    var kids = [_]*core.Control{&child.control};
    var frame = FrameStub.init(&kids);
    frame.control.rect = .{ .x = 0, .y = 0, .w = 24, .h = 24 };

    paintControl(&frame.control, &ps, &s7_native_theme, &adapter);

    try std.testing.expect(frame.painted);
    try std.testing.expect(child.painted); // the native child painted directly to pixels
    const accent = default_pixel_theme.color(.accent);
    const danger = default_pixel_theme.color(.danger);
    try std.testing.expectEqual(accent, ps.get(0, 0)); // frame ring
    try std.testing.expectEqual(danger, ps.get(8, 8)); // child fill (its own rect)
    try std.testing.expectEqual(danger, ps.get(15, 15)); // child fill far corner (8+8-1)
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(16, 16)); // outside the child, interior untouched
}

test "paintNode (b'): a NATIVE child arranged OUTSIDE its parent is clipped to the parent's rect" {
    // Clip nesting: the child's rect pokes past the parent; the dispatcher clips it to parent∩child so it
    // can never paint outside the parent. Parent (0,0,16,16); child arranged (8,8,16,16) → only (8..15) shows.
    var ps = try PixelSurface.init(std.testing.allocator, 32, 32);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var child = FillStub.init();
    child.control.rect = .{ .x = 8, .y = 8, .w = 16, .h = 16 }; // extends to (24,24), past the parent
    var kids = [_]*core.Control{&child.control};
    var frame = FrameStub.init(&kids);
    frame.control.rect = .{ .x = 0, .y = 0, .w = 16, .h = 16 };

    paintControl(&frame.control, &ps, &s7_native_theme, &adapter);

    const danger = default_pixel_theme.color(.danger);
    try std.testing.expectEqual(danger, ps.get(15, 15)); // inside the parent → painted
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(16, 16)); // past the parent's edge → CLIPPED, untouched
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(23, 23)); // child's nominal far corner → clipped away
}

test "paintNode (c): 3-deep mix native>cell>native composites correctly" {
    // native FRAME ⊃ cell FRAME-ish leaf ⊃ native FILL. The middle node is cell (rasterized), and the
    // native grandchild must STILL paint natively over the flushed cells (the ancestor_flushed handoff).
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    var ps = try PixelSurface.init(std.testing.allocator, 32, 32);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    // Grandchild: a native fill at cell (2,2) = pixel (16,16), 8×8.
    var gchild = FillStub.init();
    gchild.control.rect = .{ .x = 16, .y = 16, .w = 8, .h = 8 };
    var g_kids = [_]*core.Control{&gchild.control};

    // Middle: a CELL node (no paint) that renders a glyph at cell (1,1)=pixel(8,8) AND owns the native
    // grandchild as a child. A paintless container: its cell render writes its own cell; the dispatcher
    // flushes its region, then descends to the native grandchild.
    const CellContainer = struct {
        control: core.Control,
        kids: []const *core.Control,
        const vt = core.Control.VTable{
            .measure = m,
            .arrange = a,
            .render = r,
            .children = ch,
            // no .paint ⇒ cell
        };
        fn m(_: *core.Control, avail: core.Size, _: core.LayoutContext) core.Size {
            return avail;
        }
        fn a(_: *core.Control, _: core.Rect) void {}
        fn r(_: *const core.Control, s: *core.Surface) void {
            s.putCluster(1, 1, "h", 1, .default, .default); // cell (1,1) = pixel (8,8), the interior
        }
        fn ch(c: *const core.Control) []const *core.Control {
            const self: *const @This() = @fieldParentPtr("control", c);
            return self.kids;
        }
    };
    // The middle node is arranged in the frame's INTERIOR (8,8)..(24,24) — so its region flush never
    // clobbers the frame's outer ring (a real cell child of a frame is inset, not coincident with it).
    var middle = CellContainer{ .control = .{ .vtable = &CellContainer.vt }, .kids = &g_kids };
    middle.control.rect = .{ .x = 8, .y = 8, .w = 16, .h = 16 };
    var m_kids = [_]*core.Control{&middle.control};

    var frame = FrameStub.init(&m_kids);
    frame.control.rect = .{ .x = 0, .y = 0, .w = 32, .h = 32 };

    // Up-front cell render (the middle node's 'h' cell).
    middle.control.render(&adapter.surface);

    paintControl(&frame.control, &ps, &s7_native_theme, &adapter);

    try std.testing.expect(frame.painted);
    try std.testing.expect(gchild.painted);
    const accent = default_pixel_theme.color(.accent);
    const danger = default_pixel_theme.color(.danger);
    const fg = default_pixel_theme.fg;
    try std.testing.expectEqual(accent, ps.get(0, 0)); // outer native frame ring
    // Middle cell node rasterized its 'h' at cell (1,1) = pixel (8,8): cols 0,1,2 lit.
    try std.testing.expectEqual(fg, ps.get(8, 8));
    try std.testing.expectEqual(fg, ps.get(10, 8));
    // Native grandchild painted OVER the flushed cells at (16,16): danger fill present.
    try std.testing.expectEqual(danger, ps.get(16, 16));
    try std.testing.expectEqual(danger, ps.get(23, 23));
}

test "paintNode (d): the fully-cell tree is BYTE-IDENTICAL to the legacy flat flush (dual-mode invariant)" {
    // A native-backend surface but a wholly paintless tree → every node rasterizes via the adapter. The
    // result must equal `adapter.flush()` over the whole surface (the pre-recursion behaviour). Render the
    // same cell scene twice and compare pixel buffers: recursion path vs a direct whole-surface flush.
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();

    // Reference: direct whole-surface flush.
    var ps_ref = try PixelSurface.init(std.testing.allocator, 24, 16);
    defer ps_ref.deinit(std.testing.allocator);
    ps_ref.theme = &default_pixel_theme;
    var adapter_ref = try CellAdapter.init(std.testing.allocator, &ps_ref);
    defer adapter_ref.deinit(std.testing.allocator);
    adapter_ref.surface.putCluster(0, 0, "h", 1, .default, .default);
    adapter_ref.surface.putCluster(1, 1, "i", 1, .default, .default);
    adapter_ref.flush();

    // Recursion: a paintless cell container holding two paintless cell leaves, dispatched via paintControl.
    var ps_rec = try PixelSurface.init(std.testing.allocator, 24, 16);
    defer ps_rec.deinit(std.testing.allocator);
    ps_rec.theme = &default_pixel_theme;
    var adapter_rec = try CellAdapter.init(std.testing.allocator, &ps_rec);
    defer adapter_rec.deinit(std.testing.allocator);

    var l0 = CellLeafStub.init(0, 0, "h");
    l0.control.rect = .{ .x = 0, .y = 0, .w = 8, .h = 8 };
    var l1 = CellLeafStub.init(1, 1, "i");
    l1.control.rect = .{ .x = 8, .y = 8, .w = 8, .h = 8 };
    var kids = [_]*core.Control{ &l0.control, &l1.control };

    // A paintless root container so the WHOLE tree is cell (the dual-mode case): `paintControl` takes the
    // legacy whole-surface flush — the path that must stay byte-identical.
    const PaintlessRoot = struct {
        control: core.Control,
        kids: []const *core.Control,
        const vt = core.Control.VTable{ .measure = m, .arrange = a, .render = r, .children = ch };
        fn m(_: *core.Control, avail: core.Size, _: core.LayoutContext) core.Size {
            return avail;
        }
        fn a(_: *core.Control, _: core.Rect) void {}
        fn r(_: *const core.Control, _: *core.Surface) void {}
        fn ch(c: *const core.Control) []const *core.Control {
            const self: *const @This() = @fieldParentPtr("control", c);
            return self.kids;
        }
    };
    var proot = PaintlessRoot{ .control = .{ .vtable = &PaintlessRoot.vt }, .kids = &kids };
    proot.control.rect = .{ .x = 0, .y = 0, .w = 24, .h = 16 };

    // Up-front render both leaves into the recursion adapter, then dispatch (paintless root ⇒ whole flush).
    l0.control.render(&adapter_rec.surface);
    l1.control.render(&adapter_rec.surface);
    paintControl(&proot.control, &ps_rec, &s7_native_theme, &adapter_rec);

    // Byte-identical buffers.
    try std.testing.expectEqualSlices(u32, ps_ref.pixels, ps_rec.pixels);
}

test "paintNode (d, recursion): a cell root over a native sibling flushes ONCE; its cell child does not re-flush over the native ink" {
    // `paintControl`'s paintless-root fast path never reaches `paintNode`; `paintControlPolicy` under a
    // native theme does. The root is paintless (flushes its whole region first); a native FillStub child
    // then paints over it; a SECOND paintless child overlapping the fill must be skipped
    // (`ancestor_flushed`), else its own region flush would clobber the native ink.
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    var ps = try PixelSurface.init(std.testing.allocator, 24, 16);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var fill = FillStub.init();
    fill.control.rect = .{ .x = 8, .y = 0, .w = 8, .h = 8 };
    var cell_kid = CellLeafStub.init(0, 0, "h");
    cell_kid.control.rect = .{ .x = 0, .y = 0, .w = 24, .h = 16 }; // covers the fill
    var kids = [_]*core.Control{ &fill.control, &cell_kid.control };

    const PaintlessRoot = struct {
        control: core.Control,
        kids: []const *core.Control,
        const vt = core.Control.VTable{ .measure = m, .arrange = a, .render = r, .children = ch };
        fn m(_: *core.Control, avail: core.Size, _: core.LayoutContext) core.Size {
            return avail;
        }
        fn a(_: *core.Control, _: core.Rect) void {}
        fn r(_: *const core.Control, _: *core.Surface) void {}
        fn ch(c: *const core.Control) []const *core.Control {
            const self: *const @This() = @fieldParentPtr("control", c);
            return self.kids;
        }
    };
    var root = PaintlessRoot{ .control = .{ .vtable = &PaintlessRoot.vt }, .kids = &kids };
    root.control.rect = .{ .x = 0, .y = 0, .w = 24, .h = 16 };

    cell_kid.control.render(&adapter.surface);
    paintControlPolicy(&root.control, &ps, &s7_native_theme, &adapter, .{});

    try std.testing.expect(fill.painted);
    const danger = default_pixel_theme.color(.danger);
    try std.testing.expectEqual(danger, ps.get(8, 0)); // the native fill survived the cell sibling
    try std.testing.expectEqual(danger, ps.get(15, 7));
}

test "CellAdapter.setOriginY: snaps down to a whole cell row and sets both origins together" {
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps.deinit(std.testing.allocator);
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 8), adapter.setOriginY(13)); // font8x8: cell_h 8
    try std.testing.expectEqual(@as(u32, 8), ps.origin_y);
    try std.testing.expectEqual(@as(u16, 1), adapter.surface.origin_y);
    try std.testing.expectEqual(@as(u32, 0), adapter.setOriginY(7));
    try std.testing.expectEqual(@as(u32, 0), ps.origin_y);
    try std.testing.expectEqual(@as(u16, 0), adapter.surface.origin_y);
    try std.testing.expectEqual(@as(u32, 16), adapter.setOriginY(16));
    try std.testing.expectEqual(@as(u16, 2), adapter.surface.origin_y);
}

test "PixelSurface.wrap: pitch below width and a short buffer are errors; a tight last row is fine" {
    var buf: [34]u32 = @splat(0);
    try std.testing.expectError(error.BadPitch, PixelSurface.wrap(&buf, 10, 3, 9, .{}));
    try std.testing.expectError(error.BufferTooSmall, PixelSurface.wrap(buf[0..33], 10, 3, 12, .{})); // needs 12*2+10 = 34
    const ps = try PixelSurface.wrap(&buf, 10, 3, 12, .{}); // 12*2+10 = 34 fits
    try std.testing.expectEqual(@as(u32, 12), ps.pitch);
    try std.testing.expectEqual(@as(usize, 34), @as(usize, ps.pitch) * (ps.height - 1) + ps.width);
}

// ── S10 geometric primitive tests (task 01KW1FGEK) ───────────────────────────────────────────────

test "fillTriangle: axis-aligned right triangle fills the right pixels" {
    // Vertices: (0,0), (4,0), (0,4) — a lower-left right triangle on a 6×6 surface.
    var ps = try PixelSurface.init(std.testing.allocator, 6, 6);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 6, .h = 6 });
    const col: Rgba = 0xFF0000;
    painter.fillTriangle(0, 0, 4, 0, 0, 4, col);
    // The diagonal goes from (4,0) to (0,4): at row y, the rightmost x is 4-y.
    // Row 0: x=[0..4] all filled.
    try std.testing.expectEqual(col, ps.get(0, 0));
    try std.testing.expectEqual(col, ps.get(4, 0));
    // Row 2: x=[0..2] filled, x=3 outside.
    try std.testing.expectEqual(col, ps.get(0, 2));
    try std.testing.expectEqual(col, ps.get(2, 2));
    // Row 4: x=[0..0] only (the tip).
    try std.testing.expectEqual(col, ps.get(0, 4));
    // Outside the triangle: (5,0) untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(5, 0));
    // Row 5: completely outside.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 5));
}

test "fillTriangle: upward-pointing equilateral-ish triangle (▲ shape)" {
    // Vertices: (4,0) top, (0,4) bottom-left, (8,4) bottom-right — approximates ▲ on a 10×6 surface.
    var ps = try PixelSurface.init(std.testing.allocator, 10, 6);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 10, .h = 6 });
    const col: Rgba = 0x00FF00;
    painter.fillTriangle(4, 0, 0, 4, 8, 4, col);
    // Apex (4,0) must be filled.
    try std.testing.expectEqual(col, ps.get(4, 0));
    // Base row y=4: x=[0..8] filled (the full base).
    try std.testing.expectEqual(col, ps.get(0, 4));
    try std.testing.expectEqual(col, ps.get(8, 4));
    // Centre of triangle — should be inside.
    try std.testing.expectEqual(col, ps.get(4, 2));
    // Outside the bounding box: (9,4) and (4,5) untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(9, 4));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(4, 5));
}

test "fillTriangle: clips to the painter rect (S1 containment)" {
    // Triangle spans the full 8×8 surface but the painter clip is [2,6)×[2,6).
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 2, .y = 2, .w = 4, .h = 4 });
    painter.fillTriangle(0, 0, 7, 0, 0, 7, 0xFFFFFF);
    // Nothing outside the clip should be written.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(1, 1));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(6, 6));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(7, 7));
    // At least the clip origin (2,2) may be filled if it's inside the triangle.
    // (0,0)-(7,0)-(0,7) diagonal: at (2,2), is it inside? Yes: 2+2=4 < 7. Row 2, x≤5.
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 2));
}

test "fillTriangle: degenerate — all three vertices on the same row draws a horizontal segment" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 8, .h = 8 });
    // All on row 3: segment from x=1 to x=5.
    painter.fillTriangle(1, 3, 5, 3, 3, 3, 0xAAAAAA);
    try std.testing.expectEqual(@as(Rgba, 0xAAAAAA), ps.get(1, 3));
    try std.testing.expectEqual(@as(Rgba, 0xAAAAAA), ps.get(5, 3));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 3));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(6, 3));
    // No other rows written.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 2));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 4));
}

test "fillTriangle: zero-area triangle (two vertices identical) draws exactly its one edge" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 4, .h = 4 });
    // Two vertices identical — degenerates to a line or point.
    painter.fillTriangle(1, 1, 1, 1, 3, 3, 0x111111);
    // The degenerate triangle collapses to its one real edge: the diagonal (1,1)-(3,3), nothing else.
    for (0..4) |y| for (0..4) |x| {
        const want: Rgba = if (x == y and x >= 1) 0x111111 else 0;
        try std.testing.expectEqual(want, ps.get(@intCast(x), @intCast(y)));
    };
}

// ── strokeLine tests ─────────────────────────────────────────────────────────────────────────────

test "strokeLine: horizontal line — all pixels on that row filled" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 4);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 8, .h = 4 });
    painter.strokeLine(1, 2, 6, 2, 0x0000FF, 1);
    // All columns 1..6 on row 2 must be written.
    var x: u32 = 1;
    while (x <= 6) : (x += 1) try std.testing.expectEqual(@as(Rgba, 0x0000FF), ps.get(x, 2));
    // Columns 0 and 7 untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 2));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(7, 2));
    // Other rows untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 1));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 3));
}

test "strokeLine: vertical line — all pixels on that column filled" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 4, .h = 8 });
    painter.strokeLine(2, 1, 2, 6, 0xFF0000, 1);
    var y: u32 = 1;
    while (y <= 6) : (y += 1) try std.testing.expectEqual(@as(Rgba, 0xFF0000), ps.get(2, y));
    // Row 0 and 7 untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 7));
    // Other columns untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(1, 3));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 3));
}

test "strokeLine: shallow diagonal (dx > dy) — endpoints hit" {
    var ps = try PixelSurface.init(std.testing.allocator, 10, 5);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 10, .h = 5 });
    painter.strokeLine(0, 0, 8, 2, 0x00FFFF, 1);
    // Endpoints must be written.
    try std.testing.expectEqual(@as(Rgba, 0x00FFFF), ps.get(0, 0));
    try std.testing.expectEqual(@as(Rgba, 0x00FFFF), ps.get(8, 2));
}

test "strokeLine: steep diagonal (dy > dx) — endpoints hit" {
    var ps = try PixelSurface.init(std.testing.allocator, 5, 10);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 5, .h = 10 });
    painter.strokeLine(1, 0, 3, 8, 0xFF00FF, 1);
    // Endpoints hit.
    try std.testing.expectEqual(@as(Rgba, 0xFF00FF), ps.get(1, 0));
    try std.testing.expectEqual(@as(Rgba, 0xFF00FF), ps.get(3, 8));
}

test "strokeLine: zero-length line (x0==x1, y0==y1) draws a single pixel" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 4, .h = 4 });
    painter.strokeLine(2, 2, 2, 2, 0xFFFFFF, 1);
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 2));
    // Neighbours untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(1, 2));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 2));
}

test "strokeLine: clips to the painter rect (S1 containment)" {
    // A horizontal line from (0,0) to (7,0) on a surface where the clip starts at x=3.
    var ps = try PixelSurface.init(std.testing.allocator, 8, 4);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 3, .y = 0, .w = 5, .h = 4 });
    painter.strokeLine(0, 0, 7, 0, 0xABCDEF, 1);
    // Columns 0..2 are outside the clip — must be untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 0));
    // Columns 3..7 are inside the clip — written (the line runs through them).
    try std.testing.expectEqual(@as(Rgba, 0xABCDEF), ps.get(3, 0));
    try std.testing.expectEqual(@as(Rgba, 0xABCDEF), ps.get(7, 0));
}

test "strokeLine: thickness=2 paints a wider band" {
    var ps = try PixelSurface.init(std.testing.allocator, 10, 6);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 10, .h = 6 });
    // Horizontal line at y=3, thickness=2 → rows 2 and 3 painted.
    painter.strokeLine(0, 3, 9, 3, 0x888888, 2);
    try std.testing.expectEqual(@as(Rgba, 0x888888), ps.get(5, 2));
    try std.testing.expectEqual(@as(Rgba, 0x888888), ps.get(5, 3));
    // Row above and below the band untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(5, 1));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(5, 4));
}

// ── fillCircle / strokeCircle tests ─────────────────────────────────────────────────────────────

test "fillCircle: r=0 draws a single pixel at the centre" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 4, .h = 4 });
    painter.fillCircle(2, 2, 0, 0xFFFFFF);
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 2));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(1, 2));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 2));
}

test "fillCircle: r=2 fills inside the circle, leaves outside empty" {
    // 7×7 surface, circle at (3,3) r=2.
    var ps = try PixelSurface.init(std.testing.allocator, 7, 7);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 7, .h = 7 });
    painter.fillCircle(3, 3, 2, 0x00FF00);
    // Centre must be filled.
    try std.testing.expectEqual(@as(Rgba, 0x00FF00), ps.get(3, 3));
    // Edge of circle: (3, 1) and (3, 5) are on the boundary (dy=2, dx=0 → inside r²=4+0=4, just on it).
    try std.testing.expectEqual(@as(Rgba, 0x00FF00), ps.get(3, 1));
    try std.testing.expectEqual(@as(Rgba, 0x00FF00), ps.get(3, 5));
    // Left/right extremes: (1,3) and (5,3).
    try std.testing.expectEqual(@as(Rgba, 0x00FF00), ps.get(1, 3));
    try std.testing.expectEqual(@as(Rgba, 0x00FF00), ps.get(5, 3));
    // Outside: corner (0,0) and beyond.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(6, 6));
}

test "fillCircle: clips to the painter rect (S1 containment)" {
    // Circle at (4,4) r=3 on a 10×10 surface, but painter clip is [0,4)×[0,4).
    var ps = try PixelSurface.init(std.testing.allocator, 10, 10);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 4, .h = 4 });
    painter.fillCircle(4, 4, 3, 0xFF0000);
    // Nothing outside the [0,4)×[0,4) clip must be written.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(4, 4));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(9, 9));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 4));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(4, 0));
}

test "fillCircle: r=3 full disc — spot-checks inside vs just outside" {
    // 9×9 surface, circle at (4,4) r=3: all pixels with dist²<=9 filled, dist²>9 empty.
    var ps = try PixelSurface.init(std.testing.allocator, 9, 9);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 9, .h = 9 });
    painter.fillCircle(4, 4, 3, 0x0000FF);
    // Spot-check: (4,4) centre — inside.
    try std.testing.expectEqual(@as(Rgba, 0x0000FF), ps.get(4, 4));
    // (4,1): dy=3, dx=0 → dist²=9 — on boundary, filled.
    try std.testing.expectEqual(@as(Rgba, 0x0000FF), ps.get(4, 1));
    // (2,2): dx=2,dy=2 → dist²=8 ≤ 9 — inside.
    try std.testing.expectEqual(@as(Rgba, 0x0000FF), ps.get(2, 2));
    // (1,4): dx=3, dy=0 — on boundary, filled.
    try std.testing.expectEqual(@as(Rgba, 0x0000FF), ps.get(1, 4));
    // (0,0): dist²=32 — outside.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
    // (8,8): outside.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(8, 8));
}

test "strokeCircle: r=3 outlines the circle perimeter, centre empty" {
    var ps = try PixelSurface.init(std.testing.allocator, 9, 9);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 9, .h = 9 });
    painter.strokeCircle(4, 4, 3, 0xFFFF00);
    // The top/bottom/left/right cardinal points are on the perimeter.
    try std.testing.expectEqual(@as(Rgba, 0xFFFF00), ps.get(4, 1)); // top
    try std.testing.expectEqual(@as(Rgba, 0xFFFF00), ps.get(4, 7)); // bottom
    try std.testing.expectEqual(@as(Rgba, 0xFFFF00), ps.get(1, 4)); // left
    try std.testing.expectEqual(@as(Rgba, 0xFFFF00), ps.get(7, 4)); // right
    // Centre is NOT filled by stroke.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(4, 4));
    // Well outside.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(8, 8));
}

test "strokeCircle: r=0 draws a single pixel" {
    var ps = try PixelSurface.init(std.testing.allocator, 4, 4);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 4, .h = 4 });
    painter.strokeCircle(2, 2, 0, 0xFFFFFF);
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 2));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(1, 2));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(3, 2));
}

test "strokeCircle: clips to the painter rect (S1 containment)" {
    var ps = try PixelSurface.init(std.testing.allocator, 10, 10);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 3, .y = 3, .w = 4, .h = 4 });
    // Circle at (5,5) r=4 — extends to x=1,9 and y=1,9, but clip is [3,7)×[3,7).
    painter.strokeCircle(5, 5, 4, 0xAA00AA);
    // Outside the clip must be untouched.
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 5));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(9, 5));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(5, 0));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(5, 9));
}

// ── S10: the dual-mode showcase end-to-end (the arrange-on-pixel reconciliation) ───────────────────
// These pin the EXACT contract the dual-mode gallery (prism.gallery + user/win/prismdemo.zig) relies on (rendering-projections.md §"The
// native-widget arc", the S10 open-question): the SAME real-control tree renders NATIVE (proportional
// beveled widgets) or CELL (the terminal rasterization), switchable, with no cell↔native corruption.
//
// The reconciliation the open-question demanded the FIRST real scene to establish: a layout-only panel
// (StackPanel) is paintless ⇒ a CELL node in the native recursion, but its `renderFn` writes ONLY
// `fillBackground` (blank cells) — so even though the pixel arrange puts its `c.rect` in PIXEL units
// (cell coords its renderFn would mis-place), blanks are blanks: its `flushRegion` paints background,
// and every interactive leaf paints natively OVER that fill by the recursion.
// The cell-render-coord vs native-pixel-rect divergence (the open-question's hazard) therefore never
// manifests, because no LEAF participates as a cell node — they are all native. This is the design's
// "arrange the whole tree once on the pixel context" honored by an ALL-NATIVE interactive tree.

test "S10 showcase NATIVE: real Border⊃StackPanel⊃[Button,Checkbox] arranged on the PIXEL ctx paints native widgets" {
    const ctrls = @import("../controls/controls.zig");
    const deco = @import("../controls/decorators/decorators.zig");
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();

    // The representative tree. Every interactive leaf paints natively (the all-native contract).
    var btn = ctrls.Button.init("Run", &.{});
    var chk = ctrls.Checkbox.init("ready", true);
    var kids = [_]*core.Control{ &btn.control, &chk.control };
    var panel = ctrls.StackPanel.init(&kids); // layout-only, paintless ⇒ a cell node (blank fill only)
    var frame = deco.Border.init(&panel.control); // native frame (paint body)

    // Arrange on the PIXEL LayoutContext: Border inset = textWidth("│")×line_height = 8×8 px (one cell),
    // so children land cell-aligned in pixels — the open-question's coordinate reconciliation.
    const pctx = layoutContext(font8x8_metrics);
    const desired = frame.control.measure(.{ .w = 400, .h = 200 }, pctx);
    frame.control.arrange(.{ .x = 0, .y = 0, .w = desired.w, .h = desired.h });
    // Pixel rects (not cells): the frame spans `desired` PIXELS, the child is inset 8px.
    try std.testing.expect(desired.w >= 16 and desired.h >= 16); // at least frame + content in pixels
    try std.testing.expectEqual(@as(i32, 8), btn.control.rect.x); // first child inset one cell = 8 px

    var ps = try PixelSurface.init(std.testing.allocator, @intCast(desired.w), @intCast(desired.h));
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    // The caller contract: render the WHOLE cell tree into the adapter up front (the StackPanel's blank
    // fill lands here; the native leaves' stray cell renders are overpainted by their native paint).
    frame.control.render(&adapter.surface);

    // NATIVE backend: a pixel theme + default policy ⇒ resolve .native ⇒ the recursion paints widgets.
    ps.backend_policy = .{};
    paintSurface(&frame.control, &ps, &s7_native_theme, &adapter);

    // The Border painted its native frame as an ETCHED groove (its default .flat elevation): the OUTER
    // 1px line is recessed (bevel_dark top/left, bevel_light bottom/right), the INNER 1px wall inverted.
    // So the inner top-left wall pixel (1,1) is the raised lit token (bevel_light = white) — a STROKED
    // edge from the native paint body, NOT a rasterized box-drawing glyph (the dual-mode discriminator).
    try std.testing.expect(frame.control.paintEngages(&s7_native_theme));
    const bevel_light = default_pixel_theme.resolveCell(.white, false);
    const bevel_dark = default_pixel_theme.resolveCell(.black, false);
    try std.testing.expectEqual(bevel_light, ps.get(1, 1)); // inner raised groove wall (lit), native stroke
    try std.testing.expectEqual(bevel_light, ps.get(@intCast(desired.w - 1), 0)); // outer recessed light edge (br side, top-right)
    _ = bevel_dark;

    // The Button painted natively: its bevel frame lights the top edge with bevel_light (white). The
    // button sits at the StackPanel's first row inside the frame — its arranged pixel rect top-left.
    // Its native paint engaged (pixel theme) — proven by a lit bevel edge at its rect origin.
    try std.testing.expect(btn.control.paintEngages(&s7_native_theme));
    const bx: u32 = @intCast(btn.control.rect.x);
    const by: u32 = @intCast(btn.control.rect.y);
    try std.testing.expectEqual(bevel_light, ps.get(bx, by)); // the button's lit top-left bevel pixel
}

test "TextBlock native paint agrees with measure: '_' (bottom-row ink) survives an exactly-line_height-tall label" {
    // Regression (2026-07-03, metal-found via the wifiui panel): TextBlock painted at +control_pad on
    // both axes while measuring bare textWidth×line_height, so a label arranged EXACTLY at its measure
    // clipped the glyph's bottom pad rows — '_' (ink only on its bottom row) vanished ("underscores
    // read as spaces"), descenders were amputated, and the last columns were cut. Paint now inks at
    // the rect origin (vertically centered only when the rect is TALLER than one line).
    const ctrls = @import("../controls/controls.zig");
    var tb = ctrls.TextBlock.init("_");
    const pctx = layoutContext(font8x8_metrics);
    const d = tb.control.measure(.{ .w = 80, .h = 8 }, pctx);
    try std.testing.expectEqual(@as(u16, 8), d.w); // one glyph: 8 px — the exact-fit arrange below is the trap
    tb.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = 8 });

    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    tb.control.render(&adapter.surface);
    paintSurface(&tb.control, &ps, &s7_native_theme, &adapter);

    // font8x8 '_' = 0xFF on glyph row 7 (its ONLY ink). With origin-anchored paint the whole row lands
    // inside the 8px clip; under the old +pad offset it fell past the rect and read as a space.
    const fg = default_pixel_theme.resolveCell(s7_native_theme.color(.fg), false);
    try std.testing.expectEqual(fg, ps.get(0, 7)); // leftmost column too — no x-pad clipping the glyph
    try std.testing.expectEqual(fg, ps.get(7, 7)); // rightmost column of the full-width underscore row
}

test "a paint-capable node mounted after the first frame paints on a native surface with no per-node setup" {
    const ctrls = @import("../controls/controls.zig");
    const deco = @import("../controls/decorators/decorators.zig");

    var btn = ctrls.Button.init("Run", &.{});
    var chk = ctrls.Checkbox.init("ready", true);
    var kids = [_]*core.Control{ &btn.control, &chk.control };
    var panel = ctrls.StackPanel.init(&kids);
    var frame = deco.Border.init(&panel.control);

    // Nothing was ever walked or flagged: every node engages on a pixel theme, none on a cell theme.
    try std.testing.expect(frame.control.paintEngages(&s7_native_theme));
    try std.testing.expect(btn.control.paintEngages(&s7_native_theme));
    try std.testing.expect(chk.control.paintEngages(&s7_native_theme));
    try std.testing.expect(!btn.control.paintEngages(&s7_cell_theme));

    // A late-mounted control really paints: arrange it and paint straight through the native dispatcher.
    btn.control.arrange(.{ .x = 0, .y = 0, .w = 48, .h = 16 });
    var ps = try PixelSurface.init(std.testing.allocator, 48, 16);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    paintControlPolicy(&btn.control, &ps, &s7_native_theme, &adapter, .{});
    try std.testing.expectEqual(default_pixel_theme.resolveCell(.white, false), ps.get(0, 0)); // the button's lit bevel corner: not a blank hole
}

test "S10 showcase CELL: the SAME tree on a cell theme is PIXEL-IDENTICAL to the legacy CellAdapter flush" {
    // The dual-mode no-regression guarantee: flipping to cell mode (force-cell override OR a cell theme)
    // yields EXACTLY the pre-existing terminal rasterization — byte-for-byte the legacy `adapter.flush()`.
    const ctrls = @import("../controls/controls.zig");
    const deco = @import("../controls/decorators/decorators.zig");
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();

    // Build the SAME tree shape twice; arrange BOTH on the CELL context (cell mode lays out in cells).
    const buildAndFlush = struct {
        fn run(alloc: std.mem.Allocator, force_cell: bool, native_theme: bool) ![]u32 {
            var btn = ctrls.Button.init("Run", &.{});
            var chk = ctrls.Checkbox.init("ready", true);
            var kids = [_]*core.Control{ &btn.control, &chk.control };
            var panel = ctrls.StackPanel.init(&kids);
            var frame = deco.Border.init(&panel.control);

            const desired = frame.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
            frame.control.arrange(.{ .x = 0, .y = 0, .w = desired.w, .h = desired.h });

            const pw: u32 = @as(u32, desired.w) * 8;
            const ph: u32 = @as(u32, desired.h) * 8;
            var ps = try PixelSurface.init(alloc, pw, ph);
            ps.theme = &default_pixel_theme;
            var adapter = try CellAdapter.init(alloc, &ps);
            frame.control.render(&adapter.surface);
            const theme = if (native_theme) &s7_native_theme else &s7_cell_theme;
            const policy: BackendPolicy = if (force_cell) .{ .override = .cell } else .{};
            paintControlPolicy(&frame.control, &ps, theme, &adapter, policy);
            const out = try alloc.dupe(u32, ps.pixels);
            ps.deinit(alloc);
            adapter.deinit(alloc);
            return out;
        }
    }.run;

    // A) reference: the legacy path — a plain CellAdapter flush of the cell-rendered tree (no policy).
    const ref = blk: {
        var btn = ctrls.Button.init("Run", &.{}); // a pure cell button
        var chk = ctrls.Checkbox.init("ready", true);
        var kids = [_]*core.Control{ &btn.control, &chk.control };
        var panel = ctrls.StackPanel.init(&kids);
        var frame = deco.Border.init(&panel.control);
        const desired = frame.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
        frame.control.arrange(.{ .x = 0, .y = 0, .w = desired.w, .h = desired.h });
        var ps = try PixelSurface.init(std.testing.allocator, @as(u32, desired.w) * 8, @as(u32, desired.h) * 8);
        ps.theme = &default_pixel_theme;
        var adapter = try CellAdapter.init(std.testing.allocator, &ps);
        frame.control.render(&adapter.surface);
        adapter.flush();
        const out = try std.testing.allocator.dupe(u32, ps.pixels);
        ps.deinit(std.testing.allocator);
        adapter.deinit(std.testing.allocator);
        break :blk out;
    };
    defer std.testing.allocator.free(ref);

    // B) force-cell override on the NATIVE theme — must equal the reference (the force-cell toggle leg).
    const force_cell = try buildAndFlush(std.testing.allocator, true, true);
    defer std.testing.allocator.free(force_cell);
    try std.testing.expectEqualSlices(u32, ref, force_cell);

    // C) the cell theme (no override) — must ALSO equal the reference (the cell-theme toggle leg).
    const cell_theme = try buildAndFlush(std.testing.allocator, false, false);
    defer std.testing.allocator.free(cell_theme);
    try std.testing.expectEqualSlices(u32, ref, cell_theme);
}

// ── paints_subtree: the content-owning paint LEAF (the doubled-list fix, 01KW96 BUG #1) ──────────────

// Test-scoped synthetic controls with paint-counters: a CONTAINER (paints_subtree=true) holding one CHILD
// that also has a paint vtable. The walk must paint the container but NOT recurse into the child (the child
// drew nothing — the container owns the subtree paint). Mirrors how List/TableView draw all rows themselves.
const subtree_counters = struct {
    var container_paints: u32 = 0;
    var child_paints: u32 = 0;
    var child_ctrl: core.Control = undefined;
    var kids: [1]*core.Control = undefined;

    fn reset() void {
        container_paints = 0;
        child_paints = 0;
    }
    fn measureFixed(_: *core.Control, _: core.Size, _: core.LayoutContext) core.Size {
        return .{ .w = 20, .h = 20 };
    }
    fn arrangeNoop(_: *core.Control, _: core.Rect) void {}
    fn renderNoop(_: *const core.Control, _: *core.Surface) void {}
    fn noKids(_: *const core.Control) []const *core.Control {
        return &.{};
    }
    fn oneKid(_: *const core.Control) []const *core.Control {
        return &kids;
    }
    fn childPaint(_: *const core.Control, _: *anyopaque, _: core.Rect, _: *const core.Theme) void {
        child_paints += 1;
    }
    fn containerPaint(_: *const core.Control, _: *anyopaque, _: core.Rect, _: *const core.Theme) void {
        container_paints += 1;
    }
};

const subtree_child_vt = core.Control.VTable{
    .measure = subtree_counters.measureFixed,
    .arrange = subtree_counters.arrangeNoop,
    .render = subtree_counters.renderNoop,
    .children = subtree_counters.noKids,
    .paint = subtree_counters.childPaint,
};
const subtree_container_vt = core.Control.VTable{
    .measure = subtree_counters.measureFixed,
    .arrange = subtree_counters.arrangeNoop,
    .render = subtree_counters.renderNoop,
    .children = subtree_counters.oneKid,
    .paint = subtree_counters.containerPaint,
    .paints_subtree = true, // the leaf signal under test
};

test "paintNode: a native node's style.bg fills its rect before its paint body; its child is not restyled" {
    subtree_counters.reset();
    var plain_vt = subtree_container_vt;
    plain_vt.paints_subtree = false;
    subtree_counters.child_ctrl = .{ .vtable = &subtree_child_vt, .rect = .{ .x = 10, .y = 0, .w = 10, .h = 20 } };
    subtree_counters.kids[0] = &subtree_counters.child_ctrl;
    var container = core.Control{ .vtable = &plain_vt, .rect = .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .style = .{ .bg = .blue } };
    const theme = core.Theme{ .bg = .black, .fg = .green, .accent = .yellow, .danger = .red, .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black, .pixel = .{} };
    var ps = try PixelSurface.init(std.testing.allocator, 20, 20);
    defer ps.deinit(std.testing.allocator);
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    const mark: Rgba = 0xFF123456;
    for (ps.pixels[0 .. 20 * 20]) |*px| px.* = mark;
    paintNode(&container, &ps, &theme, &adapter, .pure, pixelRectOf(container.rect), pixelRectOf(container.rect), false);
    try std.testing.expectEqual(ps.theme.resolveCell(.blue, true), ps.get(2, 2)); // the container's bg, painted first
    try std.testing.expectEqual(ps.theme.resolveCell(.blue, true), ps.get(15, 15)); // under the (no-op painting) child too
    // Unstyled: nothing is filled.
    container.style = .{};
    for (ps.pixels[0 .. 20 * 20]) |*px| px.* = mark;
    paintNode(&container, &ps, &theme, &adapter, .pure, pixelRectOf(container.rect), pixelRectOf(container.rect), false);
    try std.testing.expectEqual(mark, ps.get(2, 2));
}

test "paintNode: the style.bg prefill is skipped when the paint body will not engage (pixel-less theme)" {
    subtree_counters.reset();
    var plain_vt = subtree_container_vt;
    plain_vt.paints_subtree = false;
    subtree_counters.child_ctrl = .{ .vtable = &subtree_child_vt, .rect = .{ .x = 10, .y = 0, .w = 10, .h = 20 } };
    subtree_counters.kids[0] = &subtree_counters.child_ctrl;
    var node = core.Control{ .vtable = &plain_vt, .rect = .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .style = .{ .bg = .blue } };
    var theme = core.Theme{ .bg = .black, .fg = .green, .accent = .yellow, .danger = .red, .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black };
    try std.testing.expect(!node.paintEngages(&theme));
    var ps = try PixelSurface.init(std.testing.allocator, 20, 20);
    defer ps.deinit(std.testing.allocator);
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    const mark: Rgba = 0xFF123456; // stands for cells a parent just flushed
    for (ps.pixels[0 .. 20 * 20]) |*px| px.* = mark;
    paintNode(&node, &ps, &theme, &adapter, .pure, pixelRectOf(node.rect), pixelRectOf(node.rect), false);
    try std.testing.expect(ps.get(2, 2) != ps.theme.resolveCell(.blue, true)); // never prefilled: the node took the cell branch
    // the same node on a pixel theme still prefills (the existing behaviour)
    theme.pixel = .{};
    paintNode(&node, &ps, &theme, &adapter, .pure, pixelRectOf(node.rect), pixelRectOf(node.rect), false);
    try std.testing.expectEqual(ps.theme.resolveCell(.blue, true), ps.get(2, 2));
}

test "paintControl: a paints_subtree container is a paint LEAF — its child's paint body fires 0 times" {
    subtree_counters.reset();
    subtree_counters.child_ctrl = .{ .vtable = &subtree_child_vt, .rect = .{ .x = 0, .y = 0, .w = 20, .h = 20 } };
    subtree_counters.kids[0] = &subtree_counters.child_ctrl;
    var container = core.Control{ .vtable = &subtree_container_vt, .rect = .{ .x = 0, .y = 0, .w = 20, .h = 20 } };

    const theme = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
        .pixel = .{},
    };
    var ps = try PixelSurface.init(std.testing.allocator, 20, 20);
    defer ps.deinit(std.testing.allocator);
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    paintControl(&container, &ps, &theme, &adapter);
    try std.testing.expectEqual(@as(u32, 1), subtree_counters.container_paints); // the container painted its subtree
    try std.testing.expectEqual(@as(u32, 0), subtree_counters.child_paints); // …and the walk did NOT recurse into it

    // Control case: clearing paints_subtree (a normal native container) DOES recurse into the child.
    subtree_counters.reset();
    var plain_vt = subtree_container_vt;
    plain_vt.paints_subtree = false;
    container.vtable = &plain_vt;
    paintControl(&container, &ps, &theme, &adapter);
    try std.testing.expectEqual(@as(u32, 1), subtree_counters.container_paints);
    try std.testing.expectEqual(@as(u32, 1), subtree_counters.child_paints); // recursion reaches the child
}

test "paintNode: a paint node whose paint will not engage (pixel-less theme) takes the cell branch in every dispatch mode" {
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    const theme = core.Theme{ .bg = .black, .fg = .green, .accent = .yellow, .danger = .red, .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black };
    const modes = [_]Dispatch{ .pure, .{ .policy = .{ .override = .native } }, .{ .policy = .{} } };
    for (modes) |mode| {
        var ps = try PixelSurface.init(std.testing.allocator, 24, 24);
        defer ps.deinit(std.testing.allocator);
        ps.theme = &default_pixel_theme;
        var adapter = try CellAdapter.init(std.testing.allocator, &ps);
        defer adapter.deinit(std.testing.allocator);
        var kids = [_]*core.Control{};
        var frame = FrameStub.init(&kids);
        frame.control.rect = .{ .x = 0, .y = 0, .w = 24, .h = 24 };
        // The node's own cells (what its render wrote): a glyph at cell (1,1).
        adapter.surface.putCluster(1, 1, "h", 1, .default, .default);
        paintNode(&frame.control, &ps, &theme, &adapter, mode, pixelRectOf(frame.control.rect), pixelRectOf(frame.control.rect), false);
        try std.testing.expect(!frame.painted); // the paint body never ran
        try std.testing.expectEqual(default_pixel_theme.fg, ps.get(8, 8)); // its cells were flushed, not left blank
    }
}

test "paintNode: a semantic stub child with a rect is never flushed or painted over its native parent (01M9STC93)" {
    subtree_counters.reset();
    var stub = core.Control{ .vtable = &core.semantic_stub_vtable, .rect = .{ .x = 2, .y = 2, .w = 8, .h = 8 } };
    subtree_counters.kids[0] = &stub;
    var plain_vt = subtree_container_vt;
    plain_vt.paints_subtree = false;
    var container = core.Control{ .vtable = &plain_vt, .rect = .{ .x = 0, .y = 0, .w = 20, .h = 20 } };
    const theme = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
        .pixel = .{},
    };
    var ps = try PixelSurface.init(std.testing.allocator, 20, 20);
    defer ps.deinit(std.testing.allocator);
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    const mark: Rgba = 0xFF123456;
    for (ps.pixels[0 .. 20 * 20]) |*px| px.* = mark; // stands in for what the container painted
    paintNode(&container, &ps, &theme, &adapter, .pure, pixelRectOf(container.rect), pixelRectOf(container.rect), false);
    try std.testing.expectEqual(mark, ps.get(5, 5)); // under the stub: the container's pixel survives
}

test "PixelPainter.blitScaled: nearest blocks, cropped by dst, and a scrolled band shows the right source rows" {
    const src = [_]u32{ 1, 2, 3, 4 };
    var buf: [16]Rgba = @splat(0); // a 4-wide, 4-row band whose top is absolute row 10
    var ps = PixelSurface{
        .pixels = &buf,
        .width = 4,
        .height = 4,
        .pitch = 4,
        .theme = &default_pixel_theme,
        .metrics = font8x8_metrics,
        .origin_y = 10,
    };
    var p = PixelPainter.init(&ps, .{ .x = 0, .y = 8, .w = 4, .h = 8 });
    // Image at absolute (0, 8), scale 2: rows 8-9 src row 0, rows 10-11 src row 0 (band rows 0-1)...
    p.blitScaled(.{ .x = 0, .y = 8, .w = 4, .h = 4 }, &src, 2, 2, 2);
    // Absolute rows 10 and 11 are the scaled image's rows 2 and 3 = source row 1.
    try std.testing.expectEqual(@as(Rgba, 3), ps.get(0, 10));
    try std.testing.expectEqual(@as(Rgba, 3), ps.get(1, 11));
    try std.testing.expectEqual(@as(Rgba, 4), ps.get(2, 10));
    try std.testing.expectEqual(@as(Rgba, 4), ps.get(3, 11));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 12)); // dst.h cropped the image at row 11
}

test "drawText: a run starting before a damage cut still shows inside it, glyph for glyph, and nothing outside" {
    const str = "HELLO wide";
    var full = try PixelSurface.init(std.testing.allocator, 96, 40);
    defer full.deinit(std.testing.allocator);
    var whole = PixelPainter.init(&full, .{ .x = 0, .y = 0, .w = 96, .h = 40 });
    whole.drawText(3, 5, str, 0xFFFFFF, 0x102030);

    // Cuts through the middle of a glyph on the left and of the line from above, and short of the right.
    const cuts = [_]PixelRect{
        .{ .x = 10, .y = 8, .w = 40, .h = 30 },
        .{ .x = 0, .y = 9, .w = 96, .h = 31 },
        .{ .x = 14, .y = 0, .w = 30, .h = 40 },
    };
    for (cuts) |cut| {
        var part = try PixelSurface.init(std.testing.allocator, 96, 40);
        defer part.deinit(std.testing.allocator);
        @memset(part.pixels, 0x00A5A5A5);
        // The node's own clip is the whole surface; the damage cut is `cut`.
        var painter = PixelPainter.initCut(&part, cut, .{ .x = 0, .y = 0, .w = 96, .h = 40 });
        painter.drawText(3, 5, str, 0xFFFFFF, 0x102030);
        try std.testing.expect(!part.clip_unsafe);
        var y: u32 = 0;
        while (y < 40) : (y += 1) {
            var x: u32 = 0;
            while (x < 96) : (x += 1) {
                const got = part.get(x, y);
                if (cut.contains(x, y)) {
                    // Inside the cut: the same pixel the whole draw wrote (the clear is the caller's, so
                    // only pixels the run covers are compared).
                    if (full.get(x, y) != 0) try std.testing.expectEqual(full.get(x, y), got);
                } else try std.testing.expectEqual(@as(Rgba, 0x00A5A5A5), got);
            }
        }
    }
}

test "drawText: a run the cut starts before is drawn; a run that starts before the node's own clip still is not" {
    var ps = try PixelSurface.init(std.testing.allocator, 64, 32);
    defer ps.deinit(std.testing.allocator);
    // The node's clip starts at x=20: an origin at x=4 was scrolled away and draws nothing at all.
    var painter = PixelPainter.initCut(&ps, .{ .x = 24, .y = 0, .w = 40, .h = 32 }, .{ .x = 20, .y = 0, .w = 44, .h = 32 });
    painter.drawText(4, 0, "WWWWWWWW", 0xFFFFFF, 0x000000);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0), p);
    // An origin inside the node's clip but left of the cut draws its visible part.
    painter.drawText(20, 0, "WWWWWWWW", 0xFFFFFF, 0x000000);
    try std.testing.expect(ps.get(24, 0) != 0 or ps.get(25, 1) != 0 or ps.get(30, 3) != 0);
}

test "drawTextProportional: an atlas run that starts before a damage cut is skipped and flags the surface unsafe" {
    var ps = try PixelSurface.init(std.testing.allocator, 13, 8);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.initCut(&ps, .{ .x = 3, .y = 0, .w = 10, .h = 8 }, .{ .x = 0, .y = 0, .w = 13, .h = 8 });
    painter.drawTextProportional(&ga.test_atlas, 0, 0, "iW", 0xFFFFFF, 0x000000);
    try std.testing.expect(ps.clip_unsafe);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0), p);
    // A run wholly inside the cut draws and leaves the flag alone.
    var ps2 = try PixelSurface.init(std.testing.allocator, 13, 8);
    defer ps2.deinit(std.testing.allocator);
    var p2 = PixelPainter.initCut(&ps2, .{ .x = 0, .y = 0, .w = 13, .h = 8 }, .{ .x = 0, .y = 0, .w = 13, .h = 8 });
    p2.drawTextProportional(&ga.test_atlas, 0, 0, "iW", 0xFFFFFF, 0x000000);
    try std.testing.expect(!ps2.clip_unsafe);
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps2.get(2, 2));
}

// ── 01M970B8K: the face union, the transparent text path, the clip fixes ────────────────────────────

test "FontMetrics.cellW: a bitmap face's cell width, an atlas face's space advance, never 0" {
    try std.testing.expectEqual(@as(u16, 8), font8x8_metrics.cellW());
    try std.testing.expectEqual(@as(u16, 16), scaledBitmapMetrics(font8x16_metrics, 2).cellW());
    var actx = AtlasContext{ .atlas = &ga.test_atlas };
    try std.testing.expectEqual(@as(u16, 4), atlasMetrics(&actx).cellW()); // test_atlas.space_advance
    try std.testing.expect(font8x8_metrics.bitmapFont() != null);
    try std.testing.expect(atlasMetrics(&actx).bitmapFont() == null);
}

test "an atlas surface keeps a bitmap face for the cell grid: CellAdapter tiles and draws with it" {
    var ps = try PixelSurface.init(std.testing.allocator, 32, 32);
    defer ps.deinit(std.testing.allocator);
    var actx = AtlasContext{ .atlas = &ga.test_atlas };
    ps.metrics = atlasMetrics(&actx);
    ps.cell_metrics = font8x8_metrics;
    try std.testing.expectEqual(@as(u16, 8), ps.cellFont().cellW());
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u16, 4), adapter.surface.w); // 32 / 8, not 32 / the atlas's space advance
    adapter.surface.putCluster(0, 0, "█", 1, .white, .black);
    adapter.flush();
    try std.testing.expectEqual(default_palette[7], ps.get(3, 3)); // the full block is drawn: no stale frame
}

test "drawTextPixel: a null bg draws only the ink and leaves every other pixel of the block as it was" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 8);
    defer ps.deinit(std.testing.allocator);
    @memset(ps.pixels, 0x445566);
    ps.drawTextPixel(0, 0, 8, 8, "|", 0xFFFFFF, null);
    var lit: usize = 0;
    var kept: usize = 0;
    for (ps.pixels) |p| {
        if (p == 0xFFFFFF) lit += 1 else if (p == 0x445566) kept += 1;
    }
    try std.testing.expect(lit > 0);
    try std.testing.expectEqual(@as(usize, 64), lit + kept); // nothing painted with any other colour
    // The same run with a bg paints the whole block.
    ps.drawTextPixel(0, 0, 8, 8, "|", 0xFFFFFF, 0x000000);
    for (ps.pixels) |p| try std.testing.expect(p == 0xFFFFFF or p == 0x000000);
}

test "drawTextAtlas: a clip that ends above the line draws nothing (no wrapped subtraction through origin_y)" {
    // Band [140, 156); the line is at y = 148 and the clip's bottom edge is y = 116 (above the line). The
    // folded bottom edge `116 - 140` used to wrap to a huge value, so the run drew outside its clip.
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps.deinit(std.testing.allocator);
    ps.origin_y = 140;
    @memset(ps.pixels, 0x7A7A7A);
    ps.drawTextAtlas(&ga.test_atlas, 0, 148, 16, 116, "iW", 0xFFFFFF, 0x112233);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0x7A7A7A), p);
    // The same through the painter's proportional text.
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 140, .w = 16, .h = 0 });
    painter.drawTextProportional(&ga.test_atlas, 0, 148, "iW", 0xFFFFFF, 0x112233);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0x7A7A7A), p);
    // A clip that does reach the line still draws.
    ps.drawTextAtlas(&ga.test_atlas, 0, 148, 16, 156, "iW", 0xFFFFFF, 0x112233);
    try std.testing.expect(ps.pixels[8 * 16 + 4] != 0x7A7A7A);
}

test "drawTextPixelLead: an atlas face cannot be cut mid-glyph, so nothing is copied and the surface is flagged" {
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps.deinit(std.testing.allocator);
    var actx = AtlasContext{ .atlas = &ga.test_atlas };
    ps.metrics = atlasMetrics(&actx);
    @memset(ps.pixels, 0x7A7A7A);
    ps.drawTextPixelLead(0, 0, .{ .x = 2, .y = 0, .w = 16, .h = 16 }, "iW", 0xFFFFFF, 0x000000);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0x7A7A7A), p); // no uninitialised scratch copied in
    try std.testing.expect(ps.clip_unsafe);
    // A bitmap face cuts: the block straddling the clip's left edge shows only its visible part, in bg + ink.
    var bm = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer bm.deinit(std.testing.allocator);
    @memset(bm.pixels, 0x7A7A7A);
    bm.drawTextPixelLead(0, 0, .{ .x = 4, .y = 0, .w = 16, .h = 16 }, "█", 0xFFFFFF, 0x000000);
    try std.testing.expectEqual(@as(Rgba, 0x7A7A7A), bm.get(3, 0)); // left of the clip: untouched
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), bm.get(4, 0));
}

test "paintNode: a paint-less control on an ATLAS surface still shows its text (cell fallback through the bitmap face)" {
    const restore = core.glyphs.force(.unicode);
    defer restore.restore();
    var ps = try PixelSurface.init(std.testing.allocator, 24, 24);
    defer ps.deinit(std.testing.allocator);
    ps.theme = &default_pixel_theme;
    var actx = AtlasContext{ .atlas = &ga.test_atlas };
    ps.metrics = atlasMetrics(&actx); // the text face is the atlas; the grid keeps `cell_metrics` (font8x8)
    var adapter = try CellAdapter.init(std.testing.allocator, &ps);
    defer adapter.deinit(std.testing.allocator);

    var leaf = CellLeafStub.init(1, 1, "h");
    leaf.control.rect = .{ .x = 8, .y = 8, .w = 8, .h = 8 };
    leaf.control.render(&adapter.surface);
    paintControl(&leaf.control, &ps, core.default_theme, &adapter);

    // 'h' row 0 = 0xE0: cols 0..2 lit at px 8..10, y = 8 (the atlas face's glyph draw drew nothing here).
    const fg = default_pixel_theme.fg;
    try std.testing.expectEqual(fg, ps.get(8, 8));
    try std.testing.expectEqual(fg, ps.get(10, 8));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(11, 8));
}

test "drawTextAtlas: a line whose top is above the band's origin is drawn cut at the origin (a scrolled atlas line is not skipped)" {
    var ps = try PixelSurface.init(std.testing.allocator, 8, 20);
    defer ps.deinit(std.testing.allocator);
    ps.origin_y = 16; // the band shows absolute rows [16, 36)
    // test_atlas: line 8, ascent 8; 'i' is 5 rows with bearing_y 6, so its ink is abs rows y+2 .. y+6.
    // The line at y = 13 has its ink at 15..19: rows 16..19 are in the band, buffer rows 0..3.
    ps.drawTextAtlas(&ga.test_atlas, 0, 13, 8, 36, "i", 0xFFFFFF, null);
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 16));
    try std.testing.expectEqual(@as(Rgba, 0xFFFFFF), ps.get(2, 19));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(2, 20)); // the ink ends at abs row 19
    // A line wholly above the band, and a clip that ends above the band, draw nothing.
    @memset(ps.pixels, 0);
    ps.drawTextAtlas(&ga.test_atlas, 0, 4, 8, 36, "i", 0xFFFFFF, 0x112233);
    ps.drawTextAtlas(&ga.test_atlas, 0, 13, 8, 15, "i", 0xFFFFFF, 0x112233);
    for (ps.pixels) |p| try std.testing.expectEqual(@as(Rgba, 0), p);
    // With a bg, the straddler's visible rows are cleared too (rows 16..20 of the 13..21 line).
    ps.drawTextAtlas(&ga.test_atlas, 0, 13, 8, 36, "i", 0xFFFFFF, 0x112233);
    try std.testing.expectEqual(@as(Rgba, 0x112233), ps.get(0, 16));
    try std.testing.expectEqual(@as(Rgba, 0x112233), ps.get(0, 20));
    try std.testing.expectEqual(@as(Rgba, 0), ps.get(0, 21)); // past the line box
}

test "chrome helpers: sunkenField / raisedPanel return the bevel+pad content rect and paint the frame (01M970B9T)" {
    var ps = try PixelSurface.init(std.testing.allocator, 40, 30);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 40, .h = 30 });
    const t = core.Theme{ .bg = .black, .fg = .green, .accent = .yellow, .danger = .red, .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black };
    const m = core.PixelMetrics{};
    const pad = @as(u32, m.fieldInset());
    try std.testing.expectEqual(@as(u16, 6), m.fieldInset()); // bevel 2 + pad 4
    const lit = painter.bevelPairPx(&t, .raised).light;
    const dark = painter.bevelPairPx(&t, .raised).dark;
    const r = PixelRect{ .x = 3, .y = 4, .w = 30, .h = 20 };

    const s = painter.sunkenField(r, &t, m, .recessed);
    try std.testing.expectEqual(PixelRect{ .x = 3 + pad, .y = 4 + pad, .w = 30 - 2 * pad, .h = 20 - 2 * pad }, s);
    try std.testing.expectEqual(dark, ps.get(3, 4)); // sunken: shadow top-left
    try std.testing.expectEqual(lit, ps.get(32, 23)); // lit bottom-right

    const p = painter.raisedPanel(r, &t, m, .raised);
    try std.testing.expectEqual(s, p);
    try std.testing.expectEqual(lit, ps.get(3, 4)); // raised: lit top-left
    try std.testing.expectEqual(dark, ps.get(32, 23));

    // A rect smaller than twice the inset collapses to zero, never wraps.
    const tiny = painter.sunkenField(.{ .x = 0, .y = 0, .w = 5, .h = 5 }, &t, m, .recessed);
    try std.testing.expectEqual(@as(u32, 0), tiny.w);
    try std.testing.expectEqual(@as(u32, 0), tiny.h);
}

test "chrome helpers: arrowIn centres an up/down triangle; a box too small draws nothing (01M970B9T)" {
    var ps = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 16, .h = 16 });
    const white: Rgba = 0xFFFFFFFF;
    // 12x12 box: n = max(12/3, 2) = 4 tall, centred: top = (12-4)/2 = 4.
    painter.arrowIn(.{ .x = 0, .y = 0, .w = 12, .h = 12 }, .up, white);
    try std.testing.expectEqual(white, ps.get(6, 4)); // the apex pixel, top-centre
    try std.testing.expect(ps.get(6, 0) != white and ps.get(0, 6) != white); // nothing outside the glyph
    try std.testing.expectEqual(white, ps.get(3, 8)); // ▲'s base is its bottom row...
    try std.testing.expect(ps.get(3, 4) != white); // ...and its top row is just the apex
    painter.fillRect(.{ .x = 0, .y = 0, .w = 16, .h = 16 }, 0);
    painter.arrowIn(.{ .x = 0, .y = 0, .w = 12, .h = 12 }, .down, white);
    try std.testing.expectEqual(white, ps.get(3, 4)); // ▼'s base is its top row
    try std.testing.expect(ps.get(3, 8) != white);
    var ps2 = try PixelSurface.init(std.testing.allocator, 16, 16);
    defer ps2.deinit(std.testing.allocator);
    var p2 = PixelPainter.init(&ps2, .{ .x = 0, .y = 0, .w = 16, .h = 16 });
    p2.arrowIn(.{ .x = 0, .y = 0, .w = 2, .h = 12 }, .down, white); // under 3px wide
    p2.arrowIn(.{ .x = 0, .y = 0, .w = 12, .h = 2 }, .down, white); // no room for the 2px glyph
    for (0..16) |y| for (0..16) |x| try std.testing.expect(ps2.get(@intCast(x), @intCast(y)) != white);
}

test "chrome helpers: rowText inks by cue (plain fg, selected accent, selected_focused bg over accent fill) (01M970B9T)" {
    var ps = try PixelSurface.init(std.testing.allocator, 24, 12);
    defer ps.deinit(std.testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 24, .h = 12 });
    const t = core.Theme{ .bg = .black, .fg = .green, .accent = .yellow, .danger = .red, .hover = .cyan, .border = .green, .bevel_light = .white, .bevel_dark = .black };
    const band = PixelRect{ .x = 0, .y = 0, .w = 24, .h = 8 };
    painter.rowBand(&t, band, .selected);
    try std.testing.expect(ps.get(23, 7) != painter.fill(&t, .accent)); // only selected_focused fills
    painter.rowBand(&t, band, .selected_focused);
    try std.testing.expectEqual(painter.fill(&t, .accent), ps.get(23, 7));
    painter.rowText(&t, 0, 0, "I", .selected_focused);
    var found_bg_ink = false;
    for (0..8) |y| for (0..8) |x| {
        if (ps.get(@intCast(x), @intCast(y)) == painter.ink(&t, .bg)) found_bg_ink = true;
    };
    try std.testing.expect(found_bg_ink);
}

/// Shared fixtures for the pixel-paint tests every control carries: one native-capable theme, one
/// cell-only theme, the palette lookup, and a native-shaped `LayoutContext` stub. Reference only from
/// `test` blocks (these decls are lazy and never compiled into a non-test build).
pub const testing = struct {
    /// The vertical extent `[top, bottom)` of the first run of `color` down column `x` of `ps` (a painted highlight
    /// band), or null when the column has none. Row-geometry tests compare it with the hit-test and semantic bands.
    pub fn colorBand(ps: *const PixelSurface, x: u32, color: Rgba) ?[2]u32 {
        var top: ?u32 = null;
        var y: u32 = 0;
        while (y < ps.height) : (y += 1) {
            if (ps.get(x, y) == color) {
                if (top == null) top = y;
            } else if (top != null) return .{ top.?, y };
        }
        return if (top) |t| .{ t, ps.height } else null;
    }

    /// A pixel-capable theme (`pixel` non-null, so `paintEngages` is true) with distinct, easy-to-sample
    /// bg / fg / accent / danger / hover / border and bevel pair (cyan light, red dark).
    pub const native_theme = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .cyan,
        .bevel_dark = .red,
        .pixel = .{},
    };

    /// The same colours with `pixel = null`: cell-only, so `paintEngages` is always false.
    pub const cell_only_theme = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black,
    };

    /// `native_theme` with `border` overridden (for tests that sample the border colour).
    pub fn nativeWithBorder(border: core.Color) core.Theme {
        var t = native_theme;
        t.border = border;
        return t;
    }

    /// `cell_only_theme` with `border` overridden.
    pub fn cellOnlyWithBorder(border: core.Color) core.Theme {
        var t = cell_only_theme;
        t.border = border;
        return t;
    }

    /// The `0x00RRGGBB` word the default palette gives `c` as a foreground (`is_bg` false) or background.
    pub fn rgbaOf(c: core.Color, is_bg: bool) Rgba {
        return default_palette[paletteIndex(c, is_bg)];
    }

    /// Count the pixels where `a` and `b` differ, split by whether the row lies in `[y0, y1)` — the
    /// focus-cue proofs' "differs on the cursor row and ONLY there" measure. Compares the overlapping extent.
    pub fn bandDiff(a: *const PixelSurface, b: *const PixelSurface, y0: u32, y1: u32) struct { inside: usize, outside: usize } {
        var inside: usize = 0;
        var outside: usize = 0;
        const w = @min(a.width, b.width);
        const h = @min(a.height, b.height);
        var y: u32 = 0;
        while (y < h) : (y += 1) {
            var x: u32 = 0;
            while (x < w) : (x += 1) {
                if (a.get(x, y) == b.get(x, y)) continue;
                if (y >= y0 and y < y1) inside += 1 else outside += 1;
            }
        }
        return .{ .inside = inside, .outside = outside };
    }

    const default_metrics = core.PixelMetrics{};

    fn byteWidth(_: ?*const anyopaque, s: []const u8) u16 {
        return @intCast(s.len);
    }

    /// A native-shaped measure context: 1 px per byte of text, 1x1 layout units, default `PixelMetrics`,
    /// and the given `line_height`.
    pub fn nativeCtx(line_h: u16) core.LayoutContext {
        return .{ .textWidthFn = byteWidth, .line_height = line_h, .unit_w = 1, .unit_h = 1, .pixel = &default_metrics };
    }
};

test "PixelPainter.drawLabel: underlines one glyph's pixel row in the ink; none with cues off; labelWidth strips" {
    var ps = try PixelSurface.init(std.testing.allocator, 48, 8);
    defer ps.deinit(std.testing.allocator);
    var p = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 48, .h = 8 });
    const ink: Rgba = 0x00AA00;
    const bg: Rgba = 0x000000;
    try std.testing.expectEqual(ps.metrics.textWidth("Save"), p.labelWidth("&Save", true));
    try std.testing.expectEqual(ps.metrics.textWidth("&Save"), p.labelWidth("&Save", false));
    ps.fillRect(.{ .x = 0, .y = 0, .w = 48, .h = 8 }, bg);
    p.drawLabel(0, 0, "S&ave", true, ink, bg);
    // Glyph 'a' spans px 8..15; its bottom row (y = line_height - 1) is the underline, the rest of that row is not.
    // Row 7 of the font8x8 glyphs for 'S','v','e' is blank, so any lit pixel there is the underline.
    const lh: u32 = ps.metrics.line_height;
    var lit: u32 = 0;
    for (0..48) |x| {
        if (ps.get(@intCast(x), lh - 1) == ink) lit += 1;
    }
    try std.testing.expectEqual(@as(u32, 8), lit);
    try std.testing.expectEqual(ink, ps.get(8, lh - 1));
    try std.testing.expectEqual(ink, ps.get(15, lh - 1));
    ps.fillRect(.{ .x = 0, .y = 0, .w = 48, .h = 8 }, bg);
    ps.mnemonic_cues = false;
    p.drawLabel(0, 0, "S&ave", true, ink, bg);
    lit = 0;
    for (0..48) |x| {
        if (ps.get(@intCast(x), lh - 1) == ink) lit += 1;
    }
    try std.testing.expectEqual(@as(u32, 0), lit);
}

test "PixelTheme: a sys_* cell colour resolves from SystemColors; .default and the role fields follow it under theme.system; a named colour is untouched" {
    const sys = core.SystemColors{
        .bg = 0x101112,
        .fg = 0x202122,
        .accent = 0x303132,
        .danger = 0x404142,
        .hover = 0x505152,
        .border = 0x606162,
        .bevel_light = 0x707172,
        .bevel_dark = 0x808182,
    };
    const pt = pixelThemeFromSys(&core.theme.system, &sys);
    try std.testing.expectEqual(@as(Rgba, 0x303132), pt.resolveCell(.sys_accent, false));
    try std.testing.expectEqual(@as(Rgba, 0x404142), pt.resolveCell(.sys_danger, true));
    try std.testing.expectEqual(@as(Rgba, 0x505152), pt.resolveCell(.sys_hover, false));
    try std.testing.expectEqual(@as(Rgba, 0x606162), pt.resolveCell(.sys_border, false));
    try std.testing.expectEqual(@as(Rgba, 0x707172), pt.resolveCell(.sys_bevel_light, false));
    try std.testing.expectEqual(@as(Rgba, 0x808182), pt.resolveCell(.sys_bevel_dark, false));
    // `.default` resolves from the host's colours under the system theme; the token accessors too.
    try std.testing.expectEqual(@as(Rgba, 0x101112), pt.resolveCell(.default, true));
    try std.testing.expectEqual(@as(Rgba, 0x202122), pt.resolveCell(.default, false));
    try std.testing.expectEqual(@as(Rgba, 0x303132), pt.color(.accent));
    // A style override of a named colour works over the system theme as over any other: the palette's red.
    try std.testing.expectEqual(@as(Rgba, 0xAA0000), pt.resolveCell(.red, false));
    // Without a host report the built-in classic set answers.
    try std.testing.expectEqual(core.theme.classic_system_colors.accent, default_pixel_theme.resolveCell(.sys_accent, false));
}
