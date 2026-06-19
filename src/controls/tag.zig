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
const invokeAction = @import("../semantic/semantic.zig").invokeAction;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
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
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — composite cell only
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
                .on_key = onKey,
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
        return .{ .w = @min(w, avail.w), .h = if (avail.h == 0) 0 else ctx.line_height };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Tag = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end = r.x +| r.w;

        const focused = c.sem_state.focused;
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

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *Tag = @fieldParentPtr("control", c);
        if ((key == '\r' or key == '\n' or key == ' ') and self.close_action != null) {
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
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Tag: non-closable — role = .label, no on_key" {
    const t = Tag.init("zig");
    try testing.expectEqual(core.Role.label, t.control.role);
    try testing.expect(t.control.on_key == null);
    try testing.expect(t.control.vtable.widget == null);
}

test "Tag: closable — role = .button, has on_key" {
    const t = Tag.initClosable("zig", .{ .verb = .invoke });
    try testing.expectEqual(core.Role.button, t.control.role);
    try testing.expect(t.control.on_key != null);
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
    t.control.sem_state.focused = true;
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
    try testing.expect(t.control.on_key.?(&t.control, '\r'));
    try testing.expect(closed);
}

test "Tag: children returns empty slice" {
    var t = Tag.init("a");
    const ch = t.control.vtable.children(&t.control);
    try testing.expectEqual(@as(usize, 0), ch.len);
}
