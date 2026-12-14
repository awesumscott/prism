//! `Style` — the per-control appearance override (design 2026-12-14 §1). It lives on `Control.style`; the
//! dispatch wrappers `Control.render` / `Control.paint` turn it into an effective `Theme` for the control
//! it is set on (and for the parts that control builds itself, via `renderAs` / `paintAs`). It never
//! cascades into content the app supplied: a child rendered inside a styled parent starts from the base
//! theme again.

const std = @import("std");
const Color = @import("cell.zig").Color;
const theme_mod = @import("theme.zig");
const Theme = theme_mod.Theme;
const Elevation = theme_mod.Elevation;
const Control = @import("control.zig").Control;

pub const Style = struct {
    /// Content ink (label, value text, marks, frame/title ink). null: the theme's `fg`.
    fg: ?Color = null,
    /// The control's surface (face, field, row area). null: the theme's `bg`.
    bg: ?Color = null,
    /// Frame affordance. null: the control type's own default.
    elevation: ?Elevation = null,

    pub fn isUnset(self: Style) bool {
        return self.fg == null and self.bg == null and self.elevation == null;
    }

    /// True when `themed` would change the theme (`fg` or `bg` set). `elevation` never rides the theme, so an
    /// elevation-only style needs no themed copy; the dispatch wrappers gate on this.
    pub fn hasColors(self: Style) bool {
        return self.fg != null or self.bg != null;
    }

    /// THE resolver: `base` with `fg` / `bg` replaced where set; every other token and `pixel` unchanged.
    pub fn themed(self: Style, base: *const Theme) Theme {
        var t = base.*;
        if (self.fg) |c| t.fg = c;
        if (self.bg) |c| t.bg = c;
        return t;
    }

    /// `top` over `under`, field by field: an unset field of `top` shows `under`'s.
    pub fn over(top: Style, under: Style) Style {
        return .{
            .fg = top.fg orelse under.fg,
            .bg = top.bg orelse under.bg,
            .elevation = top.elevation orelse under.elevation,
        };
    }

    pub fn elevationOr(self: Style, default: Elevation) Elevation {
        return self.elevation orelse default;
    }
};

test "Style.isUnset / themed: replaces only fg and bg, leaves every other token" {
    const base = &theme_mod.default;
    try std.testing.expect((Style{}).isUnset());
    try std.testing.expect(!(Style{ .elevation = .flat }).isUnset());
    const t = (Style{ .fg = .red, .bg = .blue }).themed(base);
    try std.testing.expectEqual(Color.red, t.fg);
    try std.testing.expectEqual(Color.blue, t.bg);
    try std.testing.expectEqual(base.accent, t.accent);
    try std.testing.expectEqual(base.border, t.border);
    try std.testing.expectEqual(base.hover, t.hover);
    try std.testing.expectEqual(base.bevel_light, t.bevel_light);
    const u = (Style{}).themed(base);
    try std.testing.expectEqual(base.fg, u.fg);
    try std.testing.expectEqual(base.bg, u.bg);
}

test "Style.over: top wins field by field, an unset field shows the under style" {
    const top = Style{ .fg = .red };
    const under = Style{ .fg = .green, .bg = .blue, .elevation = .raised };
    const o = top.over(under);
    try std.testing.expectEqual(@as(?Color, .red), o.fg);
    try std.testing.expectEqual(@as(?Color, .blue), o.bg);
    try std.testing.expectEqual(@as(?theme_mod.Elevation, .raised), o.elevation);
    try std.testing.expectEqual(Elevation.flat, (Style{}).elevationOr(.flat));
    try std.testing.expectEqual(Elevation.recessed, (Style{ .elevation = .recessed }).elevationOr(.flat));
}

test "Style.hasColors: an elevation-only style builds no themed copy in render or paint" {
    try std.testing.expect(!(Style{}).hasColors());
    try std.testing.expect(!(Style{ .elevation = .raised }).hasColors());
    try std.testing.expect((Style{ .fg = .red }).hasColors());
    try std.testing.expect((Style{ .bg = .red, .elevation = .raised }).hasColors());

    const Probe = struct {
        control: Control = .{ .vtable = &vt },
        seen: ?*const Theme = null,
        seen_over: ?*const Theme = null,
        const vt = Control.VTable{ .measure = m, .arrange = a, .render = r, .children = ch };
        fn m(_: *Control, _: @import("geometry.zig").Size, _: @import("layout.zig").LayoutContext) @import("geometry.zig").Size {
            return .{ .w = 1, .h = 1 };
        }
        fn a(_: *Control, _: @import("geometry.zig").Rect) void {}
        fn r(c: *const Control, s: *@import("surface.zig").Surface) void {
            const self: *@This() = @constCast(@fieldParentPtr("control", c));
            self.seen = s.theme;
            self.seen_over = s.styled_over;
        }
        fn ch(_: *Control) []const *Control {
            return &.{};
        }
    };
    var p: Probe = .{};
    p.control.style = .{ .elevation = .raised };
    var s = try @import("surface.zig").Surface.init(std.testing.allocator, 2, 1);
    defer s.deinit(std.testing.allocator);
    p.control.render(&s);
    try std.testing.expectEqual(s.theme, p.seen.?); // the surface's theme itself, not a copy
    try std.testing.expectEqual(@as(?*const Theme, null), p.seen_over);
}
