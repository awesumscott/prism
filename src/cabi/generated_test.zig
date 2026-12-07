//! GENERATED — do not hand-edit. Produced by `tools/gen-cabi.zig` from `src/cabi/spec.zig`
//! (c-abi.md §12, tracker 01M1ST89S) — mechanical per-control tests for EVERY spec entry,
//! frozen ones included: a frozen entry's `ctor`/`setters`/`binds`/`callbacks` describe its real
//! hand-written exports exactly (01M1TT63E, 01M28HAJA), so these run against the template's own
//! code; the template-only exports no table row describes keep their hand tests in
//! `cabi_test.zig`. `zig build cabi-check` fails the build if this file drifts from a fresh run.

const std = @import("std");
const testing = std.testing;
const cabi = @import("cabi.zig");
const generated = @import("generated.zig");
const prism = @import("prism");

fn newTree() cabi.Tree {
    return cabi.Tree.initWith(testing.allocator);
}
fn treePtr(tree: *cabi.Tree) ?*cabi.PrismTree {
    return @ptrCast(tree);
}
/// Concatenate every row `[0, h)` into one buffer for a before/after content comparison --
/// the round-trip evidence for a setter/bind with no `get` export in the table's vocabulary.
fn snapshotRows(t: ?*cabi.PrismTree, h: u16, buf: []u8) usize {
    var total: usize = 0;
    var y: u16 = 0;
    while (y < h) : (y += 1) {
        var row: [128]u8 = undefined;
        var row_len: usize = 0;
        if (cabi.prism_tree_row_text(t, y, &row, row.len, &row_len) != cabi.PRISM_OK) continue;
        const take = @min(row_len, buf.len - total);
        @memcpy(buf[total..][0..take], row[0..take]);
        total += take;
    }
    return total;
}
/// The index, among `ctrl`'s DIRECT semantic children, of the one child whose `state.selected` is
/// set (null when none is) -- the rendered-value check for a control whose selection only
/// recolors (spec.zig's `Observe.selected_row`). More than one marked child is a stale selection
/// left behind, and fails.
fn selectedRow(t: ?*cabi.PrismTree, ctrl: ?*cabi.PrismControl) !?usize {
    var sembuf: [4096]u8 = undefined;
    var semlen: usize = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_semantic(t, ctrl, null, 0, &sembuf, sembuf.len, &semlen));
    var semrd = prism.SemWireReader.init(sembuf[0..semlen]);
    var depth: usize = 0; // the control itself opens at depth 1, its rows at depth 2
    var row: usize = 0;
    var found: ?usize = null;
    while (semrd.next()) |e| {
        switch (e.kind) {
            .open => {
                depth += 1;
                if (depth == 2) {
                    if (e.state.selected) {
                        try testing.expectEqual(@as(?usize, null), found);
                        found = row;
                    }
                    row += 1;
                }
            },
            .tomb => if (depth == 1) {
                row += 1;
            },
            .close => depth -= 1,
            .layer => break, // a floating overlay entry follows the control's own subtree -- never its rows
        }
    }
    try testing.expect(row > 0); // the control really exposed rows -- an empty projection proves nothing
    return found;
}
/// Which cells the last paint inked in the theme's accent (fg or bg), folded to a count + an
/// order-sensitive hash of their positions: the RENDER-side proof for a control whose value only
/// recolors. The semantic read-backs above can pass on a stale render (List's `sem_state.selected`
/// syncs at invalidate time, Calendar/Stepper's typed value is read live -- neither needs a paint),
/// so a check that the accent actually MOVED on the surface is what proves the new value was
/// drawn (01M28T85G RISK 13).
const AccentMask = struct { count: usize, hash: u64 };
fn accentMask(t: ?*cabi.PrismTree) AccentMask {
    const s = &cabi.treeOf(t).?.surface.?;
    const accent = s.theme.color(.accent);
    var m = AccentMask{ .count = 0, .hash = 0xcbf29ce484222325 };
    var y: u16 = 0;
    while (y < s.h) : (y += 1) {
        var x: u16 = 0;
        while (x < s.w) : (x += 1) {
            const c = s.at(x, y);
            if (c.fg != accent and c.bg != accent) continue;
            m.count += 1;
            m.hash = (m.hash ^ (@as(u64, y) << 16 | x)) *% 0x100000001b3;
        }
    }
    return m;
}

test "generated: prism_textblock_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_textblock_new(t, "x", 1).?;
    _ = ctrl;
}

test "generated: prism_textblock_new rejects text = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_textblock_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: textblock's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_textblock_bind_text(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_textblock_unbind_text(other));
}

test "generated: prism_textblock_bind_text then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_textblock_new(t, "x", 1).?;
    const sig = cabi.prism_signal_str_new(t, "a", 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_textblock_bind_text(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_str_set(sig, "bb", 2));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_textblock_bind_text rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_textblock_new(t, "x", 1).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_str_new(other_t, "a", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_textblock_bind_text(ctrl, sig));
}

test "generated: prism_textblock_unbind_text detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_textblock_new(t, "x", 1).?;
    const sig = cabi.prism_signal_str_new(t, "a", 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_textblock_bind_text(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_textblock_unbind_text(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_str_set(sig, "bb", 2));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_button_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_button_new(t, "x", 1).?;
    _ = ctrl;
}

test "generated: prism_button_new rejects text = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_button_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_checkbox_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_checkbox_new(t, "x", 1, 1).?;
    _ = ctrl;
}

test "generated: prism_checkbox_new rejects text = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_checkbox_new(t, null, 5, 1) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_stackpanel_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_stackpanel_new(t, 0, null, 0).?;
    _ = ctrl;
}

test "generated: prism_stackpanel_new rejects children = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_stackpanel_new(t, 0, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_border_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const child_h = generated.prism_textblock_new(t, "P", 1).?;
    const ctrl = generated.prism_border_new(t, child_h).?;
    _ = ctrl;
}

test "generated: prism_avatar_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_avatar_new(t, "x", 1).?;
    _ = ctrl;
}

test "generated: prism_avatar_new rejects initials = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_avatar_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_spinner_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_spinner_new(t).?;
    _ = ctrl;
}

test "generated: prism_progressbar_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_progressbar_new(t, "x", 1).?;
    _ = ctrl;
}

test "generated: prism_progressbar_new rejects name = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_progressbar_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: progressbar's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_progressbar_set_value(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_progressbar_bind_value(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_progressbar_unbind_value(other));
}

test "generated: prism_progressbar_set_value round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_progressbar_new(t, "x", 1).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_progressbar_set_value(ctrl, 0.9));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_progressbar_bind_value then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_progressbar_new(t, "x", 1).?;
    const sig = cabi.prism_signal_f32_new(t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_progressbar_bind_value(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_f32_set(sig, 0.9));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_progressbar_bind_value rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_progressbar_new(t, "x", 1).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_f32_new(other_t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_progressbar_bind_value(ctrl, sig));
}

test "generated: prism_progressbar_unbind_value detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_progressbar_new(t, "x", 1).?;
    const sig = cabi.prism_signal_f32_new(t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_progressbar_bind_value(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_progressbar_unbind_value(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_f32_set(sig, 0.9));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_slider_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_slider_new(t, 0, 1, 0.1, 0.5).?;
    _ = ctrl;
}

test "generated: slider's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_slider_set_value(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_slider_bind_value(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_slider_unbind_value(other));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_slider_on_change(other, null));
}

test "generated: prism_slider_set_value round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_slider_new(t, 0, 1, 0.1, 0.5).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_slider_set_value(ctrl, 0));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_slider_bind_value then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_slider_new(t, 0, 1, 0.1, 0.5).?;
    const sig = cabi.prism_signal_f32_new(t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_slider_bind_value(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_f32_set(sig, 0.9));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_slider_bind_value rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_slider_new(t, 0, 1, 0.1, 0.5).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_f32_new(other_t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_slider_bind_value(ctrl, sig));
}

test "generated: prism_slider_unbind_value detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_slider_new(t, 0, 1, 0.1, 0.5).?;
    const sig = cabi.prism_signal_f32_new(t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_slider_bind_value(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_slider_unbind_value(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_f32_set(sig, 0.9));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_slider_on_change registers cleanly" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_slider_new(t, 0, 1, 0.1, 0.5).?;
    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*cabi.PrismControl, _: f32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    };
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_slider_on_change(ctrl, Impl.cb));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_slider_set_value(ctrl, 0));
    try testing.expectEqual(@as(u32, 1), hits);
}

test "generated: prism_scrollbar_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_scrollbar_new(t, 0).?;
    _ = ctrl;
}

test "generated: scrollbar's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_scrollbar_set_value(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_scrollbar_bind_value(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_scrollbar_unbind_value(other));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_scrollbar_on_change(other, null));
}

test "generated: prism_scrollbar_set_value round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_scrollbar_new(t, 0).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_scrollbar_set_value(ctrl, 0.9));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_scrollbar_bind_value then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_scrollbar_new(t, 0).?;
    const sig = cabi.prism_signal_f32_new(t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_scrollbar_bind_value(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_f32_set(sig, 0.9));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_scrollbar_bind_value rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_scrollbar_new(t, 0).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_f32_new(other_t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_scrollbar_bind_value(ctrl, sig));
}

test "generated: prism_scrollbar_unbind_value detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_scrollbar_new(t, 0).?;
    const sig = cabi.prism_signal_f32_new(t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_scrollbar_bind_value(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_scrollbar_unbind_value(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_f32_set(sig, 0.9));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_scrollbar_on_change registers cleanly" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_scrollbar_new(t, 0).?;
    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*cabi.PrismControl, _: f32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    };
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_scrollbar_on_change(ctrl, Impl.cb));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_scrollbar_set_value(ctrl, 0.9));
    try testing.expectEqual(@as(u32, 1), hits);
}

test "generated: prism_stepper_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_stepper_new(t, 5, 1).?;
    _ = ctrl;
}

test "generated: stepper's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_stepper_set_current(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_stepper_bind_step(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_stepper_unbind_step(other));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_stepper_on_change(other, null));
}

test "generated: prism_stepper_set_current round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_stepper_new(t, 5, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    const amask_before = accentMask(t);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_stepper_set_current(ctrl, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    _ = blen; // color-only change -- row_text can't see it; the semantic read-back below is the rendered-value check
    const amask_after = accentMask(t);
    try testing.expect(amask_after.count > 0); // the new value is inked in the accent...
    try testing.expect(amask_after.hash != amask_before.hash); // ...and the paint MOVED -- a stale render fails here
    var sembuf: [512]u8 = undefined;
    var semlen: usize = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_semantic(t, ctrl, null, 0, &sembuf, sembuf.len, &semlen));
    var semrd = prism.SemWireReader.init(sembuf[0..semlen]);
    var found_index: ?u32 = null;
    while (semrd.next()) |e| {
        if (e.kind != .open) continue;
        found_index = switch (e.typed) {
            .index => |ix| ix.index,
            else => null,
        };
    }
    try testing.expectEqual(@as(?u32, 3), found_index); // the NEW step is the live typed property, not just repainted
}

test "generated: prism_stepper_bind_step then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_stepper_new(t, 5, 1).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_stepper_bind_step(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    const amask_before = accentMask(t);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    _ = blen; // this control's bound field recolors without changing any glyph -- row_text can't see it; the semantic read-back below is the rendered-value check
    const amask_after = accentMask(t);
    try testing.expect(amask_after.count > 0); // the new value is inked in the accent...
    try testing.expect(amask_after.hash != amask_before.hash); // ...and the paint MOVED -- a stale render fails here
    var sembuf: [512]u8 = undefined;
    var semlen: usize = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_semantic(t, ctrl, null, 0, &sembuf, sembuf.len, &semlen));
    var semrd = prism.SemWireReader.init(sembuf[0..semlen]);
    var found_index: ?u32 = null;
    while (semrd.next()) |e| {
        if (e.kind != .open) continue;
        found_index = switch (e.typed) {
            .index => |ix| ix.index,
            else => null,
        };
    }
    try testing.expectEqual(@as(?u32, 3), found_index); // the NEW step is the live typed property, not just repainted
}

test "generated: prism_stepper_bind_step rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_stepper_new(t, 5, 1).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_u32_new(other_t, 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_stepper_bind_step(ctrl, sig));
}

test "generated: prism_stepper_unbind_step detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_stepper_new(t, 5, 1).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_stepper_bind_step(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_stepper_unbind_step(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_stepper_on_change registers cleanly" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_stepper_new(t, 5, 1).?;
    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*cabi.PrismControl, _: u32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    };
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_stepper_on_change(ctrl, Impl.cb));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_stepper_set_current(ctrl, 3));
    try testing.expectEqual(@as(u32, 1), hits);
}

test "generated: prism_calendar_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_calendar_new(t, 2024, 1).?;
    _ = ctrl;
}

test "generated: calendar's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_calendar_bind_day(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_calendar_unbind_day(other));
}

test "generated: prism_calendar_bind_day then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_calendar_new(t, 2024, 1).?;
    const sig = cabi.prism_signal_u8_new(t, 5).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_calendar_bind_day(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    const amask_before = accentMask(t);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u8_set(sig, 20));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    _ = blen; // this control's bound field recolors without changing any glyph -- row_text can't see it; the semantic read-back below is the rendered-value check
    const amask_after = accentMask(t);
    try testing.expect(amask_after.count > 0); // the new value is inked in the accent...
    try testing.expect(amask_after.hash != amask_before.hash); // ...and the paint MOVED -- a stale render fails here
    var sembuf: [512]u8 = undefined;
    var semlen: usize = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_semantic(t, ctrl, null, 0, &sembuf, sembuf.len, &semlen));
    var semrd = prism.SemWireReader.init(sembuf[0..semlen]);
    var found_day: ?u8 = null;
    while (semrd.next()) |e| {
        if (e.kind != .open) continue;
        found_day = switch (e.typed) {
            .date => |d| d.day,
            else => null,
        };
    }
    try testing.expectEqual(@as(?u8, 20), found_day); // the NEW day is the live typed property, not just repainted
}

test "generated: prism_calendar_bind_day rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_calendar_new(t, 2024, 1).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_u8_new(other_t, 5).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_calendar_bind_day(ctrl, sig));
}

test "generated: prism_calendar_unbind_day detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_calendar_new(t, 2024, 1).?;
    const sig = cabi.prism_signal_u8_new(t, 5).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_calendar_bind_day(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_calendar_unbind_day(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u8_set(sig, 20));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_groupbox_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const child_h = generated.prism_textblock_new(t, "P", 1).?;
    const ctrl = generated.prism_groupbox_new(t, "x", 1, child_h).?;
    _ = ctrl;
}

test "generated: prism_groupbox_new rejects title = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const child_h = generated.prism_textblock_new(t, "P", 1).?;
    try testing.expect(generated.prism_groupbox_new(t, null, 5, child_h) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, child_h);
}

test "generated: prism_mount_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_mount_new(t, null).?;
    _ = ctrl;
}

test "generated: mount's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_mount_set_child(other, null));
}

test "generated: prism_mount_set_child round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_mount_new(t, null).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    const rt_h = generated.prism_textblock_new(t, "ZZ", 2).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_mount_set_child(ctrl, rt_h));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_canvas_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_canvas_new(t, null, 0).?;
    _ = ctrl;
}

test "generated: prism_canvas_new rejects children = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_canvas_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_splitview_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const first_h = generated.prism_textblock_new(t, "P", 1).?;
    const second_h = generated.prism_textblock_new(t, "Q", 1).?;
    const ctrl = generated.prism_splitview_new(t, first_h, second_h).?;
    _ = ctrl;
}

test "generated: splitview's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_splitview_set_ratio(other, 0));
}

test "generated: prism_splitview_set_ratio round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const first_h = generated.prism_textblock_new(t, "P", 1).?;
    const second_h = generated.prism_textblock_new(t, "Q", 1).?;
    const ctrl = generated.prism_splitview_new(t, first_h, second_h).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_splitview_set_ratio(ctrl, 0.9));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_windowleaf_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_windowleaf_new(t, 1, 1).?;
    _ = ctrl;
}

test "generated: prism_tag_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_tag_new(t, "x", 1).?;
    _ = ctrl;
}

test "generated: prism_tag_new rejects label = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_tag_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_separator_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_separator_new(t, 0).?;
    _ = ctrl;
}

test "generated: prism_badge_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_badge_new(t, "x", 1).?;
    _ = ctrl;
}

test "generated: prism_badge_new rejects text = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_badge_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_tooltip_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_tooltip_new(t, "x", 1).?;
    _ = ctrl;
}

test "generated: prism_tooltip_new rejects text = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_tooltip_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_numericupdown_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_numericupdown_new(t, 0, 1, 0.1, 0.5).?;
    _ = ctrl;
}

test "generated: numericupdown's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_numericupdown_set_value(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_numericupdown_bind_value(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_numericupdown_unbind_value(other));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_numericupdown_on_change(other, null));
}

test "generated: prism_numericupdown_set_value round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_numericupdown_new(t, 0, 1, 0.1, 0.5).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_numericupdown_set_value(ctrl, 0));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_numericupdown_bind_value then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_numericupdown_new(t, 0, 1, 0.1, 0.5).?;
    const sig = cabi.prism_signal_f32_new(t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_numericupdown_bind_value(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_f32_set(sig, 0.9));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_numericupdown_bind_value rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_numericupdown_new(t, 0, 1, 0.1, 0.5).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_f32_new(other_t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_numericupdown_bind_value(ctrl, sig));
}

test "generated: prism_numericupdown_unbind_value detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_numericupdown_new(t, 0, 1, 0.1, 0.5).?;
    const sig = cabi.prism_signal_f32_new(t, 0.1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_numericupdown_bind_value(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_numericupdown_unbind_value(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_f32_set(sig, 0.9));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_numericupdown_on_change registers cleanly" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_numericupdown_new(t, 0, 1, 0.1, 0.5).?;
    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*cabi.PrismControl, _: f32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    };
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_numericupdown_on_change(ctrl, Impl.cb));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_numericupdown_set_value(ctrl, 0));
    try testing.expectEqual(@as(u32, 1), hits);
}

test "generated: prism_pagination_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_pagination_new(t, 5, 1).?;
    _ = ctrl;
}

test "generated: pagination's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_pagination_set_page(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_pagination_bind_page(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_pagination_unbind_page(other));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_pagination_on_change(other, null));
}

test "generated: prism_pagination_set_page round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_pagination_new(t, 5, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_pagination_set_page(ctrl, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_pagination_bind_page then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_pagination_new(t, 5, 1).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_pagination_bind_page(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_pagination_bind_page rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_pagination_new(t, 5, 1).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_u32_new(other_t, 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_pagination_bind_page(ctrl, sig));
}

test "generated: prism_pagination_unbind_page detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_pagination_new(t, 5, 1).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_pagination_bind_page(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_pagination_unbind_page(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_pagination_on_change registers cleanly" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_pagination_new(t, 5, 1).?;
    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*cabi.PrismControl, _: u32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    };
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_pagination_on_change(ctrl, Impl.cb));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_pagination_set_page(ctrl, 3));
    try testing.expectEqual(@as(u32, 1), hits);
}

test "generated: prism_datepicker_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_datepicker_new(t, 2024, 1, 1).?;
    _ = ctrl;
}

test "generated: prism_card_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const child_h = generated.prism_textblock_new(t, "P", 1).?;
    const ctrl = generated.prism_card_new(t, "x", 1, child_h).?;
    _ = ctrl;
}

test "generated: prism_card_new rejects title = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const child_h = generated.prism_textblock_new(t, "P", 1).?;
    try testing.expect(generated.prism_card_new(t, null, 5, child_h) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, child_h);
}

test "generated: prism_expander_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const content_h = generated.prism_textblock_new(t, "P", 1).?;
    const ctrl = generated.prism_expander_new(t, "x", 1, content_h).?;
    _ = ctrl;
}

test "generated: prism_expander_new rejects title = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const content_h = generated.prism_textblock_new(t, "P", 1).?;
    try testing.expect(generated.prism_expander_new(t, null, 5, content_h) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, content_h);
}

test "generated: prism_popup_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const child_h = generated.prism_textblock_new(t, "P", 1).?;
    const ctrl = generated.prism_popup_new(t, child_h).?;
    _ = ctrl;
}

test "generated: prism_dockpanel_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_dockpanel_new(t, null, 0).?;
    _ = ctrl;
}

test "generated: prism_dockpanel_new rejects children = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_dockpanel_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_uniformgrid_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_uniformgrid_new(t, null, 0).?;
    _ = ctrl;
}

test "generated: prism_uniformgrid_new rejects children = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_uniformgrid_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_wrappanel_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_wrappanel_new(t, null, 0).?;
    _ = ctrl;
}

test "generated: prism_wrappanel_new rejects children = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_wrappanel_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_rebar_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_rebar_new(t, null, 0).?;
    _ = ctrl;
}

test "generated: prism_rebar_new rejects children = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_rebar_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_toolbar_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_toolbar_new(t, null, 0).?;
    _ = ctrl;
}

test "generated: prism_toolbar_new rejects children = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_toolbar_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_tilebox_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_tilebox_new(t, 0).?;
    _ = ctrl;
}

test "generated: prism_image_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_image_new(t, "x", 1).?;
    _ = ctrl;
}

test "generated: prism_image_new rejects alt = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    try testing.expect(generated.prism_image_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_timepicker_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    _ = ctrl;
}

test "generated: timepicker's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_timepicker_set_hour(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_timepicker_set_minute(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_timepicker_bind_hour(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_timepicker_unbind_hour(other));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_timepicker_bind_minute(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_timepicker_unbind_minute(other));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_timepicker_on_change(other, null));
}

test "generated: prism_timepicker_set_hour round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_set_hour(ctrl, 0));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_timepicker_set_minute round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_set_minute(ctrl, 0));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_timepicker_bind_hour then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    const sig = cabi.prism_signal_u8_new(t, 5).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_bind_hour(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u8_set(sig, 20));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_timepicker_bind_hour rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_u8_new(other_t, 5).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_timepicker_bind_hour(ctrl, sig));
}

test "generated: prism_timepicker_unbind_hour detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    const sig = cabi.prism_signal_u8_new(t, 5).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_bind_hour(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_unbind_hour(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u8_set(sig, 20));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_timepicker_bind_minute then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    const sig = cabi.prism_signal_u8_new(t, 5).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_bind_minute(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u8_set(sig, 20));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_timepicker_bind_minute rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_u8_new(other_t, 5).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_timepicker_bind_minute(ctrl, sig));
}

test "generated: prism_timepicker_unbind_minute detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    const sig = cabi.prism_signal_u8_new(t, 5).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_bind_minute(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_unbind_minute(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u8_set(sig, 20));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_timepicker_on_change registers cleanly" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_timepicker_new(t, 1, 1).?;
    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*cabi.PrismControl, _: u8, _: u8, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    };
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_on_change(ctrl, Impl.cb));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_timepicker_set_hour(ctrl, 0));
    try testing.expectEqual(@as(u32, 1), hits);
}

test "generated: prism_colorpicker_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_colorpicker_new(t, 0).?;
    _ = ctrl;
}

test "generated: colorpicker's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_colorpicker_on_change(other, null));
}

test "generated: prism_colorpicker_on_change registers cleanly" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_colorpicker_new(t, 0).?;
    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*cabi.PrismControl, _: u8, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    };
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_colorpicker_on_change(ctrl, Impl.cb));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));
    _ = &hits; // no matching-kind setter on this control to trigger a real change -- registration-only check
}

test "generated: prism_combobox_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_combobox_new(t, "x", 1, &items_ptrs, &items_lens, items_strs.len).?;
    _ = ctrl;
}

test "generated: prism_combobox_new rejects name = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    _ = &items_strs;
    try testing.expect(generated.prism_combobox_new(t, null, 5, &items_ptrs, &items_lens, items_strs.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_combobox_new rejects items = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    _ = &items_strs;
    try testing.expect(generated.prism_combobox_new(t, "x", 1, null, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: combobox's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_combobox_set_index(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_combobox_bind_index(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_combobox_unbind_index(other));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_combobox_on_change(other, null));
}

test "generated: prism_combobox_set_index round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_combobox_new(t, "x", 1, &items_ptrs, &items_lens, items_strs.len).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_combobox_set_index(ctrl, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_combobox_bind_index then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_combobox_new(t, "x", 1, &items_ptrs, &items_lens, items_strs.len).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_combobox_bind_index(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_combobox_bind_index rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_combobox_new(t, "x", 1, &items_ptrs, &items_lens, items_strs.len).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_u32_new(other_t, 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_combobox_bind_index(ctrl, sig));
}

test "generated: prism_combobox_unbind_index detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_combobox_new(t, "x", 1, &items_ptrs, &items_lens, items_strs.len).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_combobox_bind_index(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_combobox_unbind_index(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_combobox_on_change registers cleanly" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_combobox_new(t, "x", 1, &items_ptrs, &items_lens, items_strs.len).?;
    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*cabi.PrismControl, _: u32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    };
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_combobox_on_change(ctrl, Impl.cb));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_combobox_set_index(ctrl, 3));
    try testing.expectEqual(@as(u32, 1), hits);
}

test "generated: prism_completionpopup_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const candidates_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var candidates_ptrs: [candidates_strs.len]?[*]const u8 = undefined;
    var candidates_lens: [candidates_strs.len]usize = undefined;
    for (candidates_strs, 0..) |_it, _idx| {
        candidates_ptrs[_idx] = _it.ptr;
        candidates_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_completionpopup_new(t, &candidates_ptrs, &candidates_lens, candidates_strs.len).?;
    _ = ctrl;
}

test "generated: prism_completionpopup_new rejects candidates = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const candidates_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var candidates_ptrs: [candidates_strs.len]?[*]const u8 = undefined;
    var candidates_lens: [candidates_strs.len]usize = undefined;
    for (candidates_strs, 0..) |_it, _idx| {
        candidates_ptrs[_idx] = _it.ptr;
        candidates_lens[_idx] = _it.len;
    }
    _ = &candidates_strs;
    try testing.expect(generated.prism_completionpopup_new(t, null, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_statusbar_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const panes_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var panes_ptrs: [panes_strs.len]?[*]const u8 = undefined;
    var panes_lens: [panes_strs.len]usize = undefined;
    for (panes_strs, 0..) |_it, _idx| {
        panes_ptrs[_idx] = _it.ptr;
        panes_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_statusbar_new(t, &panes_ptrs, &panes_lens, panes_strs.len).?;
    _ = ctrl;
}

test "generated: prism_statusbar_new rejects panes = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const panes_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var panes_ptrs: [panes_strs.len]?[*]const u8 = undefined;
    var panes_lens: [panes_strs.len]usize = undefined;
    for (panes_strs, 0..) |_it, _idx| {
        panes_ptrs[_idx] = _it.ptr;
        panes_lens[_idx] = _it.len;
    }
    _ = &panes_strs;
    try testing.expect(generated.prism_statusbar_new(t, null, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_propertygrid_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const rows_items = [_]generated.PrismPropertyRow{
        .{ .name_ptr = "n0", .name_len = 2, .value_ptr = "v0", .value_len = 2 },
        .{ .name_ptr = "n1", .name_len = 2, .value_ptr = "v1", .value_len = 2 },
    };
    const ctrl = generated.prism_propertygrid_new(t, &rows_items, rows_items.len).?;
    _ = ctrl;
}

test "generated: prism_propertygrid_new rejects rows = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const rows_items = [_]generated.PrismPropertyRow{
        .{ .name_ptr = "n0", .name_len = 2, .value_ptr = "v0", .value_len = 2 },
        .{ .name_ptr = "n1", .name_len = 2, .value_ptr = "v1", .value_len = 2 },
    };
    _ = &rows_items;
    try testing.expect(generated.prism_propertygrid_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_propertygrid_new rejects rows[0].name = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const rows_items = [_]generated.PrismPropertyRow{
        .{ .name_ptr = "n0", .name_len = 2, .value_ptr = "v0", .value_len = 2 },
        .{ .name_ptr = "n1", .name_len = 2, .value_ptr = "v1", .value_len = 2 },
    };
    var rows_bad = rows_items;
    rows_bad[0].name_ptr = null;
    rows_bad[0].name_len = 5;
    _ = &rows_items;
    try testing.expect(generated.prism_propertygrid_new(t, &rows_bad, rows_bad.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_propertygrid_new rejects rows[0].value = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const rows_items = [_]generated.PrismPropertyRow{
        .{ .name_ptr = "n0", .name_len = 2, .value_ptr = "v0", .value_len = 2 },
        .{ .name_ptr = "n1", .name_len = 2, .value_ptr = "v1", .value_len = 2 },
    };
    var rows_bad = rows_items;
    rows_bad[0].value_ptr = null;
    rows_bad[0].value_len = 5;
    _ = &rows_items;
    try testing.expect(generated.prism_propertygrid_new(t, &rows_bad, rows_bad.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_richtext_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const runs_items = [_]generated.PrismRichTextRun{
        .{ .text_ptr = "hi", .text_len = 2, .fg = 0, .bg = 0 },
        .{ .text_ptr = "yo", .text_len = 2, .fg = 1, .bg = 0 },
    };
    const ctrl = generated.prism_richtext_new(t, &runs_items, runs_items.len).?;
    _ = ctrl;
}

test "generated: prism_richtext_new rejects runs = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const runs_items = [_]generated.PrismRichTextRun{
        .{ .text_ptr = "hi", .text_len = 2, .fg = 0, .bg = 0 },
        .{ .text_ptr = "yo", .text_len = 2, .fg = 1, .bg = 0 },
    };
    _ = &runs_items;
    try testing.expect(generated.prism_richtext_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_richtext_new rejects runs[0].text = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const runs_items = [_]generated.PrismRichTextRun{
        .{ .text_ptr = "hi", .text_len = 2, .fg = 0, .bg = 0 },
        .{ .text_ptr = "yo", .text_len = 2, .fg = 1, .bg = 0 },
    };
    var runs_bad = runs_items;
    runs_bad[0].text_ptr = null;
    runs_bad[0].text_len = 5;
    _ = &runs_items;
    try testing.expect(generated.prism_richtext_new(t, &runs_bad, runs_bad.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: richtext's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_richtext_set_wrap(other, 0));
}

test "generated: prism_richtext_set_wrap round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const runs_items = [_]generated.PrismRichTextRun{
        .{ .text_ptr = "hi", .text_len = 2, .fg = 0, .bg = 0 },
        .{ .text_ptr = "yo", .text_len = 2, .fg = 1, .bg = 0 },
    };
    const ctrl = generated.prism_richtext_new(t, &runs_items, runs_items.len).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_richtext_set_wrap(ctrl, 1));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    _ = blen; // a layout flag has no glyph-observable round trip; painted=1 above is the assertion
}

test "generated: prism_tabcontrol_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const pages_c0 = generated.prism_textblock_new(t, "T0", 2).?;
    const pages_c1 = generated.prism_textblock_new(t, "T1", 2).?;
    const pages_c2 = generated.prism_textblock_new(t, "T2", 2).?;
    const pages_c3 = generated.prism_textblock_new(t, "T3", 2).?;
    const pages_items = [_]generated.PrismTabPage{
        .{ .title_ptr = "One", .title_len = 3, .content = pages_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = pages_c1 },
        .{ .title_ptr = "Three", .title_len = 5, .content = pages_c2 },
        .{ .title_ptr = "Four", .title_len = 4, .content = pages_c3 },
    };
    const ctrl = generated.prism_tabcontrol_new(t, &pages_items, pages_items.len).?;
    _ = ctrl;
}

test "generated: prism_tabcontrol_new rejects pages = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const pages_c0 = generated.prism_textblock_new(t, "T0", 2).?;
    const pages_c1 = generated.prism_textblock_new(t, "T1", 2).?;
    const pages_c2 = generated.prism_textblock_new(t, "T2", 2).?;
    const pages_c3 = generated.prism_textblock_new(t, "T3", 2).?;
    const pages_items = [_]generated.PrismTabPage{
        .{ .title_ptr = "One", .title_len = 3, .content = pages_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = pages_c1 },
        .{ .title_ptr = "Three", .title_len = 5, .content = pages_c2 },
        .{ .title_ptr = "Four", .title_len = 4, .content = pages_c3 },
    };
    _ = &pages_items;
    try testing.expect(generated.prism_tabcontrol_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, pages_c0);
    try cabi.checkChild(&tree, pages_c1);
    try cabi.checkChild(&tree, pages_c2);
    try cabi.checkChild(&tree, pages_c3);
}

test "generated: prism_tabcontrol_new rejects pages[0].title = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const pages_c0 = generated.prism_textblock_new(t, "T0", 2).?;
    const pages_c1 = generated.prism_textblock_new(t, "T1", 2).?;
    const pages_c2 = generated.prism_textblock_new(t, "T2", 2).?;
    const pages_c3 = generated.prism_textblock_new(t, "T3", 2).?;
    const pages_items = [_]generated.PrismTabPage{
        .{ .title_ptr = "One", .title_len = 3, .content = pages_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = pages_c1 },
        .{ .title_ptr = "Three", .title_len = 5, .content = pages_c2 },
        .{ .title_ptr = "Four", .title_len = 4, .content = pages_c3 },
    };
    var pages_bad = pages_items;
    pages_bad[0].title_ptr = null;
    pages_bad[0].title_len = 5;
    _ = &pages_items;
    try testing.expect(generated.prism_tabcontrol_new(t, &pages_bad, pages_bad.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, pages_c0);
    try cabi.checkChild(&tree, pages_c1);
    try cabi.checkChild(&tree, pages_c2);
    try cabi.checkChild(&tree, pages_c3);
}

test "generated: tabcontrol's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_tabcontrol_set_selected(other, 0));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_tabcontrol_bind_selected(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_tabcontrol_unbind_selected(other));
}

test "generated: prism_tabcontrol_set_selected round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const pages_c0 = generated.prism_textblock_new(t, "T0", 2).?;
    const pages_c1 = generated.prism_textblock_new(t, "T1", 2).?;
    const pages_c2 = generated.prism_textblock_new(t, "T2", 2).?;
    const pages_c3 = generated.prism_textblock_new(t, "T3", 2).?;
    const pages_items = [_]generated.PrismTabPage{
        .{ .title_ptr = "One", .title_len = 3, .content = pages_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = pages_c1 },
        .{ .title_ptr = "Three", .title_len = 5, .content = pages_c2 },
        .{ .title_ptr = "Four", .title_len = 4, .content = pages_c3 },
    };
    const ctrl = generated.prism_tabcontrol_new(t, &pages_items, pages_items.len).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_tabcontrol_set_selected(ctrl, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_tabcontrol_bind_selected then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const pages_c0 = generated.prism_textblock_new(t, "T0", 2).?;
    const pages_c1 = generated.prism_textblock_new(t, "T1", 2).?;
    const pages_c2 = generated.prism_textblock_new(t, "T2", 2).?;
    const pages_c3 = generated.prism_textblock_new(t, "T3", 2).?;
    const pages_items = [_]generated.PrismTabPage{
        .{ .title_ptr = "One", .title_len = 3, .content = pages_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = pages_c1 },
        .{ .title_ptr = "Three", .title_len = 5, .content = pages_c2 },
        .{ .title_ptr = "Four", .title_len = 4, .content = pages_c3 },
    };
    const ctrl = generated.prism_tabcontrol_new(t, &pages_items, pages_items.len).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_tabcontrol_bind_selected(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the bound field visibly re-rendered
}

test "generated: prism_tabcontrol_bind_selected rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const pages_c0 = generated.prism_textblock_new(t, "T0", 2).?;
    const pages_c1 = generated.prism_textblock_new(t, "T1", 2).?;
    const pages_c2 = generated.prism_textblock_new(t, "T2", 2).?;
    const pages_c3 = generated.prism_textblock_new(t, "T3", 2).?;
    const pages_items = [_]generated.PrismTabPage{
        .{ .title_ptr = "One", .title_len = 3, .content = pages_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = pages_c1 },
        .{ .title_ptr = "Three", .title_len = 5, .content = pages_c2 },
        .{ .title_ptr = "Four", .title_len = 4, .content = pages_c3 },
    };
    const ctrl = generated.prism_tabcontrol_new(t, &pages_items, pages_items.len).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_u32_new(other_t, 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_tabcontrol_bind_selected(ctrl, sig));
}

test "generated: prism_tabcontrol_unbind_selected detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const pages_c0 = generated.prism_textblock_new(t, "T0", 2).?;
    const pages_c1 = generated.prism_textblock_new(t, "T1", 2).?;
    const pages_c2 = generated.prism_textblock_new(t, "T2", 2).?;
    const pages_c3 = generated.prism_textblock_new(t, "T3", 2).?;
    const pages_items = [_]generated.PrismTabPage{
        .{ .title_ptr = "One", .title_len = 3, .content = pages_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = pages_c1 },
        .{ .title_ptr = "Three", .title_len = 5, .content = pages_c2 },
        .{ .title_ptr = "Four", .title_len = 4, .content = pages_c3 },
    };
    const ctrl = generated.prism_tabcontrol_new(t, &pages_items, pages_items.len).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_tabcontrol_bind_selected(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_tabcontrol_unbind_selected(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_grid_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const rows_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const children_c0 = generated.prism_textblock_new(t, "G0", 2).?;
    const children_c1 = generated.prism_textblock_new(t, "G1", 2).?;
    const children_arr = [_]?*cabi.PrismControl{ children_c0, children_c1 };
    const placement_items = [_]generated.PrismGridPos{
        .{ .row = 0, .col = 0 },
        .{ .row = 0, .col = 1 },
    };
    const ctrl = generated.prism_grid_new(t, &cols_items, cols_items.len, &rows_items, rows_items.len, &children_arr, children_arr.len, &placement_items, placement_items.len).?;
    _ = ctrl;
}

test "generated: prism_grid_new rejects cols = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const rows_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const children_c0 = generated.prism_textblock_new(t, "G0", 2).?;
    const children_c1 = generated.prism_textblock_new(t, "G1", 2).?;
    const children_arr = [_]?*cabi.PrismControl{ children_c0, children_c1 };
    const placement_items = [_]generated.PrismGridPos{
        .{ .row = 0, .col = 0 },
        .{ .row = 0, .col = 1 },
    };
    _ = &cols_items;
    _ = &rows_items;
    _ = &children_arr;
    _ = &placement_items;
    try testing.expect(generated.prism_grid_new(t, null, 5, &rows_items, rows_items.len, &children_arr, children_arr.len, &placement_items, placement_items.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, children_c0);
    try cabi.checkChild(&tree, children_c1);
}

test "generated: prism_grid_new rejects rows = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const rows_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const children_c0 = generated.prism_textblock_new(t, "G0", 2).?;
    const children_c1 = generated.prism_textblock_new(t, "G1", 2).?;
    const children_arr = [_]?*cabi.PrismControl{ children_c0, children_c1 };
    const placement_items = [_]generated.PrismGridPos{
        .{ .row = 0, .col = 0 },
        .{ .row = 0, .col = 1 },
    };
    _ = &cols_items;
    _ = &rows_items;
    _ = &children_arr;
    _ = &placement_items;
    try testing.expect(generated.prism_grid_new(t, &cols_items, cols_items.len, null, 5, &children_arr, children_arr.len, &placement_items, placement_items.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, children_c0);
    try cabi.checkChild(&tree, children_c1);
}

test "generated: prism_grid_new rejects children = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const rows_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const children_c0 = generated.prism_textblock_new(t, "G0", 2).?;
    const children_c1 = generated.prism_textblock_new(t, "G1", 2).?;
    const children_arr = [_]?*cabi.PrismControl{ children_c0, children_c1 };
    const placement_items = [_]generated.PrismGridPos{
        .{ .row = 0, .col = 0 },
        .{ .row = 0, .col = 1 },
    };
    _ = &cols_items;
    _ = &rows_items;
    _ = &children_arr;
    _ = &placement_items;
    try testing.expect(generated.prism_grid_new(t, &cols_items, cols_items.len, &rows_items, rows_items.len, null, 5, &placement_items, placement_items.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, children_c0);
    try cabi.checkChild(&tree, children_c1);
}

test "generated: prism_grid_new rejects placement = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const rows_items = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 },
        .{ .kind = 2, .v = 1 },
    };
    const children_c0 = generated.prism_textblock_new(t, "G0", 2).?;
    const children_c1 = generated.prism_textblock_new(t, "G1", 2).?;
    const children_arr = [_]?*cabi.PrismControl{ children_c0, children_c1 };
    const placement_items = [_]generated.PrismGridPos{
        .{ .row = 0, .col = 0 },
        .{ .row = 0, .col = 1 },
    };
    _ = &cols_items;
    _ = &rows_items;
    _ = &children_arr;
    _ = &placement_items;
    try testing.expect(generated.prism_grid_new(t, &cols_items, cols_items.len, &rows_items, rows_items.len, &children_arr, children_arr.len, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, children_c0);
    try cabi.checkChild(&tree, children_c1);
}

test "generated: prism_textinput_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_textinput_new(t).?;
    _ = ctrl;
}

test "generated: prism_textarea_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_textarea_new(t).?;
    _ = ctrl;
}

test "generated: prism_console_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_console_new(t).?;
    _ = ctrl;
}

test "generated: prism_repl_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const ctrl = generated.prism_repl_new(t).?;
    _ = ctrl;
}

test "generated: prism_radiobutton_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const group_sig = cabi.prism_signal_u32_new(t, 1).?;
    const ctrl = generated.prism_radiobutton_new(t, "x", 1, 5, group_sig).?;
    _ = ctrl;
}

test "generated: prism_radiobutton_new rejects label = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const group_sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expect(generated.prism_radiobutton_new(t, null, 5, 5, group_sig) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: radiobutton's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_radiobutton_on_change(other, null));
}

test "generated: prism_radiobutton_on_change registers cleanly" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const group_sig = cabi.prism_signal_u32_new(t, 1).?;
    const ctrl = generated.prism_radiobutton_new(t, "x", 1, 5, group_sig).?;
    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*cabi.PrismControl, _: u32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    };
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_radiobutton_on_change(ctrl, Impl.cb));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_control_set_user(ctrl, &hits));
    _ = &hits; // no matching-kind setter on this control to trigger a real change -- registration-only check
}

test "generated: prism_remotepane_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const caps_caps = [_]u16{ 1, 2 };
    const ctrl = generated.prism_remotepane_new(t, 1, &caps_caps, caps_caps.len).?;
    _ = ctrl;
}

test "generated: prism_remotepane_new rejects caps = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const caps_caps = [_]u16{ 1, 2 };
    _ = &caps_caps;
    try testing.expect(generated.prism_remotepane_new(t, 1, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_scrollviewer_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const child_h = generated.prism_textblock_new(t, "P", 1).?;
    const ctrl = generated.prism_scrollviewer_new(t, child_h).?;
    _ = ctrl;
}

test "generated: prism_accordion_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const sections_c0 = generated.prism_textblock_new(t, "S0", 2).?;
    const sections_c1 = generated.prism_textblock_new(t, "S1", 2).?;
    const sections_items = [_]generated.PrismSectionDesc{
        .{ .title_ptr = "One", .title_len = 3, .content = sections_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = sections_c1 },
    };
    const ctrl = generated.prism_accordion_new(t, &sections_items, sections_items.len, 1).?;
    _ = ctrl;
}

test "generated: prism_accordion_new rejects sections = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const sections_c0 = generated.prism_textblock_new(t, "S0", 2).?;
    const sections_c1 = generated.prism_textblock_new(t, "S1", 2).?;
    const sections_items = [_]generated.PrismSectionDesc{
        .{ .title_ptr = "One", .title_len = 3, .content = sections_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = sections_c1 },
    };
    _ = &sections_items;
    try testing.expect(generated.prism_accordion_new(t, null, 5, 1) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, sections_c0);
    try cabi.checkChild(&tree, sections_c1);
}

test "generated: prism_accordion_new rejects sections[0].title = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const sections_c0 = generated.prism_textblock_new(t, "S0", 2).?;
    const sections_c1 = generated.prism_textblock_new(t, "S1", 2).?;
    const sections_items = [_]generated.PrismSectionDesc{
        .{ .title_ptr = "One", .title_len = 3, .content = sections_c0 },
        .{ .title_ptr = "Two", .title_len = 3, .content = sections_c1 },
    };
    var sections_bad = sections_items;
    sections_bad[0].title_ptr = null;
    sections_bad[0].title_len = 5;
    _ = &sections_items;
    try testing.expect(generated.prism_accordion_new(t, &sections_bad, sections_bad.len, 1) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try cabi.checkChild(&tree, sections_c0);
    try cabi.checkChild(&tree, sections_c1);
}

test "generated: prism_treeview_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const nodes_items = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "aa", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "bb", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "cc", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "dd", .label_len = 2, .depth = 0, .expanded = 0 },
    };
    const ctrl = generated.prism_treeview_new(t, &nodes_items, nodes_items.len).?;
    _ = ctrl;
}

test "generated: prism_treeview_new rejects nodes = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const nodes_items = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "aa", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "bb", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "cc", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "dd", .label_len = 2, .depth = 0, .expanded = 0 },
    };
    _ = &nodes_items;
    try testing.expect(generated.prism_treeview_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_treeview_new rejects nodes[0].label = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const nodes_items = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "aa", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "bb", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "cc", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "dd", .label_len = 2, .depth = 0, .expanded = 0 },
    };
    var nodes_bad = nodes_items;
    nodes_bad[0].label_ptr = null;
    nodes_bad[0].label_len = 5;
    _ = &nodes_items;
    try testing.expect(generated.prism_treeview_new(t, &nodes_bad, nodes_bad.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: treeview's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_treeview_set_cursor(other, 0));
}

test "generated: prism_treeview_set_cursor round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const nodes_items = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "aa", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "bb", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "cc", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "dd", .label_len = 2, .depth = 0, .expanded = 0 },
    };
    const ctrl = generated.prism_treeview_new(t, &nodes_items, nodes_items.len).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    const amask_before = accentMask(t);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_treeview_set_cursor(ctrl, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    _ = blen; // color-only change -- row_text can't see it; the semantic read-back below is the rendered-value check
    const amask_after = accentMask(t);
    try testing.expect(amask_after.count > 0); // the new value is inked in the accent...
    try testing.expect(amask_after.hash != amask_before.hash); // ...and the paint MOVED -- a stale render fails here
    try testing.expectEqual(@as(?usize, 3), try selectedRow(t, ctrl)); // the NEW row is the one marked selected, and no other
}

test "generated: prism_list_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_list_new(t, &items_ptrs, &items_lens, items_strs.len).?;
    _ = ctrl;
}

test "generated: prism_list_new rejects items = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    _ = &items_strs;
    try testing.expect(generated.prism_list_new(t, null, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: list's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_list_bind_selected(other, null));
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_list_unbind_selected(other));
}

test "generated: prism_list_bind_selected then a signal set repaints" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_list_new(t, &items_ptrs, &items_lens, items_strs.len).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_list_bind_selected(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    const amask_before = accentMask(t);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    _ = blen; // this control's bound field recolors without changing any glyph -- row_text can't see it; the semantic read-back below is the rendered-value check
    const amask_after = accentMask(t);
    try testing.expect(amask_after.count > 0); // the new value is inked in the accent...
    try testing.expect(amask_after.hash != amask_before.hash); // ...and the paint MOVED -- a stale render fails here
    try testing.expectEqual(@as(?usize, 3), try selectedRow(t, ctrl)); // the NEW row is the one marked selected, and no other
}

test "generated: prism_list_bind_selected rejects a cross-tree signal" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_list_new(t, &items_ptrs, &items_lens, items_strs.len).?;
    var other_tree = newTree();
    defer other_tree.deinit();
    const other_t = treePtr(&other_tree);
    const sig = cabi.prism_signal_u32_new(other_t, 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_list_bind_selected(ctrl, sig));
}

test "generated: prism_list_unbind_selected detaches the signal (a later set paints nothing)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var items_ptrs: [items_strs.len]?[*]const u8 = undefined;
    var items_lens: [items_strs.len]usize = undefined;
    for (items_strs, 0..) |_it, _idx| {
        items_ptrs[_idx] = _it.ptr;
        items_lens[_idx] = _it.len;
    }
    const ctrl = generated.prism_list_new(t, &items_ptrs, &items_lens, items_strs.len).?;
    const sig = cabi.prism_signal_u32_new(t, 1).?;
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_list_bind_selected(ctrl, sig));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_list_unbind_selected(ctrl));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted)); // the unbind's own repaint
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_signal_u32_set(sig, 3));
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
    var after: [512]u8 = undefined;
    const alen = snapshotRows(t, 12, &after);
    try testing.expect(std.mem.eql(u8, before[0..blen], after[0..alen]));
}

test "generated: prism_tableview_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismTableColumnDesc{
        .{ .title_ptr = "Col", .title_len = 3, .width = 6 },
    };
    const cells_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var cells_ptrs: [cells_strs.len]?[*]const u8 = undefined;
    var cells_lens: [cells_strs.len]usize = undefined;
    for (cells_strs, 0..) |_it, _idx| {
        cells_ptrs[_idx] = _it.ptr;
        cells_lens[_idx] = _it.len;
    }
    const buttons_items = [_]generated.PrismCellButtonDesc{};
    const ctrl = generated.prism_tableview_new(t, &cols_items, cols_items.len, &cells_ptrs, &cells_lens, cells_strs.len, 4, &buttons_items, buttons_items.len).?;
    _ = ctrl;
}

test "generated: prism_tableview_new rejects cols = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismTableColumnDesc{
        .{ .title_ptr = "Col", .title_len = 3, .width = 6 },
    };
    const cells_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var cells_ptrs: [cells_strs.len]?[*]const u8 = undefined;
    var cells_lens: [cells_strs.len]usize = undefined;
    for (cells_strs, 0..) |_it, _idx| {
        cells_ptrs[_idx] = _it.ptr;
        cells_lens[_idx] = _it.len;
    }
    const buttons_items = [_]generated.PrismCellButtonDesc{};
    _ = &cols_items;
    _ = &cells_strs;
    _ = &buttons_items;
    try testing.expect(generated.prism_tableview_new(t, null, 5, &cells_ptrs, &cells_lens, cells_strs.len, 4, &buttons_items, buttons_items.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_tableview_new rejects cols[0].title = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismTableColumnDesc{
        .{ .title_ptr = "Col", .title_len = 3, .width = 6 },
    };
    var cols_bad = cols_items;
    cols_bad[0].title_ptr = null;
    cols_bad[0].title_len = 5;
    const cells_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var cells_ptrs: [cells_strs.len]?[*]const u8 = undefined;
    var cells_lens: [cells_strs.len]usize = undefined;
    for (cells_strs, 0..) |_it, _idx| {
        cells_ptrs[_idx] = _it.ptr;
        cells_lens[_idx] = _it.len;
    }
    const buttons_items = [_]generated.PrismCellButtonDesc{};
    _ = &cols_items;
    _ = &cells_strs;
    _ = &buttons_items;
    try testing.expect(generated.prism_tableview_new(t, &cols_bad, cols_bad.len, &cells_ptrs, &cells_lens, cells_strs.len, 4, &buttons_items, buttons_items.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_tableview_new rejects cells = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismTableColumnDesc{
        .{ .title_ptr = "Col", .title_len = 3, .width = 6 },
    };
    const cells_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var cells_ptrs: [cells_strs.len]?[*]const u8 = undefined;
    var cells_lens: [cells_strs.len]usize = undefined;
    for (cells_strs, 0..) |_it, _idx| {
        cells_ptrs[_idx] = _it.ptr;
        cells_lens[_idx] = _it.len;
    }
    const buttons_items = [_]generated.PrismCellButtonDesc{};
    _ = &cols_items;
    _ = &cells_strs;
    _ = &buttons_items;
    try testing.expect(generated.prism_tableview_new(t, &cols_items, cols_items.len, null, null, 5, 4, &buttons_items, buttons_items.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_tableview_new rejects buttons = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismTableColumnDesc{
        .{ .title_ptr = "Col", .title_len = 3, .width = 6 },
    };
    const cells_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var cells_ptrs: [cells_strs.len]?[*]const u8 = undefined;
    var cells_lens: [cells_strs.len]usize = undefined;
    for (cells_strs, 0..) |_it, _idx| {
        cells_ptrs[_idx] = _it.ptr;
        cells_lens[_idx] = _it.len;
    }
    const buttons_items = [_]generated.PrismCellButtonDesc{};
    _ = &cols_items;
    _ = &cells_strs;
    _ = &buttons_items;
    try testing.expect(generated.prism_tableview_new(t, &cols_items, cols_items.len, &cells_ptrs, &cells_lens, cells_strs.len, 4, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: tableview's typed exports return PRISM_ERR_KIND on a wrong-kind handle" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_tableview_set_row_cursor(other, 0));
}

test "generated: prism_tableview_set_row_cursor round trip (rendered output changes)" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const cols_items = [_]generated.PrismTableColumnDesc{
        .{ .title_ptr = "Col", .title_len = 3, .width = 6 },
    };
    const cells_strs = [_][]const u8{ "aa", "bb", "cc", "dd" };
    var cells_ptrs: [cells_strs.len]?[*]const u8 = undefined;
    var cells_lens: [cells_strs.len]usize = undefined;
    for (cells_strs, 0..) |_it, _idx| {
        cells_ptrs[_idx] = _it.ptr;
        cells_lens[_idx] = _it.len;
    }
    const buttons_items = [_]generated.PrismCellButtonDesc{};
    const ctrl = generated.prism_tableview_new(t, &cols_items, cols_items.len, &cells_ptrs, &cells_lens, cells_strs.len, 4, &buttons_items, buttons_items.len).?;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_layout(t, ctrl, 24, 12));
    var before: [512]u8 = undefined;
    const blen = snapshotRows(t, 12, &before);
    const amask_before = accentMask(t);
    try testing.expectEqual(cabi.PRISM_OK, generated.prism_tableview_set_row_cursor(ctrl, 3));
    var painted: u8 = 0;
    try testing.expectEqual(cabi.PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    _ = blen; // color-only change -- row_text can't see it; the semantic read-back below is the rendered-value check
    const amask_after = accentMask(t);
    try testing.expect(amask_after.count > 0); // the new value is inked in the accent...
    try testing.expect(amask_after.hash != amask_before.hash); // ...and the paint MOVED -- a stale render fails here
    try testing.expectEqual(@as(?usize, 3), try selectedRow(t, ctrl)); // the NEW row is the one marked selected, and no other
}

test "generated: prism_breadcrumb_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const segments_items = [_]generated.PrismSegmentDesc{
        .{ .label_ptr = "home", .label_len = 4, .cap = 0 },
        .{ .label_ptr = "docs", .label_len = 4, .cap = 0 },
    };
    const ctrl = generated.prism_breadcrumb_new(t, &segments_items, segments_items.len).?;
    _ = ctrl;
}

test "generated: prism_breadcrumb_new rejects segments = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const segments_items = [_]generated.PrismSegmentDesc{
        .{ .label_ptr = "home", .label_len = 4, .cap = 0 },
        .{ .label_ptr = "docs", .label_len = 4, .cap = 0 },
    };
    _ = &segments_items;
    try testing.expect(generated.prism_breadcrumb_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_breadcrumb_new rejects segments[0].label = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const segments_items = [_]generated.PrismSegmentDesc{
        .{ .label_ptr = "home", .label_len = 4, .cap = 0 },
        .{ .label_ptr = "docs", .label_len = 4, .cap = 0 },
    };
    var segments_bad = segments_items;
    segments_bad[0].label_ptr = null;
    segments_bad[0].label_len = 5;
    _ = &segments_items;
    try testing.expect(generated.prism_breadcrumb_new(t, &segments_bad, segments_bad.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_contextmenu_new returns non-NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Open", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "open", .id_len = 4 },
        .{ .label_ptr = "Save", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "save", .id_len = 4 },
    };
    const ctrl = generated.prism_contextmenu_new(t, &items_items, items_items.len).?;
    _ = ctrl;
}

test "generated: prism_contextmenu_new rejects items = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Open", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "open", .id_len = 4 },
        .{ .label_ptr = "Save", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "save", .id_len = 4 },
    };
    _ = &items_items;
    try testing.expect(generated.prism_contextmenu_new(t, null, 5) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_contextmenu_new rejects items[0].label = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Open", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "open", .id_len = 4 },
        .{ .label_ptr = "Save", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "save", .id_len = 4 },
    };
    var items_bad = items_items;
    items_bad[0].label_ptr = null;
    items_bad[0].label_len = 5;
    _ = &items_items;
    try testing.expect(generated.prism_contextmenu_new(t, &items_bad, items_bad.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "generated: prism_contextmenu_new rejects items[0].id = (NULL, n > 0) with PRISM_ERR_NULL" {
    var tree = newTree();
    defer tree.deinit();
    const t = treePtr(&tree);
    const items_items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Open", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "open", .id_len = 4 },
        .{ .label_ptr = "Save", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "save", .id_len = 4 },
    };
    var items_bad = items_items;
    items_bad[0].id_ptr = null;
    items_bad[0].id_len = 5;
    _ = &items_items;
    try testing.expect(generated.prism_contextmenu_new(t, &items_bad, items_bad.len) == null);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}
