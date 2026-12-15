//! The native projection's realize-descent decision — its platform-free half.
//!
//! `Window.realize` walks the control tree creating one OS control per mapped widget. Whether the walk
//! then DESCENDS into a mapped control's semantic children is a per-kind fact, and getting it wrong is
//! not cosmetic: a `.table`'s `children()` are `RowItem`s whose `FieldLeaf`s advertise `.edit`, a
//! `.tree`'s are `TreeItem`s whose `FieldLeaf`s advertise `.label`. Those children are the SEMANTIC
//! face (a11y / agent value channel — `semantic/projection.zig` reads an `.edit` widget's text), whose
//! data the OS control is populated from the descriptor instead. Descending into them created one
//! hidden HWND per cell plus a `widgets[]` entry pointing into arena memory that `TableView.setRows`
//! frees, so the next `Window.sync` dereferenced freed `FieldLeaf`s (01M8SGNB1).
//!
//! No extern, no `@compileError` guard: `zig build test` runs this on any host, like win32_overlay.zig.

const std = @import("std");
const w32 = @import("win32_consts.zig");
const prism = @import("prism");

const Control = prism.Control;
const WidgetKind = prism.WidgetKind;

/// Whether this backend realizes `kind` as a native control. A `.widget` control of a kind answered false here takes the island path
/// (`isIsland`: one `PrismOwnerDraw` child painted from the control's own `render` / `paint`), exactly as an `.owner_draw` composite
/// does; a kind answered true must have a `mappedClass` arm. The calendar is `SysMonthCal32` (N2) and the two pickers `SysDateTimePick32` (N3);
/// the separator is prism-drawn until its mapping lands (N4 an etched STATIC). The switch has NO `else`: a new
/// `WidgetKind` forces the decision.
pub fn realizes(kind: WidgetKind) bool {
    return switch (kind) {
        .label, .button, .checkbox, .edit, .progress, .radio, .combo, .slider, .group, .tab, .listbox, .statusbar => true,
        .tree, .table, .scrollbar, .numericupdown, .toolbar, .rebar, .scrollviewer, .textarea => true,
        // Owned overlay surfaces: realized by the overlay reconcile, never by the static walk.
        .context_menu, .flyout_popup, .completion_list, .tooltip => true,
        .calendar, .datepicker, .timepicker => true,
        .separator => false,
    };
}

/// Does `c` project as an island: a composite no native widget stands for (`.owner_draw`), or a `.widget` control whose kind
/// this backend does not `realizes`? One `PrismOwnerDraw` child paints its whole subtree from the cell render.
pub fn isIsland(c: *const Control) bool {
    return switch (c.vtable.native) {
        .none => false,
        .owner_draw => true,
        .widget => !realizes(c.nativeWidget().?.kind()),
    };
}

/// The descriptor of the native widget `c` realizes as, or null when it has none or is an island.
pub fn realizedWidget(c: *const Control) ?prism.NativeWidget {
    const w = c.nativeWidget() orelse return null;
    return if (realizes(w.kind())) w else null;
}

/// Whether `Window.sync` may push `spec` into an entry realized as `kind`. The sync arms read payload fields by the REALIZE-TIME kind
/// (`spec.payload.slider`, `.scrollbar`, ...), and a control's descriptor can change kind after it was realized; reading the wrong union
/// arm is a panic, so a mismatch is skipped (and logged by the caller). The kinds whose arm reads no payload at all pass whatever the
/// descriptor now is. No `else`: a new `WidgetKind` forces the decision.
pub fn syncReadsPayloadOf(kind: WidgetKind, spec: prism.NativeWidget) bool {
    return switch (kind) {
        // No payload read in `sync` (the text arms read `text`/`isPassword()`, which every arm answers).
        .tab, .toolbar, .rebar, .context_menu, .flyout_popup, .tooltip, .button, .group, .edit => true,
        .label, .checkbox, .progress, .radio, .combo, .slider, .listbox, .statusbar, .tree, .table, .scrollbar, .numericupdown, .scrollviewer, .textarea, .completion_list, .calendar, .datepicker, .timepicker => spec.kind() == kind,
        // Never realized natively here: no entry of these kinds exists, so nothing is pushed.
        .separator => false,
    };
}

/// The day a native month calendar is told to select for the model's `date`. The control always has a selection, so a model with no day
/// (`day` 0) shows its month on the 1st (a recorded difference); nothing is written back to the model until the user picks.
pub fn calendarSelection(date: prism.NativeWidget.Date) prism.NativeWidget.Date {
    return .{ .year = date.year, .month = date.month, .day = @max(date.day, 1) };
}

/// What a native date picker is told for the model's `date`: its day, or "none" (`day` 0 on a picker that `allow_none`: the control's `DTS_SHOWNONE`
/// box cleared). A picker that does not allow none has no such state, so a day-0 model shows the month's 1st, as a Calendar does. Null when the control
/// cannot hold the date at all (`SYSTEMTIME` starts in 1601), which leaves the control as it is.
pub const PickerDate = union(enum) { none, set: prism.NativeWidget.Date };
pub fn pickerDate(date: prism.NativeWidget.Date) ?PickerDate {
    if (date.day == 0 and date.allow_none) return .none;
    if (date.year < 1601) return null;
    return .{ .set = .{ .year = date.year, .month = date.month, .day = @max(date.day, 1), .allow_none = date.allow_none } };
}

/// The date half of the `SYSTEMTIME` a native time picker is given: the control holds a full date-time and the model only a time of day, so
/// the date is fixed (2000-01-01) and only the time is read back.
pub const time_picker_date: prism.NativeWidget.Date = .{ .year = 2000, .month = 1, .day = 1 };

/// Whether the trailing `children()` recursion in `Window.realize` applies to a mapped control of this
/// kind. The switch has NO `else`: a new `WidgetKind` is a compile error here, forcing the decision.
pub fn descendsIntoChildren(kind: WidgetKind) bool {
    return switch (kind) {
        // A titled frame whose children are REAL controls laid out inside it.
        .group => true,
        // The OS control is populated from the descriptor; semantic children (rows, cells, items,
        // fields) must never become widgets of their own.
        .table, .tree, .listbox, .combo, .statusbar, .completion_list => false,
        // Leaves: no children, or none that are native.
        .label, .button, .checkbox, .edit, .textarea, .progress, .radio, .slider, .scrollbar, .numericupdown => false,
        // Host their children through their OWN branch in `realize` (page pre-realize, swapped parent,
        // TBBUTTON encoding) and return before the trailing recursion; false here is the same answer.
        .tab, .scrollviewer, .rebar, .toolbar => false,
        // Owned overlay surfaces: `realize` returns before creating anything.
        .context_menu, .flyout_popup, .tooltip => false,
        // Not realized (`realizes`): an island, whose subtree is never walked.
        .calendar, .datepicker, .timepicker, .separator => false,
    };
}

/// Whether the OS control must be created `WS_CLIPSIBLINGS`. A control whose client rect is OVERLAPPED by
/// sibling widgets (prism parents every widget to the one top-level HWND) repaints over them unless it
/// excludes the siblings stacked above it. A `.tab`'s page widgets sit in its body rect as siblings
/// (`realizeTabPages`), and SysTabControl32 fills its whole client on first paint and on every hot-track
/// hover, so without the flag the labels vanish until each is hovered (01M8X8EN2). The clip excludes only
/// siblings ABOVE it in z-order, and a later-created child is created BELOW the earlier ones, so the flag
/// alone does nothing for pages created after their tab: `Window.realize` also sinks every kind this
/// answers true for to the bottom once its subtree exists (`sinkBelowSiblings`). A `.group` answers false: a group box
/// overlays its members too, but it must stay ABOVE them in z-order (a screen reader finds a control's group box by walking
/// `GW_HWNDPREV` from it; 01M9VJ860), so it is created `WS_EX_TRANSPARENT` instead (siblings beneath it are not clipped out of
/// its paint, and it answers `HTTRANSPARENT`) and is never sunk. The switch has NO `else`: a new kind forces the decision.
pub fn clipsSiblings(kind: WidgetKind) bool {
    return switch (kind) {
        .tab => true,
        .table, .group, .tree, .listbox, .combo, .statusbar, .completion_list => false,
        .label, .button, .checkbox, .edit, .textarea, .progress, .radio, .slider, .scrollbar, .numericupdown => false,
        .scrollviewer, .rebar, .toolbar => false,
        .context_menu, .flyout_popup, .tooltip => false,
        .calendar, .datepicker, .timepicker, .separator => false,
    };
}

/// Does a ToolBar child get a button of its own? It needs a native descriptor AND a label (`ToolBar.widget` gives a blank one to
/// a child without a descriptor, and `populateToolbar` skips blanks). `Window.realize` records one table entry per such child,
/// so the command ids line up with the buttons the OS holds; this is the one predicate both use.
pub fn toolbarButton(child: *const Control, label: []const u8) bool {
    return realizedWidget(child) != null and label.len != 0;
}

/// The widget-table entries `Window.realize` records for a control of `kind`: one, plus one per button of a ToolBar. Checked against
/// the free table BEFORE the first `CreateWindowExW`, so a refused control creates no window (a window made but not recorded is
/// visible, never moved or hidden, and its command id is reused by the next widget). `children` and `labels` are the ToolBar's
/// (ignored for every other kind).
pub fn slotsNeeded(kind: WidgetKind, children: []const *Control, labels: []const []const u8) usize {
    if (kind != .toolbar) return 1;
    var n: usize = 1;
    for (children, 0..) |child, ci| {
        if (toolbarButton(child, if (ci < labels.len) labels[ci] else "")) n += 1;
    }
    return n;
}

/// The `LVS_EX_*` bits `Window.realize` sends with `LVM_SETEXTENDEDLISTVIEWSTYLE` right after creating a
/// control of this kind; 0 means the kind is not a SysListView32 and nothing is sent. A `.table` is
/// created `LVS_REPORT`, where without `LVS_EX_FULLROWSELECT` only a click on the first column's label
/// selects: trk-gui's table selected only on its ID column (01M8X8EN4). The switch has NO `else`.
pub fn listViewExStyles(kind: WidgetKind) u32 {
    return switch (kind) {
        .table => w32.LVS_EX_FULLROWSELECT | w32.LVS_EX_DOUBLEBUFFER,
        .tab, .group, .tree, .listbox, .combo, .statusbar, .completion_list => 0,
        .label, .button, .checkbox, .edit, .textarea, .progress, .radio, .slider, .scrollbar, .numericupdown => 0,
        .scrollviewer, .rebar, .toolbar => 0,
        .context_menu, .flyout_popup, .tooltip => 0,
        .calendar, .datepicker, .timepicker, .separator => 0,
    };
}

/// The children `Window.realize` recurses into for `c` after handling `c` itself. None for an owner-draw island (a composite
/// with no native widget and no sash): its subtree is the composite's own cell structure, painted into ONE child window
/// (`realizeOwnerDraw`), so nothing under it is ever a native widget. The focus walk and the tests share this answer.
pub fn childrenToRealize(c: *Control) []const *Control {
    if (c.vtable.sash == null and isIsland(c)) return &.{};
    if (realizedWidget(c)) |wgt| {
        if (!descendsIntoChildren(wgt.kind())) return &.{};
    }
    return c.vtable.children(c);
}

/// Test helper: how many mapped (widget-bearing) controls a realize walk from `c` would create.
fn countWidgets(c: *Control, out: []*Control, n: *usize) void {
    if (realizedWidget(c) != null) {
        out[n.*] = c;
        n.* += 1;
    }
    for (childrenToRealize(c)) |child| countWidgets(child, out, n);
}

const testing = std.testing;

test "clipsSiblings: exactly the kinds whose rect is overlapped by sibling widgets" {
    try testing.expect(clipsSiblings(.tab));
    try testing.expect(!clipsSiblings(.group)); // the group box stays above its members (01M9VJ860)
    inline for (@typeInfo(WidgetKind).@"enum".field_values) |v| {
        const k: WidgetKind = @fromBackingInt(@intCast(v));
        if (k != .tab) try testing.expect(!clipsSiblings(k));
    }
}

test "listViewExStyles: only a table gets full-row select + double buffer" {
    try testing.expectEqual(@as(u32, 0x20 | 0x10000), listViewExStyles(.table));
    try testing.expect(listViewExStyles(.table) & w32.LVS_EX_FULLROWSELECT != 0);
    inline for (@typeInfo(WidgetKind).@"enum".field_values) |v| {
        const k: WidgetKind = @fromBackingInt(@intCast(v));
        if (k != .table) try testing.expectEqual(@as(u32, 0), listViewExStyles(k));
    }
}

test "childrenToRealize: an owner-draw island realizes no children, a native container still does" {
    var btn = prism.Button.init("Go", &.{.{ .verb = .invoke }});
    var card = prism.Card.init("t", &btn.control);
    try testing.expect(coordsIsland(&card.control));
    try testing.expectEqual(@as(usize, 0), childrenToRealize(&card.control).len);
    var kids = [_]*Control{&btn.control};
    var stack = prism.StackPanel.init(&kids);
    try testing.expectEqual(@as(usize, 1), childrenToRealize(&stack.control).len);
}

fn coordsIsland(c: *const Control) bool {
    return isIsland(c);
}

test "descendsIntoChildren: only a group walks its children in the trailing recursion" {
    try testing.expect(descendsIntoChildren(.group));
    inline for (@typeInfo(WidgetKind).@"enum".field_values) |v| {
        const k: WidgetKind = @fromBackingInt(@intCast(v));
        if (k != .group) try testing.expect(!descendsIntoChildren(k));
    }
}

test "realize walk: a TableView of N rows x M columns realizes ONE widget, not N*M cell EDITs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = [_]prism.Column{ .{ .title = "Name", .width = 8 }, .{ .title = "Size", .width = 6 } };
    const rows = [_][]const []const u8{ &.{ "a", "1" }, &.{ "b", "2" }, &.{ "c", "3" } };
    var tbl = try prism.TableView.init(a, &cols, &rows);

    // The premise: the semantic face DOES carry cell widgets that would be realized if walked.
    const row0 = tbl.control.vtable.children(&tbl.control)[0];
    const cell0 = row0.vtable.children(row0)[0];
    try testing.expectEqual(WidgetKind.edit, cell0.nativeWidget().?.kind());

    var got: [64]*Control = undefined;
    var n: usize = 0;
    countWidgets(&tbl.control, &got, &n);
    try testing.expectEqual(@as(usize, 1), n);
    try testing.expectEqual(&tbl.control, got[0]);
}

test "realize walk: after setRows the walk names only the table, never a freed FieldLeaf" {
    var arena1 = std.heap.ArenaAllocator.init(testing.allocator);
    const cols = [_]prism.Column{ .{ .title = "Name", .width = 8 }, .{ .title = "Size", .width = 6 } };
    const rows1 = [_][]const []const u8{ &.{ "a", "1" }, &.{ "b", "2" } };
    var tbl = try prism.TableView.init(arena1.allocator(), &cols, &rows1);

    var first: [16]*Control = undefined;
    var n1: usize = 0;
    countWidgets(&tbl.control, &first, &n1); // what `widgets[]` would hold after realize

    // The retained-View rebuild: reset the owning arena, then setRows (reallocating from the same allocator).
    _ = arena1.reset(.free_all);
    defer arena1.deinit();
    const rows2 = [_][]const []const u8{ &.{ "x", "9" }, &.{ "y", "8" }, &.{ "z", "7" } };
    try tbl.setRows(&cols, &rows2);

    // Everything the realize pass registered must still be live: the table control itself, nothing
    // that pointed into the arena `setRows` just replaced.
    for (first[0..n1]) |c| try testing.expectEqual(&tbl.control, c);
    try testing.expectEqual(@as(usize, 1), n1);
    // A fresh walk likewise names only the table (the new cells are not entered either).
    var second: [16]*Control = undefined;
    var n2: usize = 0;
    countWidgets(&tbl.control, &second, &n2);
    try testing.expectEqual(@as(usize, 1), n2);
}

test "realize walk: a TreeView and a List realize only themselves (no per-node FieldLeaf / row widgets)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var roots = [_]prism.TreeNode{ .{ .label = "alpha" }, .{ .label = "beta" } };
    var tv = try prism.TreeView.init(a, &roots);
    const item0 = tv.control.vtable.children(&tv.control)[0];
    const lf = item0.vtable.children(item0)[0];
    try testing.expectEqual(WidgetKind.label, lf.nativeWidget().?.kind()); // premise

    var got: [32]*Control = undefined;
    var n: usize = 0;
    countWidgets(&tv.control, &got, &n);
    try testing.expectEqual(@as(usize, 1), n);

    const items = [_][]const u8{ "one", "two", "three" };
    var list = try prism.List.init(a, &items);
    n = 0;
    countWidgets(&list.control, &got, &n);
    try testing.expectEqual(@as(usize, 1), n);
}

test "realize walk: a GroupBox still realizes its child (the one kind that descends)" {
    const lbl_vt = Control.VTable{ .measure = undefined, .arrange = undefined, .render = undefined, .children = struct {
        fn kids(_: *Control) []const *Control {
            return &.{};
        }
    }.kids, .native = .{ .widget = struct {
        fn w(_: *const Control) prism.NativeWidget {
            return .{ .text = "x", .payload = .{ .label = .{} } };
        }
    }.w } };
    var leaf: Control = .{ .vtable = &lbl_vt };
    var gb = prism.GroupBox.init("g", &leaf);
    var got: [4]*Control = undefined;
    var n: usize = 0;
    countWidgets(&gb.control, &got, &n);
    try testing.expectEqual(@as(usize, 2), n);
}

test "realize walk: a SplitView is a native container, so both panes (native leaves) are realized, not rasterized into an island" {
    const lbl_vt = Control.VTable{ .measure = undefined, .arrange = undefined, .render = undefined, .children = struct {
        fn kids(_: *Control) []const *Control {
            return &.{};
        }
    }.kids, .native = .{ .widget = struct {
        fn w(_: *const Control) prism.NativeWidget {
            return .{ .text = "x", .payload = .{ .listbox = .{} } };
        }
    }.w } };
    var left: Control = .{ .vtable = &lbl_vt };
    var right: Control = .{ .vtable = &lbl_vt };
    var sv = prism.SplitView.init(&left, &right);
    // Not an island (`realize`'s `owner_draw` branch returns before descending), and it carries the sash seam instead.
    try testing.expect(!sv.control.isOwnerDraw());
    try testing.expect(sv.control.nativeWidget() == null);
    try testing.expect(sv.control.vtable.sash != null);
    var got: [4]*Control = undefined;
    var n: usize = 0;
    countWidgets(&sv.control, &got, &n);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectEqual(&left, got[0]);
    try testing.expectEqual(&right, got[1]);
    // A nested split descends the same way.
    var inner = prism.SplitView.init(&left, &right);
    var outer_tail: Control = .{ .vtable = &lbl_vt };
    var outer = prism.SplitView.init(&inner.control, &outer_tail);
    n = 0;
    countWidgets(&outer.control, &got, &n);
    try testing.expectEqual(@as(usize, 3), n);
}

test "slotsNeeded: one entry per control, a ToolBar adds one per labelled button with a descriptor" {
    var open = prism.Button.init("Open", &.{});
    var save = prism.Button.init("Save", &.{});
    var plain = prism.TextBlock.init("x"); // has a descriptor
    const kids = [_]*Control{ &open.control, &save.control, &plain.control };
    try std.testing.expectEqual(@as(usize, 1), slotsNeeded(.button, &kids, &.{ "Open", "Save", "x" }));
    try std.testing.expectEqual(@as(usize, 1), slotsNeeded(.rebar, &kids, &.{ "a", "b", "c" }));
    try std.testing.expectEqual(@as(usize, 4), slotsNeeded(.toolbar, &kids, &.{ "Open", "Save", "x" }));
    // a blank label is no button; a label list shorter than the children leaves the rest blank
    try std.testing.expectEqual(@as(usize, 2), slotsNeeded(.toolbar, &kids, &.{ "Open", "" }));
    try std.testing.expectEqual(@as(usize, 1), slotsNeeded(.toolbar, &.{}, &.{}));
}

test "calendarSelection: no day selected shows the month's first day; a day is kept" {
    try std.testing.expectEqual(prism.NativeWidget.Date{ .year = 2025, .month = 6, .day = 1 }, calendarSelection(.{ .year = 2025, .month = 6, .day = 0 }));
    try std.testing.expectEqual(prism.NativeWidget.Date{ .year = 2025, .month = 6, .day = 17 }, calendarSelection(.{ .year = 2025, .month = 6, .day = 17 }));
}

test "syncReadsPayloadOf: an entry realized as one kind refuses a descriptor of another that its arm would read" {
    const slider: prism.NativeWidget = .{ .payload = .{ .slider = .{} } };
    const label: prism.NativeWidget = .{ .payload = .{ .label = .{} } };
    try std.testing.expect(syncReadsPayloadOf(.slider, slider));
    try std.testing.expect(!syncReadsPayloadOf(.slider, label));
    try std.testing.expect(!syncReadsPayloadOf(.scrollbar, slider));
    try std.testing.expect(!syncReadsPayloadOf(.checkbox, label));
    // A toolbar's shared-HWND button entries carry the toolbar kind and read no payload.
    try std.testing.expect(syncReadsPayloadOf(.toolbar, label));
}

test "pickerDate: no day is none only where the picker allows it (else the month's 1st), a date the control can hold is set, an earlier year is refused" {
    try std.testing.expectEqual(PickerDate{ .set = .{ .year = 2025, .month = 6, .day = 1 } }, pickerDate(.{ .year = 2025, .month = 6, .day = 0 }).?);
    try std.testing.expectEqual(PickerDate.none, pickerDate(.{ .year = 2025, .month = 6, .day = 0, .allow_none = true }).?);
    try std.testing.expectEqual(PickerDate{ .set = .{ .year = 2025, .month = 6, .day = 9 } }, pickerDate(.{ .year = 2025, .month = 6, .day = 9 }).?);
    try std.testing.expect(pickerDate(.{ .year = 1600, .month = 6, .day = 9 }) == null);
    try std.testing.expectEqual(PickerDate.none, pickerDate(.{ .year = 5, .month = 6, .day = 0, .allow_none = true }).?);
}

test "realizes: answers every kind; only the separator is false here, and a false kind is an island" {
    var n_false: usize = 0;
    inline for (@typeInfo(WidgetKind).@"enum".field_values) |v| {
        const k: WidgetKind = @fromBackingInt(@intCast(v));
        if (!realizes(k)) {
            n_false += 1;
            try testing.expect(k == .separator);
        }
    }
    try testing.expectEqual(@as(usize, 1), n_false);
}

test "isIsland: a .widget control of an unrealized kind is an island, realizes no children, and is no widget entry" {
    var cal = try prism.Calendar.init(2025, 6);
    var dp = try prism.DatePicker.init(2025, 6, 15);
    var tp = prism.TimePicker.init(9, 30);
    var sep = prism.Separator.init(.horizontal);
    // The calendar and the two pickers are native here: not islands, one widget entry each, and a DatePicker's embedded Calendar is not realized.
    inline for (.{ &cal.control, &dp.control, &tp.control }) |c| {
        try testing.expect(!isIsland(c));
        try testing.expect(realizedWidget(c) != null);
        try testing.expectEqual(@as(usize, 0), childrenToRealize(c).len);
    }
    inline for (.{&sep.control}) |c| {
        try testing.expect(c.hasNativeWidget()); // it carries a descriptor...
        try testing.expect(isIsland(c)); // ...and this backend draws it itself
        try testing.expect(realizedWidget(c) == null);
        try testing.expectEqual(@as(usize, 0), childrenToRealize(c).len);
        var seen: [4]*Control = undefined;
        var count: usize = 0;
        countWidgets(c, &seen, &count);
        try testing.expectEqual(@as(usize, 0), count);
        try testing.expect(!toolbarButton(c, "label"));
    }
    var btn = prism.Button.init("Go", &.{.{ .verb = .invoke }});
    try testing.expect(!isIsland(&btn.control)); // a realized kind is not
    try testing.expect(realizedWidget(&btn.control) != null);
}
