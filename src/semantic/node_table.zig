//! `SemanticNodeTable`: a platform-free snapshot of one island's projected subtree (design U1). A sink on
//! `semanticView` that records the walk as a flat table in pre-order: per node its key (the mirror's: the
//! control's address, compared and never dereferenced), parent, role, `WidgetKind`, copied name, id, value,
//! typed value, state, verbs, shown rect, access key, ring/Tab-stop/group facts and the numeric value. A
//! UI Automation provider resolves `(island, key)` against the current table on every call, so no provider
//! outlives the tree it answers for, and `diff(old, new)` says what to raise events for.
//!
//! Facts the mirror stream already projects (Tab stop, group key, rect scaling, kind, numeric value) come from
//! the same sources: `FocusRing.isTabStop` / `groupKey`, `core.shownRect`, `mirror_sink.Rect32` / `Typed`.
//! The strings are copied into the table's arena, so a table stays valid after the tree it was built from.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Role = core.Role;
const State = core.State;
const VerbSet = core.VerbSet;
const Verb = core.Verb;
const SemanticValue = core.SemanticValue;
const WidgetKind = core.WidgetKind;
const FocusRing = @import("../input/focus.zig").FocusRing;
const mirror = @import("mirror_sink.zig");

pub const Rect32 = mirror.Rect32;
pub const Typed = mirror.Typed;
pub const num_none = mirror.num_none;
pub const num_fraction = mirror.num_fraction;
pub const num_ranged = mirror.num_ranged;

pub const Synth = enum { none, col_header_row, col_header };

/// The key of a synthesized header node: the table's key under the top bit (a control address never has it), with the column
/// plus one in bits 48..62 (0 for the header band). Addresses use 47 bits.
pub fn headerKey(table_key: u64, col: ?u32) u64 {
    const c: u64 = if (col) |x| @as(u64, x) + 1 else 0;
    return (1 << 63) | (c << 48) | (table_key & ((1 << 48) - 1));
}

pub const Node = struct {
    /// The control's address: stable while the control lives, so equal across rebuilds of the same tree.
    key: u64,
    /// Index of the parent node; null for a root (the base tree's root and each overlay entry's root).
    parent: ?u32,
    first_child: ?u32 = null,
    last_child: ?u32 = null,
    next_sibling: ?u32 = null,
    /// 0 for the base tree, then 1.. per overlay entry the walk reached.
    layer: u32,
    role: Role,
    kind: ?WidgetKind,
    state: State,
    verbs: VerbSet,
    /// Sealed (a tombstone): a rect and a role, nothing else.
    tomb: bool = false,
    name: []const u8 = "",
    /// `Control.id`, the automation id; empty when the control has none.
    id: []const u8 = "",
    /// The live text of an edit or text area.
    value: []const u8 = "",
    typed: Typed = .none,
    /// Shown rect in surface pixels (cell rect times the table's `cell_w` / `cell_h`); zero width or height is empty.
    rect: Rect32 = .{},
    /// The access key (`Control.mnemonicChar`: ASCII lowercase), null for none.
    mnemonic: ?u8 = null,
    /// A member of the focus ring.
    ring: bool = false,
    /// A ring member the ring's Tab stops on (`FocusRing.isTabStop`). Advisory for UI Automation.
    tab_stop: bool = false,
    /// The "one Tab stop, arrows inside" group the node belongs to (`FocusRing.groupKey`: a radio group's signal, a
    /// ToolBar's own address); 0 for none.
    group: u64 = 0,
    /// This node is the host of a radio group (`FocusRing.groupHost`): a named plain container or a GroupBox holding exactly
    /// the group's radios. Its `group` then carries the group's key. A host is an ordinary Group node, nothing is synthesized.
    group_host: bool = false,
    /// A radio's 1-based position in its group and the group's size (`FocusRing.radioPosition`: ring order, a disabled
    /// member counted, across parents); 0, 0 for a node that is no radio group member.
    group_pos: u32 = 0,
    group_size: u32 = 0,
    accepts_text: bool = false,
    password: bool = false,
    /// The node carries text a reader walks (UI Automation's Text pattern): an unmasked edit or text area, or a control with
    /// `semanticText`. The text is `value`; `caret`, `anchor` and `view` are byte offsets into it (clamped to its length).
    text: bool = false,
    /// A client can set the selection (`VTable.semanticSelect`).
    text_sel: bool = false,
    caret: u32 = 0,
    /// The selection's other end; equal to `caret` for none.
    anchor: u32 = 0,
    /// The first visible row's offset (a row start of `rows`).
    view: u32 = 0,
    /// The byte offset a one-row text is drawn from, sideways (`SemanticCaret.hview`); null for text that is not scrolled that way.
    hview: ?u32 = null,
    /// The byte the drawn caret glyph sits before, cells shifting the text from it on one column (`SemanticCaret.hcaret`); null for none.
    hcaret: ?u32 = null,
    /// How many lines (rows) are drawn from `view`; null for as many as the rect holds (`SemanticCaret.view_rows`).
    view_rows: ?u32 = null,
    /// The screen row the last line is drawn on, apart from `view_rows` (a Repl's input row); null for none (`SemanticCaret.tail_row`).
    tail_row: ?u32 = null,
    /// The caret changes are the node's to report: a client can select, or the caret is live (a Repl's input).
    text_caret: bool = false,
    /// The text's screen rows as byte offsets of their first bytes (`VTable.semanticRows`: the control's own wrap); empty for a
    /// control that does not wrap, whose rows are its hard lines.
    rows: []const u32 = &.{},
    /// A client can scroll the text (`VTable.semanticScroll`).
    text_scroll: bool = false,
    /// A scroll bar laid out left to right.
    horizontal: bool = false,
    /// `num_none`, `num_fraction` (`num` in 0..1) or `num_ranged` (`num` in the control's units, with `min`, `max`, `step`).
    num_kind: u8 = num_none,
    num: f32 = 0,
    min: f32 = 0,
    max: f32 = 0,
    step: f32 = 0,
    /// A text area the model does not let the user edit.
    read_only: bool = false,
    /// Not a control: a node the table adds for a `.table` widget's column header (UI Automation's Table pattern reads the
    /// headers as elements). `col_header_row` is the header band (first child of the table), `col_header` one column's title.
    synth: Synth = .none,
    /// A row of a `.table` node: where it is shown, when that is not its place among the table's children (a sorted TableView keeps
    /// its row children in data order). Set by the host after the build; null reads as the child's own place.
    display_row: ?u32 = null,
    /// A `col_header`'s column.
    col: u32 = 0,
    /// A `.table` node's column count.
    col_count: u32 = 0,

    pub fn has(self: Node, v: Verb) bool {
        return self.verbs.contains(v);
    }
};

/// Row starts a reader can trust for `t`: the first 0, strictly ascending, none past the text, none inside a CRLF pair or a UTF-8
/// scalar, and a row starting after every `\n`.
pub fn validRows(rows: []const u32, t: []const u8) bool {
    if (rows.len == 0 or rows[0] != 0) return false;
    for (rows[1..], 0..) |r, i| {
        if (r <= rows[i] or r > t.len) return false;
        if (r < t.len and (t[r] & 0xC0) == 0x80) return false;
        if (r < t.len and t[r] == '\n' and t[r - 1] == '\r') return false;
    }
    var k: usize = 0; // every break is followed by a row start
    for (t, 0..) |ch, i| if (ch == '\n') {
        while (k < rows.len and rows[k] < i + 1) k += 1;
        if (k >= rows.len or rows[k] != i + 1) return false;
    };
    return true;
}

fn finite(f: f32) f32 {
    return if (std.math.isFinite(f)) f else 0;
}

const HostKey = struct { host: *const Control, key: u64 };

pub const SemanticNodeTable = struct {
    alloc: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    nodes: std.ArrayList(Node) = .empty,
    index: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    first_root: ?u32 = null,
    last_root: ?u32 = null,
    /// The focus ring's members (`FocusRing.items`), set only by `begin`, which makes the caller state the ring.
    ring_items: []const *Control = &.{},
    /// The radio groups' hosts, resolved once per build by `begin` (`FocusRing.groupHost`): (host control, group key).
    hosts: std.ArrayList(HostKey) = .empty,
    /// What a control's cell rect is multiplied by to reach surface pixels.
    cell_w: u32 = 1,
    cell_h: u32 = 1,
    /// An allocation failed while building: the table is not whole and must not be used.
    failed: bool = false,
    cur: ?*const Control = null,
    stack: std.ArrayList(u32) = .empty,
    layer_no: u32 = 0,

    pub fn init(alloc: std.mem.Allocator) SemanticNodeTable {
        return .{ .alloc = alloc, .arena = std.heap.ArenaAllocator.init(alloc) };
    }

    pub fn deinit(self: *SemanticNodeTable) void {
        self.nodes.deinit(self.alloc);
        self.index.deinit(self.alloc);
        self.stack.deinit(self.alloc);
        self.hosts.deinit(self.alloc);
        self.arena.deinit();
    }

    /// Start a fresh table (capacity is kept). `ring` is the island's focus ring, whose members are the keyboard-focusable
    /// nodes and whose Tab stops and groups the nodes carry; null only for a host that has none (a static snapshot), where
    /// no node is a ring member.
    pub fn begin(self: *SemanticNodeTable, ring: ?*const FocusRing) void {
        self.ring_items = if (ring) |r| r.items else &.{};
        _ = self.arena.reset(.retain_capacity);
        self.nodes.clearRetainingCapacity();
        self.index.clearRetainingCapacity();
        self.stack.clearRetainingCapacity();
        self.first_root = null;
        self.last_root = null;
        self.failed = false;
        self.cur = null;
        self.layer_no = 0;
        self.hosts.clearRetainingCapacity();
        const r = ring orelse return;
        for (r.items, 0..) |m, i| {
            if (r.radioPosition(i) == null) continue;
            const key = FocusRing.groupKey(m) orelse continue;
            const k: u64 = @intFromPtr(key);
            var seen = false;
            for (self.hosts.items) |h| if (h.key == k) {
                seen = true;
                break;
            };
            if (seen) continue;
            const host = r.groupHost(key) orelse continue;
            self.hosts.append(self.alloc, .{ .host = host, .key = k }) catch {
                self.failed = true;
            };
        }
    }

    /// Seal the table: false when the build ran out of memory.
    pub fn finish(self: *SemanticNodeTable) bool {
        if (self.failed) return false;
        self.index.ensureTotalCapacity(self.alloc, @intCast(self.nodes.items.len)) catch {
            self.failed = true;
            return false;
        };
        for (self.nodes.items, 0..) |n, i| self.index.putAssumeCapacity(n.key, @intCast(i));
        return true;
    }

    pub fn len(self: *const SemanticNodeTable) usize {
        return self.nodes.items.len;
    }

    pub fn at(self: *SemanticNodeTable, n: *const Control) void {
        self.cur = n;
    }

    pub fn get(self: *const SemanticNodeTable, i: u32) *const Node {
        return &self.nodes.items[i];
    }

    /// The node index for a key, or null (a key no longer present).
    pub fn find(self: *const SemanticNodeTable, key: u64) ?u32 {
        return self.index.get(key);
    }

    /// The node holding keyboard focus (`State.focused`), or null.
    pub fn focused(self: *const SemanticNodeTable) ?u32 {
        for (self.nodes.items, 0..) |n, i| if (n.state.focused and !n.tomb) return @intCast(i);
        return null;
    }

    pub const ChildIter = struct {
        table: *const SemanticNodeTable,
        next_i: ?u32,
        pub fn next(self: *ChildIter) ?u32 {
            const i = self.next_i orelse return null;
            self.next_i = self.table.nodes.items[i].next_sibling;
            return i;
        }
    };

    /// The children of node `i` in tree order.
    pub fn children(self: *const SemanticNodeTable, i: u32) ChildIter {
        return .{ .table = self, .next_i = self.nodes.items[i].first_child };
    }

    /// The roots (the base tree, then each overlay entry) in stream order.
    pub fn roots(self: *const SemanticNodeTable) ChildIter {
        return .{ .table = self, .next_i = self.first_root };
    }

    fn copy(self: *SemanticNodeTable, s: []const u8) []const u8 {
        if (s.len == 0) return "";
        return self.arena.allocator().dupe(u8, s) catch {
            self.failed = true;
            return "";
        };
    }

    fn rectOf(self: *const SemanticNodeTable, n: *const Control) Rect32 {
        const r = core.shownRect(n) orelse core.Rect{};
        if (r.w == 0 or r.h == 0) return .{};
        return .{
            .x = @as(u32, r.x) * self.cell_w,
            .y = @as(u32, r.y) * self.cell_h,
            .w = @as(u32, r.w) * self.cell_w,
            .h = @as(u32, r.h) * self.cell_h,
        };
    }

    fn append(self: *SemanticNodeTable, node: Node) ?u32 {
        const i: u32 = @intCast(self.nodes.items.len);
        self.nodes.append(self.alloc, node) catch {
            self.failed = true;
            return null;
        };
        const nodes = self.nodes.items;
        if (node.parent) |p| {
            if (nodes[p].last_child) |l| nodes[l].next_sibling = i else nodes[p].first_child = i;
            nodes[p].last_child = i;
        } else {
            if (self.last_root) |l| nodes[l].next_sibling = i else self.first_root = i;
            self.last_root = i;
        }
        return i;
    }

    pub fn open(self: *SemanticNodeTable, role: Role, name: []const u8, id: []const u8, state: State, verb_set: VerbSet, _: bool, value: []const u8, typed: SemanticValue) void {
        const n = self.cur orelse {
            self.failed = true; // a walk that never said which node
            return;
        };
        self.cur = null;
        var node = Node{
            .key = @intFromPtr(n),
            .parent = if (self.stack.items.len > 0) self.stack.items[self.stack.items.len - 1] else null,
            .layer = self.layer_no,
            .role = role,
            .kind = null,
            .state = state,
            .verbs = verb_set,
            .name = self.copy(name),
            .id = self.copy(id),
            .value = self.copy(value),
            .rect = self.rectOf(n),
            .mnemonic = n.mnemonicChar(),
            .accepts_text = n.acceptsText(),
        };
        if (n.nativeWidget()) |wgt| {
            node.kind = wgt.kind();
            node.password = wgt.isPassword();
            switch (wgt.payload) {
                .scrollbar => |p| {
                    node.horizontal = p.horizontal;
                    node.num = finite(p.value);
                    node.num_kind = num_fraction;
                },
                .progress => |p| {
                    node.num = finite(p.value);
                    node.num_kind = num_fraction;
                },
                .slider, .numericupdown => |p| {
                    node.num = finite(p.range_value);
                    node.num_kind = num_ranged;
                    node.min = finite(p.range_min);
                    node.max = finite(p.range_max);
                    node.step = finite(p.range_step);
                },
                .textarea => |p| node.read_only = p.read_only,
                .combo => node.value = self.copy(wgt.text), // the selected text, which the projection's `value` leaves out
                .table => |p| node.col_count = @intCast(p.columns.len),
                else => {},
            }
        }
        if (n.vtable.semanticText) |f| {
            var buf: std.Io.Writer.Allocating = .init(self.arena.allocator());
            if (f(n, &buf.writer)) |_| node.value = buf.written() else |_| self.failed = true;
        }
        // the Text pattern's document: an unmasked edit's own text, or a control's `semanticText`; a password's text is never offered
        node.text = !node.password and (n.vtable.semanticText != null or (node.kind != null and (node.kind.? == .edit or node.kind.? == .textarea)));
        if (node.text) {
            const vlen: usize = node.value.len;
            const c: core.SemanticCaret = if (n.vtable.semanticCaret) |f| f(n) else .{ .caret = vlen, .anchor = vlen };
            node.caret = @intCast(@min(c.caret, vlen));
            node.anchor = @intCast(@min(c.anchor, vlen));
            node.view = @intCast(@min(c.view, vlen));
            node.hview = if (c.hview) |v| @intCast(@min(v, vlen)) else null;
            node.hcaret = if (c.hcaret) |v| @intCast(@min(v, vlen)) else null;
            node.view_rows = if (c.view_rows) |v| @intCast(@min(v, std.math.maxInt(u32))) else null;
            node.tail_row = if (c.tail_row) |v| @intCast(@min(v, std.math.maxInt(u32))) else null;
            node.text_caret = c.live or n.vtable.semanticSelect != null;
            node.text_sel = n.vtable.semanticSelect != null;
            node.text_scroll = n.vtable.semanticScroll != null;
            if (n.vtable.semanticRows) |f| {
                if (f(n, self.arena.allocator())) |rows| {
                    if (validRows(rows, node.value)) node.rows = rows; // a hook that answers nonsense leaves the hard lines
                } else |_| self.failed = true;
            }
        }
        node.typed = switch (typed) {
            .none => .none,
            .date => |d| .{ .date = .{ .year = d.year, .month = @backingInt(d.month), .day = d.day } },
            .index => |ix| .{ .index = .{ .index = ix.index, .count = ix.count, .label = self.copy(ix.label) } },
            .text => |t| .{ .text = self.copy(t) },
        };
        const ring = FocusRing{ .items = self.ring_items };
        for (self.ring_items, 0..) |m, i| if (m == n) {
            node.ring = true;
            node.tab_stop = ring.isTabStop(i);
            if (FocusRing.groupKey(n)) |g| node.group = @intFromPtr(g);
            if (ring.radioPosition(i)) |rp| {
                node.group_pos = rp.pos;
                node.group_size = rp.size;
            }
            break;
        };
        for (self.hosts.items) |h| if (h.host == n) {
            node.group_host = true;
            node.group = h.key;
            break;
        };
        const i = self.append(node) orelse return;
        self.stack.append(self.alloc, i) catch {
            self.failed = true;
        };
        if (n.nativeWidget()) |wgt| switch (wgt.payload) {
            .table => |p| self.headers(i, node, p.columns),
            else => {},
        };
    }

    /// A `.table` widget's column headers as nodes under the table, before its rows: a band, then one header per column, each in
    /// the table's first row (its rect: the columns' widths laid left to right, cut at the table's edge).
    fn headers(self: *SemanticNodeTable, table: u32, tn: Node, columns: []const core.ColumnDesc) void {
        if (columns.len == 0) return;
        const band_h: u32 = @min(tn.rect.h, self.cell_h);
        const band = self.append(.{
            .key = headerKey(tn.key, null),
            .parent = table,
            .layer = tn.layer,
            .role = .group,
            .kind = null,
            .state = .{},
            .verbs = .empty,
            .rect = .{ .x = tn.rect.x, .y = tn.rect.y, .w = tn.rect.w, .h = band_h },
            .synth = .col_header_row,
        }) orelse return;
        var x: u32 = 0;
        for (columns, 0..) |col, ci| {
            const w = @min(@as(u32, col.width) * self.cell_w, tn.rect.w -| x);
            _ = self.append(.{
                .key = headerKey(tn.key, @intCast(ci)),
                .parent = band,
                .layer = tn.layer,
                .role = .label,
                .kind = null,
                .state = .{},
                .verbs = .empty,
                .name = self.copy(col.title),
                .rect = if (w == 0 or band_h == 0) .{} else .{ .x = tn.rect.x + x, .y = tn.rect.y, .w = w, .h = band_h },
                .synth = .col_header,
                .col = @intCast(ci),
            });
            x +|= @as(u32, col.width) * self.cell_w;
        }
    }

    pub fn tomb(self: *SemanticNodeTable, role: Role) void {
        const n = self.cur orelse {
            self.failed = true;
            return;
        };
        self.cur = null;
        _ = self.append(.{
            .key = @intFromPtr(n),
            .parent = if (self.stack.items.len > 0) self.stack.items[self.stack.items.len - 1] else null,
            .layer = self.layer_no,
            .role = role,
            .kind = null,
            .state = .{},
            .verbs = .empty,
            .tomb = true,
            .rect = self.rectOf(n),
        });
    }

    pub fn close(self: *SemanticNodeTable, _: Role) void {
        _ = self.stack.pop();
    }

    pub fn layer(self: *SemanticNodeTable, _: bool) void {
        self.layer_no += 1;
    }
};

// ── diff ───────────────────────────────────────────────────────────────────────────────────────

pub const Prop = enum { name, value, checked, expanded, selected, enabled, bounds, group, caret };
pub const StructureKind = enum { added, removed, moved, reordered };

pub const Change = union(enum) {
    /// Keyboard focus moved between nodes (a key, or null for none).
    focus: struct { from: ?u64, to: ?u64 },
    property: struct { key: u64, prop: Prop },
    /// `key` is the node added, removed or moved; for `reordered` it is the parent whose children changed order
    /// (0 for the roots).
    structure: struct { key: u64, kind: StructureKind },
};

fn sameTyped(a: Typed, b: Typed) bool {
    return switch (a) {
        .none => b == .none,
        .date => |x| b == .date and x.year == b.date.year and x.month == b.date.month and x.day == b.date.day,
        .index => |x| b == .index and x.index == b.index.index and x.count == b.index.count and std.mem.eql(u8, x.label, b.index.label),
        .text => |x| b == .text and std.mem.eql(u8, x, b.text),
    };
}

fn parentKey(t: *const SemanticNodeTable, n: Node) u64 {
    return if (n.parent) |p| t.nodes.items[p].key else 0;
}

fn childKeysEqual(a: *const SemanticNodeTable, ai: ?u32, b: *const SemanticNodeTable, bi: ?u32) bool {
    var ia = if (ai) |i| a.children(i) else a.roots();
    var ib = if (bi) |i| b.children(i) else b.roots();
    while (true) {
        const x = ia.next();
        const y = ib.next();
        if (x == null and y == null) return true;
        if (x == null or y == null) return false;
        if (a.nodes.items[x.?].key != b.nodes.items[y.?].key) return false;
    }
}

/// What changed from `old` to `new` (both sealed), appended to `out` in new-tree order: the focus move, the
/// property changes of nodes in both, then structure (added and moved in new order, removed in old order, and
/// a parent whose same children changed order). A `bounds` change is reported alone: it is not structure.
pub fn diff(alloc: std.mem.Allocator, old: *const SemanticNodeTable, new: *const SemanticNodeTable, out: *std.ArrayList(Change)) std.mem.Allocator.Error!void {
    const of = old.focused();
    const nf = new.focused();
    const ofk: ?u64 = if (of) |i| old.nodes.items[i].key else null;
    const nfk: ?u64 = if (nf) |i| new.nodes.items[i].key else null;
    if (ofk != nfk) try out.append(alloc, .{ .focus = .{ .from = ofk, .to = nfk } });

    for (new.nodes.items) |n| {
        const oi = old.find(n.key) orelse continue;
        const o = old.nodes.items[oi];
        if (!std.mem.eql(u8, o.name, n.name)) try out.append(alloc, .{ .property = .{ .key = n.key, .prop = .name } });
        if (!std.mem.eql(u8, o.value, n.value) or !sameTyped(o.typed, n.typed) or o.num != n.num)
            try out.append(alloc, .{ .property = .{ .key = n.key, .prop = .value } });
        if (o.state.tree.checked != n.state.tree.checked) try out.append(alloc, .{ .property = .{ .key = n.key, .prop = .checked } });
        if (o.state.tree.expanded != n.state.tree.expanded) try out.append(alloc, .{ .property = .{ .key = n.key, .prop = .expanded } });
        if (o.state.tree.selected != n.state.tree.selected) try out.append(alloc, .{ .property = .{ .key = n.key, .prop = .selected } });
        if (o.state.tree.disabled != n.state.tree.disabled) try out.append(alloc, .{ .property = .{ .key = n.key, .prop = .enabled } });
        if (n.text_caret and (o.caret != n.caret or o.anchor != n.anchor)) try out.append(alloc, .{ .property = .{ .key = n.key, .prop = .caret } });
        if (!std.meta.eql(o.rect, n.rect)) try out.append(alloc, .{ .property = .{ .key = n.key, .prop = .bounds } });
        if (o.group_host != n.group_host or o.group_pos != n.group_pos or o.group_size != n.group_size)
            try out.append(alloc, .{ .property = .{ .key = n.key, .prop = .group } });
    }

    for (new.nodes.items) |n| {
        const oi = old.find(n.key) orelse {
            try out.append(alloc, .{ .structure = .{ .key = n.key, .kind = .added } });
            continue;
        };
        if (parentKey(old, old.nodes.items[oi]) != parentKey(new, n))
            try out.append(alloc, .{ .structure = .{ .key = n.key, .kind = .moved } });
    }
    for (old.nodes.items) |o| {
        if (new.find(o.key) == null) try out.append(alloc, .{ .structure = .{ .key = o.key, .kind = .removed } });
    }

    // Order: a parent present in both whose child keys are the same set in another order.
    if (!childKeysEqual(old, null, new, null) and sameChildSet(old, null, new, null))
        try out.append(alloc, .{ .structure = .{ .key = 0, .kind = .reordered } });
    for (new.nodes.items, 0..) |n, i| {
        const oi = old.find(n.key) orelse continue;
        if (!childKeysEqual(old, oi, new, @intCast(i)) and sameChildSet(old, oi, new, @intCast(i)))
            try out.append(alloc, .{ .structure = .{ .key = n.key, .kind = .reordered } });
    }
}

fn sameChildSet(a: *const SemanticNodeTable, ai: ?u32, b: *const SemanticNodeTable, bi: ?u32) bool {
    var na: usize = 0;
    var ia = if (ai) |i| a.children(i) else a.roots();
    while (ia.next()) |_| na += 1;
    var nb: usize = 0;
    var ib = if (bi) |i| b.children(i) else b.roots();
    while (ib.next()) |x| {
        nb += 1;
        const k = b.nodes.items[x].key;
        var found = false;
        var it = if (ai) |i| a.children(i) else a.roots();
        while (it.next()) |y| if (a.nodes.items[y].key == k) {
            found = true;
            break;
        };
        if (!found) return false;
    }
    return na == nb;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const projection = @import("projection.zig");
const controls = @import("../controls/controls.zig");

fn build(t: *SemanticNodeTable, root: *Control, items: ?[]const *Control) !void {
    var ring: ?FocusRing = if (items) |i| .{ .items = i } else null;
    t.begin(if (ring) |*r| r else null);
    projection.semanticView(root, .{ .host_focused = true, .overlay = null }, t);
    try testing.expect(t.finish());
}

/// A labelled leaf (`VTable.label`): the one way to a mnemonic until the shipped controls opt in.
const Labelled = struct {
    control: Control,
    text: []const u8,
    const vt = Control.VTable{ .measure = measure, .arrange = core.noopArrange, .render = core.noopRender, .children = core.noopChildren, .label = label };
    fn init(text: []const u8) Labelled {
        return .{ .control = .{ .vtable = &vt, .role = .button, .mnemonics = true, .name = text }, .text = text };
    }
    fn measure(_: *Control, _: core.Size, _: core.LayoutContext) core.Size {
        return .{};
    }
    fn label(c: *const Control) []const u8 {
        const self: *const Labelled = @fieldParentPtr("control", c);
        return self.text;
    }
};

const Fixture = struct {
    btn: Labelled = Labelled.init("&Go"),
    chk: controls.Checkbox = controls.Checkbox.init("Opt", false),
    list: controls.List = undefined,
    exp: controls.Expander = undefined,
    inner: controls.TextBlock = controls.TextBlock.init("inner"),
    extra: controls.TextBlock = controls.TextBlock.init("new row"),
    kids: [5]*Control = undefined,
    root: controls.StackPanel = undefined,
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(testing.allocator),

    fn setup(f: *Fixture) !void {
        f.list = try controls.List.init(f.arena.allocator(), &.{ "a", "b" });
        f.exp = controls.Expander.init("More", &f.inner.control);
        f.exp.control.sem_state.expanded = false; // what a disclosure row (TreeView) reports
        f.btn.control.rect = .{ .x = 2, .y = 1, .w = 6, .h = 1 };
        f.kids = .{ &f.btn.control, &f.chk.control, &f.list.control, &f.exp.control, &f.extra.control };
        f.root = controls.StackPanel.init(f.kids[0..4]);
    }
    fn deinit(f: *Fixture) void {
        f.arena.deinit();
    }
};

test "node_table: keys are the control addresses, stable across rebuilds, with parents, rects, name and access key" {
    var f = Fixture{};
    try f.setup();
    defer f.deinit();
    var t = SemanticNodeTable.init(testing.allocator);
    defer t.deinit();
    t.cell_w = 8;
    t.cell_h = 16;
    try build(&t, &f.root.control, null);
    const r = t.get(t.find(@intFromPtr(&f.root.control)).?);
    const bi = t.find(@intFromPtr(&f.btn.control)).?;
    const b = t.get(bi);
    try testing.expectEqual(@as(?u32, null), r.parent);
    try testing.expectEqual(@intFromPtr(&f.root.control), t.get(b.parent.?).key);
    try testing.expectEqual(Rect32{ .x = 16, .y = 16, .w = 48, .h = 16 }, b.rect);
    try testing.expectEqual(core.Role.button, b.role);
    try testing.expectEqualStrings("Go", b.name); // the projection strips the `&`
    try testing.expectEqual(@as(?u8, 'g'), b.mnemonic);
    const row = t.get(t.find(@intFromPtr(&f.list.rows[1].control)).?);
    try testing.expectEqual(@intFromPtr(&f.list.control), t.get(row.parent.?).key);
    try testing.expectEqual(core.Role.listitem, row.role);
    const n = t.len();
    const k_btn = b.key;
    try build(&t, &f.root.control, null);
    try testing.expectEqual(n, t.len());
    try testing.expectEqual(@as(?u32, bi), t.find(k_btn));
}

test "node_table: a rebuilt table owns its strings (the tree can change under it)" {
    var f = Fixture{};
    try f.setup();
    defer f.deinit();
    var t = SemanticNodeTable.init(testing.allocator);
    defer t.deinit();
    try build(&t, &f.root.control, null);
    f.chk.control.name = "changed";
    try testing.expect(!std.mem.eql(u8, t.get(t.find(@intFromPtr(&f.chk.control)).?).name, "changed"));
}

test "node_table: diff reports a focus move, a toggle, an expand and an added row" {
    var f = Fixture{};
    try f.setup();
    defer f.deinit();
    var ring_items = [_]*Control{ &f.btn.control, &f.chk.control };
    var a = SemanticNodeTable.init(testing.allocator);
    defer a.deinit();
    var b = SemanticNodeTable.init(testing.allocator);
    defer b.deinit();
    f.btn.control.focused = true;
    try build(&a, &f.root.control, &ring_items);
    f.btn.control.focused = false;
    f.chk.control.focused = true;
    f.chk.set(true);
    f.exp.control.sem_state.expanded = true;
    f.root.children = f.kids[0..5]; // a row appended
    try build(&b, &f.root.control, &ring_items);
    var out: std.ArrayList(Change) = .empty;
    defer out.deinit(testing.allocator);
    try diff(testing.allocator, &a, &b, &out);
    var focus = false;
    var checked = false;
    var expanded = false;
    var added: usize = 0;
    var other: usize = 0;
    for (out.items) |c| switch (c) {
        .focus => |m| {
            focus = true;
            try testing.expectEqual(@as(?u64, @intFromPtr(&f.btn.control)), m.from);
            try testing.expectEqual(@as(?u64, @intFromPtr(&f.chk.control)), m.to);
        },
        .property => |p| switch (p.prop) {
            .checked => {
                checked = true;
                try testing.expectEqual(@intFromPtr(&f.chk.control), p.key);
            },
            .expanded => {
                expanded = true;
                try testing.expectEqual(@intFromPtr(&f.exp.control), p.key);
            },
            else => other += 1,
        },
        .structure => |s| {
            if (s.kind == .added) added += 1 else other += 1;
        },
    };
    try testing.expect(focus and checked and expanded);
    try testing.expectEqual(@as(usize, 1), added);
    try testing.expectEqual(@as(usize, 0), other);
    // an identical rebuild reports nothing
    out.clearRetainingCapacity();
    try diff(testing.allocator, &b, &b, &out);
    try testing.expectEqual(@as(usize, 0), out.items.len);
}

test "node_table: a removed child and a re-ordered list are structure changes" {
    var x = controls.TextBlock.init("x");
    var y = controls.TextBlock.init("y");
    var kids = [_]*Control{ &x.control, &y.control };
    var root = controls.StackPanel.init(&kids);
    var a = SemanticNodeTable.init(testing.allocator);
    defer a.deinit();
    var b = SemanticNodeTable.init(testing.allocator);
    defer b.deinit();
    try build(&a, &root.control, null);
    kids = .{ &y.control, &x.control };
    try build(&b, &root.control, null);
    var out: std.ArrayList(Change) = .empty;
    defer out.deinit(testing.allocator);
    try diff(testing.allocator, &a, &b, &out);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expectEqual(StructureKind.reordered, out.items[0].structure.kind);
    try testing.expectEqual(@intFromPtr(&root.control), out.items[0].structure.key);
    var one = [_]*Control{&x.control};
    var root2 = controls.StackPanel.init(&one);
    try build(&b, &root2.control, null);
    out.clearRetainingCapacity();
    try diff(testing.allocator, &a, &b, &out);
    var removed: usize = 0;
    for (out.items) |c| if (c == .structure and c.structure.kind == .removed) {
        removed += 1;
    };
    try testing.expect(removed >= 1);
}

test "node_table: a radio group and a toolbar carry the Tab stop and the group key the mirror does" {
    var sig = @import("../reactivity/signal.zig").Signal(usize).init(1);
    var r0 = controls.RadioButton.init("a", 0, &sig);
    var r1 = controls.RadioButton.init("b", 1, &sig);
    var b0 = controls.Button.init("x", &.{.{ .verb = .invoke }});
    var tb_kids = [_]*Control{&b0.control};
    var tb = controls.ToolBar.init(&tb_kids);
    var kids = [_]*Control{ &r0.control, &r1.control, &tb.control };
    var root = controls.StackPanel.init(&kids);
    b0.control.parent = &tb.control;
    var ring_items = [_]*Control{ &r0.control, &r1.control, &b0.control };
    var t = SemanticNodeTable.init(testing.allocator);
    defer t.deinit();
    try build(&t, &root.control, &ring_items);
    const n0 = t.get(t.find(@intFromPtr(&r0.control)).?);
    const n1 = t.get(t.find(@intFromPtr(&r1.control)).?);
    const nb = t.get(t.find(@intFromPtr(&b0.control)).?);
    try testing.expectEqual(@as(u64, @intFromPtr(&sig)), n0.group);
    try testing.expectEqual(n0.group, n1.group);
    try testing.expect(!n0.tab_stop and n1.tab_stop and n0.ring and n1.ring);
    try testing.expectEqual(@as(u64, @intFromPtr(&tb.control)), nb.group);
    try testing.expectEqual(@as(?WidgetKind, .toolbar), t.get(t.find(@intFromPtr(&tb.control)).?).kind);
}

test "node_table: a GroupBox over three radios is the group host and the radios are 1..3 of 3; an unhosted group has positions and no host" {
    const Signal = @import("../reactivity/signal.zig").Signal;
    var sig = Signal(usize).init(1);
    var r0 = controls.RadioButton.init("a", 0, &sig);
    var r1 = controls.RadioButton.init("b", 1, &sig);
    var r2 = controls.RadioButton.init("c", 2, &sig);
    var kids = [_]*Control{ &r0.control, &r1.control, &r2.control };
    var sp = controls.StackPanel.init(&kids);
    for (kids) |k| k.parent = &sp.control;
    var gb = controls.GroupBox.init("Size", &sp.control);
    sp.control.parent = &gb.control;
    var t = SemanticNodeTable.init(testing.allocator);
    defer t.deinit();
    try build(&t, &gb.control, &kids);
    const g = t.get(t.find(@intFromPtr(&gb.control)).?);
    try testing.expect(g.group_host);
    try testing.expectEqual(@as(u64, @intFromPtr(&sig)), g.group);
    try testing.expectEqual(@as(u32, 0), g.group_size);
    for (kids, 1..) |k, want| {
        const n = t.get(t.find(@intFromPtr(k)).?);
        try testing.expect(!n.group_host);
        try testing.expectEqual(@as(u32, @intCast(want)), n.group_pos);
        try testing.expectEqual(@as(u32, 3), n.group_size);
    }
    try testing.expect(!t.get(t.find(@intFromPtr(&sp.control)).?).group_host);

    // no named container: no host, positions still present
    gb.control.name = "";
    var bare = controls.StackPanel.init(&kids);
    for (kids) |k| k.parent = &bare.control;
    try build(&t, &bare.control, &kids);
    for (t.nodes.items) |n| try testing.expect(!n.group_host);
    try testing.expectEqual(@as(u32, 2), t.get(t.find(@intFromPtr(&r1.control)).?).group_pos);
    try testing.expectEqual(@as(u32, 3), t.get(t.find(@intFromPtr(&r1.control)).?).group_size);
}

test "node_table: diff reports a group change when a host appears or a set grows" {
    const Signal = @import("../reactivity/signal.zig").Signal;
    var sig = Signal(usize).init(1);
    var r0 = controls.RadioButton.init("a", 0, &sig);
    var r1 = controls.RadioButton.init("b", 1, &sig);
    var two = [_]*Control{ &r0.control, &r1.control };
    var sp = controls.StackPanel.init(&two);
    for (two) |k| k.parent = &sp.control;
    var a = SemanticNodeTable.init(testing.allocator);
    defer a.deinit();
    var b = SemanticNodeTable.init(testing.allocator);
    defer b.deinit();
    try build(&a, &sp.control, &two);
    sp.control.name = "Size"; // the container is now the host
    try build(&b, &sp.control, &two);
    var out: std.ArrayList(Change) = .empty;
    defer out.deinit(testing.allocator);
    try diff(testing.allocator, &a, &b, &out);
    var hits: usize = 0;
    for (out.items) |c| if (c == .property and c.property.prop == .group and c.property.key == @intFromPtr(&sp.control)) {
        hits += 1;
    };
    try testing.expectEqual(@as(usize, 1), hits);
    try testing.expectEqual(@as(usize, 0), blk: {
        out.clearRetainingCapacity();
        try diff(testing.allocator, &b, &b, &out);
        break :blk out.items.len;
    });
}

test "validRows: row starts a reader can trust, and the ones it refuses" {
    try testing.expect(validRows(&.{ 0, 5 }, "abc\r\ndef"));
    try testing.expect(validRows(&.{0}, ""));
    try testing.expect(validRows(&.{ 0, 4, 6 }, "abc\nd\n")); // a row after every break, the empty last one included
    try testing.expect(!validRows(&.{ 0, 4, 5 }, "abc\r\ndef")); // inside a CRLF pair
    try testing.expect(!validRows(&.{ 0, 2 }, "a\xc3\xa9b")); // inside a scalar
    try testing.expect(!validRows(&.{ 0, 3 }, "abc\ndef")); // a break with no row after it
    try testing.expect(!validRows(&.{ 0, 4 }, "abc\ndef\nx")); // the second break's next row is missing
    try testing.expect(!validRows(&.{ 1, 4 }, "abc\ndef")); // the first is not 0
    try testing.expect(!validRows(&.{ 0, 4, 4 }, "abc\ndef")); // not ascending
    try testing.expect(!validRows(&.{ 0, 9 }, "abc")); // past the text
}
