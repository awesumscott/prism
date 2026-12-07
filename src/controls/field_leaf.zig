//! `FieldLeaf` — the inert `.field` leaf Control TableView (one per cell) and TreeView (one per visible
//! row) project for the semantic face. `name` is the field's label (a column title, or "label"),
//! `widget().text` its value; `kind` picks the native widget the descriptor advertises (`.edit` for a
//! table cell, `.label` for a tree node). Paints nothing, measures zero, has no children.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Size = core.Size;
const Surface = core.Surface;

pub const FieldLeaf = struct {
    control: Control,
    text: []const u8,
    kind: Kind,

    /// The widget kinds a field leaf advertises.
    pub const Kind = enum { edit, label };

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .native = .{ .widget = widgetFn },
    };

    pub fn init(name: []const u8, text: []const u8, kind: Kind) FieldLeaf {
        return .{
            .control = .{ .vtable = &vtable, .role = .field, .name = name },
            .text = text,
            .kind = kind,
        };
    }
    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const FieldLeaf = @fieldParentPtr("control", c);
        return .{ .text = self.text, .payload = switch (self.kind) {
            .edit => .{ .edit = .{} },
            .label => .{ .label = .{} },
        } };
    }
    fn measureFn(_: *Control, _: Size, _: core.LayoutContext) Size {
        return .{};
    }
    fn renderFn(_: *const Control, _: *Surface) void {}
};

test "FieldLeaf: a .field leaf named for the field, whose widget carries the text and the kind's payload" {
    const edit = FieldLeaf.init("Name", "alpha", .edit);
    const w = edit.control.nativeWidget().?;
    try std.testing.expectEqual(core.WidgetKind.edit, w.kind());
    try std.testing.expectEqualStrings("alpha", w.text);
    try std.testing.expectEqualStrings("Name", edit.control.name);
    try std.testing.expectEqual(core.Role.field, edit.control.role);

    const label = FieldLeaf.init("label", "root", .label);
    try std.testing.expectEqual(core.WidgetKind.label, label.control.nativeWidget().?.kind());
}
