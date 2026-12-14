//! Copy for the list-shaped controls (`List`, `TableView`, `TreeView`): the `Copy` mode, the `on_copied` hook, the
//! chord test and the one routine that runs a copy, so the three controls differ only in `writeSelection`.
//!
//! Nothing selected, an empty control, or a `custom` hook that wrote nothing: no clipboard write, the slot untouched,
//! no `on_copied`, and the chord still consumed (a terminal that keeps Ctrl+C as a quit key must not quit on an empty
//! list and copy on a full one). `.off` does not consume. The text is assembled in an allocating writer on the
//! control's allocator and freed after the call; out of memory is `.failed`.

const std = @import("std");
const core = @import("../core/core.zig");

const Control = core.Control;
const Keystroke = core.Keystroke;

pub const Copy = union(enum) {
    /// The built-in text for the selection.
    selection,
    /// The control does not handle the copy chord: it returns false and the key goes on as any unclaimed key.
    off,
    /// The app writes the text (`ctx` is the control's `Control.ctx`). Writing nothing copies nothing.
    custom: *const fn (c: *Control, out: *std.Io.Writer, ctx: ?*anyopaque) std.Io.Writer.Error!void,
};

/// Told what the clipboard answered, after a copy that offered text (`ctx` is the control's `Control.ctx`).
pub const OnCopied = *const fn (c: *Control, result: core.clipboard.Result, ctx: ?*anyopaque) void;

/// Exactly Ctrl with C or Insert.
pub fn isCopyChord(ks: Keystroke) bool {
    switch (ks) {
        .chord => |ch| return (ch.key == .c or ch.key == .insert) and ch.mods.eql(.{ .ctrl = true }),
        .text => return false,
    }
}

/// One cell of a row: TAB, CR and LF each written as a space, so a pasted row keeps its columns.
pub fn writeCell(out: *std.Io.Writer, cell: []const u8) std.Io.Writer.Error!void {
    var from: usize = 0;
    for (cell, 0..) |b, i| {
        if (b == '\t' or b == '\r' or b == '\n') {
            try out.writeAll(cell[from..i]);
            try out.writeByte(' ');
            from = i + 1;
        }
    }
    try out.writeAll(cell[from..]);
}

/// Run a copy for `owner` (a List, TableView or TreeView: `control`, `alloc`, `copy`, `on_copied`, `writeSelection`).
/// Null: `copy` is `.off`, or there was nothing to copy. Otherwise the host's answer.
pub fn run(owner: anytype, alloc: std.mem.Allocator) ?core.clipboard.Result {
    if (owner.copy == .off) return null;
    var aw: std.Io.Writer.Allocating = .init(alloc);
    defer aw.deinit();
    const wrote = switch (owner.copy) {
        .selection => owner.writeSelection(&aw.writer),
        .custom => |f| f(&owner.control, &aw.writer, owner.control.ctx),
        .off => unreachable,
    };
    var result: core.clipboard.Result = undefined;
    if (wrote) |_| {
        const text = aw.written();
        if (text.len == 0) return null;
        result = core.clipboard.copyReporting(text);
    } else |_| {
        result = .failed;
    }
    if (owner.on_copied) |f| f(&owner.control, result, owner.control.ctx);
    return result;
}

/// The keystroke half: true when the chord was copy's (consumed), whatever the copy came to.
pub fn handleKey(owner: anytype, alloc: std.mem.Allocator, ks: Keystroke) bool {
    if (owner.copy == .off or !isCopyChord(ks)) return false;
    _ = run(owner, alloc);
    return true;
}

const testing = std.testing;

test "isCopyChord: exactly Ctrl with C or Insert" {
    try testing.expect(isCopyChord(Keystroke.with(.c, .{ .ctrl = true })));
    try testing.expect(isCopyChord(Keystroke.with(.insert, .{ .ctrl = true })));
    try testing.expect(!isCopyChord(Keystroke.with(.c, .{})));
    try testing.expect(!isCopyChord(Keystroke.with(.c, .{ .ctrl = true, .shift = true })));
    try testing.expect(!isCopyChord(Keystroke.with(.c, .{ .ctrl = true, .alt = true })));
    try testing.expect(!isCopyChord(Keystroke.with(.insert, .{ .shift = true })));
    try testing.expect(!isCopyChord(Keystroke.char('c')));
}

test "writeCell: TAB, CR and LF each become a space" {
    var buf: [32]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeCell(&w, "a\tb\r\nc");
    try testing.expectEqualStrings("a b  c", w.buffered());
}

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────

const List = @import("list.zig").List;
const TableView = @import("table_view.zig").TableView;
const TableColumn = @import("table_view.zig").Column;
const CellButton = @import("table_view.zig").CellButton;
const TreeView = @import("tree_view.zig").TreeView;
const TreeNode = @import("tree_view.zig").TreeNode;
const FocusRing = @import("../input/focus.zig").FocusRing;
const PixelSession = @import("../render/render.zig").PixelSession;
const clipboard = core.clipboard;

const Sink = struct {
    calls: u32 = 0,
    buf: [128]u8 = undefined,
    len: usize = 0,
    answer: clipboard.Result = .sent,
    fn set(ctx: ?*anyopaque, utf8: []const u8) clipboard.Result {
        const self: *Sink = @ptrCast(@alignCast(ctx.?));
        self.calls += 1;
        self.len = utf8.len;
        @memcpy(self.buf[0..utf8.len], utf8);
        return self.answer;
    }
    fn text(self: *const Sink) []const u8 {
        return self.buf[0..self.len];
    }
};

const ctrl_c = Keystroke.with(.c, .{ .ctrl = true });
const ctrl_ins = Keystroke.with(.insert, .{ .ctrl = true });

var told_calls: u32 = 0;
var told: clipboard.Result = .failed;
fn onCopiedProbe(_: *Control, r: clipboard.Result, _: ?*anyopaque) void {
    told_calls += 1;
    told = r;
}

fn customWriter(_: *Control, out: *std.Io.Writer, _: ?*anyopaque) std.Io.Writer.Error!void {
    try out.writeAll("custom text");
}
fn customNothing(_: *Control, _: *std.Io.Writer, _: ?*anyopaque) std.Io.Writer.Error!void {}

/// The whole matrix on one control that is nothing-selected-free: `owner` has a selection whose text is `want`.
fn proveCopy(owner: anytype, want: []const u8) !void {
    var sink: Sink = .{};
    clipboard.install(.{ .ctx = &sink, .set = Sink.set });
    defer clipboard.uninstall(&sink);
    clipboard.clearSlot();
    defer clipboard.clearSlot();
    owner.on_copied = onCopiedProbe;
    told_calls = 0;

    // Cell look: through the focus ring, both chords.
    var members = [_]*Control{&owner.control};
    var ring = FocusRing.init(&members);
    for ([_]Keystroke{ ctrl_c, ctrl_ins }) |ks| {
        clipboard.clearSlot();
        sink.calls = 0;
        try testing.expect(ring.handleKey(ks));
        try testing.expectEqual(@as(u32, 1), sink.calls);
        try testing.expectEqualStrings(want, sink.text());
        try testing.expectEqualStrings(want, clipboard.pasteText());
    }
    try testing.expectEqual(@as(u32, 2), told_calls);
    try testing.expectEqual(clipboard.Result.sent, told); // on_copied gets the sink's answer
    sink.answer = .ok;
    _ = owner.control.keystroke(ctrl_c);
    try testing.expectEqual(clipboard.Result.ok, told);
    sink.answer = .sent;

    // Pixel look: PixelSession.key.
    {
        var pring_members = [_]*Control{&owner.control};
        var pring = FocusRing.init(&pring_members);
        var sess = try PixelSession.init(testing.allocator, &owner.control, .{ .ring = &pring });
        defer sess.deinit();
        sink.calls = 0;
        clipboard.clearSlot();
        _ = sess.key(ctrl_c);
        try testing.expectEqual(@as(u32, 1), sink.calls);
        try testing.expectEqualStrings(want, clipboard.pasteText());
        _ = sess.key(ctrl_ins);
        try testing.expectEqual(@as(u32, 2), sink.calls);
    }

    // Not the chord: shift, alt, plain c.
    sink.calls = 0;
    _ = owner.control.keystroke(Keystroke.with(.c, .{ .ctrl = true, .shift = true }));
    _ = owner.control.keystroke(Keystroke.char('c'));
    try testing.expectEqual(@as(u32, 0), sink.calls);

    // custom replaces the text; one that writes nothing copies nothing yet still consumes.
    owner.copy = .{ .custom = customWriter };
    try testing.expect(owner.control.keystroke(ctrl_c));
    try testing.expectEqualStrings("custom text", sink.text());
    try testing.expectEqualStrings("custom text", clipboard.pasteText());
    owner.copy = .{ .custom = customNothing };
    sink.calls = 0;
    told_calls = 0;
    try testing.expect(owner.control.keystroke(ctrl_c));
    try testing.expectEqual(@as(u32, 0), sink.calls);
    try testing.expectEqual(@as(u32, 0), told_calls);
    try testing.expectEqualStrings("custom text", clipboard.pasteText()); // slot untouched

    // off: not consumed, nothing copied.
    owner.copy = .off;
    try testing.expect(!owner.control.keystroke(ctrl_c));
    try testing.expect(!ring.handleKey(ctrl_ins));
    try testing.expectEqual(@as(u32, 0), sink.calls);
    try testing.expectEqual(@as(?clipboard.Result, null), owner.copySelection());

    // OOM is .failed, reported to on_copied, slot untouched.
    owner.copy = .selection;
    var fa = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    try testing.expectEqual(@as(?clipboard.Result, .failed), run(owner, fa.allocator()));
    try testing.expectEqual(clipboard.Result.failed, told);
    try testing.expectEqual(@as(u32, 0), sink.calls);
}

test "copy List: both chords, cell and pixel; custom, nothing, off, on_copied" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try List.init(arena.allocator(), &.{ "alpha", "be\tta\nx", "gamma" });
    list.setSelected(1, false);
    try proveCopy(&list, "be ta x");
}

test "copy List: nothing selected or empty writes nothing, still consumes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var sink: Sink = .{};
    clipboard.install(.{ .ctx = &sink, .set = Sink.set });
    defer clipboard.uninstall(&sink);
    clipboard.clearSlot();
    defer clipboard.clearSlot();
    _ = clipboard.copy("keep");
    sink.calls = 0;
    var list = try List.init(arena.allocator(), &.{ "a", "b" });
    list.on_copied = onCopiedProbe;
    told_calls = 0;
    try testing.expect(list.control.keystroke(ctrl_c)); // nothing selected
    var empty = try List.init(arena.allocator(), &.{});
    empty.on_copied = onCopiedProbe;
    try testing.expect(empty.control.keystroke(ctrl_c)); // empty: before the early-out
    try testing.expectEqual(@as(u32, 0), sink.calls);
    try testing.expectEqual(@as(u32, 0), told_calls);
    try testing.expectEqualStrings("keep", clipboard.pasteText());
    empty.copy = .off;
    try testing.expect(!empty.control.keystroke(ctrl_c));
}

const cols = [_]TableColumn{ .{ .title = "Name", .width = 8 }, .{ .title = "Act", .width = 6, .buttons = &btns }, .{ .title = "Note", .width = 10 } };
const btns = [_]CellButton{ .{ .label = "go" }, .{ .label = "go" }, .{ .label = "go" } };
const trows = [_][]const []const u8{
    &.{ "charlie", "", "c1" },
    &.{ "alice", "", "a\t1\r\nz" },
    &.{ "bob", "", "b1" },
};

test "copy TableView: the cursor row TAB-joined, a cell with TAB and LF flattened, the button column skipped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &cols, &trows);
    tbl.row_cursor = .at(1);
    try proveCopy(&tbl, "alice\ta 1  z");
}

test "copy TableView: a sorted table copies the displayed row" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tbl = try TableView.init(arena.allocator(), &cols, &trows);
    tbl.clickHeader(0); // ascending: alice, bob, charlie
    tbl.row_cursor = .at(0);
    var sink: Sink = .{};
    clipboard.install(.{ .ctx = &sink, .set = Sink.set });
    defer clipboard.uninstall(&sink);
    clipboard.clearSlot();
    defer clipboard.clearSlot();
    try testing.expect(tbl.control.keystroke(ctrl_c));
    try testing.expectEqualStrings("alice\ta 1  z", sink.text());
    tbl.row_cursor = .at(2);
    _ = tbl.control.keystroke(ctrl_c);
    try testing.expectEqualStrings("charlie\tc1", sink.text());
}

test "copy TableView: an empty table consumes and writes nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var sink: Sink = .{};
    clipboard.install(.{ .ctx = &sink, .set = Sink.set });
    defer clipboard.uninstall(&sink);
    var tbl = try TableView.init(arena.allocator(), &.{.{ .title = "A", .width = 4 }}, &.{});
    try testing.expect(tbl.control.keystroke(ctrl_c));
    try testing.expectEqual(@as(u32, 0), sink.calls);
}

test "copy TreeView: the cursor node's label, no indent" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var kids = [_]TreeNode{ .{ .label = "child\none" }, .{ .label = "two" } };
    var roots = [_]TreeNode{ .{ .label = "root", .children = &kids, .expanded = true }, .{ .label = "leaf" } };
    var tv = try TreeView.init(arena.allocator(), &roots);
    defer tv.deinit();
    tv.setCursor(1);
    try proveCopy(&tv, "child one");
}

test "copy TreeView: an empty tree consumes and writes nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var sink: Sink = .{};
    clipboard.install(.{ .ctx = &sink, .set = Sink.set });
    defer clipboard.uninstall(&sink);
    var roots = [_]TreeNode{};
    var tv = try TreeView.init(arena.allocator(), &roots);
    defer tv.deinit();
    try testing.expect(tv.control.keystroke(ctrl_c));
    try testing.expectEqual(@as(u32, 0), sink.calls);
}
