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
    grid = 10006,
    grid_item = 10007,
    table = 10012,
    table_item = 10013,
    selection_item = 10010,
    text = 10014,
    toggle = 10015,
};
pub const PatternSet = std.EnumSet(Pattern);

/// ControlType for a role and kind (a `.table` is a DataGrid: its Grid and Table patterns and header elements announce the column
/// headers, as Windows' report-mode ListView does): the kind when the control maps to a native widget kind, else the role. Exhaustive over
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
        .table => .data_grid,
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
        // A calendar is the OS's own `SysMonthCal32` on this target, which answers its own UIA (never reached for a realized one); the type
        // is Calendar (50001) for a host that draws it. The pickers and the separator are native here too (N3, N4), so these answers serve a
        // host that draws them; a Separator is UIA Separator (50038), as Windows reports its own etched STATIC.
        .calendar => .calendar,
        .datepicker, .timepicker => .edit,
        .separator => .separator,
    };
}

/// ControlType of node `i`: `controlType`, refined by where the node sits (a row of a TreeView is a TreeItem, a stub of a
/// TabControl a TabItem, a row of a TableView a DataItem) and by what it is (a synthesized column header).
pub fn controlTypeOf(t: *const Table, i: u32) ControlType {
    const n = t.get(i);
    switch (n.synth) {
        .col_header_row => return .header,
        .col_header => return .header_item,
        .none => {},
    }
    const base = controlType(n.role, n.kind);
    if (isTabStub(t, i)) return .tab_item;
    // a region that carries text of its own (a Console's scrollback) is a Document, whose Value a screen reader reads
    if (base == .pane and n.kind == null and n.text) return .document;
    if (base != .list_item) return base;
    if (n.state.tree.expanded != null) return .tree_item;
    const p = n.parent orelse return base;
    return switch (t.get(p).kind orelse return base) {
        .tree => .tree_item,
        .tab => .tab_item,
        .table => .data_item,
        else => base,
    };
}

/// A TabControl's title stub: a button under a `.tab` node whose one verb switches to it (`.scroll`).
fn isTabStub(t: *const Table, i: u32) bool {
    const n = t.get(i);
    if (n.role != .button or !n.has(.scroll)) return false;
    const p = n.parent orelse return false;
    return t.get(p).kind == .tab;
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
    if (n.num_kind != nt.num_none or (n.typed == .index and n.typed.index.count > 0)) {
        s.insert(.range_value);
    } else if (n.kind == .edit or n.kind == .textarea or n.kind == .combo or n.role == .field or n.has(.set_value) or n.typed != .none or n.value.len > 0) {
        s.insert(.value);
    }
    if (n.text) s.insert(.text);
    if (n.role == .list) s.insert(.selection);
    if (n.kind) |k| switch (k) {
        .listbox, .tab, .tree, .completion_list => s.insert(.selection),
        else => {},
    };
    return s;
}

/// The patterns node `i` offers: `patterns` of the node, refined by its place (a tab stub is selectable, a DataGrid has the Grid
/// and Table patterns and its cells the GridItem and TableItem ones). A synthesized header offers none.
pub fn patternsOf(t: *const Table, i: u32) PatternSet {
    const n = t.get(i).*;
    var s = patterns(n);
    if (n.synth != .none) return s;
    if (isTabStub(t, i)) {
        s.remove(.invoke);
        s.insert(.selection_item);
    }
    if (n.kind == .table) {
        s.insert(.grid);
        s.insert(.table);
    }
    if (cellOf(t, i) != null) {
        s.insert(.grid_item);
        s.insert(.table_item);
    }
    return s;
}

/// A Value pattern is read-only unless the node carries the `set_value` verb (and a text area is not read-only).
pub fn valueReadOnly(n: Node) bool {
    if (n.read_only) return true;
    // a text field takes typing without any verb, a combo takes an item's text; a node that offers `set_value` takes a value;
    // anything else is read-only
    return !(n.has(.set_value) or n.has(.text) or n.kind == .combo or ((n.kind == .edit or n.kind == .textarea) and n.accepts_text));
}

/// The text of a node's Value pattern: the live text of an edit or combo, else the typed value (a date as `YYYY-MM-DD`, an index
/// as `n of count`, free text). `buf` backs a formatted one; "" when there is none.
pub fn valueText(n: Node, buf: []u8) []const u8 {
    if (n.value.len > 0) return n.value;
    return switch (n.typed) {
        .none => "",
        .text => |t| t,
        .date => |d| std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{ d.year, d.month, d.day }) catch "",
        .index => |ix| if (ix.label.len > 0) ix.label else std.fmt.bufPrint(buf, "{d} of {d}", .{ ix.index + 1, ix.count }) catch "",
    };
}

/// A RangeValue pattern's numbers: the ranged controls' own, or an index (a Stepper's step, a Pagination's page) as 0..count-1.
pub const Range = struct { value: f64, min: f64, max: f64, step: f64, read_only: bool };

pub fn rangeOf(n: Node) ?Range {
    if (n.num_kind != nt.num_none) {
        const ranged = n.num_kind == nt.num_ranged;
        const ro = !n.has(.set_value);
        if (ranged) return .{ .value = n.num, .min = n.min, .max = n.max, .step = n.step, .read_only = ro };
        return .{ .value = n.num, .min = 0, .max = 1, .step = 0, .read_only = true }; // a progress bar or scroll bar: shown, not set
    }
    switch (n.typed) {
        .index => |ix| if (ix.count > 0) return .{
            .value = @floatFromInt(ix.index),
            .min = 0,
            .max = @floatFromInt(ix.count - 1),
            .step = 1,
            .read_only = !n.has(.set_value),
        },
        else => {},
    }
    return null;
}

/// `AccessKey` for a node's mnemonic: `"Alt+S"`; empty for none.
pub fn accessKey(buf: *[8]u8, mnemonic: ?u8) []const u8 {
    const c = mnemonic orelse return "";
    return std.fmt.bufPrint(buf, "Alt+{c}", .{std.ascii.toUpper(c)}) catch "";
}

// ── the DataGrid: rows, cells, header elements ───────────────────────────────────────────────────

/// A cell of a DataGrid: a child of a row (a child of a `.table` node) at `row`, `col` (0-based, the header band not counted).
pub const Cell = struct { table: u32, row: u32, col: u32 };

fn isGridRow(t: *const Table, i: u32) bool {
    const n = t.get(i);
    if (n.synth != .none) return false;
    const p = n.parent orelse return false;
    return t.get(p).kind == .table;
}

/// The row index of `i` as the table shows it (header band excluded), or null when `i` is no row of a table: the host's
/// `display_row` (a sorted table), else its place among the table's children.
pub fn rowOf(t: *const Table, i: u32) ?u32 {
    if (!isGridRow(t, i)) return null;
    if (t.get(i).display_row) |d| return d;
    var it = t.children(t.get(i).parent.?);
    var r: u32 = 0;
    while (it.next()) |c| {
        if (c == i) return r;
        if (t.get(c).synth == .none) r += 1;
    }
    return null;
}

/// The cell `i` is, or null.
pub fn cellOf(t: *const Table, i: u32) ?Cell {
    const n = t.get(i);
    if (n.synth != .none) return null;
    const p = n.parent orelse return null;
    const row = rowOf(t, p) orelse return null;
    var it = t.children(p);
    var c: u32 = 0;
    while (it.next()) |k| : (c += 1) if (k == i) return .{ .table = t.get(p).parent.?, .row = row, .col = c };
    return null;
}

/// The grid's size: the rows (header band excluded) and the columns the schema names.
pub fn gridSize(t: *const Table, table: u32) struct { rows: u32, cols: u32 } {
    var it = t.children(table);
    var r: u32 = 0;
    while (it.next()) |c| if (t.get(c).synth == .none) {
        r += 1;
    };
    return .{ .rows = r, .cols = t.get(table).col_count };
}

/// The cell at (`row`, `col`) of the table (`row` as displayed), or null past either edge.
pub fn gridItem(t: *const Table, table: u32, row: u32, col: u32) ?Element {
    var it = t.children(table);
    while (it.next()) |rc| {
        if (t.get(rc).synth != .none or rowOf(t, rc) != row) continue;
        var ci = t.children(rc);
        var c: u32 = 0;
        while (ci.next()) |cc| : (c += 1) if (c == col) return cc;
        return null;
    }
    return null;
}

/// The header element of column `col`, or null (a table with no schema, or a column past it).
pub fn columnHeader(t: *const Table, table: u32, col: u32) ?Element {
    var it = t.children(table);
    while (it.next()) |b| if (t.get(b).synth == .col_header_row) {
        var hi = t.children(b);
        while (hi.next()) |h| if (t.get(h).col == col) return h;
    };
    return null;
}

// ── selection ────────────────────────────────────────────────────────────────────────────────────

/// SelectionItem.IsSelected: a row's or tab's `selected`, a radio's checked.
pub fn isSelected(n: Node) bool {
    return if (n.kind == .radio) n.state.tree.checked else n.state.tree.selected;
}

/// SelectionItem.SelectionContainer: a radio's is the group's host (a plain container or GroupBox that holds exactly the group),
/// none for an unhosted group; any other selectable item's is its parent (the list, tree, tab control or grid).
pub fn selectionContainer(t: *const Table, i: u32) ?Element {
    const n = t.get(i);
    if (n.kind == .radio) {
        if (n.group == 0) return null;
        for (t.nodes.items, 0..) |h, hi| if (h.group_host and h.group == n.group) return @intCast(hi);
        return null;
    }
    return n.parent;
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
        .patterns = patternsOf(t, e),
        .rect = n.rect,
        .is_offscreen = n.rect.w == 0 or n.rect.h == 0,
        .position_in_set = if (n.kind == .radio) n.group_pos else 0,
        .size_of_set = if (n.kind == .radio) n.group_size else 0,
    };
}

// ── events: the snapshot diff as UI Automation raises (U4) ────────────────────────────────────────────────

/// `UIA_*PropertyId` and `UIA_*EventId` (UIAutomationClient.h) the island raises.
pub const prop = struct {
    pub const name: i32 = 30005;
    pub const is_enabled: i32 = 30010;
    pub const value: i32 = 30045;
    pub const range_value: i32 = 30047;
    pub const is_selected: i32 = 30079;
    pub const expand_collapse_state: i32 = 30070;
    pub const toggle_state: i32 = 30086;
    pub const position_in_set: i32 = 30152;
    pub const size_of_set: i32 = 30153;
};
pub const evt = struct {
    pub const focus_changed: i32 = 20005;
    pub const element_selected: i32 = 20012;
    pub const text_selection_changed: i32 = 20014;
    pub const text_changed: i32 = 20015;
};
/// `StructureChangeType`.
pub const structure = struct {
    pub const child_added: i32 = 0;
    pub const child_removed: i32 = 1;
    pub const children_invalidated: i32 = 2;
    pub const children_reordered: i32 = 5;

    /// `UiaRaiseStructureChangedEvent`'s runtime id is "used only if the structureChangeType is StructureChangeType_ChildRemoved;
    /// otherwise, it should be NULL" (MS Learn): the id of the element that went. Every other kind passes none.
    pub fn carriesRuntimeId(kind: i32) bool {
        return kind == child_removed;
    }
};

/// A property value as the event carries it; text lives in the arena the caller gave `raises`.
pub const EventValue = union(enum) { none, int: i32, boolean: bool, real: f64, text: []const u8 };

/// One thing to raise. Keys are node keys; a null provider key is the island's root (the parent of a node whose parent is gone, or of
/// a root node).
pub const Raise = union(enum) {
    focus: u64,
    property: struct { key: u64, id: i32, old: EventValue, new: EventValue },
    automation: struct { key: u64, id: i32 },
    /// `provider` is the element the event is raised on; `child` the added or removed node (0 for none).
    structure: struct { provider: ?u64, kind: i32, child: u64 },
};

/// More structure changes than this are one `children_invalidated` on the root: a client refetches the subtree rather than being told
/// each node (UI Automation's own guidance for bulk changes).
pub const bulk_structure = 16;

fn toggleValue(n: Node) EventValue {
    return .{ .int = if (n.state.tree.checked) 1 else 0 };
}

fn expandValue(n: Node) EventValue {
    return .{ .int = if (n.state.tree.expanded) |x| (if (x) @as(i32, 1) else 0) else 3 };
}

fn textValue(arena: std.mem.Allocator, n: Node) std.mem.Allocator.Error!EventValue {
    var buf: [64]u8 = undefined;
    return .{ .text = try arena.dupe(u8, valueText(n, &buf)) };
}

/// What to raise for the changes `nt.diff(old, new)` found, in order: focus, then each changed property as the pattern property the
/// client reads it as (a toggle's checked state as ToggleState, a radio's as IsSelected, a ranged value as RangeValue and its text as
/// Value), a selection that took as ElementSelected, then structure. `bounds` is not raised: nothing a screen reader speaks follows it.
/// Text is copied into `arena`.
pub fn raises(arena: std.mem.Allocator, old: *const Table, new: *const Table, changes: []const nt.Change, out: *std.ArrayList(Raise)) std.mem.Allocator.Error!void {
    var structural: usize = 0;
    for (changes) |ch| if (ch == .structure and ch.structure.kind != .reordered) {
        structural += 1;
    };
    for (changes) |ch| switch (ch) {
        .focus => |f| if (f.to) |to| try out.append(arena, .{ .focus = to }),
        .property => |pc| {
            const ni = new.find(pc.key) orelse continue;
            const oi = old.find(pc.key) orelse continue;
            const n = new.get(ni).*;
            const o = old.get(oi).*;
            if (n.synth != .none or n.tomb) continue;
            switch (pc.prop) {
                .name => try out.append(arena, .{ .property = .{ .key = pc.key, .id = prop.name, .old = .{ .text = try arena.dupe(u8, o.name) }, .new = .{ .text = try arena.dupe(u8, n.name) } } }),
                .value => {
                    const ps = patternsOf(new, ni);
                    if (ps.contains(.range_value)) {
                        if (rangeOf(n)) |r| try out.append(arena, .{ .property = .{ .key = pc.key, .id = prop.range_value, .old = .{ .real = if (rangeOf(o)) |ro| ro.value else r.value }, .new = .{ .real = r.value } } });
                    } else if (ps.contains(.value) and !ps.contains(.text)) { // a Text-pattern node raises TextChanged below, not its whole text again as a Value property
                        try out.append(arena, .{ .property = .{ .key = pc.key, .id = prop.value, .old = try textValue(arena, o), .new = try textValue(arena, n) } });
                    }
                    if (n.text and !std.mem.eql(u8, o.value, n.value)) try out.append(arena, .{ .automation = .{ .key = pc.key, .id = evt.text_changed } });
                },
                .checked, .selected => {
                    // a radio's checked state and any other item's selected state are one thing to a client: IsSelected
                    if ((pc.prop == .checked) == (n.kind == .radio)) {
                        const now = isSelected(n);
                        try out.append(arena, .{ .property = .{ .key = pc.key, .id = prop.is_selected, .old = .{ .boolean = isSelected(o) }, .new = .{ .boolean = now } } });
                        if (now) try out.append(arena, .{ .automation = .{ .key = pc.key, .id = evt.element_selected } });
                    } else if (pc.prop == .checked and patternsOf(new, ni).contains(.toggle)) {
                        try out.append(arena, .{ .property = .{ .key = pc.key, .id = prop.toggle_state, .old = toggleValue(o), .new = toggleValue(n) } });
                    }
                },
                .expanded => if (n.state.tree.expanded != null) try out.append(arena, .{ .property = .{ .key = pc.key, .id = prop.expand_collapse_state, .old = expandValue(o), .new = expandValue(n) } }),
                .enabled => try out.append(arena, .{ .property = .{ .key = pc.key, .id = prop.is_enabled, .old = .{ .boolean = !o.state.tree.disabled }, .new = .{ .boolean = !n.state.tree.disabled } } }),
                .group => if (n.kind == .radio) {
                    try out.append(arena, .{ .property = .{ .key = pc.key, .id = prop.position_in_set, .old = .{ .int = @intCast(o.group_pos) }, .new = .{ .int = @intCast(n.group_pos) } } });
                    try out.append(arena, .{ .property = .{ .key = pc.key, .id = prop.size_of_set, .old = .{ .int = @intCast(o.group_size) }, .new = .{ .int = @intCast(n.group_size) } } });
                },
                .caret => if (n.text) try out.append(arena, .{ .automation = .{ .key = pc.key, .id = evt.text_selection_changed } }),
                .bounds => {},
            }
        },
        .structure => |sc| {
            if (sc.kind == .reordered) {
                try out.append(arena, .{ .structure = .{ .provider = if (sc.key == 0) null else sc.key, .kind = structure.children_reordered, .child = 0 } });
                continue;
            }
            if (structural > bulk_structure) continue; // one invalidation below
            switch (sc.kind) {
                .added => try out.append(arena, .{ .structure = .{ .provider = parentIn(new, new, sc.key), .kind = structure.child_added, .child = sc.key } }),
                .removed => try out.append(arena, .{ .structure = .{ .provider = parentIn(old, new, sc.key), .kind = structure.child_removed, .child = sc.key } }),
                .moved => {
                    try out.append(arena, .{ .structure = .{ .provider = parentIn(old, new, sc.key), .kind = structure.child_removed, .child = sc.key } });
                    try out.append(arena, .{ .structure = .{ .provider = parentIn(new, new, sc.key), .kind = structure.child_added, .child = sc.key } });
                },
                .reordered => unreachable,
            }
        },
    };
    if (structural > bulk_structure) try out.append(arena, .{ .structure = .{ .provider = null, .kind = structure.children_invalidated, .child = 0 } });
}

/// The key of node `key`'s parent in `from`, as long as that parent still exists in `live`; null (the island root) otherwise.
fn parentIn(from: *const Table, live: *const Table, key: u64) ?u64 {
    const i = from.find(key) orelse return null;
    const p = from.get(i).parent orelse return null;
    const pk = from.get(p).key;
    if (live.find(pk) == null) return null;
    return pk;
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

test "uia map: a TableView is a DataGrid with header elements, its rows DataItems and its cells GridItems with column and row" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cols = [_]controls.Column{ .{ .title = "Name", .width = 6 }, .{ .title = "Size", .width = 5 } };
    const rows = [_][]const []const u8{ &.{ "a.txt", "12" }, &.{ "b.zig", "340" }, &.{ "c.txt", "7" } };
    var tv = try controls.TableView.init(arena.allocator(), &cols, &rows);
    tv.control.rect = .{ .x = 1, .y = 2, .w = 20, .h = 4 };
    var kids = [_]*Control{&tv.control};
    var root = controls.StackPanel.init(&kids);
    var t = Table.init(testing.allocator);
    defer t.deinit();
    t.cell_w = 8;
    t.cell_h = 16;
    try build(&t, &root.control, &.{});

    const ti = t.find(@intFromPtr(&tv.control)).?;
    try testing.expectEqual(ControlType.data_grid, controlTypeOf(&t, ti));
    var kb: [8]u8 = undefined;
    const pt = properties(&t, ti, &kb);
    try testing.expect(pt.patterns.contains(.grid) and pt.patterns.contains(.table) and pt.patterns.contains(.selection));
    const size = gridSize(&t, ti);
    try testing.expectEqual(@as(u32, 3), size.rows); // the header band is not a row
    try testing.expectEqual(@as(u32, 2), size.cols);

    // the headers: a band then one HeaderItem per column, named by the title, laid left to right in the table's first row
    const h0 = columnHeader(&t, ti, 0).?;
    const h1 = columnHeader(&t, ti, 1).?;
    try testing.expectEqual(ControlType.header_item, controlTypeOf(&t, h0));
    try testing.expectEqualStrings("Name", t.get(h0).name);
    try testing.expectEqualStrings("Size", t.get(h1).name);
    try testing.expectEqual(@as(u32, 8), t.get(h0).rect.x);
    try testing.expectEqual(@as(u32, 6 * 8), t.get(h0).rect.w);
    try testing.expectEqual(@as(u32, 8 + 6 * 8), t.get(h1).rect.x);
    try testing.expect(columnHeader(&t, ti, 2) == null);
    try testing.expectEqual(ControlType.header, controlTypeOf(&t, t.get(h0).parent.?));
    try testing.expect(properties(&t, h0, &kb).patterns.count() == 0);

    // rows and cells: row 1, column 1 is the "340" cell; it is a GridItem and a TableItem and reads back its position
    const c11 = gridItem(&t, ti, 1, 1).?;
    try testing.expectEqualStrings("340", t.get(c11).value);
    try testing.expectEqualStrings("Size", t.get(c11).name); // a cell is named by its column
    const cell = cellOf(&t, c11).?;
    try testing.expectEqual(ti, cell.table);
    try testing.expectEqual(@as(u32, 1), cell.row);
    try testing.expectEqual(@as(u32, 1), cell.col);
    const pc = properties(&t, c11, &kb);
    try testing.expect(pc.patterns.contains(.grid_item) and pc.patterns.contains(.table_item));
    try testing.expect(pc.patterns.contains(.value) and valueReadOnly(t.get(c11).*)); // the text is there, read-only
    const row1 = parentOf(&t, c11).?;
    try testing.expectEqual(ControlType.data_item, controlTypeOf(&t, row1));
    try testing.expectEqual(@as(?u32, 1), rowOf(&t, row1));
    try testing.expect(properties(&t, row1, &kb).patterns.contains(.selection_item));
    try testing.expect(gridItem(&t, ti, 3, 0) == null and gridItem(&t, ti, 0, 2) == null);
    try testing.expect(cellOf(&t, ti) == null and cellOf(&t, row1) == null);
    try testing.expectEqual(ti, selectionContainer(&t, row1).?);
}

test "uia map: a tab stub is a TabItem that selects, a combo's text is its value, a Pagination and a Stepper are ranges over their index" {
    var page = controls.TextBlock.init("page one");
    var pages = [_]controls.TabPage{.{ .title = "One", .content = &page.control }};
    var tc = controls.TabControl.init(&pages);
    var combo = controls.ComboBox.initNamed("Colour", &.{ "red", "green" });
    combo.setIndex(1);
    var pg = controls.Pagination.init(5, 2);
    var stp = controls.Stepper.init(4, 3);
    var kids = [_]*Control{ &tc.control, &combo.control, &pg.control, &stp.control };
    var root = controls.StackPanel.init(&kids);
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &.{});
    var kb: [8]u8 = undefined;

    const tci = t.find(@intFromPtr(&tc.control)).?;
    var it = t.children(tci);
    const stub = it.next().?;
    try testing.expectEqual(ControlType.tab_item, controlTypeOf(&t, stub));
    const ps = properties(&t, stub, &kb);
    try testing.expect(ps.patterns.contains(.selection_item) and !ps.patterns.contains(.invoke));
    try testing.expectEqual(tci, selectionContainer(&t, stub).?);

    const ci = t.find(@intFromPtr(&combo.control)).?;
    var vb: [32]u8 = undefined;
    try testing.expectEqualStrings("green", valueText(t.get(ci).*, &vb));
    try testing.expect(!valueReadOnly(t.get(ci).*));

    const pi = t.find(@intFromPtr(&pg.control)).?;
    try testing.expect(properties(&t, pi, &kb).patterns.contains(.range_value));
    const pr = rangeOf(t.get(pi).*).?;
    try testing.expectEqual(@as(f64, 2), pr.value);
    try testing.expectEqual(@as(f64, 4), pr.max);
    try testing.expect(!pr.read_only);
    const si = t.find(@intFromPtr(&stp.control)).?;
    try testing.expectEqual(@as(f64, 3), rangeOf(t.get(si).*).?.value);
}

test "uia map: a Console and a Repl surface their scrollback as a read-only Value on a Document" {
    var con = controls.Console.init();
    con.appendLine("first line");
    con.appendLine("second line");
    con.append("partial");
    var repl = controls.Repl.init();
    repl.console.appendLine("ok");
    var kids = [_]*Control{ &con.control, &repl.control };
    var root = controls.StackPanel.init(&kids);
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &.{});
    var kb: [8]u8 = undefined;
    var vb: [8]u8 = undefined;
    const ci = t.find(@intFromPtr(&con.control)).?;
    try testing.expectEqualStrings("first line\nsecond line\npartial", valueText(t.get(ci).*, &vb));
    try testing.expectEqual(ControlType.document, controlTypeOf(&t, ci));
    try testing.expect(properties(&t, ci, &kb).patterns.contains(.value) and valueReadOnly(t.get(ci).*));
    const ri = t.find(@intFromPtr(&repl.control)).?;
    try testing.expectEqualStrings("ok\n> ", valueText(t.get(ri).*, &vb)); // the scrollback and the input row (the prompt)
    try testing.expect(valueReadOnly(t.get(ri).*));
    // new output is read on the next build
    con.appendLine("third");
    try build(&t, &root.control, &.{});
    try testing.expect(std.mem.find(u8, valueText(t.get(t.find(@intFromPtr(&con.control)).?).*, &vb), "third") != null);
}

fn diffOf(arena: std.mem.Allocator, old: *const Table, new: *const Table, out: *std.ArrayList(Raise)) !void {
    var changes: std.ArrayList(nt.Change) = .empty;
    defer changes.deinit(testing.allocator);
    try nt.diff(testing.allocator, old, new, &changes);
    try raises(arena, old, new, changes.items, out);
}

fn findProp(rs: []const Raise, key: u64, id: i32) ?@FieldType(Raise, "property") {
    for (rs) |r| switch (r) {
        .property => |p| if (p.key == key and p.id == id) return p,
        else => {},
    };
    return null;
}

test "uia events: a toggle, an expand, a page, a selection and a ring move are the pattern properties and events a client follows" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var chk = controls.Checkbox.init("Opt", false);
    var inner = controls.TextBlock.init("inner");
    var exp = controls.Expander.init("More", &inner.control);
    var pager = controls.Pagination.init(5, 0);
    pager.control.name = "Pages";
    var list = try controls.List.init(a, &.{ "a", "b" });
    var one = controls.Button.init("One", &.{.{ .verb = .invoke }});
    var kids = [_]*Control{ &chk.control, &exp.control, &pager.control, &list.control, &one.control };
    var root = controls.StackPanel.init(&kids);
    var items = [_]*Control{ &chk.control, &one.control };
    var ring = prism.FocusRing{ .items = &items };
    var old = Table.init(testing.allocator);
    defer old.deinit();
    var new = Table.init(testing.allocator);
    defer new.deinit();

    old.begin(&ring);
    prism.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &old);
    try testing.expect(old.finish());

    chk.set(true);
    exp.toggle();
    pager.setPage(3);
    list.setSelected(1, false);
    _ = ring.focus(&one.control);
    new.begin(&ring);
    prism.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &new);
    try testing.expect(new.finish());

    var rs: std.ArrayList(Raise) = .empty;
    try diffOf(a, &old, &new, &rs);

    const tg = findProp(rs.items, @intFromPtr(&chk.control), prop.toggle_state).?;
    try testing.expectEqual(EventValue{ .int = 0 }, tg.old);
    try testing.expectEqual(EventValue{ .int = 1 }, tg.new);
    const ex = findProp(rs.items, @intFromPtr(&exp.control), prop.expand_collapse_state).?;
    try testing.expectEqual(EventValue{ .int = 0 }, ex.old);
    try testing.expectEqual(EventValue{ .int = 1 }, ex.new);
    const pg = findProp(rs.items, @intFromPtr(&pager.control), prop.range_value).?;
    try testing.expectEqual(EventValue{ .real = 3 }, pg.new);
    const row = @intFromPtr(&list.rows[1].control);
    const sel = findProp(rs.items, row, prop.is_selected).?;
    try testing.expectEqual(EventValue{ .boolean = true }, sel.new);
    var selected_event = false;
    var focus_to: ?u64 = null;
    var added: ?u64 = null;
    for (rs.items) |r| switch (r) {
        .automation => |e| if (e.key == row and e.id == evt.element_selected) {
            selected_event = true;
        },
        .focus => |k| focus_to = k,
        .structure => |s| if (s.kind == structure.child_added) {
            added = s.child;
        },
        else => {},
    };
    try testing.expect(selected_event);
    try testing.expectEqual(@as(?u64, @intFromPtr(&one.control)), focus_to);
    try testing.expectEqual(@as(?u64, @intFromPtr(&inner.control)), added); // the expander's content appears
    try testing.expectEqual(@as(?u64, @intFromPtr(&exp.control)), blk: {
        for (rs.items) |r| switch (r) {
            .structure => |s| if (s.kind == structure.child_added) break :blk s.provider,
            else => {},
        };
        break :blk null;
    });

    // nothing changed: nothing to raise
    var again: std.ArrayList(Raise) = .empty;
    try diffOf(a, &new, &new, &again);
    try testing.expectEqual(@as(usize, 0), again.items.len);
}

test "uia events: only a ChildRemoved structure event carries a runtime id" {
    try testing.expect(structure.carriesRuntimeId(structure.child_removed));
    try testing.expect(!structure.carriesRuntimeId(structure.child_added));
    try testing.expect(!structure.carriesRuntimeId(structure.children_invalidated));
    try testing.expect(!structure.carriesRuntimeId(structure.children_reordered));
}

test "uia events: a text change raises Name and Value as text with the old and the new; bulk structure is one invalidation; a removed node's provider falls back to the root" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var one = controls.Button.init("One", &.{.{ .verb = .invoke }});
    var lines: [20]controls.TextBlock = undefined;
    var line_ptrs: [20]*Control = undefined;
    for (&lines, 0..) |*l, i| {
        l.* = controls.TextBlock.init("line");
        line_ptrs[i] = &l.control;
    }
    var pad = controls.StackPanel.init(&line_ptrs);
    var inner = controls.TextBlock.init("inner");
    var exp = controls.Expander.init("More", &pad.control);
    _ = &inner;
    var kids = [_]*Control{ &one.control, &exp.control };
    var root = controls.StackPanel.init(&kids);
    var old = Table.init(testing.allocator);
    defer old.deinit();
    var new = Table.init(testing.allocator);
    defer new.deinit();

    old.begin(null);
    prism.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &old);
    try testing.expect(old.finish());
    one.control.name = "Uno";
    exp.toggle(); // twenty rows appear
    new.begin(null);
    prism.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &new);
    try testing.expect(new.finish());

    var rs: std.ArrayList(Raise) = .empty;
    try diffOf(a, &old, &new, &rs);
    const nm = findProp(rs.items, @intFromPtr(&one.control), prop.name).?;
    try testing.expectEqualStrings("One", nm.old.text);
    try testing.expectEqualStrings("Uno", nm.new.text);
    var invalidated: usize = 0;
    var added: usize = 0;
    for (rs.items) |r| switch (r) {
        .structure => |s| if (s.kind == structure.children_invalidated) {
            invalidated += 1;
        } else if (s.kind == structure.child_added) {
            added += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), invalidated);
    try testing.expectEqual(@as(usize, 0), added);

    // the reverse: the rows go; with one row removed under a parent that stays, the parent is the provider
    var rs2: std.ArrayList(Raise) = .empty;
    exp.toggle();
    old.deinit();
    old = Table.init(testing.allocator);
    old.begin(null);
    prism.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &old);
    try testing.expect(old.finish());
    try diffOf(a, &new, &old, &rs2);
    var inv2: usize = 0;
    for (rs2.items) |r| switch (r) {
        .structure => |s| if (s.kind == structure.children_invalidated) {
            inv2 += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), inv2);
}

test "byKind: a calendar is the UIA Calendar control type (50001)" {
    try std.testing.expectEqual(ControlType.calendar, byKind(.calendar));
    try std.testing.expectEqual(@as(u32, 50001), @backingInt(byKind(.calendar)));
}

test "uia text: an unmasked field, an area, a Console and a Repl offer the Text pattern with their caret; a password field and a plain label do not" {
    var ti = controls.TextInput.init();
    ti.setText("hello");
    ti.ed.caret = 2;
    ti.ed.anchor = 4;
    var secret = controls.TextInput.init();
    secret.mask = true;
    secret.setText("hunter2");
    var ta = controls.TextArea.init();
    try ta.setText("one\ntwo");
    var con = controls.Console.init();
    con.appendLine("first");
    con.append("par");
    var repl = controls.Repl.init();
    repl.console.appendLine("ok");
    var label = controls.TextBlock.init("plain");
    var kids = [_]*Control{ &ti.control, &secret.control, &ta.control, &con.control, &repl.control, &label.control };
    var root = controls.StackPanel.init(&kids);
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &.{});
    var kb: [8]u8 = undefined;
    const tin = t.get(t.find(@intFromPtr(&ti.control)).?);
    try testing.expect(properties(&t, t.find(@intFromPtr(&ti.control)).?, &kb).patterns.contains(.text));
    try testing.expect(tin.text and tin.text_sel);
    try testing.expectEqual(@as(u32, 2), tin.caret);
    try testing.expectEqual(@as(u32, 4), tin.anchor);
    try testing.expectEqualStrings("hello", tin.value);
    try testing.expect(!properties(&t, t.find(@intFromPtr(&secret.control)).?, &kb).patterns.contains(.text)); // a secret is never walked
    try testing.expect(!properties(&t, t.find(@intFromPtr(&label.control)).?, &kb).patterns.contains(.text));
    const tar = t.get(t.find(@intFromPtr(&ta.control)).?);
    try testing.expect(tar.text and tar.text_sel);
    try testing.expectEqualStrings("one\ntwo", tar.value);
    // a Console's caret is the end of its scrollback and nothing in it can be selected by a client
    const cn = t.get(t.find(@intFromPtr(&con.control)).?);
    try testing.expect(cn.text and !cn.text_sel);
    try testing.expectEqual(@as(u32, @intCast(cn.value.len)), cn.caret);
    try testing.expectEqualStrings("first\npar", cn.value);
    try testing.expect(properties(&t, t.find(@intFromPtr(&con.control)).?, &kb).patterns.contains(.text));
    const rp = t.get(t.find(@intFromPtr(&repl.control)).?);
    try testing.expect(rp.text and !rp.text_sel);
    try testing.expectEqualStrings("ok\n> ", rp.value); // the scrollback, then the input row (the prompt)
    try testing.expectEqual(@as(u32, 5), rp.caret);
    // an empty Console is still a Document with the pattern
    var empty = controls.Console.init();
    var k2 = [_]*Control{&empty.control};
    var r2 = controls.StackPanel.init(&k2);
    try build(&t, &r2.control, &.{});
    const ei = t.find(@intFromPtr(&empty.control)).?;
    try testing.expectEqual(ControlType.document, controlTypeOf(&t, ei));
    try testing.expect(properties(&t, ei, &kb).patterns.contains(.text));
}

test "uia text: a caret move raises TextSelectionChanged, typing raises TextChanged and selection, and a Console's growth only TextChanged" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ti = controls.TextInput.init();
    ti.setText("abc");
    var con = controls.Console.init();
    con.appendLine("one");
    var kids = [_]*Control{ &ti.control, &con.control };
    var root = controls.StackPanel.init(&kids);
    var old = Table.init(testing.allocator);
    defer old.deinit();
    var new = Table.init(testing.allocator);
    defer new.deinit();
    try build(&old, &root.control, &.{});

    // a caret move alone
    ti.ed.caret = 1;
    try build(&new, &root.control, &.{});
    var rs: std.ArrayList(Raise) = .empty;
    try diffOf(a, &old, &new, &rs);
    var sel: usize = 0;
    var changed: usize = 0;
    for (rs.items) |r| switch (r) {
        .automation => |e| {
            if (e.key == @intFromPtr(&ti.control) and e.id == evt.text_selection_changed) sel += 1;
            if (e.id == evt.text_changed) changed += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), sel);
    try testing.expectEqual(@as(usize, 0), changed);

    // typing: the text and the caret change
    old.deinit();
    old = Table.init(testing.allocator);
    try build(&old, &root.control, &.{});
    ti.setText("abcd");
    con.appendLine("two");
    new.deinit();
    new = Table.init(testing.allocator);
    try build(&new, &root.control, &.{});
    var rs2: std.ArrayList(Raise) = .empty;
    try diffOf(a, &old, &new, &rs2);
    var field_changed: usize = 0;
    var console_changed: usize = 0;
    var console_sel: usize = 0;
    var value_events: usize = 0;
    for (rs2.items) |r| switch (r) {
        .property => |pc| if (pc.id == prop.value) {
            value_events += 1; // the text rides TextChanged; a Value property event would carry all of it as BSTRs besides
        },
        .automation => |e| {
            if (e.id == evt.text_changed and e.key == @intFromPtr(&ti.control)) field_changed += 1;
            if (e.id == evt.text_changed and e.key == @intFromPtr(&con.control)) console_changed += 1;
            if (e.id == evt.text_selection_changed and e.key == @intFromPtr(&con.control)) console_sel += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), field_changed);
    try testing.expectEqual(@as(usize, 1), console_changed);
    try testing.expectEqual(@as(usize, 0), console_sel); // the scrollback has no selection to change
    try testing.expectEqual(@as(usize, 0), value_events);
}

test "uia text: a Repl's typing is TextChanged on it, the Console beside it stays output-only, and a wrapped area's rows reach the node" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repl = controls.Repl.init();
    repl.console.appendLine("ok");
    var con = controls.Console.init();
    con.appendLine("one");
    var ta = controls.TextArea.init();
    try ta.setText("aaaa bbbb cccc\nxx");
    ta.control.last_ctx = prism.layout.cell;
    ta.control.rect = .{ .x = 0, .y = 0, .w = 6, .h = 2 };
    var kids = [_]*Control{ &repl.control, &con.control, &ta.control };
    var root = controls.StackPanel.init(&kids);
    var old = Table.init(testing.allocator);
    defer old.deinit();
    var new = Table.init(testing.allocator);
    defer new.deinit();
    try build(&old, &root.control, &.{});
    for ("ls") |ch| _ = repl.control.keystroke(prism.Keystroke.char(ch));
    try build(&new, &root.control, &.{});
    var rs: std.ArrayList(Raise) = .empty;
    try diffOf(a, &old, &new, &rs);
    var repl_changed: usize = 0;
    var console_changed: usize = 0;
    for (rs.items) |r| switch (r) {
        .automation => |e| {
            if (e.id == evt.text_changed and e.key == @intFromPtr(&repl.control)) repl_changed += 1;
            if (e.id == evt.text_changed and e.key == @intFromPtr(&con.control)) console_changed += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), repl_changed);
    try testing.expectEqual(@as(usize, 0), console_changed);
    const rn = new.get(new.find(@intFromPtr(&repl.control)).?);
    try testing.expectEqualStrings("ok\n> ls", rn.value);
    try testing.expectEqual(@as(u32, 7), rn.caret);
    const cn = new.get(new.find(@intFromPtr(&con.control)).?);
    try testing.expectEqualStrings("one\n", cn.value); // no input row
    try testing.expect(cn.rows.len == 0 and !cn.text_sel and cn.text_scroll);
    const tn = new.get(new.find(@intFromPtr(&ta.control)).?);
    try testing.expectEqualSlices(u32, &.{ 0, 5, 10, 15 }, tn.rows); // the control's own wrap: "aaaa" "bbbb" "cccc" "xx"
    try testing.expect(tn.text_scroll and tn.text_sel);
}

/// A text node with `semanticText` and no scroll hook, as a plain host-side stand-in for a control that cannot scroll.
const StillText = struct {
    control: Control,
    const vt = Control.VTable{ .measure = measure, .arrange = arrange, .render = render, .children = children, .semanticText = text };
    fn init() StillText {
        return .{ .control = .{ .vtable = &vt, .role = .region } };
    }
    fn measure(_: *Control, _: prism.Size, _: prism.LayoutContext) prism.Size {
        return .{};
    }
    fn arrange(_: *Control, _: prism.Rect) void {}
    fn render(_: *const Control, _: *prism.Surface) void {}
    fn children(_: *Control) []const *Control {
        return &.{};
    }
    fn text(_: *const Control, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeAll("one\ntwo\nthree");
    }
};

test "uia text: a control with text and no scroll hook is done when the range start is drawn and cannot scroll otherwise" {
    const act_mod = @import("win32_uia_act.zig");
    const txt_mod = @import("win32_uia_text.zig");
    var st = StillText.init();
    st.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 2 }; // two rows drawn from the top
    var kids = [_]*Control{&st.control};
    var root = controls.StackPanel.init(&kids);
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &.{});
    const n = t.get(t.find(@intFromPtr(&st.control)).?);
    try testing.expect(n.text and !n.text_scroll);
    const f = txt_mod.Frame{ .x = 0, .y = 0, .w = 80, .h = 32, .cell_w = 8, .cell_h = 16, .view = 0 };
    const d = txt_mod.Doc{ .t = n.value };
    try testing.expect(txt_mod.isShown(d, f, 5)); // "two"
    try testing.expectEqual(act_mod.ScrollPlan.done, act_mod.scrollPlan(n.text_scroll, txt_mod.isShown(d, f, 5)));
    try testing.expect(!txt_mod.isShown(d, f, 9)); // "three": the third row of two
    try testing.expectEqual(act_mod.ScrollPlan.unsupported, act_mod.scrollPlan(n.text_scroll, txt_mod.isShown(d, f, 9)));
    // text wider than the frame is cut: a start past its columns is not drawn
    const wide = txt_mod.Doc{ .t = "0123456789abcdef" };
    const narrow = txt_mod.Frame{ .x = 0, .y = 0, .w = 32, .h = 16, .cell_w = 8, .cell_h = 16, .view = 0 };
    try testing.expect(txt_mod.isShown(wide, narrow, 2));
    try testing.expect(!txt_mod.isShown(wide, narrow, 8));
    try testing.expectEqual(act_mod.ScrollPlan.act, act_mod.scrollPlan(true, false));
}

test "uia text: a TextInput scrolled sideways publishes its view, the visible range and shown follow it, and ScrollIntoView scrolls it" {
    const act_mod = @import("win32_uia_act.zig");
    const txt_mod = @import("win32_uia_text.zig");
    var ti = controls.TextInput.init();
    ti.setText("abcdefghijklmno");
    _ = ti.control.measure(.{ .w = 10, .h = 1 }, prism.layout.cell);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var kids = [_]*Control{&ti.control};
    var root = controls.StackPanel.init(&kids);
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &.{});
    var n = t.get(t.find(@intFromPtr(&ti.control)).?);
    try testing.expect(n.text and n.text_scroll);
    try testing.expectEqual(@as(?u32, 6), n.hview); // the caret is at the end, so the view starts six in
    const frame = txt_mod.Frame{ .x = 0, .y = 0, .w = 80, .h = 16, .cell_w = 8, .cell_h = 16, .view = n.view, .hview = if (n.hview) |v| v else null };
    const d = txt_mod.Doc{ .t = n.value };
    var sp: [2]txt_mod.Span = undefined;
    _ = txt_mod.visibleSpans(d, frame, &sp);
    try testing.expectEqualStrings("ghijklmno", n.value[sp[0].start..sp[0].end]);
    try testing.expect(!txt_mod.isShown(d, frame, 2)); // 'c' is scrolled off the left
    try testing.expect(txt_mod.isShown(d, frame, 14));
    // ScrollIntoView on the start of the text: the plan is to ask the control, which puts it at the left edge
    try testing.expectEqual(act_mod.ScrollPlan.act, act_mod.scrollPlan(n.text_scroll, txt_mod.isShown(d, frame, 0)));
    try testing.expectEqual(act_mod.Outcome.done, act_mod.scrollText(.{ .control = &ti.control }, 0, true, .{}));
    var t2 = Table.init(testing.allocator);
    defer t2.deinit();
    try build(&t2, &root.control, &.{});
    n = t2.get(t2.find(@intFromPtr(&ti.control)).?);
    try testing.expectEqual(@as(?u32, 0), n.hview);
    const f2 = txt_mod.Frame{ .x = 0, .y = 0, .w = 80, .h = 16, .cell_w = 8, .cell_h = 16, .view = n.view, .hview = if (n.hview) |v| v else null };
    _ = txt_mod.visibleSpans(d, f2, &sp);
    try testing.expectEqualStrings("abcdefghij", n.value[sp[0].start..sp[0].end]);
    try testing.expect(txt_mod.isShown(d, f2, 0) and !txt_mod.isShown(d, f2, 12));
    // a password field is no text node, so its view is not published
    var secret = controls.TextInput.init();
    secret.mask = true;
    secret.setText("hunter2-hunter2");
    var kids2 = [_]*Control{&secret.control};
    var root2 = controls.StackPanel.init(&kids2);
    var t3 = Table.init(testing.allocator);
    defer t3.deinit();
    try build(&t3, &root2.control, &.{});
    try testing.expectEqual(@as(?u32, null), t3.get(t3.find(@intFromPtr(&secret.control)).?).hview);
}

test "uia text: the caret glyph a lit TextInput draws is published, and the model and ScrollIntoView count its cell" {
    const act_mod = @import("win32_uia_act.zig");
    const txt_mod = @import("win32_uia_text.zig");
    var ti = controls.TextInput.init();
    ti.setText("abcdefghijklmno");
    _ = ti.control.measure(.{ .w = 10, .h = 1 }, prism.layout.cell);
    ti.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    ti.control.focused = true;
    var surf = try prism.Surface.init(testing.allocator, 10, 1);
    defer surf.deinit(testing.allocator);
    _ = ti.control.keystroke(prism.Keystroke.key(.home));
    ti.control.render(&surf); // lit: "|abcdefghi"
    var kids = [_]*Control{&ti.control};
    var root = controls.StackPanel.init(&kids);
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &.{});
    var n = t.get(t.find(@intFromPtr(&ti.control)).?);
    try testing.expectEqual(@as(?u32, 0), n.hview);
    try testing.expectEqual(@as(?u32, 0), n.hcaret);
    const frameOf = struct {
        fn of(nd: *const prism.node_table.Node) txt_mod.Frame {
            return .{ .x = 0, .y = 0, .w = 80, .h = 16, .cell_w = 8, .cell_h = 16, .view = nd.view, .hview = if (nd.hview) |v| v else null, .caret_glyph = if (nd.hcaret) |v| v else null };
        }
    }.of;
    const d = txt_mod.Doc{ .t = n.value };
    var sp: [2]txt_mod.Span = undefined;
    _ = txt_mod.visibleSpans(d, frameOf(n), &sp);
    try testing.expectEqualStrings("abcdefghi", n.value[sp[0].start..sp[0].end]); // the glyph's cell is one of the ten
    try testing.expect(!txt_mod.isShown(d, frameOf(n), 9)); // 'j'
    // ScrollIntoView on 'j' at the bottom: the control scrolls, and 'j' is the last shown (the glyph at 0 is left of the new view)
    try testing.expectEqual(act_mod.ScrollPlan.act, act_mod.scrollPlan(n.text_scroll, txt_mod.isShown(d, frameOf(n), 9)));
    try testing.expectEqual(act_mod.Outcome.done, act_mod.scrollText(.{ .control = &ti.control }, 9, false, .{}));
    var t2 = Table.init(testing.allocator);
    defer t2.deinit();
    try build(&t2, &root.control, &.{});
    n = t2.get(t2.find(@intFromPtr(&ti.control)).?);
    try testing.expectEqual(@as(?u32, 1), n.hview);
    try testing.expect(txt_mod.isShown(d, frameOf(n), 9));
    // an unlit field publishes no glyph
    ti.control.focused = false;
    ti.control.render(&surf);
    var t3 = Table.init(testing.allocator);
    defer t3.deinit();
    try build(&t3, &root.control, &.{});
    try testing.expectEqual(@as(?u32, null), t3.get(t3.find(@intFromPtr(&ti.control)).?).hcaret);
}

test "uia text: a Repl's input caret moving raises TextSelectionChanged and reports one selection; a Console's does not; the node places the input row" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repl = controls.Repl.init();
    repl.console.appendLine("ok");
    repl.console.appendInput("abc");
    repl.control.rect = .{ .x = 0, .y = 0, .w = 20, .h = 6 };
    repl.console.control.rect = repl.control.rect;
    var con = controls.Console.init();
    con.appendLine("one");
    var kids = [_]*Control{ &repl.control, &con.control };
    var root = controls.StackPanel.init(&kids);
    var old = Table.init(testing.allocator);
    defer old.deinit();
    var new = Table.init(testing.allocator);
    defer new.deinit();
    try build(&old, &root.control, &.{});
    const on = old.get(old.find(@intFromPtr(&repl.control)).?);
    try testing.expect(on.text_caret and !on.text_sel); // a selection a client cannot set, a caret it hears
    try testing.expectEqual(@as(?u32, 5), on.tail_row); // the input row is the bottom row of six
    try testing.expectEqual(@as(?u32, 1), on.view_rows); // the one committed line
    const cn = old.get(old.find(@intFromPtr(&con.control)).?);
    try testing.expect(!cn.text_caret and cn.tail_row == null);
    _ = repl.control.keystroke(prism.Keystroke.key(.arrow_left));
    con.appendLine("two");
    try build(&new, &root.control, &.{});
    var rs: std.ArrayList(Raise) = .empty;
    try diffOf(a, &old, &new, &rs);
    var repl_sel: usize = 0;
    var con_sel: usize = 0;
    var repl_changed: usize = 0;
    for (rs.items) |r| switch (r) {
        .automation => |e| {
            if (e.id == evt.text_selection_changed and e.key == @intFromPtr(&repl.control)) repl_sel += 1;
            if (e.id == evt.text_selection_changed and e.key == @intFromPtr(&con.control)) con_sel += 1;
            if (e.id == evt.text_changed and e.key == @intFromPtr(&repl.control)) repl_changed += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), repl_sel);
    try testing.expectEqual(@as(usize, 0), con_sel);
    try testing.expectEqual(@as(usize, 0), repl_changed); // a caret move is not a change of the text
}
