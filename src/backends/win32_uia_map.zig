//! Win32 UI Automation mapping (design U1, section 5): the role + `WidgetKind` to ControlType table, the pattern set,
//! the property values and the synthesized radio-group elements, all over a `SemanticNodeTable`. Platform-free (no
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

// ── elements: the nodes, plus one synthesized Group per (parent, group key) of radios ───────────────

/// A radio group has no UI Automation control type, so each (parent, group key) of radios becomes a synthetic Group element
/// that parents them (the radios are SelectionItem children). It has no AutomationId and no node of its own.
pub const SynthGroup = struct {
    /// The node the radios are children of; null when they are roots.
    parent: ?u32,
    /// `Node.group`: the radios' shared signal.
    group: u64,
    /// The group's accessible name: left empty until radio group naming is designed (a name would come from here, so the
    /// provider reads one field). Filled by `groupName`.
    name: []const u8 = "",
};

pub const Element = union(enum) {
    node: u32,
    group: SynthGroup,

    pub fn eql(a: Element, b: Element) bool {
        return switch (a) {
            .node => |x| b == .node and b.node == x,
            .group => |x| b == .group and b.group.parent == x.parent and b.group.group == x.group,
        };
    }
};

fn grouped(n: Node) bool {
    return n.kind == .radio and n.group != 0 and !n.tomb;
}

/// The name of a synthesized radio group. Empty until the design for group naming lands; `Properties.name` reads it.
pub fn groupName(t: *const Table, g: SynthGroup) []const u8 {
    _ = t;
    return g.name;
}

/// The element `node` is a child of: its node parent, or the synthetic group when it is a grouped radio. Null for a root.
pub fn parentOf(t: *const Table, e: Element) ?Element {
    switch (e) {
        .group => |g| return if (g.parent) |p| .{ .node = p } else null,
        .node => |i| {
            const n = t.get(i).*;
            if (grouped(n)) return .{ .group = .{ .parent = n.parent, .group = n.group } };
            return if (n.parent) |p| .{ .node = p } else null;
        },
    }
}

/// Append the children of `parent` (null: the roots) to `out`, in tree order, a group's radios folded into one group element
/// at the first radio's position.
pub fn childrenOf(alloc: std.mem.Allocator, t: *const Table, parent: ?Element, out: *std.ArrayList(Element)) std.mem.Allocator.Error!void {
    const start = out.items.len;
    const p = parent orelse {
        var it = t.roots();
        while (it.next()) |c| try appendChild(alloc, t, null, c, out, start);
        return;
    };
    switch (p) {
        .group => |g| {
            var it = if (g.parent) |gp| t.children(gp) else t.roots();
            while (it.next()) |c| {
                const n = t.get(c);
                if (grouped(n.*) and n.group == g.group) try out.append(alloc, .{ .node = c });
            }
        },
        .node => |i| {
            var it = t.children(i);
            while (it.next()) |c| try appendChild(alloc, t, i, c, out, start);
        },
    }
}

fn appendChild(alloc: std.mem.Allocator, t: *const Table, parent: ?u32, c: u32, out: *std.ArrayList(Element), start: usize) !void {
    const n = t.get(c);
    if (!grouped(n.*)) return out.append(alloc, .{ .node = c });
    const g = SynthGroup{ .parent = parent, .group = n.group };
    for (out.items[start..]) |e| if (e.eql(.{ .group = g })) return;
    try out.append(alloc, .{ .group = g });
}

/// The stable key of an element for its runtime id: a node's key; a synthetic group's a mix of its parent's key and the
/// group key (non-zero, and distinct from every node key in practice: keys are addresses, this is a hash).
pub fn elementKey(t: *const Table, e: Element) u64 {
    switch (e) {
        .node => |i| return t.get(i).key,
        .group => |g| {
            const pk: u64 = if (g.parent) |p| t.get(p).key else 0;
            var buf: [16]u8 = undefined;
            std.mem.writeInt(u64, buf[0..8], pk, .little);
            std.mem.writeInt(u64, buf[8..16], g.group, .little);
            return std.hash.Wyhash.hash(0x756961, &buf) | 1;
        },
    }
}

/// Resolve a key against the table (a node's or a synthetic group's), or null when it is no longer present.
pub fn resolve(t: *const Table, key: u64) ?Element {
    if (t.find(key)) |i| return .{ .node = i };
    for (t.nodes.items) |n| {
        if (!grouped(n)) continue;
        const e = Element{ .group = .{ .parent = n.parent, .group = n.group } };
        if (elementKey(t, e) == key) return e;
    }
    return null;
}

pub const Properties = struct {
    control_type: ControlType,
    name: []const u8,
    /// `Control.id`; empty for none and always for a synthetic group.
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
};

/// The property values of an element. `key_buf` backs `access_key`.
pub fn properties(t: *const Table, e: Element, key_buf: *[8]u8) Properties {
    switch (e) {
        .node => |i| {
            const n = t.get(i).*;
            return .{
                .control_type = controlTypeOf(t, i),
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
            };
        },
        .group => |g| {
            var r: nt.Rect32 = .{};
            var focused = false;
            var any = false;
            var disabled = true;
            var it = if (g.parent) |p| t.children(p) else t.roots();
            while (it.next()) |c| {
                const n = t.get(c);
                if (!grouped(n.*) or n.group != g.group) continue;
                focused = focused or n.state.focused;
                disabled = disabled and n.state.tree.disabled;
                if (n.rect.w == 0 or n.rect.h == 0) continue;
                if (!any) {
                    r = n.rect;
                    any = true;
                } else {
                    const x1 = @max(r.x + r.w, n.rect.x + n.rect.w);
                    const y1 = @max(r.y + r.h, n.rect.y + n.rect.h);
                    r.x = @min(r.x, n.rect.x);
                    r.y = @min(r.y, n.rect.y);
                    r.w = x1 - r.x;
                    r.h = y1 - r.y;
                }
            }
            return .{
                .control_type = .group,
                .name = groupName(t, g),
                .automation_id = "",
                .is_enabled = !disabled,
                .has_keyboard_focus = false, // focus is on a radio: a Group is not itself focusable
                .is_keyboard_focusable = false,
                .is_password = false,
                .access_key = "",
                .patterns = PatternSet.empty,
                .rect = r,
                .is_offscreen = !any,
            };
        },
    }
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
    const pb = properties(&t, .{ .node = t.find(@intFromPtr(&btn.control)).? }, &kb);
    try testing.expectEqual(ControlType.button, pb.control_type);
    try testing.expectEqualStrings("Go", pb.name);
    try testing.expectEqualStrings("", pb.access_key);
    try testing.expectEqualStrings("Alt+G", accessKey(&kb, 'g'));
    try testing.expectEqualStrings("Alt+5", accessKey(&kb, '5'));
    try testing.expectEqualStrings("", accessKey(&kb, null));
    try testing.expect(pb.patterns.contains(.invoke) and !pb.patterns.contains(.toggle));
    try testing.expect(pb.is_keyboard_focusable and pb.is_enabled);

    const pc = properties(&t, .{ .node = t.find(@intFromPtr(&chk.control)).? }, &kb);
    try testing.expectEqual(ControlType.check_box, pc.control_type);
    try testing.expect(pc.patterns.contains(.toggle) and !pc.patterns.contains(.invoke));
    try testing.expectEqualStrings("", pc.access_key);

    const pl = properties(&t, .{ .node = t.find(@intFromPtr(&list.control)).? }, &kb);
    try testing.expectEqual(ControlType.list, pl.control_type);
    try testing.expect(pl.patterns.contains(.selection));
    const pr = properties(&t, .{ .node = t.find(@intFromPtr(&list.rows[0].control)).? }, &kb);
    try testing.expectEqual(ControlType.list_item, pr.control_type);
    try testing.expect(pr.patterns.contains(.selection_item));

    const pe = properties(&t, .{ .node = t.find(@intFromPtr(&exp.control)).? }, &kb);
    try testing.expect(pe.patterns.contains(.expand_collapse));
    try testing.expectEqual(ControlType.group, pe.control_type); // an Expander is a Group that expands
    // a TreeView branch row: a list item that reports `expanded`
    const pt = properties(&t, .{ .node = t.find(@intFromPtr(&row.control)).? }, &kb);
    try testing.expectEqual(ControlType.tree_item, pt.control_type);
    try testing.expect(pt.patterns.contains(.expand_collapse) and pt.patterns.contains(.selection_item));
}

test "uia map: a radio group is one synthesized Group with the radios as children; every radio is keyboard focusable" {
    var s = prism.Signal(usize).init(1);
    var r0 = controls.RadioButton.init("a", 0, &s);
    var r1 = controls.RadioButton.init("b", 1, &s);
    var b0 = controls.Button.init("x", &.{.{ .verb = .invoke }});
    var kids = [_]*Control{ &b0.control, &r0.control, &r1.control };
    var root = controls.StackPanel.init(&kids);
    var ring = [_]*Control{ &b0.control, &r0.control, &r1.control };
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &ring);

    const root_i = t.find(@intFromPtr(&root.control)).?;
    var out: std.ArrayList(Element) = .empty;
    defer out.deinit(testing.allocator);
    try childrenOf(testing.allocator, &t, .{ .node = root_i }, &out);
    try testing.expectEqual(@as(usize, 2), out.items.len); // the button, then one Group (two radios folded)
    try testing.expect(out.items[0] == .node and out.items[1] == .group);
    const g = out.items[1];
    var kb: [8]u8 = undefined;
    const pg = properties(&t, g, &kb);
    try testing.expectEqual(ControlType.group, pg.control_type);
    try testing.expectEqualStrings("", pg.automation_id);
    try testing.expectEqualStrings("", pg.name);
    try testing.expect(!pg.is_keyboard_focusable);

    var radios: std.ArrayList(Element) = .empty;
    defer radios.deinit(testing.allocator);
    try childrenOf(testing.allocator, &t, g, &radios);
    try testing.expectEqual(@as(usize, 2), radios.items.len);
    for (radios.items) |e| {
        const p = properties(&t, e, &kb);
        try testing.expectEqual(ControlType.radio_button, p.control_type);
        try testing.expect(p.patterns.contains(.selection_item) and !p.patterns.contains(.toggle));
        try testing.expect(p.is_keyboard_focusable); // the Tab-stop bit is advisory
        try testing.expect(parentOf(&t, e).?.eql(g));
    }
    try testing.expect(parentOf(&t, g).?.eql(.{ .node = root_i }));
    try testing.expect(!t.get(radios.items[0].node).tab_stop or !t.get(radios.items[1].node).tab_stop);
    // the group resolves by its own key
    const gk = elementKey(&t, g);
    try testing.expect(resolve(&t, gk).?.eql(g));
    try testing.expect(gk != t.get(root_i).key);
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
    try childrenOf(testing.allocator, &t, .{ .node = ti }, &out);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expect(out.items[0] == .node);
    try testing.expect(t.get(out.items[0].node).group != 0); // grouped for Tab, not for UIA
}
