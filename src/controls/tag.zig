//! `Tag` — a labeled chip `[ label ]`, optionally with a trailing close affordance `×` (or `x`
//! in ascii7). The chip renders like a button but semantically represents a filterable/removable
//! tag (e.g. a search filter chip or a selected category).
//!
//! **Roles**:
//!   - Non-closable (`close_action = null`): `role = .label` — purely informational.
//!   - Closable: `role = .button` — the close `×` is an invokable affordance (the whole tag
//!     is the interactive element; pressing Enter/Space invokes the close action).
//! **Layout**: `[ ` + label (+ ` ×`) + ` ]` — width = 4 + label width (+ 2 for the close glyph).
//! **Colors**: bracket chrome inks `border`; label inks `fg`; close glyph inks `danger`.
//!             Focus cue: the entire tag switches to `accent`.
//! **Composite cell only**: `widget = null`. No native mapping in this wave.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const invokeAction = @import("../semantic/semantic.zig").invokeAction;
const Control = core.Control;
const Keystroke = core.Keystroke;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const Action = core.Action;
const CapSet = core.CapSet;
const glyphs = core.glyphs;

pub const Tag = struct {
    control: Control,
    /// The label text of the tag chip.
    label: []const u8,
    /// Per-instance color. `.default` ⇒ theme tokens (border/fg/danger).
    fg: Color = .default,
    /// If non-null, the tag is closable and this action is invoked on Enter/Space.
    close_action: ?Action = null,
    /// The cap set used when invoking the close action. PUBLIC by default.
    invoke_caps: CapSet = .{},

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — composite cell only
        .owner_draw = true,
    };

    /// Create a non-closable label tag.
    pub fn init(label: []const u8) Tag {
        return .{
            .control = .{ .vtable = &vtable, .role = .label, .name = label },
            .label = label,
        };
    }

    /// Create a closable tag. The `close_action` is invoked (cap-checked) on Enter/Space.
    pub fn initClosable(label: []const u8, close_action: Action) Tag {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .button,
                .name = label,
                .actions = &.{},
                .on_keystroke = onKeystroke,
            },
            .label = label,
            .close_action = close_action,
        };
    }

    /// The close glyph, tier-aware. Unicode/CP437: `×` (U+00D7). ASCII-7: `x`.
    fn closeGlyph() []const u8 {
        return switch (glyphs.current()) {
            .ascii7 => "x",
            .cp437, .unicode => "\xc3\x97", // U+00D7 ×
        };
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Tag = @fieldParentPtr("control", c);
        // "[ " + label + " ]" — always 4 extra cells
        var w: u16 = ctx.textWidth("[ ") +| ctx.textWidth(self.label) +| ctx.textWidth(" ]");
        // Closable: insert " ×" before the trailing " ]"
        if (self.close_action != null) {
            w +|= ctx.textWidth(" ") +| ctx.textWidth(closeGlyph());
        }
        // Native: add bevel + control_pad so the bevel frame doesn't eat into the chip face.
        // Cell: line_height unchanged.
        return .{ .w = @min(w, avail.w), .h = ctx.nativeControlH(avail.h) };
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Tag = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;

        const focused = c.focused and s.host_focused;
        // Color resolution:
        //   - Focused: everything inks accent.
        //   - Unfocused, explicit fg: use the override.
        //   - Unfocused, default: chrome = border, label = fg, close = danger.
        const explicit = self.fg != .default;
        const chrome: Color = if (focused) s.theme.color(.accent) else if (explicit) self.fg else s.theme.color(.border);
        const label_col: Color = if (focused) s.theme.color(.accent) else if (explicit) self.fg else s.theme.color(.fg);
        const close_col: Color = if (focused) s.theme.color(.accent) else if (explicit) self.fg else s.theme.color(.danger);

        var x = render.drawText(s, r.x, r.y, end, "[ ", chrome);
        x = render.drawText(s, x, r.y, end, self.label, label_col);
        if (self.close_action != null) {
            x = render.drawText(s, x, r.y, end, " ", chrome);
            x = render.drawText(s, x, r.y, end, closeGlyph(), close_col);
        }
        _ = render.drawText(s, x, r.y, end, " ]", chrome);
    }

    /// Enter or Space.
    fn isActivate(ks: Keystroke) bool {
        return switch (ks) {
            .text => |cp| cp == ' ',
            .chord => |ch| ch.key == .enter,
        };
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *Tag = @fieldParentPtr("control", c);
        if (isActivate(ks) and self.close_action != null) {
            // Invoke the close action via the semantic path (cap-checked).
            const act = self.close_action.?;
            if (act.handler) |h| {
                if (self.invoke_caps.has(act.cap)) {
                    h(c, c.ctx);
                }
            }
            return true;
        }
        return false;
    }

    /// Pixel-paint vtable body (rendering Projection 2 — a native chip/pill). DEFINING feature: a RAISED
    /// accent-filled face (a beveled chip) carrying the label in the bg color; a closable tag adds a small
    /// `×` at the right end drawn by two crossing `strokeLine` diagonals. Falls back (no-op) when not
    /// engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Tag = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        // The chip face: accent when focused (or default), else the per-instance fg override.
        const face_color: Color = if (c.focused and painter.ps.host_focused) theme.color(.accent) else if (self.fg != .default) self.fg else theme.color(.accent);
        const face_rgba = painter.resolveColor(face_color, true);
        const label_rgba = painter.resolveColor(theme.color(.bg), false);

        // 1) The RAISED accent-filled chip face.
        painter.fillRect(r, face_rgba);
        painter.bevelFrame(r, lit_c, dark_c, m.bevel_width);

        const pad = @as(u32, m.bevel_width) + @as(u32, m.control_pad);
        const cw = @as(u32, painter.ps.metrics.font.cell_w);

        // 2) The `×` close affordance at the right (closable only), composed from two crossing diagonals.
        //    Reserve its cell first so the label doesn't overrun it.
        var label_right = r.x +| r.w -| pad;
        if (self.close_action != null) {
            const x_side = @min(@as(u32, painter.ps.metrics.line_height) -| 2, r.h -| 2);
            if (x_side >= 3) {
                const xb = r.x +| r.w -| pad -| x_side;
                const yb = r.y +| (r.h -| x_side) / 2;
                const close_rgba = painter.resolveColor(theme.color(.danger), false);
                drawCross(painter, xb, yb, x_side, close_rgba);
                label_right = xb;
            }
        }

        // 3) The label, inset by the bevel + pad, in the bg color (light text on the colored chip).
        const tx = r.x +| pad;
        const ty = r.y +| pad;
        // Clip the label to the available width before the close glyph (whole-codepoint coarse clip).
        const avail_px = if (label_right > tx) label_right - tx else 0;
        const max_chars = if (cw == 0) self.label.len else @min(self.label.len, avail_px / cw);
        painter.drawText(tx, ty, self.label[0..max_chars], label_rgba, face_rgba);
    }

    /// Draw a small `×` glyph inside a `side`×`side` box at `(x0,y0)` via two `strokeLine` diagonals.
    fn drawCross(painter: *PixelPainter, x0: u32, y0: u32, side: u32, color: pixel_surface.Rgba) void {
        if (side == 0) return;
        const x1 = x0 +| (side - 1);
        const y1 = y0 +| (side - 1);
        painter.strokeLine(x0, y0, x1, y1, color, 1); // ↘ diagonal
        painter.strokeLine(x1, y0, x0, y1, color, 1); // ↙ diagonal
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Tag: non-closable — role = .label, no on_keystroke" {
    const t = Tag.init("zig");
    try testing.expectEqual(core.Role.label, t.control.role);
    try testing.expect(!t.control.takesKeys());
    try testing.expect(t.control.vtable.widget == null);
}

test "Tag: closable — role = .button, has on_keystroke" {
    const t = Tag.initClosable("zig", .{ .verb = .invoke });
    try testing.expectEqual(core.Role.button, t.control.role);
    try testing.expect(t.control.takesKeys());
}

test "Tag: measure — non-closable width = 2 + label + 2" {
    var t = Tag.init("zig");
    const d = t.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    // "[ " + "zig" + " ]" = 2 + 3 + 2 = 7
    try testing.expectEqual(@as(u16, 7), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
}

test "Tag: measure — closable adds space + close glyph width" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var t = Tag.initClosable("zig", .{ .verb = .invoke });
    const d = t.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    // "[ " + "zig" + " " + "x" + " ]" = 2 + 3 + 1 + 1 + 2 = 9
    try testing.expectEqual(@as(u16, 9), d.w);
}

test "Tag: render — chrome uses border token, label uses fg (unfocused, default fg)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var t = Tag.init("go");
    _ = t.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    t.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    t.control.render(&s);
    // "[ go ]"
    try testing.expectEqualStrings("[", s.at(0, 0).glyph());
    try testing.expectEqualStrings(" ", s.at(1, 0).glyph());
    try testing.expectEqualStrings("g", s.at(2, 0).glyph());
    // Default theme: border = green (same as fg in the hacker theme)
    // Just check the chrome is there
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // border token = green (default theme)
}

test "Tag: render — focused tag inks everything in accent" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var t = Tag.init("go");
    t.control.focused = true;
    _ = t.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    t.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    t.control.render(&s);
    // Default theme accent = yellow
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg);
    try testing.expectEqual(core.Color.yellow, s.at(2, 0).fg);
}

test "Tag: closable — Enter invokes the close handler" {
    var closed: bool = false;
    const handler = struct {
        fn h(c: *Control, ctx: ?*anyopaque) void {
            _ = c;
            const flag: *bool = @ptrCast(@alignCast(ctx.?));
            flag.* = true;
        }
    }.h;
    var t = Tag.initClosable("x", .{ .verb = .invoke, .handler = handler });
    t.control.ctx = &closed;
    try testing.expect(t.control.keystroke(Keystroke.key(.enter)));
    try testing.expect(closed);
}

test "Tag: children returns empty slice" {
    var t = Tag.init("a");
    const ch = t.control.vtable.children(&t.control);
    try testing.expectEqual(@as(usize, 0), ch.len);
}

// ── S9: native pixel paint — Tag (raised accent-filled chip + optional × close affordance) ──────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .blue,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};

fn rgbaOf(c: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(c, is_bg)];
}

test "Tag native paint: a raised accent-filled chip face (defining look)" {
    var ps = try PixelSurface.init(testing.allocator, 96, 24);
    defer ps.deinit(testing.allocator);
    var t = Tag.init("zig");
    t.control.native_paint = true;
    t.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    t.control.paint(&painter, t.control.rect, &native_test_theme);

    // The chip face is filled with the accent (yellow). Sample well inside (past the bevel bands), in a
    // region clear of the label glyphs (lower band of the face).
    const accent_bg = rgbaOf(.yellow, true);
    try testing.expectEqual(accent_bg, ps.get(60, 20)); // interior accent fill
    // Raised bevel: top-left reads the lit edge, bottom-right the shadow.
    const lit = rgbaOf(.cyan, false);
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow
    try testing.expectEqual(lit, ps.get(0, 0)); // raised top-left → lit
    try testing.expectEqual(shadow, ps.get(95, 23)); // raised bottom-right → shadow
}

test "Tag native paint: a closable tag inks an × (danger) at the right end" {
    var ps = try PixelSurface.init(testing.allocator, 96, 24);
    defer ps.deinit(testing.allocator);
    var t = Tag.initClosable("zig", .{ .verb = .invoke });
    t.control.native_paint = true;
    t.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    t.control.paint(&painter, t.control.rect, &native_test_theme);

    // The close × inks danger (red). Scan the right portion of the face for a danger pixel.
    const danger = rgbaOf(.red, false);
    var found = false;
    var y: u32 = 4;
    while (y < 20 and !found) : (y += 1) {
        var x: u32 = 70;
        while (x < 94) : (x += 1) {
            if (ps.get(x, y) == danger) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found); // the × close affordance is present
}

test "Tag native paint: a cell-only theme (pixel == null) does NOT engage (no crash)" {
    var ps = try PixelSurface.init(testing.allocator, 96, 24);
    defer ps.deinit(testing.allocator);
    var t = Tag.init("zig");
    t.control.native_paint = true;
    t.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .blue,
        .bevel_light = .white,
        .bevel_dark = .black,
    };
    try testing.expect(!t.control.paintEngages(&cell_only));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    t.control.paint(&painter, t.control.rect, &cell_only);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Tag native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var t = Tag.init("go"); // native_paint = false (default)
    _ = t.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    t.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    t.control.render(&s);
    try testing.expectEqualStrings("[", s.at(0, 0).glyph()); // chrome unperturbed
    try testing.expectEqualStrings("g", s.at(2, 0).glyph()); // label unperturbed
    try testing.expectEqual(core.Color.green, s.at(0, 0).fg); // border token (default theme)
}

test "Tag: wires on_keystroke; Enter and Space activate, other keys do not" {
    var closed: u32 = 0;
    const handler = struct {
        fn h(_: *Control, ctx: ?*anyopaque) void {
            const n: *u32 = @ptrCast(@alignCast(ctx.?));
            n.* += 1;
        }
    }.h;
    var t = Tag.initClosable("x", .{ .verb = .invoke, .handler = handler });
    t.control.ctx = &closed;
    try testing.expect(t.control.on_keystroke != null);
    try testing.expect(t.control.keystroke(Keystroke.key(.enter)));
    try testing.expect(t.control.keystroke(Keystroke.char(' ')));
    try testing.expect(t.control.keystroke(Keystroke.with(.enter, .{ .alt = true })));
    try testing.expectEqual(@as(u32, 3), closed);
    try testing.expect(!t.control.keystroke(Keystroke.with(.m, .{ .ctrl = true })));
    try testing.expect(!t.control.keystroke(Keystroke.char(0xF003)));
    try testing.expect(!t.control.keystroke(Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(u32, 3), closed);
}
