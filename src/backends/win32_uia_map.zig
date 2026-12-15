//! Win32 UI Automation mapping (design U1, section 5): the role + `WidgetKind` to ControlType table, the pattern set,
//! and the property values (a radio group's host is an ordinary node), all over a `SemanticNodeTable`. Platform-free (no
//! externs, no COM): the provider (`win32_uia.zig`, U2) asks this file and answers with the result, and its host-unit
//! tests run under `zig build test` on any host. `build.zig` lists it in `win32_host_roots`.

const std = @import("std");
const prism = @import("prism");
const nt = prism.node_table;
const Role = prism.Role;
const WidgetKind = prism.WidgetKind;
const Table = prism.SemanticNodeTable;
const Node = nt.Node;

/// `UIA_*ControlTypeId` (UIAutomationClient.h).
pub const ControlType = enum(u32) {
    button = 50000,
    calendar = 50001,
    check_box = 50002,
    combo_box = 50003,
    edit = 50004,
    hyperlink = 50005,
    image = 50006,
    list_item = 50007,
    list = 50008,
    menu = 50009,
    menu_bar = 50010,
    menu_item = 50011,
    progress_bar = 50012,
    radio_button = 50013,
    scroll_bar = 50014,
    slider = 50015,
    spinner = 50016,
    status_bar = 50017,
    tab = 50018,
    tab_item = 50019,
    text = 50020,
    tool_bar = 50021,
    tool_tip = 50022,
    tree = 50023,
    tree_item = 50024,
    custom = 50025,
    group = 50026,
    thumb = 50027,
    data_grid = 50028,
    data_item = 50029,
    document = 50030,
    split_button = 50031,
    window = 50032,
    pane = 50033,
    header = 50034,
    header_item = 50035,
    table = 50036,
    title_bar = 50037,
    separator = 50038,
};

/// `UIA_*PatternId`: the patterns a prism node can offer (design section 5).
pub const Pattern = enum(u32) {
    invoke = 10000,
    selection = 10001,
    value = 10002,
    range_value = 10003,
    expand_collapse = 10005,
    selection_item = 10010,
    toggle = 10015,
};
pub const PatternSet = std.EnumSet(Pattern);

/// ControlType for a role and kind (`.table` answers List with ListItem rows until U3 maps it to DataGrid with the Grid and Table
/// patterns, so column headers are announced): the kind when the control maps to a native widget kind, else the role. Exhaustive over
/// both enums (a new `Role` or `WidgetKind` member is a compile error here until it is mapped).
pub fn controlType(role: Role, kind: ?WidgetKind) ControlType {
    // A `.label` kind is every TextBlock, including a List's row stubs and a menu's items: a role that says more wins.
    const k = kind orelse return byRole(role);
    return switch (k) {
        .label => switch (role) {
            .listitem, .menuitem, .button, .toggle => byRole(role),
            .group, .region, .label, .field, .list => .text,
        },
        else => byKind(k),
    };
}

fn byRole(role: Role) ControlType {
    return switch (role) {
        .group => .group,
        .region => .pane,
        .label => .text,
        .button => .button,
        .field => .edit,
        .toggle => .check_box,
        .list => .list,
        .listitem => .list_item,
        .menuitem => .menu_item,
    };
}

fn byKind(k: WidgetKind) ControlType {
    return switch (k) {
        .label => .text,
        .button => .button,
        .checkbox => .check_box,
        .edit => .edit,
        .progress => .progress_bar,
        .radio => .radio_button,
        .combo => .combo_box,
        .slider => .slider,
        .group => .group,
        .tab => .tab,
        .listbox => .list,
        .statusbar => .status_bar,
        .tree => .tree,
        .table => .list, // DataGrid with Grid/Table patterns (column headers announced) is U3's; until then a List of ListItems
        .scrollbar => .scroll_bar,
        .numericupdown => .spinner,
        .toolbar => .tool_bar,
        .rebar => .pane,
        .scrollviewer => .pane,
        .textarea => .edit,
        .context_menu => .menu,
        .flyout_popup => .pane,
        .completion_list => .list,
        .tooltip => .tool_tip,
    };
}

/// ControlType of node `i`: `controlType`, refined by where the node sits (a row of a TreeView is a TreeItem, a stub of a
/// TabControl a TabItem).
pub fn controlTypeOf(t: *const Table, i: u32) ControlType {
    const n = t.get(i);
    const base = controlType(n.role, n.kind);
    if (base != .list_item) return base;
    if (n.state.tree.expanded != null) return .tree_item;
    const p = n.parent orelse return base;
    return switch (t.get(p).kind orelse return base) {
        .tree => .tree_item,
        .tab => .tab_item,
        else => base,
    };
}

fn isToggleLike(n: Node) bool {
    if (n.kind == .radio or n.role == .listitem or n.state.tree.expanded != null) return false;
    return n.role == .toggle or n.kind == .checkbox or n.has(.toggle);
}

/// The patterns node `n` offers. Each acts through `invokeAction` (U3).
pub fn patterns(n: Node) PatternSet {
    var s = PatternSet.empty;
    if (n.tomb) return s;
    const radio = n.kind == .radio;
    const toggle = isToggleLike(n);
    if (toggle) s.insert(.toggle);
    if (n.has(.invoke) and !toggle and !radio) s.insert(.invoke);
    if (n.state.tree.expanded != null) s.insert(.expand_collapse);
    if (n.role == .listitem or radio) s.insert(.selection_item);
    if (n.num_kind != nt.num_none) {
        s.insert(.range_value);
    } else if (n.kind == .edit or n.kind == .textarea or n.kind == .combo or n.role == .field or n.has(.set_value) or n.typed != .none) {
        s.insert(.value);
    }
    if (n.role == .list) s.insert(.selection);
    if (n.kind) |k| switch (k) {
        .listbox, .tab, .tree, .completion_list => s.insert(.selection),
        else => {},
    };
    return s;
}

/// A Value pattern is read-only unless the node carries the `set_value` verb (and a text area is not read-only).
pub fn valueReadOnly(n: Node) bool {
    return !n.has(.set_value) or n.read_only;
}

/// `AccessKey` for a node's mnemonic: `"Alt+S"`; empty for none.
pub fn accessKey(buf: *[8]u8, mnemonic: ?u8) []const u8 {
    const c = mnemonic orelse return "";
    return std.fmt.bufPrint(buf, "Alt+{c}", .{std.ascii.toUpper(c)}) catch "";
}

// ── elements: the nodes ────────────────────────────────────────────────────────────────────────

/// An element is a node of the table (by index). A radio group has no UI Automation control type and nothing is synthesized
/// for it: a group with a host (`Node.group_host`) is that ordinary node, a Group with the host's name; a group without one has
/// its radios under their real parents. Either way each radio carries its position and the set size (`Properties`).
pub const Element = u32;

/// The element `e` is a child of; null for a root.
pub fn parentOf(t: *const Table, e: Element) ?Element {
    return t.get(e).parent;
}

/// Append the children of `parent` (null: the roots) to `out`, in tree order.
pub fn childrenOf(alloc: std.mem.Allocator, t: *const Table, parent: ?Element, out: *std.ArrayList(Element)) std.mem.Allocator.Error!void {
    var it = if (parent) |p| t.children(p) else t.roots();
    while (it.next()) |c| try out.append(alloc, c);
}

/// The stable key of an element for its runtime id: the node's key.
pub fn elementKey(t: *const Table, e: Element) u64 {
    return t.get(e).key;
}

/// Resolve a key against the table, or null when it is no longer present.
pub fn resolve(t: *const Table, key: u64) ?Element {
    return t.find(key);
}

pub const Properties = struct {
    control_type: ControlType,
    name: []const u8,
    /// `Control.id`; empty for none.
    automation_id: []const u8,
    is_enabled: bool,
    has_keyboard_focus: bool,
    /// A ring member. The Tab-stop bit is advisory in UI Automation: every radio of a group answers true.
    is_keyboard_focusable: bool,
    is_password: bool,
    access_key: []const u8,
    patterns: PatternSet,
    /// Surface pixels in the island (zero width or height: empty).
    rect: nt.Rect32,
    /// Offscreen: clipped or unarranged.
    is_offscreen: bool,
    /// `UIA_PositionInSetPropertyId` / `UIA_SizeOfSetPropertyId`: a radio's 1-based position and its group's size; 0, 0 (the
    /// properties are not supported) for a node in no radio group.
    position_in_set: u32,
    size_of_set: u32,
};

/// The property values of an element. `key_buf` backs `access_key`.
pub fn properties(t: *const Table, e: Element, key_buf: *[8]u8) Properties {
    const n = t.get(e).*;
    return .{
        .control_type = controlTypeOf(t, e),
        .name = n.name,
        .automation_id = n.id,
        .is_enabled = !n.state.tree.disabled,
        .has_keyboard_focus = n.state.focused,
        .is_keyboard_focusable = n.ring,
        .is_password = n.password,
        .access_key = accessKey(key_buf, n.mnemonic),
        .patterns = patterns(n),
        .rect = n.rect,
        .is_offscreen = n.rect.w == 0 or n.rect.h == 0,
        .position_in_set = if (n.kind == .radio) n.group_pos else 0,
        .size_of_set = if (n.kind == .radio) n.group_size else 0,
    };
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const Control = prism.Control;
const controls = prism; // the controls are exported flat

fn build(t: *Table, root: *Control, items: []const *Control) !void {
    const ring = prism.FocusRing{ .items = items };
    t.begin(&ring);
    prism.semanticView(root, .{ .host_focused = true, .overlay = null }, t);
    try testing.expect(t.finish());
}

test "uia map: ControlType answers for every role and every kind" {
    const roles = [_]struct { Role, ControlType }{
        .{ .group, .group },      .{ .region, .pane }, .{ .label, .text },         .{ .button, .button },      .{ .field, .edit },
        .{ .toggle, .check_box }, .{ .list, .list },   .{ .listitem, .list_item }, .{ .menuitem, .menu_item },
    };
    inline for (roles) |r| try testing.expectEqual(r[1], controlType(r[0], null));
    inline for (@typeInfo(WidgetKind).@"enum".field_names) |name| {
        const k: WidgetKind = @field(WidgetKind, name);
        const ct = controlType(.region, k); // the kind wins over the role
        try testing.expect(@backingInt(ct) >= 50000);
    }
    try testing.expectEqual(ControlType.tool_bar, controlType(.region, .toolbar));
    try testing.expectEqual(ControlType.radio_button, controlType(.toggle, .radio));
    try testing.expectEqual(ControlType.spinner, controlType(.field, .numericupdown));
}

test "uia map: a button, toggle, list and disclosure answer the expected ControlType and patterns" {
    var btn = controls.Button.init("Go", &.{.{ .verb = .invoke }});
    var chk = controls.Checkbox.init("Opt", true);
    var alloc = std.heap.ArenaAllocator.init(testing.allocator);
    defer alloc.deinit();
    var list = try controls.List.init(alloc.allocator(), &.{ "a", "b" });
    var inner = controls.TextBlock.init("inner");
    var exp = controls.Expander.init("More", &inner.control);
    exp.control.sem_state.expanded = true;
    var row = controls.TextBlock.init("branch");
    row.control.role = .listitem;
    row.control.sem_state.expanded = false;
    var kids = [_]*Control{ &btn.control, &chk.control, &list.control, &exp.control, &row.control };
    var root = controls.StackPanel.init(&kids);
    var ring = [_]*Control{ &btn.control, &chk.control };
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &ring);

    var kb: [8]u8 = undefined;
    const pb = properties(&t, t.find(@intFromPtr(&btn.control)).?, &kb);
    try testing.expectEqual(ControlType.button, pb.control_type);
    try testing.expectEqualStrings("Go", pb.name);
    try testing.expectEqualStrings("", pb.access_key);
    try testing.expectEqualStrings("Alt+G", accessKey(&kb, 'g'));
    try testing.expectEqualStrings("Alt+5", accessKey(&kb, '5'));
    try testing.expectEqualStrings("", accessKey(&kb, null));
    try testing.expect(pb.patterns.contains(.invoke) and !pb.patterns.contains(.toggle));
    try testing.expect(pb.is_keyboard_focusable and pb.is_enabled);

    const pc = properties(&t, t.find(@intFromPtr(&chk.control)).?, &kb);
    try testing.expectEqual(ControlType.check_box, pc.control_type);
    try testing.expect(pc.patterns.contains(.toggle) and !pc.patterns.contains(.invoke));
    try testing.expectEqualStrings("", pc.access_key);

    const pl = properties(&t, t.find(@intFromPtr(&list.control)).?, &kb);
    try testing.expectEqual(ControlType.list, pl.control_type);
    try testing.expect(pl.patterns.contains(.selection));
    const pr = properties(&t, t.find(@intFromPtr(&list.rows[0].control)).?, &kb);
    try testing.expectEqual(ControlType.list_item, pr.control_type);
    try testing.expect(pr.patterns.contains(.selection_item));

    const pe = properties(&t, t.find(@intFromPtr(&exp.control)).?, &kb);
    try testing.expect(pe.patterns.contains(.expand_collapse));
    try testing.expectEqual(ControlType.group, pe.control_type); // an Expander is a Group that expands
    // a TreeView branch row: a list item that reports `expanded`
    const pt = properties(&t, t.find(@intFromPtr(&row.control)).?, &kb);
    try testing.expectEqual(ControlType.tree_item, pt.control_type);
    try testing.expect(pt.patterns.contains(.expand_collapse) and pt.patterns.contains(.selection_item));
}

test "uia map: a GroupBox over three radios: the box is the Group host with its caption, the radios are its children 1..3 of 3" {
    var s = prism.Signal(usize).init(1);
    var r0 = controls.RadioButton.init("a", 0, &s);
    var r1 = controls.RadioButton.init("b", 1, &s);
    var r2 = controls.RadioButton.init("c", 2, &s);
    var kids = [_]*Control{ &r0.control, &r1.control, &r2.control };
    var sp = controls.StackPanel.init(&kids);
    for (kids) |k| k.parent = &sp.control;
    var gb = controls.GroupBox.init("Size", &sp.control);
    sp.control.parent = &gb.control;
    var outer = [_]*Control{&gb.control};
    var root = controls.StackPanel.init(&outer);
    gb.control.parent = &root.control;
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &kids);

    const gi = t.find(@intFromPtr(&gb.control)).?;
    try testing.expect(t.get(gi).group_host);
    var kb: [8]u8 = undefined;
    const pg = properties(&t, gi, &kb);
    try testing.expectEqual(ControlType.group, pg.control_type);
    try testing.expectEqualStrings("Size", pg.name);
    try testing.expectEqual(@as(u32, 0), pg.size_of_set);
    for (kids, 1..) |k, want| {
        const ri = t.find(@intFromPtr(k)).?;
        const p = properties(&t, ri, &kb);
        try testing.expectEqual(ControlType.radio_button, p.control_type);
        try testing.expect(p.patterns.contains(.selection_item) and !p.patterns.contains(.toggle));
        try testing.expect(p.is_keyboard_focusable); // the Tab-stop bit is advisory
        try testing.expectEqual(@as(u32, @intCast(want)), p.position_in_set);
        try testing.expectEqual(@as(u32, 3), p.size_of_set);
        try testing.expect(!t.get(ri).group_host);
        try testing.expectEqual(t.get(gi).group, t.get(ri).group);
    }
    // the radios sit under the panel under the box: no element between them and their real parent
    const ri0 = t.find(@intFromPtr(&r0.control)).?;
    try testing.expectEqual(t.find(@intFromPtr(&sp.control)).?, parentOf(&t, ri0).?);
    // a node's key resolves back to it
    try testing.expectEqual(gi, resolve(&t, elementKey(&t, gi)).?);
}

test "uia map: an unhosted radio group has no Group element; its radios keep their real parent and group-wide positions" {
    var s = prism.Signal(usize).init(1);
    var r0 = controls.RadioButton.init("a", 0, &s);
    var r1 = controls.RadioButton.init("b", 1, &s);
    var b0 = controls.Button.init("x", &.{.{ .verb = .invoke }});
    var kids = [_]*Control{ &b0.control, &r0.control, &r1.control };
    var root = controls.StackPanel.init(&kids);
    for (kids) |k| k.parent = &root.control;
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &kids);

    const root_i = t.find(@intFromPtr(&root.control)).?;
    var out: std.ArrayList(Element) = .empty;
    defer out.deinit(testing.allocator);
    try childrenOf(testing.allocator, &t, root_i, &out);
    try testing.expectEqual(@as(usize, 3), out.items.len); // the button and the two radios, no Group between
    var kb: [8]u8 = undefined;
    for (t.nodes.items) |n| try testing.expect(!n.group_host);
    const p1 = properties(&t, out.items[2], &kb);
    try testing.expectEqual(@as(u32, 2), p1.position_in_set);
    try testing.expectEqual(@as(u32, 2), p1.size_of_set);
    const pb = properties(&t, out.items[0], &kb);
    try testing.expectEqual(@as(u32, 0), pb.size_of_set); // a button is in no set
    try testing.expect(parentOf(&t, out.items[1]).? == root_i);
}

test "uia map: a toolbar is a ToolBar and its buttons are plain children (no synthesized group)" {
    var b0 = controls.Button.init("x", &.{.{ .verb = .invoke }});
    var tb_kids = [_]*Control{&b0.control};
    var tb = controls.ToolBar.init(&tb_kids);
    var kids = [_]*Control{&tb.control};
    var root = controls.StackPanel.init(&kids);
    b0.control.parent = &tb.control;
    var ring = [_]*Control{&b0.control};
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &ring);
    const ti = t.find(@intFromPtr(&tb.control)).?;
    try testing.expectEqual(ControlType.tool_bar, controlTypeOf(&t, ti));
    var out: std.ArrayList(Element) = .empty;
    defer out.deinit(testing.allocator);
    try childrenOf(testing.allocator, &t, ti, &out);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expect(t.get(out.items[0]).group != 0); // grouped for Tab, not for UIA
}
