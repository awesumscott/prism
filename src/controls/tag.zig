//! `Tag` — a labeled chip `[ label ]`, optionally with a trailing close affordance `×` (or `x`
//! in ascii7). The chip renders like a button but semantically represents a filterable/removable
//! tag (e.g. a search filter chip or a selected category).
//!
//! **Roles**:
//!   - Non-closable (`kind = .label`): `role = .label` — purely informational.
//!   - Closable: `role = .button` — the close `×` is an invokable affordance (the whole tag
//!     is the interactive element; pressing Enter/Space invokes the close action). The form is chosen at init
//!     (`kind`) and is not reassignable.
//! **Semantic face**: a closable tag offers one `invoke` verb (the close, under its cap) in `control.actions`;
//!   Enter/Space goes through `invokeAction`, so the key and an agent share one cap check (a denied close is not
//!   consumed). The close action is derived from `kind` at the tag's live address on every read
//!   (`vtable.derivedActions`), so a moved tag never leaves a dangling slice. PRECEDENCE: a host that sets
//!   `control.actions` itself (the C ABI does, to carry its own cap and callback) REPLACES the derived close
//!   action; the key and the projection then both read the host's table. The name is the live `label`.
//! **Layout**: `[ ` + label (+ ` ×`) + ` ]` — width = 4 + label width (+ 2 for the close glyph).
//! **Colors**: bracket chrome inks `border`; label inks `fg`; close glyph inks `danger`.
//!             Focus cue: the entire tag switches to `accent`.
//! **Composite cell only**: `widget = null`. No native mapping in this wave.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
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
    /// Chosen at init: a plain label, or closable with the close `Action` (its `cap` gates it, its `handler` closes).
    kind: Kind = .label,
    /// The cap set the keyboard path invokes the close action with. PUBLIC by default.
    invoke_caps: CapSet = .{},
    pub const Kind = union(enum) { label, closable: Action };

    pub const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — composite cell only
        .native = .owner_draw,
        .semanticName = semanticNameFn,
        .derivedActions = derivedActionsFn,
    };

    fn semanticNameFn(c: *const Control) []const u8 {
        const self: *const Tag = @fieldParentPtr("control", c);
        return self.label;
    }

    /// The close action, derived from `kind` at the tag's live address on every read (`vtable.derivedActions`).
    fn derivedActionsFn(c: *const Control) []const Action {
        const self: *const Tag = @fieldParentPtr("control", c);
        return switch (self.kind) {
            .label => &.{},
            .closable => |*a| @as(*const [1]Action, a),
        };
    }

    fn isClosable(self: *const Tag) bool {
        return self.kind == .closable;
    }

    /// `c` as the `Tag` embedding it, only if it really is one (vtable identity, not a descriptor kind).
    pub fn fromControl(c: *Control) ?*Tag {
        return core.downcast(Tag, c);
    }

    /// Create a non-closable label tag.
    pub fn init(label: []const u8) Tag {
        return .{
            .control = .{ .vtable = &vtable, .role = .label, .name = label },
            .label = label,
        };
    }

    /// Create a closable tag. The close action is invoked (cap-checked, through `invokeAction`) on Enter/Space.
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
            .kind = .{ .closable = close_action },
        };
    }

    /// The close glyph, tier-aware. Unicode: `×` (U+00D7). CP437/ASCII-7: `x` (× is not in CP437).
    fn closeGlyph() []const u8 {
        return glyphs.set(.close);
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Tag = @fieldParentPtr("control", c);
        // "[ " + label + " ]" — always 4 extra cells
        var w: u16 = ctx.textWidth("[ ") +| ctx.textWidth(self.label) +| ctx.textWidth(" ]");
        // Closable: insert " ×" before the trailing " ]"
        if (self.isClosable()) {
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

        // Color resolution: the explicit fg override, else chrome = border, label = fg, close = danger. Focus is not an
        // ink here (an ink an unstyled tag may already wear shows no change): `render.focusCue` reverses the whole tag.
        const chrome: Color = c.style.fg orelse s.theme.color(.border);
        const label_col: Color = s.theme.ink(.{});
        const close_col: Color = c.style.fg orelse s.theme.color(.danger);

        var x = render.drawText(s, r.x, r.y, end, "[ ", chrome);
        x = render.drawText(s, x, r.y, end, self.label, label_col);
        if (self.isClosable()) {
            x = render.drawText(s, x, r.y, end, " ", chrome);
            x = render.drawText(s, x, r.y, end, closeGlyph(), close_col);
        }
        x = render.drawText(s, x, r.y, end, " ]", chrome);
        render.focusCue(s, c, r.x, x, r.y);
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *Tag = @fieldParentPtr("control", c);
        if (!ks.isActivate() or !self.isClosable()) return false;
        // The semantic path (cap-checked): a denied or disabled close is not consumed; an unwired one is (as before).
        invokeAction(c, self.kind.closable.verb, self.invoke_caps) catch |e| return e == error.NoHandler;
        return true;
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

        const bevel = painter.bevelPairPx(theme, c.style.elevationOr(.raised));
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        // The chip face: `style.bg`, else `style.fg`, else accent. Focus is the bg-inked ring drawn last, not a face
        // colour. The label inks the theme bg (light on the accent chip) unless `style.bg` set the face itself, where
        // the bg would vanish into it and the label inks `fg` instead.
        const face_color: Color = c.style.bg orelse c.style.fg orelse theme.color(.accent);
        const face_rgba = painter.resolveColor(face_color, true);
        const label_rgba = if (c.style.bg != null) painter.contentInk(theme, .{}) else painter.ink(theme, .bg);

        // 1) The RAISED accent-filled chip face.
        painter.fillRect(r, face_rgba);
        painter.bevelFrame(r, lit_c, dark_c, m.bevel_width);

        const pad = @as(u32, m.fieldInset());

        // 2) The `×` close affordance at the right (closable only), composed from two crossing diagonals.
        //    Reserve its cell first so the label doesn't overrun it.
        var label_right = r.x +| r.w -| pad;
        if (self.isClosable()) {
            const x_side = @min(@as(u32, painter.ps.metrics.line_height) -| 2, r.h -| 2);
            if (x_side >= 3) {
                const xb = r.x +| r.w -| pad -| x_side;
                const yb = r.y +| (r.h -| x_side) / 2;
                const close_rgba = painter.ink(theme, .danger);
                drawCross(painter, xb, yb, x_side, close_rgba);
                label_right = xb;
            }
        }

        // 3) The label, inset by the bevel + pad, in the bg color (light text on the colored chip).
        const tx = r.x +| pad;
        const ty = r.y +| pad;
        // Clip the label at `label_right` by display width (not bytes: a multi-byte label stays valid, a proportional
        // atlas clips in pixels).
        painter.drawTextTo(tx, ty, label_right, self.label, label_rgba, face_rgba);

        // 4) The keyboard-focus cue, last: a bg-inked ring on the accent face.
        painter.focusCueInk(c, theme, r, m, .bg);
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
    try testing.expect(t.control.nativeWidget() == null);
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
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var t = Tag.initClosable("zig", .{ .verb = .invoke });
    const d = t.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    // "[ " + "zig" + " " + "x" + " ]" = 2 + 3 + 1 + 1 + 2 = 9
    try testing.expectEqual(@as(u16, 9), d.w);
}

test "Tag: render — chrome uses border token, label uses fg (unfocused, default fg)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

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

test "Tag: render — focused tag reverses (bg ink over an accent fill), not an accent ink" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var t = Tag.init("go");
    t.control.focused = true;
    _ = t.control.measure(.{ .w = 20, .h = 1 }, core.layout.cell);
    t.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 1 });
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    t.control.render(&s);
    for ([_]u16{ 0, 2, 5 }) |x| {
        try testing.expectEqual(s.theme.color(.accent), s.at(x, 0).bg);
        try testing.expectEqual(s.theme.color(.bg), s.at(x, 0).fg);
    }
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

test "Tag native paint: a raised accent-filled chip face (defining look)" {
    var ps = try PixelSurface.init(testing.allocator, 96, 24);
    defer ps.deinit(testing.allocator);
    var t = Tag.init("zig");
    t.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    t.control.paint(&painter, t.control.rect, &pxt.native_theme);

    // The chip face is filled with the accent (yellow). Sample well inside (past the bevel bands), in a
    // region clear of the label glyphs (lower band of the face).
    const accent_bg = pxt.rgbaOf(.yellow, true);
    try testing.expectEqual(accent_bg, ps.get(60, 20)); // interior accent fill
    // Raised bevel: top-left reads the lit edge, bottom-right the shadow.
    const lit = pxt.rgbaOf(.cyan, false);
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow
    try testing.expectEqual(lit, ps.get(0, 0)); // raised top-left → lit
    try testing.expectEqual(shadow, ps.get(95, 23)); // raised bottom-right → shadow
}

test "Tag native paint: a closable tag inks an × (danger) at the right end" {
    var ps = try PixelSurface.init(testing.allocator, 96, 24);
    defer ps.deinit(testing.allocator);
    var t = Tag.initClosable("zig", .{ .verb = .invoke });
    t.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    t.control.paint(&painter, t.control.rect, &pxt.native_theme);

    // The close × inks danger (red). Scan the right portion of the face for a danger pixel.
    const danger = pxt.rgbaOf(.red, false);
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
    t.control.rect = .{ .x = 0, .y = 0, .w = 96, .h = 24 };
    try testing.expect(!t.control.paintEngages(&pxt.cell_only_theme));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 96, .h = 24 });
    t.control.paint(&painter, t.control.rect, &pxt.cell_only_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Tag native paint: the CELL render is UNCHANGED (dual-mode invariant)" {
    const restore = glyphs.force(.ascii7);
    defer restore.restore();

    var t = Tag.init("go");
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

var close_hits: u32 = 0;
fn countClose(_: *Control, _: ?*anyopaque) void {
    close_hits += 1;
}

test "Tag: a closable tag lists invoke in the projection and invokeAction closes it; a label tag lists none" {
    close_hits = 0;
    var t = Tag.initClosable("x", .{ .verb = .invoke, .cap = @fromBackingInt(@intCast(5)), .handler = countClose });
    var v = @import("../semantic/text_sink.zig").SemanticText{};
    // never arranged: the action is derived, nothing to wire
    @import("../semantic/projection.zig").semanticView(&t.control, .{ .caps = .{ .held = &.{@fromBackingInt(@intCast(5))} }, .host_focused = true, .overlay = null }, &v);
    try testing.expect(std.mem.find(u8, v.slice(), "button \"x\" {invoke}") != null);
    var v2 = @import("../semantic/text_sink.zig").SemanticText{};
    @import("../semantic/projection.zig").semanticView(&t.control, .{ .host_focused = true, .overlay = null }, &v2);
    try testing.expect(std.mem.find(u8, v2.slice(), "{invoke}") == null); // cap 5 not held
    try testing.expectError(error.Denied, invokeAction(&t.control, .invoke, .{}));
    try invokeAction(&t.control, .invoke, .{ .held = &.{@fromBackingInt(@intCast(5))} });
    try testing.expectEqual(@as(u32, 1), close_hits);

    var plain = Tag.init("p");
    var v3 = @import("../semantic/text_sink.zig").SemanticText{};
    @import("../semantic/projection.zig").semanticView(&plain.control, .{ .host_focused = true, .overlay = null }, &v3);
    try testing.expect(std.mem.find(u8, v3.slice(), "{") == null);
}

test "Tag: Enter without the close cap is not consumed and does not close; with it, it closes" {
    close_hits = 0;
    var t = Tag.initClosable("x", .{ .verb = .invoke, .cap = @fromBackingInt(@intCast(5)), .handler = countClose });
    try testing.expect(!t.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(u32, 0), close_hits);
    t.invoke_caps = .{ .held = &.{@fromBackingInt(@intCast(5))} };
    try testing.expect(t.control.keystroke(Keystroke.key(.enter)));
    try testing.expectEqual(@as(u32, 1), close_hits);
}

test "Tag: the close action is derived at the live address: a moved tag invokes through the NEW tag, never the old copy" {
    close_hits = 0;
    var a = Tag.initClosable("x", .{ .verb = .invoke, .cap = @fromBackingInt(@intCast(5)), .handler = countClose });
    var b = a; // moved with no walk in between
    a.kind = .{ .closable = .{ .verb = .invoke, .cap = @fromBackingInt(@intCast(5)), .handler = null } }; // the old copy is changed / gone
    try invokeAction(&b.control, .invoke, .{ .held = &.{@fromBackingInt(@intCast(5))} });
    try testing.expectEqual(@as(u32, 1), close_hits);
    try testing.expect(b.control.actionList().ptr == @as([*]const Action, @ptrCast(&b.kind.closable)));
}

test "Tag: precedence: an app-installed `control.actions` replaces the derived close action (key and projection agree)" {
    close_hits = 0;
    var t = Tag.initClosable("x", .{ .verb = .invoke, .handler = countClose });
    t.control.actions = &.{.{ .verb = .invoke, .cap = @fromBackingInt(@intCast(9)), .handler = null }}; // the host's own table
    try testing.expectError(error.Denied, invokeAction(&t.control, .invoke, .{}));
    try testing.expect(!t.control.keystroke(Keystroke.key(.enter))); // denied by the host's cap
    try testing.expectEqual(@as(u32, 0), close_hits); // the derived close never ran
}

test "Tag: reassigning `label` is followed by the projected name" {
    var t = Tag.init("old");
    t.label = "new";
    try testing.expectEqualStrings("new", t.control.vtable.semanticName.?(&t.control));
}

test "Tag native paint: a multi-byte label clips at the close glyph by width, not by byte count (01M970B92)" {
    // Three two-byte scalars in room for three cells. Counting bytes drew the first one and a half of them (one
    // whole glyph, then a lone lead byte); clipping by width draws all three, exactly as a roomier tag does.
    var a_ps = try PixelSurface.init(testing.allocator, 80, 24);
    defer a_ps.deinit(testing.allocator);
    var b_ps = try PixelSurface.init(testing.allocator, 80, 24);
    defer b_ps.deinit(testing.allocator);
    var a = Tag.init("\u{e9}\u{e9}\u{e9}");
    var b = Tag.init("\u{e9}\u{e9}\u{e9}");
    const cw = a_ps.metrics.cellW();
    const m = core.PixelMetrics{};
    const pad = @as(u32, m.fieldInset());
    a.control.rect = .{ .x = 0, .y = 0, .w = @intCast(2 * pad + 3 * cw), .h = 24 };
    b.control.rect = .{ .x = 0, .y = 0, .w = @intCast(2 * pad + 6 * cw), .h = 24 };
    var pa = PixelPainter.init(&a_ps, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    var pb = PixelPainter.init(&b_ps, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    a.control.paint(&pa, a.control.rect, &pxt.native_theme);
    b.control.paint(&pb, b.control.rect, &pxt.native_theme);
    // The label rows of the three cells: identical in both.
    var y: u32 = pad;
    while (y < pad + a_ps.metrics.line_height) : (y += 1) {
        var x: u32 = pad;
        while (x < pad + 3 * cw) : (x += 1) try testing.expectEqual(b_ps.get(x, y), a_ps.get(x, y));
    }
    // And a one-cell room still shows its whole first glyph and nothing past it.
    var c = Tag.init("\u{e9}\u{e9}");
    c.control.rect = .{ .x = 0, .y = 0, .w = @intCast(2 * pad + cw), .h = 24 };
    var c_ps = try PixelSurface.init(testing.allocator, 80, 24);
    defer c_ps.deinit(testing.allocator);
    var pc = PixelPainter.init(&c_ps, .{ .x = 0, .y = 0, .w = 80, .h = 24 });
    c.control.paint(&pc, c.control.rect, &pxt.native_theme);
    y = pad;
    while (y < pad + c_ps.metrics.line_height) : (y += 1) {
        var x: u32 = pad;
        while (x < pad + cw) : (x += 1) try testing.expectEqual(b_ps.get(x, y), c_ps.get(x, y));
    }
}
