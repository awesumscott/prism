//! Host-unit tests that call the C ABI's export fns directly as Zig functions. Every export that lives in
//! `generated.zig` is referenced as `generated.<name>`, every one in `cabi.zig` as `cabi.<name>`; a Zig-level
//! caller needs the export marked `pub` (`export` alone only gives C linkage), which the frozen templates and the
//! generator's inline shims carry.
//!
//! Referenced from `cabi.zig`'s `test {}` block so Zig's test collector picks these up. Every test runs under
//! `std.testing.allocator` so a leak fails the test.

const std = @import("std");
const testing = std.testing;
const prism = @import("prism");
const cabi = @import("cabi.zig");
const prism_app = @import("prism_app");
const generated = @import("generated.zig");
const ts = @import("test_support.zig");

const Keystroke = prism.Keystroke;
/// A keystroke in the wire form the C ABI takes.
fn kw(ks: Keystroke) u32 {
    return ks.toWire();
}

const PrismControl = cabi.PrismControl;
const PrismTree = cabi.PrismTree;
const PrismSignal = cabi.PrismSignal;
const PRISM_OK = cabi.PRISM_OK;
const PRISM_ERR_NULL = cabi.PRISM_ERR_NULL;
const PRISM_ERR_KIND = cabi.PRISM_ERR_KIND;
const PRISM_ERR_ARG = cabi.PRISM_ERR_ARG;
const PRISM_ERR_FULL = cabi.PRISM_ERR_FULL;
const PRISM_ERR_STATE = cabi.PRISM_ERR_STATE;
const PRISM_ERR_DENIED = cabi.PRISM_ERR_DENIED;
const PRISM_ERR_NOT_FOUND = cabi.PRISM_ERR_NOT_FOUND;
const PRISM_ERR_TOO_SMALL = cabi.PRISM_ERR_TOO_SMALL;
const PRISM_SEM_FLAG_BAD_ID = cabi.PRISM_SEM_FLAG_BAD_ID;

test "cabi: layout renders a Border(StackPanel(TextBlock bound to signal, Button)) tree" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const sig = cabi.prism_signal_str_new(t, "hi", 2).?;
    const tb = generated.prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_bind_text(tb, sig));
    const btn = generated.prism_button_new(t, "OK", 2).?;
    const kids = [_]?*PrismControl{ tb, btn };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;
    const border = generated.prism_border_new(t, panel).?;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, border, 40, 6));
    try testing.expect(try ts.rowsContain(t, 6, "hi"));
    try testing.expect(try ts.rowsContain(t, 6, "OK"));
}

var g_click_sig: ?*PrismSignal = null;
fn testOnClick(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    _ = cabi.prism_signal_str_set(g_click_sig, "clicked", 7);
}

test "cabi: a button callback sets a bound str signal; tree_frame reflects it" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const sig = cabi.prism_signal_str_new(t, "before", 6).?;
    g_click_sig = sig;
    defer g_click_sig = null;
    const tb = generated.prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_bind_text(tb, sig));
    const btn = generated.prism_button_new(t, "Go", 2).?;
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(btn, testOnClick));
    const kids = [_]?*PrismControl{ tb, btn };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, panel, 40, 4));
    try testing.expect(try ts.rowsContain(t, 4, "before"));

    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(btn, @backingInt(prism.Verb.invoke), null, 0));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expect(try ts.rowsContain(t, 4, "clicked"));
    try testing.expect(!try ts.rowsContain(t, 4, "before"));
}

test "cabi: frame after a signal set of LONGER text renders the whole new text" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const sig = cabi.prism_signal_str_new(t, "idle", 4).?;
    const tb = generated.prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_bind_text(tb, sig));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 20, 1));
    try testing.expect(try ts.rowsContain(t, 1, "idle"));

    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_set(sig, "saved (verb invoke)", 19));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expect(try ts.rowsContain(t, 1, "saved (verb invoke)"));
}

test "cabi: set_text aliasing its own get_text output is safe (shrink)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_text(tb, "hello world", 11)); // now backed by str_buf

    var ptr: ?[*]const u8 = null;
    var len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_get_text(tb, &ptr, &len));
    try testing.expectEqual(@as(usize, 11), len);

    try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_text(tb, ptr, 5)); // ptr ALIASES str_buf itself
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_get_text(tb, &ptr, &len));
    try testing.expectEqual(@as(usize, 5), len);
    try testing.expect(std.mem.eql(u8, ptr.?[0..len], "hello"));
}

test "cabi: get_text's empty result has a NULL ptr, unbound AND through a bound signal" {
    // RULED 2026-09-11 (01M1TT636): prism_textblock_get_text now follows the uniform (NULL, 0) rule
    // every other OUT string in this ABI already follows (prism_textinput_get_text/
    // prism_textarea_get_text, 01M1T5HZV item 5) instead of the frozen slice-1 exception the header
    // preamble used to carve out by name. This test FAILS against the pre-fix body (`op.* = txt.ptr;`
    // unconditionally), which returned a non-NULL pointer into the arena/signal buffer for a
    // zero-length string on both paths below.
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    // Unbound: constructed with an empty label. `ptr`/`len` start at a NON-NULL/non-zero sentinel
    // (01M28KC9J NIT) -- seeding them `null`/`0` before asserting `ptr == null`/`len == 0` would pass
    // vacuously against an export that never writes `op.*`/`ol.*` at all; a sentinel proves the export
    // actually WROTE the NULL/0, not merely that the test's own initial value survived untouched.
    const tb = generated.prism_textblock_new(t, "", 0).?;
    var ptr: ?[*]const u8 = @ptrFromInt(0xdead);
    var len: usize = 0xdead;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_get_text(tb, &ptr, &len));
    try testing.expectEqual(@as(usize, 0), len);
    try testing.expect(ptr == null);

    // Bound to a signal whose current value is ALSO empty -- get_text reads THROUGH the signal
    // (c-abi.md §3), so the rule must hold for the signal's buffer too, not just the arena label.
    const sig = cabi.prism_signal_str_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_bind_text(tb, sig));
    ptr = @ptrFromInt(0xdead);
    len = 0xdead;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_get_text(tb, &ptr, &len));
    try testing.expectEqual(@as(usize, 0), len);
    try testing.expect(ptr == null);

    // A non-empty bound value stays non-NULL -- the rule is about len == 0 only, never a blanket policy.
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_set(sig, "hi", 2));
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_get_text(tb, &ptr, &len));
    try testing.expectEqual(@as(usize, 2), len);
    try testing.expect(ptr != null);
    try testing.expect(std.mem.eql(u8, ptr.?[0..len], "hi"));
}

var g_invoke_hits: u32 = 0;
fn countingCb(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_invoke_hits += 1;
}

test "cabi: invoke enforces cap gating (DENIED) and reports a missing verb (NOT_FOUND)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "S", 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(btn, @backingInt(prism.Verb.invoke), 7, countingCb));

    g_invoke_hits = 0;
    try testing.expectEqual(PRISM_ERR_DENIED, cabi.prism_control_invoke(btn, @backingInt(prism.Verb.invoke), null, 0));
    try testing.expectEqual(@as(u32, 0), g_invoke_hits);

    var caps = [_]u16{7};
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(btn, @backingInt(prism.Verb.invoke), &caps, 1));
    try testing.expectEqual(@as(u32, 1), g_invoke_hits);

    try testing.expectEqual(PRISM_ERR_NOT_FOUND, cabi.prism_control_invoke(btn, @backingInt(prism.Verb.toggle), null, 0));
}

test "cabi: a DISABLED control refuses invoke (STATE); a verb registered with a NULL callback stays a discoverable, runnable-by-cap no-op (OK)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "S", 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(btn, @backingInt(prism.Verb.invoke), 0, countingCb));
    g_invoke_hits = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(btn, @backingInt(prism.Verb.invoke), null, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_state(btn, 0x01)); // PRISM_STATE_DISABLED
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_control_invoke(btn, @backingInt(prism.Verb.invoke), null, 0));
    try testing.expectEqual(@as(u32, 1), g_invoke_hits); // the disabled invoke ran nothing
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_state(btn, 0));

    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(btn, @backingInt(prism.Verb.toggle), 0, null));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(btn, @backingInt(prism.Verb.toggle), null, 0));
}

test "cabi: invoke_caps lets Enter fire a cap-gated action; without it Enter is a silent no-op" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "S", 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(btn, @backingInt(prism.Verb.invoke), 5, countingCb));
    var items = [_]?*PrismControl{btn};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));

    g_invoke_hits = 0;
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed)); // no invoke_caps yet ⇒ Denied, swallowed
    try testing.expectEqual(@as(u8, 1), consumed); // Button.onKeystroke consumes Enter regardless of the cap outcome
    try testing.expectEqual(@as(u32, 0), g_invoke_hits);

    var caps = [_]u16{5};
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(btn, &caps, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u32, 1), g_invoke_hits);
}

test "cabi: re-registering a Checkbox's built-in .toggle verb is PRISM_ERR_ARG; invoke still flips it" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const cb = generated.prism_checkbox_new(t, "opt", 3, 0).?;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_add_action(cb, @backingInt(prism.Verb.toggle), 0, countingCb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(cb, @backingInt(prism.Verb.toggle), null, 0));
    var out: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_checkbox_get_checked(cb, &out));
    try testing.expectEqual(@as(u8, 1), out);
}

test "cabi: a wrong-kind handle returns PRISM_ERR_KIND" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "x", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textblock_set_text(btn, "y", 1));

    const tb = generated.prism_textblock_new(t, "", 0).?;
    const usig = cabi.prism_signal_u8_new(t, 0).?; // bool removed from the signal set ⇒ u8 exercises the same KIND path
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textblock_bind_text(tb, usig));
}

test "cabi: BUG-1 -- every frozen bind rejects a signal from a DIFFERENT tree, and vice versa" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    var other = ts.tree();
    defer other.deinit();
    const ot = ts.treePtr(&other);

    // A signal from `other` bound to a control on `t`.
    const tb = generated.prism_textblock_new(t, "", 0).?;
    const other_str_sig = cabi.prism_signal_str_new(ot, "", 0).?;
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textblock_bind_text(tb, other_str_sig));

    const ti = generated.prism_textinput_new(t).?;
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textinput_bind_output(ti, other_str_sig));

    const ta = generated.prism_textarea_new(t).?;
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textarea_bind_output(ta, other_str_sig));

    const rp = generated.prism_repl_new(t).?;
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_repl_bind_output(rp, other_str_sig));

    const lst = generated.prism_list_new(t, null, null, 0).?;
    const other_u32_sig = cabi.prism_signal_u32_new(ot, 0).?;
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_list_bind_selected(lst, other_u32_sig));

    // The REVERSE direction: a signal from `t` bound to a control on `other`.
    const tb2 = generated.prism_textblock_new(ot, "", 0).?;
    const t_str_sig = cabi.prism_signal_str_new(t, "", 0).?;
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textblock_bind_text(tb2, t_str_sig));

    // RadioButton binds its group signal at CONSTRUCTION, not a separate bind_ call.
    const t_u32_sig = cabi.prism_signal_u32_new(t, 0).?;
    try testing.expect(generated.prism_radiobutton_new(ot, "R", 1, 0, t_u32_sig) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(ot));
}

test "cabi: row_text TOO_SMALL contract; PRISM_ERR_STATE before the first layout" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "hello", 5).?;

    var buf: [2]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_row_text(t, 0, &buf, buf.len, &out_len));

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 10, 1));
    try testing.expectEqual(PRISM_ERR_TOO_SMALL, cabi.prism_tree_row_text(t, 0, &buf, buf.len, &out_len));
    try testing.expectEqual(@as(usize, 10), out_len); // the full 10-cell row is needed
}

var g_enter_hits: u32 = 0;
fn onEnterCb(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_enter_hits += 1;
}

test "cabi: tree_key Tab cycles focus; Enter invokes the focused button" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const b1 = generated.prism_button_new(t, "A", 1).?;
    const b2 = generated.prism_button_new(t, "B", 1).?;
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(b2, onEnterCb));
    var items = [_]?*PrismControl{ b1, b2 };
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 2));

    g_enter_hits = 0;
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.tab)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_enter_hits);
}

test "cabi: set_focus called again unlights the previous ring (exactly one control ends up focused)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const b1 = generated.prism_button_new(t, "A", 1).?;
    const b2 = generated.prism_button_new(t, "B", 1).?;
    var items = [_]?*PrismControl{ b1, b2 };
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 2));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.tab)), &consumed)); // focus moves to b2

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 2)); // re-set ⇒ FocusRing.replace unlights b2, focuses b1

    const kids = [_]?*PrismControl{ b1, b2 };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;
    var buf: [256]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, panel, null, 0, &buf, buf.len, &out_len));
    var rd = prism.SemWireReader.init(buf[0..out_len]);
    var focused_count: u32 = 0;
    while (rd.next()) |e| {
        if (e.kind == .open and e.state.focused) focused_count += 1;
    }
    try testing.expectEqual(@as(u32, 1), focused_count);
}

test "cabi: semantic projection round-trips through SemWireReader and redacts by cap" {
    // BUG-6 (cabi review 01M1SQ5S3P): the ORIGINAL (5d4c09f9) version of this test never set
    // `secret_tb`'s NAME — only its display text — so `e.name` could never equal "secret" and
    // `!saw_secret` passed VACUOUSLY (true whether or not redaction worked). Fixed per the review's own
    // note: `set_name` the fixture (TextBlock.init sets `.text`, not `.control.name` — unlike Button,
    // which sets `.name = label` at construction, cf. `src/controls/button.zig`), and add the POSITIVE
    // holder-cap pair (same query, cap 9 HELD ⇒ the node DOES appear) so the negative half is proven to
    // depend on the cap, not on some other reason the name never surfaces.
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "Run", 3).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_role(btn, @backingInt(prism.Role.button)));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_id(btn, "run", 3));
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(btn, countingCb));

    const secret_tb = generated.prism_textblock_new(t, "secret", 6).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_name(secret_tb, "secret", 6)); // BUG-6 fix
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_observe_cap(secret_tb, 9, 0)); // no tombstone ⇒ silence

    const kids = [_]?*PrismControl{ btn, secret_tb };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;

    var buf: [512]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, panel, null, 0, &buf, buf.len, &out_len));

    var rd = prism.SemWireReader.init(buf[0..out_len]);
    var saw_button_invoke = false;
    var saw_secret = false;
    while (rd.next()) |e| {
        if (e.kind == .open and std.mem.eql(u8, e.name, "Run")) {
            for (e.verbs) |v| {
                if (v == .invoke) saw_button_invoke = true;
            }
        }
        if (std.mem.eql(u8, e.name, "secret")) saw_secret = true;
    }
    try testing.expect(saw_button_invoke);
    try testing.expect(!saw_secret); // the cap-9 node never entered the projection at all, without the cap

    // BUG-6's positive pair: the SAME query WITH cap 9 held must surface it — proves the negative
    // above is the CAP gate, not a naming accident (e.g. a typo'd node.name that could never match).
    var caps = [_]u16{9};
    var out_len2: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, panel, &caps, 1, &buf, buf.len, &out_len2));
    var rd2 = prism.SemWireReader.init(buf[0..out_len2]);
    var saw_secret_with_cap = false;
    while (rd2.next()) |e| {
        if (std.mem.eql(u8, e.name, "secret")) saw_secret_with_cap = true;
    }
    try testing.expect(saw_secret_with_cap);
}

test "cabi: an action-bearing node without an id withholds its verbs and flags BAD_ID" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "NoId", 4).?;
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(btn, countingCb)); // action-bearing, no set_id call

    var buf: [256]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, btn, null, 0, &buf, buf.len, &out_len));
    try testing.expect(out_len >= 1);
    try testing.expect((buf[0] & PRISM_SEM_FLAG_BAD_ID) != 0);

    var rd = prism.SemWireReader.init(buf[0..out_len]);
    var verb_count: usize = 0;
    while (rd.next()) |e| {
        if (e.kind == .open) verb_count += e.verbs.len;
    }
    try testing.expectEqual(@as(usize, 0), verb_count);
}

test "cabi: prism_control_set_state sets sem_state bits, reflected in the semantic projection" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "note", 4).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_state(tb, 0x02 | 0x04)); // CHECKED | SELECTED

    var buf: [128]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, tb, null, 0, &buf, buf.len, &out_len));
    var rd = prism.SemWireReader.init(buf[0..out_len]);
    const e = rd.next().?;
    try testing.expect(e.state.tree.checked);
    try testing.expect(e.state.tree.selected);
    try testing.expect(!e.state.tree.hovered);
    try testing.expect(!e.state.tree.disabled);
}

var g_change_hits: u32 = 0;
fn onChangeCb(_: ?*PrismControl, _: u8, _: ?*anyopaque) callconv(.c) void {
    g_change_hits += 1;
}

test "cabi: checkbox on_change fires once per real change, not on a no-op" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const cb = generated.prism_checkbox_new(t, "opt", 3, 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_checkbox_on_change(cb, onChangeCb));

    g_change_hits = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_checkbox_set_checked(cb, 0)); // already false ⇒ no-op
    try testing.expectEqual(@as(u32, 0), g_change_hits);
    try testing.expectEqual(PRISM_OK, generated.prism_checkbox_set_checked(cb, 1)); // a real change
    try testing.expectEqual(@as(u32, 1), g_change_hits);

    var out: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_checkbox_get_checked(cb, &out));
    try testing.expectEqual(@as(u8, 1), out);
}

test "cabi: stackpanel_new refuses a child already parented (returns NULL, sets last_error ARG)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    var kids1 = [_]?*PrismControl{tb};
    const p1 = generated.prism_stackpanel_new(t, 0, &kids1, 1);
    try testing.expect(p1 != null);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_last_error(t));

    var kids2 = [_]?*PrismControl{tb}; // already parented under p1
    const p2 = generated.prism_stackpanel_new(t, 0, &kids2, 1);
    try testing.expect(p2 == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "cabi: the 17th bind on one signal returns PRISM_ERR_FULL" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const sig = cabi.prism_signal_str_new(t, "x", 1).?;
    var tbs: [17]?*PrismControl = undefined;
    var i: usize = 0;
    while (i < 16) : (i += 1) {
        tbs[i] = generated.prism_textblock_new(t, "", 0).?;
        try testing.expectEqual(PRISM_OK, generated.prism_textblock_bind_text(tbs[i].?, sig));
    }
    tbs[16] = generated.prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_ERR_FULL, generated.prism_textblock_bind_text(tbs[16].?, sig));
}

test "cabi: prism_tree_run rejects a mismatched PrismRunOptions.struct_size" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    const opts = cabi.PrismRunOptions{
        .struct_size = 4, // deliberately wrong
        .mode = @backingInt(cabi.RunModeTag.terminal),
        .width = 0,
        .height = 0,
        .raw_arrows = 0,
        .quit_keys_ptr = null,
        .quit_keys_len = 0,
        .title_ptr = null,
        .title_len = 0,
        .on_tick = null,
        .tick_user = null,
    };
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_run(t, tb, &opts));
}

test "cabi: destroy refuses (PRISM_ERR_STATE, frees nothing) while a callback is in flight" {
    // Heap-allocated (unlike every other test's stack `Tree`): `prism_tree_destroy` itself calls
    // `alloc.destroy(tree)`, which requires a pointer `alloc.create` actually produced.
    const tree = testing.allocator.create(cabi.Tree) catch unreachable;
    tree.* = cabi.Tree.initWith(testing.allocator);
    const t = ts.treePtr(tree);
    const btn = generated.prism_button_new(t, "S", 1).?;
    const Impl = struct {
        fn cb(c: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
            const node = cabi.nodeOf(c).?;
            // Attempting destroy/run FROM inside a callback must be refused, not honored.
            testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_destroy(ts.treePtr(node.tree))) catch unreachable;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(btn, Impl.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(btn, @backingInt(prism.Verb.invoke), null, 0));
    // The callback returned (in_callback back to 0) ⇒ destroy now succeeds normally.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_destroy(t));
}

test "cabi: stackpanel_new refuses a child from another tree" {
    var tree_a = ts.tree();
    defer tree_a.deinit();
    var tree_b = ts.tree();
    defer tree_b.deinit();
    const ta = ts.treePtr(&tree_a);
    const tb_ = ts.treePtr(&tree_b);
    const foreign = generated.prism_textblock_new(tb_, "x", 1).?;
    var kids = [_]?*PrismControl{foreign};
    const p = generated.prism_stackpanel_new(ta, 0, &kids, 1);
    try testing.expect(p == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(ta));
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── one test per fix of the review's bug list ───────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

test "cabi: BUG-1 -- an equal-LENGTH, different-content str signal set twice reads back correctly (was a UAF)" {
    // `prism_signal_str_set` used to re-point `str_buf` via `replaceBuf` (freeing the OLD allocation) and then call
    // `Signal.set`, whose own `contentEql` read the freed buffer. The export now bypasses `Signal.set`'s compare once its
    // own pre-free compare has proven the bytes differ. This test exercises that exact call but is not a discriminating
    // revert-check: the freed slot holds either its old bytes or 0x55 fill, and neither equals the new bytes, so
    // reverting to `sig.set(node.str_buf.items)` still passes.
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const sig = cabi.prism_signal_str_new(t, "ab", 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_set(sig, "cd", 2)); // same length, different bytes
    var ptr: ?[*]const u8 = null;
    var len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &ptr, &len));
    try testing.expectEqual(@as(usize, 2), len);
    try testing.expect(std.mem.eql(u8, ptr.?[0..len], "cd")); // NOT "ab", NOT poison bytes
    // Do it again -- twice in a row is the shape that actually flushed out the bug during red-team.
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_set(sig, "ef", 2));
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &ptr, &len));
    try testing.expect(std.mem.eql(u8, ptr.?[0..len], "ef"));
}

test "cabi: BUG-2/5 -- set_focus refuses PRISM_ERR_STATE while the tree is (simulated) running, and set_focus/tree_key share ONE ring" {
    // The run loop itself needs a real TTY (prism_c.h's own contract), so this tests the seam the fix
    // actually exposes: `tree.running` gates `prism_tree_set_focus` (defense in depth against a re-set
    // from inside a callback), and `prism_tree_set_focus`/`prism_tree_key` operate on the SAME
    // `tree.ring` field `prism_tree_run` shares with `runRoot` (`.ring = &tree.ring` in cabi.zig) --
    // before the fix, `prism_tree_run` built a SECOND, independent `FocusRing` from `focus_items`.
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const b1 = generated.prism_button_new(t, "A", 1).?;
    const b2 = generated.prism_button_new(t, "B", 1).?;
    var items = [_]?*PrismControl{ b1, b2 };
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 2));
    // The ring `prism_tree_key` drives IS `tree.ring` -- move it with Tab and read the change back
    // through the SAME field a real `prism_tree_run` call would share (`&tree.ring`), not a copy.
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.tab)), &consumed));
    try testing.expect(consumed == 1);
    try testing.expect(tree.ring.items.ptr == tree.focus_items.ptr); // one ring, one backing array

    tree.running = true; // simulate "mid-run" without a TTY
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_set_focus(t, &items, 2));
    tree.running = false;
}

test "cabi: BUG-3 -- a bind issued AFTER the first layout still repaints on the very next frame (was stale until an unrelated change)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "static", 6).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 20, 1));
    try testing.expect(try ts.rowsContain(t, 1, "static"));

    const sig = cabi.prism_signal_str_new(t, "bound-val", 9).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_bind_text(tb, sig)); // bind AFTER layout
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted); // must repaint from the bind alone -- nothing else changed
    try testing.expect(try ts.rowsContain(t, 1, "bound-val"));
    try testing.expect(!try ts.rowsContain(t, 1, "static"));
}

test "cabi: BUG-3 -- an unbind issued AFTER layout also repaints, falling back to the local text" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "local", 5).?;
    const sig = cabi.prism_signal_str_new(t, "boundtext", 9).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_bind_text(tb, sig));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 20, 1));
    try testing.expect(try ts.rowsContain(t, 1, "boundtext"));

    try testing.expectEqual(PRISM_OK, generated.prism_textblock_unbind_text(tb)); // unbind AFTER layout
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expect(try ts.rowsContain(t, 1, "local"));
    try testing.expect(!try ts.rowsContain(t, 1, "boundtext"));
}

test "cabi: runStatusOf (an exhaustive switch over RunError, checked at compile time); unsupported and no window are UNSUPPORTED, out of memory is OOM, the rest IO (01M970B91)" {
    try testing.expectEqual(cabi.PRISM_ERR_UNSUPPORTED, cabi.runStatusOf(error.Unsupported));
    try testing.expectEqual(cabi.PRISM_ERR_UNSUPPORTED, cabi.runStatusOf(error.NoWindowSystem));
    try testing.expectEqual(cabi.PRISM_ERR_IO, cabi.runStatusOf(error.GraphicsUnavailable));
    try testing.expectEqual(cabi.PRISM_ERR_IO, cabi.runStatusOf(error.Overflow));
    try testing.expectEqual(cabi.PRISM_ERR_IO, cabi.runStatusOf(error.NotATerminal));
    try testing.expectEqual(cabi.PRISM_ERR_OOM, cabi.runStatusOf(error.OutOfMemory)); // an allocation failure is OOM, not a backend I/O failure (review b10 F3)
}

test "cabi: BUG-4 + struct_size positive pair -- native mode on non-Windows is PRISM_ERR_UNSUPPORTED, never ERR_IO or ERR_ARG" {
    if (@import("builtin").target.os.tag == .windows) return error.SkipZigTest; // this assertion is host-OS-specific
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    const opts = cabi.PrismRunOptions{
        .struct_size = @sizeOf(cabi.PrismRunOptions), // CORRECT this time -- the positive pair for the
        // existing "rejects a mismatched struct_size" test above: a correct size must reach PAST the
        // ARG check into the mode dispatch, landing on UNSUPPORTED (native, non-Windows), not IO.
        .mode = @backingInt(cabi.RunModeTag.native),
        .width = 10,
        .height = 10,
        .raw_arrows = 0,
        .quit_keys_ptr = null,
        .quit_keys_len = 0,
        .title_ptr = null,
        .title_len = 0,
        .on_tick = null,
        .tick_user = null,
    };
    const result = cabi.prism_tree_run(t, tb, &opts);
    try testing.expectEqual(cabi.PRISM_ERR_UNSUPPORTED, result);
    try testing.expect(result != PRISM_ERR_ARG);
    try testing.expect(result != cabi.PRISM_ERR_IO);
}

test "cabi: R1 -- row_text refuses PRISM_ERR_NULL for a NULL buf with cap > 0" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 10, 1));
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_row_text(t, 0, null, 5, &out_len));
}

test "cabi: R5 -- set_text on a BOUND TextBlock returns PRISM_ERR_STATE (was silently shadowed by the signal)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    const sig = cabi.prism_signal_str_new(t, "y", 1).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_bind_text(tb, sig));
    try testing.expectEqual(PRISM_ERR_STATE, generated.prism_textblock_set_text(tb, "z", 1));
}

test "cabi: NIT -- tree_key Tab on an empty focus ring reports consumed=0" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    var consumed: u8 = 1; // pre-set nonzero so a bug that leaves it untouched can't false-pass
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.tab)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
}

test "cabi: prism_tree_key offers an arrow to the focused control only; a decline is 0 and moves no focus (01M9VBGEE)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const a = generated.prism_button_new(t, "A", 1).?;
    const ptrs = [_]?[*]const u8{ "r0", "r1" };
    const lens = [_]usize{ 2, 2 };
    const list = generated.prism_list_new(t, &ptrs, &lens, 2).?;
    const b = generated.prism_button_new(t, "B", 1).?;
    const field = generated.prism_textinput_new(t).?;
    var items = [_]?*PrismControl{ a, list, b, field };
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 4));
    const ca = cabi.nodeOf(a).?.control();
    const cl = cabi.nodeOf(list).?.control();
    const cb = cabi.nodeOf(b).?.control();
    const cf = cabi.nodeOf(field).?.control();
    var consumed: u8 = 1;

    // A Button declines every arrow: 0, and focus stays.
    try testing.expect(ca.focused);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.arrow_down)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
    try testing.expect(ca.focused and !cl.focused);
    // Tab moves to the List (the twin: the ring can move). The List keeps Down (cursor 0 -> 1), and at its last row
    // keeps it still: focus stays.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.tab)), &consumed));
    try testing.expect(cl.focused);
    consumed = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.arrow_down)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    consumed = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.arrow_down)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expect(cl.focused); // the edge keeps the arrow
    // The List declines Right: 0, focus stays on the List.
    consumed = 1;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.arrow_right)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
    try testing.expect(cl.focused and !cb.focused);
    // A single-line TextInput keeps Left at the caret's edge and declines Up (0, focus stays).
    try testing.expect(tree.ring.focus(cf));
    try testing.expect(cf.focused);
    consumed = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.arrow_left)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    consumed = 1;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.arrow_up)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
    try testing.expect(cf.focused);
}

test "cabi: prism_tree_key answers 0 for an arrow on an empty ring (nothing focused to offer it to)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    var consumed: u8 = 1;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.arrow_down)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
}

test "cabi: prism_tree_run hands PrismRunOptions.raw_arrows to the loop through the tree (01M8Y1HC6)" {
    if (@import("builtin").target.os.tag == .windows) return error.SkipZigTest; // native mode is reachable there
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    var opts = cabi.PrismRunOptions{
        .struct_size = @sizeOf(cabi.PrismRunOptions),
        .mode = @backingInt(cabi.RunModeTag.native), // refused as UNSUPPORTED off Windows, after the options were read
        .width = 10,
        .height = 10,
        .raw_arrows = 1,
        .quit_keys_ptr = null,
        .quit_keys_len = 0,
        .title_ptr = null,
        .title_len = 0,
        .on_tick = null,
        .tick_user = null,
    };
    try testing.expectEqual(cabi.PRISM_ERR_UNSUPPORTED, cabi.prism_tree_run(t, tb, &opts));
    try testing.expect(tree.raw_arrows);
    opts.raw_arrows = 0;
    try testing.expectEqual(cabi.PRISM_ERR_UNSUPPORTED, cabi.prism_tree_run(t, tb, &opts));
    try testing.expect(!tree.raw_arrows);
}

test "cabi: prism_tree_run's loop options carry raw_arrows to run_app, both ways (01M8Y1HC6)" {
    var tree = ts.tree();
    defer tree.deinit();
    const opts = std.mem.zeroInit(cabi.PrismRunOptions, .{ .struct_size = @sizeOf(cabi.PrismRunOptions) });
    tree.raw_arrows = true;
    try testing.expect(cabi.runOptionsOf(&tree, .terminal, &opts, "", &.{}).raw_arrows);
    tree.raw_arrows = false;
    try testing.expect(!cabi.runOptionsOf(&tree, .terminal, &opts, "", &.{}).raw_arrows);
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

test "cabi: prism_tree_run PRISM_MODE_WINDOW is UNSUPPORTED unless the library has the desktop window, and then needs a size (01M8XMCPN, c-abi.md 9i)" {
    const builtin = @import("builtin");
    // A real window is the drivers' to prove (scripts/desktop-drive.sh on Windows, desktop-verify-x11 on Linux); here every
    // answer that opens none. On Linux that takes an empty DISPLAY (as good as unset to wgz): no X server, so UNSUPPORTED.
    const linux_x11 = builtin.target.os.tag == .linux and !builtin.target.abi.isAndroid();
    if (prism_app.has_desktop_window and builtin.target.os.tag == .windows) return error.SkipZigTest;
    const saved_display: ?[:0]u8 = if (comptime linux_x11 and prism_app.has_desktop_window) blk: {
        const d = std.c.getenv("DISPLAY") orelse break :blk null;
        break :blk try testing.allocator.dupeSentinel(u8, std.mem.span(d), 0);
    } else null;
    defer if (saved_display) |d| testing.allocator.free(d);
    if (comptime linux_x11 and prism_app.has_desktop_window) _ = setenv("DISPLAY", "", 1);
    defer if (comptime linux_x11 and prism_app.has_desktop_window) {
        // Put back what was there: the saved value, or no variable at all if it was unset.
        if (saved_display) |d| _ = setenv("DISPLAY", d.ptr, 1) else _ = unsetenv("DISPLAY");
    };
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    var opts = std.mem.zeroInit(cabi.PrismRunOptions, .{ .struct_size = @sizeOf(cabi.PrismRunOptions), .mode = @backingInt(cabi.RunModeTag.window), .width = 10, .height = 3 });
    // No desktop host built in, or one with no window on this target (`error.NoWindowSystem`): refused, not a summary, not IO.
    try testing.expectEqual(cabi.PRISM_ERR_UNSUPPORTED, cabi.prism_tree_run(t, tb, &opts));
    if (prism_app.has_desktop_window) {
        opts.width = 0; // a window needs its size, as native does
        try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_run(t, tb, &opts));
    }
}

test "cabi: prism_tree_run's loop options leave window_sink null, so PRISM_MODE_WINDOW is the interactive window (01M8XMCPN)" {
    var tree = ts.tree();
    defer tree.deinit();
    const opts = std.mem.zeroInit(cabi.PrismRunOptions, .{ .struct_size = @sizeOf(cabi.PrismRunOptions) });
    try testing.expect(cabi.runOptionsOf(&tree, .window, &opts, "", &.{}).window_sink == null);
}

test "cabi: frame reports painted=0 on an already-clean tree (second frame, nothing changed)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 10, 1)); // first frame paints
    var painted: u8 = 1; // pre-set nonzero
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── exports that had no Zig test ──────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

test "cabi: prism_abi_version packs major/minor as documented" {
    const v = cabi.prism_abi_version();
    try testing.expectEqual((cabi.PRISM_ABI_MAJOR << 16) | cabi.PRISM_ABI_MINOR, v);
}

test "cabi: prism_tree_new/prism_tree_destroy round trip via the hosted allocator" {
    const t = cabi.prism_tree_new();
    try testing.expect(t != null);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_destroy(t));
}

test "cabi: prism_control_set_user/get_user round trip" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    var marker: u32 = 42;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(tb, &marker));
    var out: ?*anyopaque = null;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_get_user(tb, &out));
    try testing.expectEqual(@as(?*anyopaque, &marker), out);
}

test "cabi: prism_control_rect reports the laid-out rect" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "hi", 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 10, 1));
    var x: u16 = 0;
    var y: u16 = 0;
    var w: u16 = 0;
    var h: u16 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_rect(tb, &x, &y, &w, &h));
    try testing.expectEqual(@as(u16, 0), x);
    try testing.expectEqual(@as(u16, 0), y);
    try testing.expectEqual(@as(u16, 10), w);
    try testing.expectEqual(@as(u16, 1), h);
}

test "cabi: wire colour byte 0 (default) is the unset override (null); a RichText run's 0 likewise" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    const ctl = cabi.nodeOf(tb).?.control();
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_fg(tb, @backingInt(prism.Color.red)));
    try testing.expectEqual(@as(?prism.Color, .red), ctl.style.fg);
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_fg(tb, 0));
    try testing.expectEqual(@as(?prism.Color, null), ctl.style.fg);
    const runs = [_]generated.PrismRichTextRun{.{ .text_ptr = "a", .text_len = 1, .fg = 0, .bg = @backingInt(prism.Color.blue) }};
    const rt = generated.prism_richtext_new(t, &runs, runs.len).?;
    const rbody = cabi.nodeOf(rt).?.bodyOf(.richtext).?;
    try testing.expectEqual(@as(?prism.Color, null), rbody.runs[0].fg);
    try testing.expectEqual(@as(?prism.Color, .blue), rbody.runs[0].bg);
}

test "cabi: prism_textblock_set_fg / prism_border_set_fg accept a valid Color, reject a garbage one" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_fg(tb, @backingInt(prism.Color.red)));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textblock_set_fg(tb, 250)); // not a valid Color ordinal
    const child = generated.prism_textblock_new(t, "y", 1).?;
    const border = generated.prism_border_new(t, child).?;
    try testing.expectEqual(PRISM_OK, generated.prism_border_set_fg(border, @backingInt(prism.Color.blue)));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_border_set_fg(border, 250));
}

test "cabi: the colour enum accepts the eight sys_* host roles (9..16) and rejects 17 (5.3 batch, Y1)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    var v: u8 = @backingInt(prism.Color.sys_accent);
    while (v <= @backingInt(prism.Color.sys_fg)) : (v += 1)
        try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_fg(tb, v));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textblock_set_fg(tb, v));
}

test "cabi: prism_textblock_set_fg / prism_textinput_set_fg write the control's style.fg; 0 unsets" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    const ti = generated.prism_textinput_new(t).?;
    inline for (.{ tb, ti }, .{ &generated.prism_textblock_set_fg, &generated.prism_textinput_set_fg }) |h, set| {
        const ctl = cabi.nodeOf(h).?.control();
        try testing.expectEqual(PRISM_OK, set(h, @backingInt(prism.Color.blue)));
        try testing.expectEqual(@as(?prism.Color, .blue), ctl.style.fg);
        try testing.expectEqual(PRISM_OK, set(h, 0));
        try testing.expectEqual(@as(?prism.Color, null), ctl.style.fg);
    }
}

test "cabi: prism_border_set_fg / prism_radiobutton_set_fg write the control's style.fg; 0 unsets" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const child = generated.prism_textblock_new(t, "y", 1).?;
    const border = generated.prism_border_new(t, child).?;
    const group = cabi.prism_signal_u32_new(t, 0).?;
    const radio = generated.prism_radiobutton_new(t, "A", 1, 0, group).?;
    inline for (.{ border, radio }, .{ &generated.prism_border_set_fg, &generated.prism_radiobutton_set_fg }) |h, set| {
        const ctl = cabi.nodeOf(h).?.control();
        try testing.expectEqual(PRISM_OK, set(h, @backingInt(prism.Color.blue)));
        try testing.expectEqual(@as(?prism.Color, .blue), ctl.style.fg);
        try testing.expectEqual(PRISM_OK, set(h, 0));
        try testing.expectEqual(@as(?prism.Color, null), ctl.style.fg);
    }
}

test "cabi: prism_signal_str_get reads back the current value" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const sig = cabi.prism_signal_str_new(t, "hello", 5).?;
    var ptr: ?[*]const u8 = null;
    var len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &ptr, &len));
    try testing.expectEqual(@as(usize, 5), len);
    try testing.expect(std.mem.eql(u8, ptr.?[0..len], "hello"));
}

test "cabi: prism_signal_str_new's signal_list.append OOM frees str_buf and reports NULL/PRISM_ERR_OOM, no leak" {
    // fail_index=1: the FIRST galloc allocation (str_buf.appendSlice's grow, on the empty ArrayList)
    // succeeds; the SECOND (tree.signal_list.append's grow) fails -- the path `prism_signal_str_new` guards: without that guard, this SignalNode would never reach
    // `signal_list`, so `Tree.deinit` would never iterate it to free `str_buf`, and `testing.allocator`
    // catches the leak. The arena uses a REAL (non-failing) backing allocator so the Node itself always
    // allocates -- only `galloc`-routed calls are made to fail.
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 1 });
    var tree = cabi.Tree{ .galloc = failing.allocator(), .arena = std.heap.ArenaAllocator.init(testing.allocator) };
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const sig = cabi.prism_signal_str_new(t, "hi", 2);
    try testing.expect(sig == null);
    try testing.expectEqual(cabi.PRISM_ERR_OOM, cabi.prism_tree_last_error(t));
    // R7 (01M1TAHM6C): pin the failure to EXACTLY the intended allocation (`fail_index = 1` means "one
    // successful alloc, then the next fails") so the test can't silently keep "passing" if a future
    // change adds or removes a `galloc` call earlier in this path and the induced OOM ends up hitting a
    // DIFFERENT allocation than the one this test's own comment claims. NOTE: the task body's suggested
    // field name (`failing.index`) does not exist on this Zig version's `std.testing.FailingAllocator`
    // (0.17.1) -- the real field is `alloc_index`, incremented only on a SUCCESSFUL alloc, so its value
    // after the induced failure is the count of allocations that succeeded before it (1, matching
    // fail_index's own doc: "the number of successful allocations you can expect").
    try testing.expectEqual(@as(usize, 1), failing.alloc_index);
}

test "cabi: prism_signal_u8_new/set/get round trip" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const sig = cabi.prism_signal_u8_new(t, 3).?;
    var out: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_u8_get(sig, &out));
    try testing.expectEqual(@as(u8, 3), out);
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_u8_set(sig, 9));
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_u8_get(sig, &out));
    try testing.expectEqual(@as(u8, 9), out);
}

test "cabi: prism_signal_u32_new/set/get round trip" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const sig = cabi.prism_signal_u32_new(t, 100).?;
    var out: u32 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_u32_get(sig, &out));
    try testing.expectEqual(@as(u32, 100), out);
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_u32_set(sig, 5000));
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_u32_get(sig, &out));
    try testing.expectEqual(@as(u32, 5000), out);
}

test "cabi: prism_signal_f32_new/set/get round trip" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const sig = cabi.prism_signal_f32_new(t, 1.5).?;
    var out: f32 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_f32_get(sig, &out));
    try testing.expectApproxEqAbs(@as(f32, 1.5), out, 1e-6);
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_f32_set(sig, 2.75));
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_f32_get(sig, &out));
    try testing.expectApproxEqAbs(@as(f32, 2.75), out, 1e-6);
}

test "cabi: prism_tree_request_quit refuses PRISM_ERR_STATE when the tree isn't running" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_request_quit(t));
}

const ClipFake = struct {
    answer: prism.clipboard.Result = .ok,
    calls: u32 = 0,
    got: [32]u8 = undefined,
    got_len: usize = 0,
    fn set(ctx: ?*anyopaque, utf8: []const u8) prism.clipboard.Result {
        const self: *ClipFake = @ptrCast(@alignCast(ctx.?));
        self.calls += 1;
        self.got_len = @min(utf8.len, self.got.len);
        @memcpy(self.got[0..self.got_len], utf8[0..self.got_len]);
        return self.answer;
    }
};

test "cabi: prism_clipboard_set_text maps the host's answer onto PRISM_OK / UNSUPPORTED / IO, and checks its arguments first" {
    // No host installed: an explicit UNSUPPORTED, never OK.
    try testing.expectEqual(cabi.PRISM_ERR_UNSUPPORTED, cabi.prism_clipboard_set_text("abc", 3));

    var f = ClipFake{};
    prism.clipboard.install(.{ .ctx = &f, .set = ClipFake.set });
    defer prism.clipboard.uninstall(&f);
    try testing.expectEqual(PRISM_OK, cabi.prism_clipboard_set_text("ID \xe2\x9c\x93", 6)); // "ID ✓"
    try testing.expectEqualStrings("ID \xe2\x9c\x93", f.got[0..f.got_len]);
    try testing.expectEqual(PRISM_OK, cabi.prism_clipboard_set_text(null, 0)); // NULL with 0: the empty string
    try testing.expectEqual(@as(usize, 0), f.got_len);

    const calls = f.calls;
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_clipboard_set_text(null, 3));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_clipboard_set_text("a\xffb", 3)); // not UTF-8
    try testing.expectEqual(calls, f.calls); // neither reached the host

    f.answer = .failed;
    try testing.expectEqual(cabi.PRISM_ERR_IO, cabi.prism_clipboard_set_text("abc", 3));
    f.answer = .unsupported;
    try testing.expectEqual(cabi.PRISM_ERR_UNSUPPORTED, cabi.prism_clipboard_set_text("abc", 3));
    f.answer = .sent; // an unconfirmed request is still PRISM_OK to the original call (ABI-4.10 callers unchanged)
    try testing.expectEqual(PRISM_OK, cabi.prism_clipboard_set_text("abc", 3));
}

test "cabi: prism_clipboard_set_text_ex says whether the OK was confirmed (.ok -> 0) or only sent (.sent -> 1), and 0 for every failure (01M93SW0QV)" {
    var f = ClipFake{};
    prism.clipboard.install(.{ .ctx = &f, .set = ClipFake.set });
    defer prism.clipboard.uninstall(&f);
    var sent: u8 = 9;
    f.answer = .ok;
    try testing.expectEqual(PRISM_OK, cabi.prism_clipboard_set_text_ex("abc", 3, &sent));
    try testing.expectEqual(@as(u8, 0), sent);
    f.answer = .sent;
    try testing.expectEqual(PRISM_OK, cabi.prism_clipboard_set_text_ex("abc", 3, &sent));
    try testing.expectEqual(@as(u8, 1), sent);
    try testing.expectEqual(PRISM_OK, cabi.prism_clipboard_set_text_ex("abc", 3, null)); // out_sent is optional
    f.answer = .failed;
    sent = 9;
    try testing.expectEqual(cabi.PRISM_ERR_IO, cabi.prism_clipboard_set_text_ex("abc", 3, &sent));
    try testing.expectEqual(@as(u8, 0), sent);
    f.answer = .sent;
    sent = 9;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_clipboard_set_text_ex("a\xffb", 3, &sent));
    try testing.expectEqual(@as(u8, 0), sent); // an argument error never reports "sent"
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_clipboard_set_text_ex(null, 3, &sent));
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── class B hand adapters (01M1ST0DP): TextInput / TextArea / Console / Repl ─────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

test "cabi: textinput get_text/set_text round trip; over-capacity write is PRISM_ERR_ARG" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ti = generated.prism_textinput_new(t).?;
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_get_text(ti, &out_ptr, &out_len));
    try testing.expectEqual(@as(usize, 0), out_len);
    try testing.expect(out_ptr == null); // empty result's ptr is NULL (01M1T5HZV item 5)
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_set_text(ti, "hello", 5));
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_get_text(ti, &out_ptr, &out_len));
    try testing.expectEqualStrings("hello", out_ptr.?[0..out_len]);
    const big: [300]u8 = @splat('x');
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textinput_set_text(ti, &big, 300));
}

test "cabi: prism_textinput_set_multiline is not exported" {
    try testing.expect(!@hasDecl(generated, "prism_textinput_set_multiline"));
}

test "cabi: textinput wrong-kind handle returns PRISM_ERR_KIND on every typed export" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textinput_set_text(other, "a", 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textinput_get_text(other, null, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textinput_bind_output(other, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textinput_unbind_output(other));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textinput_on_change(other, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textinput_on_submit(other, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textinput_set_mask(other, 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textinput_set_fg(other, 0));
}

var g_ti_submit_hits: u32 = 0;
var g_ti_submit_buf: [64]u8 = undefined;
var g_ti_submit_len: usize = 0;
fn onTiSubmit(_: ?*PrismControl, ptr: ?[*]const u8, len: usize, _: ?*anyopaque) callconv(.c) void {
    g_ti_submit_hits += 1;
    g_ti_submit_len = len;
    const n = @min(len, g_ti_submit_buf.len); // the global is fixed-size: a longer line is clipped, never overrun
    if (n > 0) @memcpy(g_ti_submit_buf[0..n], ptr.?[0..n]);
}

test "cabi: typing through prism_tree_key inserts at caret; Enter fires the submit callback with the typed bytes" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ti = generated.prism_textinput_new(t).?;
    var items = [_]?*PrismControl{ti};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'a', &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'b', &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_get_text(ti, &out_ptr, &out_len));
    try testing.expectEqualStrings("ab", out_ptr.?[0..out_len]);

    g_ti_submit_hits = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_on_submit(ti, onTiSubmit));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_ti_submit_hits);
    try testing.expectEqualStrings("ab", g_ti_submit_buf[0..g_ti_submit_len]);
}

var g_ti_change_hits: u32 = 0;
fn onTiChange(_: ?*PrismControl, _: ?[*]const u8, _: usize, _: ?*anyopaque) callconv(.c) void {
    g_ti_change_hits += 1;
}

test "cabi: textinput on_change fires on every edit" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ti = generated.prism_textinput_new(t).?;
    g_ti_change_hits = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_on_change(ti, onTiChange));
    var items = [_]?*PrismControl{ti};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'z', &consumed));
    try testing.expectEqual(@as(u32, 1), g_ti_change_hits);
}

test "cabi: textinput bind_output writes the outbound signal on every edit; unbind stops it" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ti = generated.prism_textinput_new(t).?;
    const sig = cabi.prism_signal_str_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_bind_output(ti, sig));
    var items = [_]?*PrismControl{ti};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'q', &consumed));
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &out_ptr, &out_len));
    try testing.expectEqualStrings("q", out_ptr.?[0..out_len]);
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_unbind_output(ti));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'r', &consumed));
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &out_ptr, &out_len));
    try testing.expectEqualStrings("q", out_ptr.?[0..out_len]); // unchanged after unbind
}

test "BUG-5: cabi textinput -- an external prism_signal_str_set write is reconciled even after a silent set_text" {
    // The exact reviewer sequence at the ABI layer: bind, type "ab", an EXTERNAL prism_signal_str_set
    // re-points the signal to "zzz" (out_prev never sees it), prism_textinput_set_text("abc") (a silent
    // load -- never touches out_prev, per its own contract), Backspace -> "ab". The shadow says
    // "unchanged from ab" -- but the signal's REAL value ("zzz") still differs, so the write-through
    // must still happen.
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ti = generated.prism_textinput_new(t).?;
    const sig = cabi.prism_signal_str_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_bind_output(ti, sig));
    var items = [_]?*PrismControl{ti};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'a', &consumed));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'b', &consumed));
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &out_ptr, &out_len));
    try testing.expectEqualStrings("ab", out_ptr.?[0..out_len]);

    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_set(sig, "zzz", 3)); // external writer
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_set_text(ti, "abc", 3)); // silent load
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.backspace)), &consumed)); // Backspace: "abc" -> "ab"

    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &out_ptr, &out_len));
    try testing.expectEqualStrings("ab", out_ptr.?[0..out_len]); // must catch up, not stay "zzz"
}

test "cabi: textinput set_mask/set_fg accept valid input; set_fg rejects a garbage tag" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ti = generated.prism_textinput_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_set_text(ti, "hi", 2));
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_set_mask(ti, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_set_fg(ti, @backingInt(prism.Color.red)));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textinput_set_fg(ti, 250));
}

test "cabi: textarea set_text/get_text round trip across lines; text over PRISM_TEXTAREA_CAP is PRISM_ERR_ARG and leaves prior content untouched; a long line is fine" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ta = generated.prism_textarea_new(t).?;
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expectEqual(@as(usize, 0), out_len);
    try testing.expect(out_ptr == null); // empty result's ptr is NULL (01M1T5HZV item 5)
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_set_text(ta, "one\ntwo\nthree", 13));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expectEqualStrings("one\ntwo\nthree", out_ptr.?[0..out_len]);

    const too_long: [4097]u8 = @splat('y');
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textarea_set_text(ta, &too_long, 4097));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expectEqualStrings("one\ntwo\nthree", out_ptr.?[0..out_len]);

    const long_line: [200]u8 = @splat('y'); // no line limit any more
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_set_text(ta, &long_line, 200));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expectEqualStrings(&long_line, out_ptr.?[0..out_len]);
}

test "BUG-5: cabi textarea -- an external prism_signal_str_set write is reconciled even when set_text reloads identical content" {
    // TextArea's own set_text (unlike TextInput's) already fires the real change plumbing on every
    // reset+appendLine, so the reviewer's exact "silent load" shape doesn't reproduce verbatim -- the
    // actual silent-skip collision for TextArea needs the RELOADED content to match, byte-for-byte, what
    // TextArea itself last pushed (both total length AND per-chunk bytes), so even the length-mismatch
    // catch-all reads "unchanged" -- exactly what reloading the SAME text via set_text produces here.
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ta = generated.prism_textarea_new(t).?;
    const sig = cabi.prism_signal_str_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_bind_output(ta, sig));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_set_text(ta, "ab", 2));
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &out_ptr, &out_len));
    try testing.expectEqualStrings("ab", out_ptr.?[0..out_len]);

    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_set(sig, "zzz", 3)); // external writer
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_set_text(ta, "ab", 2)); // reloads IDENTICAL content

    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &out_ptr, &out_len));
    try testing.expectEqualStrings("ab", out_ptr.?[0..out_len]); // must catch up, not stay "zzz"
}

test "cabi: textarea set_text: 40 lines of one byte are accepted" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ta = generated.prism_textarea_new(t).?;
    const text = "1\n2\n3\n4\n5\n6\n7\n8\n9\n0\n1\n2\n3\n4\n5\n6\n7\n8\n9\n0\n1\n2\n3\n4\n5\n6\n7\n8\n9\n0\n1\n2\n3\n4\n5\n6\n7\n8\n9\n0";
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_set_text(ta, text, text.len));
    try testing.expectEqual(@as(usize, 40), cabi.nodeOf(ta).?.bodyOf(.textarea).?.lineCount());
}

var g_ta_change_hits: u32 = 0;
var g_ta_change_text: [4096]u8 = undefined;
var g_ta_change_len: usize = 0;
fn onTaChange(_: ?*PrismControl, ptr: ?[*]const u8, len: usize, _: ?*anyopaque) callconv(.c) void {
    g_ta_change_hits += 1;
    g_ta_change_len = len;
    if (ptr) |p| @memcpy(g_ta_change_text[0..len], p[0..len]);
}

test "cabi: textarea on_change fires with the text, which equals get_text; bind_output writes on edit" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ta = generated.prism_textarea_new(t).?;
    const sig = cabi.prism_signal_str_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_bind_output(ta, sig));
    g_ta_change_hits = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_on_change(ta, onTaChange));
    var items = [_]?*PrismControl{ta};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'z', &consumed));
    try testing.expectEqual(@as(u32, 1), g_ta_change_hits);
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expectEqualStrings("z", out_ptr.?[0..out_len]);
    try testing.expectEqualStrings(out_ptr.?[0..out_len], g_ta_change_text[0..g_ta_change_len]); // the callback carried the text
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &out_ptr, &out_len));
    try testing.expectEqualStrings("z", out_ptr.?[0..out_len]);
}

test "cabi: textarea append_line appends, and evicts the oldest line when full" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ta = generated.prism_textarea_new(t).?;
    g_ta_change_hits = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_on_change(ta, onTaChange));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_append_line(ta, "one", 3));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_append_line(ta, "two", 3));
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expectEqualStrings("one\ntwo", out_ptr.?[0..out_len]);
    try testing.expectEqual(@as(u32, 2), g_ta_change_hits);
    // Fill to the brim with 1000-byte lines: the oldest go, the newest stays.
    const big: [1000]u8 = @splat('x');
    for (0..5) |_| try testing.expectEqual(PRISM_OK, generated.prism_textarea_append_line(ta, &big, big.len));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_append_line(ta, "last", 4));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expect(out_len <= 4096);
    try testing.expect(std.mem.startsWith(u8, out_ptr.?[0..out_len], "xxx")); // "one" and "two" are gone
    try testing.expect(std.mem.endsWith(u8, out_ptr.?[0..out_len], "\nlast"));
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textarea_append_line(other, "x", 1));
    try testing.expectEqual(PRISM_ERR_NULL, generated.prism_textarea_append_line(ta, null, 3));
}

test "cabi: textarea append_line accepts the get_text pointer of a full area" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ta = generated.prism_textarea_new(t).?;
    const big: [1000]u8 = @splat('x');
    for (0..4) |_| try testing.expectEqual(PRISM_OK, generated.prism_textarea_append_line(ta, &big, big.len));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_append_line(ta, "tail", 4));
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    const tail_ptr = out_ptr.? + (out_len - 4);
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_append_line(ta, tail_ptr, 4));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expect(std.mem.endsWith(u8, out_ptr.?[0..out_len], "\ntail\ntail"));
    const whole = out_ptr.?[0..out_len];
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_append_line(ta, whole.ptr, whole.len));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expect(std.mem.endsWith(u8, out_ptr.?[0..out_len], "\ntail\ntail"));
}

test "cabi: textarea set_follow_tail/set_read_only accept a bool; wrong-kind is PRISM_ERR_KIND" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ta = generated.prism_textarea_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_set_follow_tail(ta, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_set_read_only(ta, 1));
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textarea_set_follow_tail(other, 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textarea_set_read_only(other, 1));
}

test "cabi: console append/appendline + line_count/get_line; get_line past the end is PRISM_ERR_ARG" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const con = generated.prism_console_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_console_appendline(con, "first", 5));
    try testing.expectEqual(PRISM_OK, generated.prism_console_appendline(con, "second", 6));
    var count: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_console_line_count(con, &count));
    try testing.expectEqual(@as(u32, 2), count);
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_console_get_line(con, 0, &out_ptr, &out_len));
    try testing.expectEqualStrings("first", out_ptr.?[0..out_len]);
    try testing.expectEqual(PRISM_OK, generated.prism_console_get_line(con, 1, &out_ptr, &out_len));
    try testing.expectEqualStrings("second", out_ptr.?[0..out_len]);
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_console_get_line(con, 2, &out_ptr, &out_len));
}

test "cabi: console append accumulates a partial line; flush commits it WITHOUT writing more text" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const con = generated.prism_console_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_console_append(con, "sec", 3));
    try testing.expectEqual(PRISM_OK, generated.prism_console_append(con, "ond", 3));
    var count: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_console_line_count(con, &count));
    try testing.expectEqual(@as(u32, 0), count); // still partial -- not yet committed
    try testing.expectEqual(PRISM_OK, generated.prism_console_flush(con));
    try testing.expectEqual(PRISM_OK, generated.prism_console_line_count(con, &count));
    try testing.expectEqual(@as(u32, 1), count);
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_console_get_line(con, 0, &out_ptr, &out_len));
    try testing.expectEqualStrings("second", out_ptr.?[0..out_len]);
}

test "cabi: console flush with nothing partial adds no line; an empty appendline after the ring wraps is empty" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const con = generated.prism_console_new(t).?;
    var count: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_console_flush(con));
    try testing.expectEqual(PRISM_OK, generated.prism_console_line_count(con, &count));
    try testing.expectEqual(@as(u32, 0), count);
    for (0..64) |_| try testing.expectEqual(PRISM_OK, generated.prism_console_appendline(con, "x", 1));
    try testing.expectEqual(PRISM_OK, generated.prism_console_flush(con));
    try testing.expectEqual(PRISM_OK, generated.prism_console_appendline(con, "", 0));
    try testing.expectEqual(PRISM_OK, generated.prism_console_line_count(con, &count));
    try testing.expectEqual(@as(u32, 64), count);
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 99;
    try testing.expectEqual(PRISM_OK, generated.prism_console_get_line(con, 63, &out_ptr, &out_len));
    try testing.expectEqual(@as(usize, 0), out_len);
}

var g_console_submit_hits: u32 = 0;
var g_console_submit_buf: [64]u8 = undefined;
var g_console_submit_len: usize = 0;
fn onConsoleSubmit(_: ?*PrismControl, ptr: ?[*]const u8, len: usize, _: ?*anyopaque) callconv(.c) void {
    g_console_submit_hits += 1;
    g_console_submit_len = len;
    const n = @min(len, g_console_submit_buf.len); // fixed-size global: clip, never overrun
    if (n > 0) @memcpy(g_console_submit_buf[0..n], ptr.?[0..n]);
}

test "cabi: console set_prompt + on_submit fires with the typed input line, then the input clears" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const con = generated.prism_console_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_console_set_prompt(con, "$ ", 2));
    g_console_submit_hits = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_console_on_submit(con, onConsoleSubmit));
    var items = [_]?*PrismControl{con};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'h', &consumed));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'i', &consumed));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u32, 1), g_console_submit_hits);
    try testing.expectEqualStrings("hi", g_console_submit_buf[0..g_console_submit_len]);
}

test "cabi: console scroll_up/scroll_down move the scrollback offset" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const con = generated.prism_console_new(t).?;
    for (0..5) |i| {
        var buf: [8]u8 = undefined;
        const s = std.mem.print(&buf, "L{d}", .{i}) catch unreachable;
        try testing.expectEqual(PRISM_OK, generated.prism_console_appendline(con, s.ptr, s.len));
    }
    const cb = cabi.nodeOf(con).?.bodyOf(.console).?;
    try testing.expectEqual(@as(usize, 0), cb.scroll_up);
    try testing.expectEqual(PRISM_OK, generated.prism_console_scroll_up(con, 2));
    try testing.expectEqual(@as(usize, 2), cb.scroll_up);
    try testing.expectEqual(PRISM_OK, generated.prism_console_scroll_down(con, 1));
    try testing.expectEqual(@as(usize, 1), cb.scroll_up);
    try testing.expectEqual(PRISM_OK, generated.prism_console_scroll_up(con, 99)); // clamped to the oldest line
    try testing.expectEqual(@as(usize, 4), cb.scroll_up);
}

test "cabi: console wrong-kind handle returns PRISM_ERR_KIND on every typed export" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_console_append(other, "a", 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_console_appendline(other, "a", 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_console_line_count(other, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_console_get_line(other, 0, null, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_console_flush(other));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_console_scroll_up(other, 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_console_scroll_down(other, 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_console_set_prompt(other, "a", 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_console_on_submit(other, null));
}

test "cabi: repl append/appendline + line_count/set_prompt; bind_output/hist_count/get_hist after a submit" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const rp = generated.prism_repl_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_appendline(rp, "welcome", 7));
    var count: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_line_count(rp, &count));
    try testing.expectEqual(@as(u32, 1), count);
    try testing.expectEqual(PRISM_OK, generated.prism_repl_set_prompt(rp, "> ", 2));

    const sig = cabi.prism_signal_str_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_bind_output(rp, sig));
    var items = [_]?*PrismControl{rp};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'h', &consumed));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 'i', &consumed));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));

    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &out_ptr, &out_len));
    try testing.expectEqualStrings("hi", out_ptr.?[0..out_len]);

    var hist_count: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_hist_count(rp, &hist_count));
    try testing.expectEqual(@as(u32, 1), hist_count);
    try testing.expectEqual(PRISM_OK, generated.prism_repl_get_hist(rp, 0, &out_ptr, &out_len));
    try testing.expectEqualStrings("hi", out_ptr.?[0..out_len]);
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_repl_get_hist(rp, 1, &out_ptr, &out_len));

    try testing.expectEqual(PRISM_OK, generated.prism_repl_unbind_output(rp));
}

test "cabi: repl wrong-kind handle returns PRISM_ERR_KIND on every typed export" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_repl_append(other, "a", 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_repl_appendline(other, "a", 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_repl_line_count(other, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_repl_set_prompt(other, "a", 1));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_repl_hist_count(other, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_repl_get_hist(other, 0, null, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_repl_bind_output(other, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_repl_unbind_output(other));
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── class D hand adapters (01M1ST0E4): RadioButton / Tag.initClosable / RemotePane / ScrollViewer ────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

test "cabi: radiobutton ctor rejects a non-u32 group signal (PRISM_ERR_KIND, last_error set, nothing leaked)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const bad_sig = cabi.prism_signal_f32_new(t, 0).?;
    try testing.expect(generated.prism_radiobutton_new(t, "X", 1, 0, bad_sig) == null);
    try testing.expectEqual(PRISM_ERR_KIND, cabi.prism_tree_last_error(t));
}

test "cabi: radiobutton group selection swaps the rendered mark through a shared u32 signal (two radios)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const group = cabi.prism_signal_u32_new(t, 0).?;
    const ra = generated.prism_radiobutton_new(t, "Alpha", 5, 0, group).?;
    const rb = generated.prism_radiobutton_new(t, "Beta", 4, 1, group).?;
    const kids = [_]?*PrismControl{ ra, rb };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?; // vertical: one radio per row

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, panel, 30, 2));
    var row0: [64]u8 = undefined;
    var row0_len: usize = 0;
    var row1: [64]u8 = undefined;
    var row1_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_row_text(t, 0, &row0, row0.len, &row0_len));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_row_text(t, 1, &row1, row1.len, &row1_len));
    try testing.expect(std.mem.find(u8, row0[0..row0_len], "\xE2\x80\xA2") != null); // Alpha (index 0) selected
    try testing.expect(std.mem.find(u8, row1[0..row1_len], "\xE2\x80\xA2") == null);

    // Select Beta (index 1) through the SHARED signal -- both radios must swap (bindGroup subscribed both).
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_u32_set(group, 1));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_row_text(t, 0, &row0, row0.len, &row0_len));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_row_text(t, 1, &row1, row1.len, &row1_len));
    try testing.expect(std.mem.find(u8, row0[0..row0_len], "\xE2\x80\xA2") == null);
    try testing.expect(std.mem.find(u8, row1[0..row1_len], "\xE2\x80\xA2") != null); // Beta now selected
}

var g_radio_hits: u32 = 0;
var g_radio_last: u32 = 0;
fn onRadioChange(_: ?*PrismControl, value: u32, _: ?*anyopaque) callconv(.c) void {
    g_radio_hits += 1;
    g_radio_last = value;
}

test "cabi: radiobutton on_change fires with the selected index when THIS radio becomes selected (Space)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const group = cabi.prism_signal_u32_new(t, 0).?;
    _ = generated.prism_radiobutton_new(t, "A", 1, 0, group).?;
    const rb = generated.prism_radiobutton_new(t, "B", 1, 1, group).?;
    g_radio_hits = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_radiobutton_on_change(rb, onRadioChange));
    var items = [_]?*PrismControl{rb};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, ' ', &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_radio_hits);
    try testing.expectEqual(@as(u32, 1), g_radio_last);
}

test "cabi: radiobutton wrong-kind handle is PRISM_ERR_KIND; prism_control_set_invoke_caps now accepts one" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_radiobutton_on_change(other, null));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_radiobutton_set_fg(other, 0));

    const group = cabi.prism_signal_u32_new(t, 0).?;
    const ra = generated.prism_radiobutton_new(t, "A", 1, 0, group).?;
    const caps = [_]u16{7};
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(ra, &caps, 1));
}

var g_tag_close_hits: u32 = 0;
fn onTagClose(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_tag_close_hits += 1;
}

test "cabi: prism_tag_new_closable -- Enter (keyboard) fires the close callback" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tag = cabi.prism_tag_new_closable(t, "zig", 3, 0, onTagClose).?;
    g_tag_close_hits = 0;
    var items = [_]?*PrismControl{tag};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_tag_close_hits);
}

test "cabi: prism_tag_new_closable -- prism_control_invoke (agent path) fires the SAME registration" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tag = cabi.prism_tag_new_closable(t, "zig", 3, 0, onTagClose).?;
    g_tag_close_hits = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(tag, @backingInt(prism.Verb.invoke), null, 0));
    try testing.expectEqual(@as(u32, 1), g_tag_close_hits);
}

test "cabi: prism_tag_new_closable cap-gates the agent-invoke path (DENIED without the cap, OK with it)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tag = cabi.prism_tag_new_closable(t, "zig", 3, 7, onTagClose).?; // cap=7 required
    g_tag_close_hits = 0;
    try testing.expectEqual(PRISM_ERR_DENIED, cabi.prism_control_invoke(tag, @backingInt(prism.Verb.invoke), null, 0));
    try testing.expectEqual(@as(u32, 0), g_tag_close_hits);
    const caps = [_]u16{7};
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(tag, @backingInt(prism.Verb.invoke), &caps, 1));
    try testing.expectEqual(@as(u32, 1), g_tag_close_hits);
}

test "BUG-3: prism_control_set_invoke_caps now accepts .tag -- WITHOUT the grant, keyboard Enter on a cap-gated closable Tag is DENIED" {
    // Tag.onKeystroke gates the close action on `self.invoke_caps.has(act.cap)` (tag.zig) -- with cap=7 at
    // construction and invoke_caps left at its EMPTY default, Enter must NOT fire the close callback,
    // even though the AGENT path (prism_control_invoke, which presents its own caps directly) CAN fire
    // it by presenting cap 7 explicitly (the existing "cap-gates the agent-invoke path" test above).
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tag = cabi.prism_tag_new_closable(t, "zig", 3, 7, onTagClose).?; // cap=7 required
    g_tag_close_hits = 0;
    var items = [_]?*PrismControl{tag};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed); // a denied close is not consumed
    try testing.expectEqual(@as(u32, 0), g_tag_close_hits); // DENIED -- no invoke_caps granted
}

test "BUG-3: granting the cap via prism_control_set_invoke_caps makes keyboard Enter close a cap-gated Tag" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tag = cabi.prism_tag_new_closable(t, "zig", 3, 7, onTagClose).?; // cap=7 required
    const caps = [_]u16{7};
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(tag, &caps, 1));
    g_tag_close_hits = 0;
    var items = [_]?*PrismControl{tag};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_tag_close_hits); // now GRANTED -- Enter closes
}

test "BUG-3: prism_control_set_invoke_caps stays PRISM_ERR_KIND on a control kind with no invoke_caps field at all" {
    // TableView carries an invoke_caps field too (table_view.zig CellButton), but PER CELL -- there is
    // no single control-level field this export could write, so it stays PRISM_ERR_KIND there exactly
    // like every OTHER kind that has no invoke_caps field of its own (Avatar, chosen here as a plain,
    // already-covered stand-in for "any non-{button,checkbox,radiobutton,tag} kind").
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    const caps = [_]u16{0};
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_control_set_invoke_caps(other, &caps, 1));
}

test "01M970B8X: prism_control_set_invoke_caps accepts a slider and a numericupdown" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const caps = [_]u16{7};
    const sl = generated.prism_slider_new(t, 0, 10, 1, 5).?;
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(sl, &caps, 1));
    const nud = generated.prism_numericupdown_new(t, 0, 10, 1, 5).?;
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(nud, &caps, 1));
}

test "b9 K1: add_action(slider / numericupdown, SET_VALUE, cap) gates the built-in verb; the keys then refuse without the cap held and move the value with it" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const verb: u8 = @backingInt(prism.Verb.set_value);
    const sl = generated.prism_slider_new(t, 0, 10, 1, 5).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(sl, verb, 7, null));
    const sc = cabi.nodeOf(sl).?.control();
    try testing.expect(sc.keystroke(prism.Keystroke.key(.arrow_right))); // consumed
    try testing.expectEqual(@as(f32, 5), cabi.nodeOf(sl).?.body.slider.currentValue());
    const caps = [_]u16{7};
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(sl, &caps, 1));
    try testing.expect(sc.keystroke(prism.Keystroke.key(.arrow_right)));
    try testing.expectEqual(@as(f32, 6), cabi.nodeOf(sl).?.body.slider.currentValue());
    try testing.expectEqual(cabi.PRISM_ERR_DENIED, cabi.prism_control_invoke(sl, verb, null, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(sl, verb, &caps, 1));
    const nud = generated.prism_numericupdown_new(t, 0, 10, 1, 5).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(nud, verb, 7, null));
    const nc = cabi.nodeOf(nud).?.control();
    try testing.expect(nc.keystroke(prism.Keystroke.key(.end)));
    try testing.expectEqual(@as(f32, 5), cabi.nodeOf(nud).?.body.numericupdown.currentValue());
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(nud, &caps, 1));
    try testing.expect(nc.keystroke(prism.Keystroke.key(.end)));
    try testing.expectEqual(@as(f32, 10), cabi.nodeOf(nud).?.body.numericupdown.currentValue());
    // A callback cannot replace the library's handler, and another built-in verb stays refused.
    try testing.expectEqual(cabi.PRISM_ERR_ARG, cabi.prism_control_add_action(sl, verb, 7, onTagClose));
}

test "BUG-4: TimePicker -- unbinding ONE field of a signal shared by both fields leaves the OTHER field's binding alive" {
    // hour_sig and minute_sig subscribe the SAME *Control (subscribe is keyed by control pointer, not
    // by field) -- binding one signal to BOTH fields leaves exactly ONE subscriber-list entry.
    // unbindOptional's shared, unconditional unsubscribe used to drop that ONE entry on either field's
    // unbind, silently killing the OTHER still-bound field's invalidation too.
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tp = generated.prism_timepicker_new(t, 1, 1).?;
    const sig = cabi.prism_signal_u8_new(t, 5).?;
    try testing.expectEqual(PRISM_OK, generated.prism_timepicker_bind_hour(tp, sig));
    try testing.expectEqual(PRISM_OK, generated.prism_timepicker_bind_minute(tp, sig));
    try testing.expectEqual(PRISM_OK, generated.prism_timepicker_unbind_hour(tp));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tp, 24, 12));
    var before: [512]u8 = undefined;
    const blen = readRow(t, 0, &before);
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_u8_set(sig, 20));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted); // minute is STILL subscribed -- must still repaint
    var after: [512]u8 = undefined;
    const alen = readRow(t, 0, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the rendered minute changed
}

test "cabi: re-registering a stricter cap on a closable Tag denies BOTH the keyboard path and the invoke path, consistently" {
    // Construct PUBLIC (cap=0), so Enter fires with no invoke_caps set (matching the existing
    // "Enter fires the close callback" test above) -- then register a STRICTER cap through
    // prism_control_add_action, mirroring the agent's own re-registration path. Before the
    // sync fix, `Tag.onKeystroke` kept checking the TAG'S OWN close action's cap, frozen at
    // the ORIGINAL (PUBLIC) value -- so the keyboard path would still ALLOW even though the agent
    // path (which reads node.actions[0].cap, correctly updated by addAction) now DENIES: an
    // authority-gate divergence. Revert-proof: without the fix, the keyboard assertion below fails
    // (g_tag_close_hits becomes 1, not 0).
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tag = cabi.prism_tag_new_closable(t, "zig", 3, 0, onTagClose).?; // cap=0 (PUBLIC) at construction
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(tag, @backingInt(prism.Verb.invoke), 7, onTagClose)); // re-register: cap=7 required now

    g_tag_close_hits = 0;
    var items = [_]?*PrismControl{tag};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed)); // keyboard path, no caps presented
    try testing.expectEqual(@as(u8, 0), consumed); // a denied close is not consumed (Tag.onKeystroke goes through invokeAction)
    try testing.expectEqual(@as(u32, 0), g_tag_close_hits); // DENIED — the stricter cap is not held

    try testing.expectEqual(PRISM_ERR_DENIED, cabi.prism_control_invoke(tag, @backingInt(prism.Verb.invoke), null, 0)); // invoke path, no caps
    try testing.expectEqual(@as(u32, 0), g_tag_close_hits); // DENIED too — consistent with the keyboard path
}

test "cabi: remotepane reconstructs a projection captured via prism_tree_semantic from another control" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "OK", 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_id(btn, "b1", 2));
    var wire: [512]u8 = undefined;
    var wire_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, btn, null, 0, &wire, wire.len, &wire_len));

    const caps = [_]u16{1};
    const pane = generated.prism_remotepane_new(t, 99, &caps, 1).?;
    try testing.expectEqual(PRISM_OK, generated.prism_remotepane_set_projection(pane, &wire, wire_len));
    var out_trunc: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_remotepane_is_truncated(pane, &out_trunc));
    try testing.expectEqual(@as(u8, 0), out_trunc);
    // the reconstructed projection is what the pane draws: the captured button's label
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, pane, 20, 3));
    try testing.expect(try ts.rowsContain(t, 3, "OK"));
}

test "cabi: remotepane wrong-kind handle returns PRISM_ERR_KIND" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_remotepane_set_projection(other, null, 0));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_remotepane_is_truncated(other, null));
}

test "cabi: scrollviewer clips its child to the viewport; set_scroll reveals content below the fold" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const t0 = generated.prism_textblock_new(t, "L0", 2).?;
    const t1 = generated.prism_textblock_new(t, "L1", 2).?;
    const t2 = generated.prism_textblock_new(t, "L2", 2).?;
    const t3 = generated.prism_textblock_new(t, "L3", 2).?;
    const kids = [_]?*PrismControl{ t0, t1, t2, t3 };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 4).?; // vertical
    const sv = generated.prism_scrollviewer_new(t, panel).?;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, sv, 10, 2)); // viewport only 2 rows tall
    try testing.expect(try ts.rowsContain(t, 2, "L0"));
    try testing.expect(!try ts.rowsContain(t, 2, "L2")); // clipped below the fold

    try testing.expectEqual(PRISM_OK, generated.prism_scrollviewer_set_scroll(sv, 0, 2));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expect(try ts.rowsContain(t, 2, "L2"));
    try testing.expect(!try ts.rowsContain(t, 2, "L0")); // scrolled past
}

test "cabi: scrollviewer set_show_scrollbar sets the flag, ensure_visible scrolls the row into view; wrong-kind is PRISM_ERR_KIND" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const t0 = generated.prism_textblock_new(t, "L0", 2).?;
    const t1 = generated.prism_textblock_new(t, "L1", 2).?;
    const t2 = generated.prism_textblock_new(t, "L2", 2).?;
    const t3 = generated.prism_textblock_new(t, "L3", 2).?;
    const kids = [_]?*PrismControl{ t0, t1, t2, t3 };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 4).?;
    const sv = generated.prism_scrollviewer_new(t, panel).?;
    const svb = cabi.nodeOf(sv).?.bodyOf(.scrollviewer).?;
    try testing.expect(!svb.show_scrollbar);
    try testing.expectEqual(PRISM_OK, generated.prism_scrollviewer_set_show_scrollbar(sv, 1));
    try testing.expect(svb.show_scrollbar);
    try testing.expectEqual(PRISM_OK, generated.prism_scrollviewer_set_show_scrollbar(sv, 0));
    try testing.expect(!svb.show_scrollbar);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, sv, 10, 2)); // a 2-row viewport over 4 rows
    try testing.expectEqual(@as(u16, 0), svb.scroll_y);
    try testing.expectEqual(PRISM_OK, generated.prism_scrollviewer_ensure_visible(sv, 3, 1)); // row 3, one tall
    try testing.expectEqual(@as(u16, 2), svb.scroll_y); // the smallest scroll that shows it: rows 2..3
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_scrollviewer_set_scroll(other, 0, 0));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_scrollviewer_ensure_visible(other, 0, 0));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_scrollviewer_set_show_scrollbar(other, 1));
}

// ── class-C: descriptor arrays (01M1ST0DX, c-abi.md §12) — hand-written tests ──────────────────────
// The mechanical `generated_test.zig` already covers every new control's ctor-non-NULL, wrong-kind,
// setter-round-trip, and bind-then-set-repaints shapes generically. These four hand-written tests cover
// what the mechanical emitter cannot: a SEMANTIC assertion (the exact page content shown, not just "some
// row differs"), a real cross-module row-equality proof against `examples/app_tree.zig`, and the n=0
// edge case for a string-array ctor arg.

test "cabi: prism_combobox_new with n=0 items constructs and renders with no selected item" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const cb = generated.prism_combobox_new(t, "Empty", 5, null, null, 0).?;
    // `prism_tree_layout` already forces a full measure/arrange/render (its own doc comment) — no
    // separate `prism_tree_frame` needed (a second call here would correctly report painted=0: nothing
    // dirty). The real assertion is that layout/render didn't crash reading `items[selectedIndex()]`
    // with a NULL/zero-length items array.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, cb, 20, 3));
    var row: [64]u8 = undefined;
    var row_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_row_text(t, 0, &row, row.len, &row_len));
    // No items ⇒ selectedText() == "" ⇒ the row is blank space plus only the " ▼"/" v" dropdown marker —
    // never a crash reading `items[selectedIndex()]` (n=0 must never dereference `ptrs`/`lens`, which
    // are NULL here). row_text pads every arranged column (the control fills the full 20-wide layout
    // rect regardless of its own measured width), so the meaningful bound is on NON-space bytes, not the
    // raw row length.
    var non_space: usize = 0;
    for (row[0..row_len]) |b| {
        if (b != ' ') non_space += 1;
    }
    try testing.expect(non_space <= 3); // the dropdown marker glyph alone (<=3 UTF-8 bytes), nothing else
}

test "cabi: TabControl page switch via set_selected shows the NEWLY selected page's own content" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const p0 = generated.prism_textblock_new(t, "PageZeroContent", "PageZeroContent".len).?;
    const p1 = generated.prism_textblock_new(t, "PageOneContent", "PageOneContent".len).?;
    const pages = [_]generated.PrismTabPage{
        .{ .title_ptr = "Tab0", .title_len = 4, .content = p0 },
        .{ .title_ptr = "Tab1", .title_len = 4, .content = p1 },
    };
    const tc = generated.prism_tabcontrol_new(t, &pages, pages.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tc, 40, 4));
    try testing.expect(try ts.rowsContain(t, 4, "PageZeroContent"));
    try testing.expect(!try ts.rowsContain(t, 4, "PageOneContent"));

    try testing.expectEqual(PRISM_OK, generated.prism_tabcontrol_set_selected(tc, 1));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expect(try ts.rowsContain(t, 4, "PageOneContent"));
    try testing.expect(!try ts.rowsContain(t, 4, "PageZeroContent"));

    // The bind path (prism_tabcontrol_bind_selected) is exercised by the mechanical
    // `generated_test.zig`'s "bind_selected then a signal set repaints" test; this test adds the
    // stronger EXACT-content assertion the generic row-diff check can't make.
}

// ── Grid: a C ABI-built app_tree replica renders the SAME rows as examples/app_tree.zig's OWN Grid,
// through the plain Zig API (01M1ST0DX — the highest-value class-C item). Built independently: the
// cabi-side tree uses ONLY generated ctor calls (textblock/button/checkbox/grid), the Zig-side tree is
// `app_tree.zig`'s real `buildTree()` — the two are compared by rendering EACH tree's `Grid` control
// (not the whole Border▸StackPanel▸Grid tree — the grid's own row content is what items_track/
// items_struct's Track/GridPos descriptors are under test, and comparing the grid subtree directly
// avoids needing to replicate title/border chrome that's plain-render-invariant anyway) at the SAME
// (w, h) and diffing the plain-glyph row dump byte for byte. `row_text`/`Surface.dumpPlain` both emit
// ONLY glyph bytes (no color) — so per-instance `fg` overrides (app_tree.zig's `title.fg = .green`, its
// `v_key`/`v_status` semantic-only fields) need no replica; only TEXT CONTENT and control TYPES matter
// for this comparison, and both are reproduced exactly below.
const app_tree = @import("app_tree");

/// Read `s`'s rendered rows `[0, h)` into `buf` through `Surface.rowGlyphs`, the same glyph-dump rule
/// `prism_tree_row_text` uses: the library against itself, so this half of the row-equality proof pins the
/// C ABI's buffer handling and tree plumbing, not the dump rule (that has its own `Surface` tests).
fn dumpSurfaceRows(s: *const prism.Surface, h: u16, buf: []u8) usize {
    var total: usize = 0;
    var y: u16 = 0;
    while (y < h) : (y += 1) {
        var glyphs = s.rowGlyphs(y);
        while (glyphs.next()) |g| {
            if (total + g.len <= buf.len) @memcpy(buf[total..][0..g.len], g);
            total += g.len;
        }
    }
    return total;
}

test "cabi: a Grid built via the C ABI renders the SAME rows as examples/app_tree.zig's own Grid" {
    const GRID_W: u16 = 60;
    const GRID_H: u16 = 6; // app_tree.zig's grid_rows: 6 `.auto` rows, 2 cols (fixed 9 / star 1)

    // ── ground truth: the REAL app_tree.zig tree, Zig API only ────────────────────────────────────
    const root = try app_tree.buildTree(testing.allocator);
    defer testing.allocator.destroy(app_tree.app(root)); // buildTree's own single heap allocation
    const grid_ctrl = &app_tree.app(root).grid.control;

    var zig_surf = try prism.Surface.init(testing.allocator, GRID_W, GRID_H);
    defer zig_surf.deinit(testing.allocator);
    var zig_sched = prism.Scheduler.init(grid_ctrl);
    _ = zig_sched.frame(&zig_surf, .{ .x = 0, .y = 0, .w = GRID_W, .h = GRID_H });
    var zig_buf: [4096]u8 = undefined;
    const zig_len = dumpSurfaceRows(&zig_surf, GRID_H, &zig_buf);

    // ── the C ABI replica: the SAME control types + text, built through generated ctors only ───────
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const l_status = generated.prism_textblock_new(t, "status", "status".len).?;
    const v_status = generated.prism_textblock_new(t, "status: idle", "status: idle".len).?; // status signal's initial value
    const l_uni = generated.prism_textblock_new(t, "unicode", "unicode".len).?;
    const v_uni_text = "日本 café ☕ 😀 🇺🇸"; // byte-for-byte the same literal as app_tree.zig's v_uni
    const v_uni = generated.prism_textblock_new(t, v_uni_text, v_uni_text.len).?;
    const l_save = generated.prism_textblock_new(t, "save", "save".len).?;
    const btn_save = generated.prism_button_new(t, "Save", "Save".len).?;
    const l_del = generated.prism_textblock_new(t, "delete", "delete".len).?;
    const btn_del = generated.prism_button_new(t, "Delete", "Delete".len).?;
    const l_key = generated.prism_textblock_new(t, "api key", "api key".len).?;
    const v_key_text = "sk-•••"; // byte-for-byte the same literal as app_tree.zig's v_key (cell-render
    // shows it regardless of the real tree's tombstone/observe_cap — those gate the SEMANTIC wire only)
    const v_key = generated.prism_textblock_new(t, v_key_text, v_key_text.len).?;
    const l_opt = generated.prism_textblock_new(t, "options", "options".len).?;
    const cb_wrap = generated.prism_checkbox_new(t, "wrap text", "wrap text".len, 0).?;

    const children = [_]?*cabi.PrismControl{
        l_status, v_status, l_uni, v_uni,
        l_save,   btn_save, l_del, btn_del,
        l_key,    v_key,    l_opt, cb_wrap,
    };
    const cols = [_]generated.PrismGridTrack{
        .{ .kind = 0, .v = 9 }, // .fixed(9)
        .{ .kind = 2, .v = 1 }, // .star(1)
    };
    const rows: [6]generated.PrismGridTrack = @splat(.{ .kind = 1, .v = 0 }); // 6× .auto
    const placement = [_]generated.PrismGridPos{
        .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
        .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
        .{ .row = 2, .col = 0 }, .{ .row = 2, .col = 1 },
        .{ .row = 3, .col = 0 }, .{ .row = 3, .col = 1 },
        .{ .row = 4, .col = 0 }, .{ .row = 4, .col = 1 },
        .{ .row = 5, .col = 0 }, .{ .row = 5, .col = 1 },
    };
    const grid_handle = generated.prism_grid_new(
        t,
        &cols,
        cols.len,
        &rows,
        rows.len,
        &children,
        children.len,
        &placement,
        placement.len,
    ).?;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, grid_handle, GRID_W, GRID_H));
    var cabi_buf: [4096]u8 = undefined;
    var cabi_len: usize = 0;
    var y: u16 = 0;
    while (y < GRID_H) : (y += 1) {
        var row: [256]u8 = undefined;
        var row_len: usize = 0;
        try testing.expectEqual(PRISM_OK, cabi.prism_tree_row_text(t, y, &row, row.len, &row_len));
        @memcpy(cabi_buf[cabi_len..][0..row_len], row[0..row_len]);
        cabi_len += row_len;
    }

    try testing.expectEqualStrings(zig_buf[0..zig_len], cabi_buf[0..cabi_len]);
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── 01M1T2JKAH batch-review fixes — BUG-A..E ──────────────────────────────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

fn readRow(t: ?*PrismTree, y: u16, buf: []u8) usize {
    var len: usize = 0;
    _ = cabi.prism_tree_row_text(t, y, buf.ptr, buf.len, &len);
    return len;
}

test "BUG-A: prism_grid_new rejects placement_n != children count" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const c0 = generated.prism_textblock_new(t, "a", 1).?;
    const cols = [_]generated.PrismGridTrack{.{ .kind = 0, .v = 5 }};
    const rows = [_]generated.PrismGridTrack{.{ .kind = 1, .v = 0 }};
    const children = [_]?*cabi.PrismControl{c0};
    // TWO placements for ONE child -- must be rejected, not panic at the next layout.
    const placement = [_]generated.PrismGridPos{ .{ .row = 0, .col = 0 }, .{ .row = 1, .col = 0 } };
    const h = generated.prism_grid_new(t, &cols, cols.len, &rows, rows.len, &children, children.len, &placement, placement.len);
    try testing.expect(h == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "a refused prism_grid_new leaves nothing allocated in the tree arena (01M970B9J F8)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const c0 = generated.prism_textblock_new(t, "a", 1).?;
    const cols = [_]generated.PrismGridTrack{ .{ .kind = 0, .v = 5 }, .{ .kind = 1, .v = 0 } };
    const rows = [_]generated.PrismGridTrack{.{ .kind = 1, .v = 0 }};
    const children = [_]?*cabi.PrismControl{c0};
    const placement = [_]generated.PrismGridPos{ .{ .row = 0, .col = 0 }, .{ .row = 1, .col = 0 } }; // 2 placements, 1 child: refused
    // The arena hands out sequential addresses within a chunk: two probes taken back to back sit `gap` apart, and a
    // probe taken after the refused ctor sits the same `gap` after the one before it exactly when the ctor
    // released everything it allocated.
    const p0 = try tree.arena.allocator().create(u128); // 16-aligned: the arrays below then need no padding the arena could not give back
    const p1 = try tree.arena.allocator().create(u128);
    const gap = @intFromPtr(p1) - @intFromPtr(p0);
    try testing.expect(generated.prism_grid_new(t, &cols, cols.len, &rows, rows.len, &children, children.len, &placement, placement.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    const p2 = try tree.arena.allocator().create(u128);
    try testing.expectEqual(gap, @intFromPtr(p2) - @intFromPtr(p1));
    // and the refusal stranded nothing: the child is still adoptable
    const kids = [_]?*cabi.PrismControl{c0};
    const ok = [_]generated.PrismGridPos{.{ .row = 0, .col = 0 }};
    try testing.expect(generated.prism_grid_new(t, &cols, cols.len, &rows, rows.len, &kids, kids.len, &ok, ok.len) != null);
}

test "BUG-B: prism_grid_new rejects more tracks than MAX_GRID_TRACKS" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    var cols: [prism.MAX_GRID_TRACKS + 1]generated.PrismGridTrack = undefined;
    for (&cols) |*c| c.* = .{ .kind = 1, .v = 0 };
    const rows = [_]generated.PrismGridTrack{.{ .kind = 1, .v = 0 }};
    const h = generated.prism_grid_new(t, &cols, cols.len, &rows, rows.len, null, 0, null, 0);
    try testing.expect(h == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "01M970B8F: a Grid ctor refused by Grid.init strands no child and records no node" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const c0 = generated.prism_textblock_new(t, "a", 1).?;
    var cols: [prism.MAX_GRID_TRACKS + 1]generated.PrismGridTrack = undefined;
    for (&cols) |*c| c.* = .{ .kind = 1, .v = 0 };
    const rows = [_]generated.PrismGridTrack{.{ .kind = 1, .v = 0 }};
    const children = [_]?*cabi.PrismControl{c0};
    const placement = [_]generated.PrismGridPos{.{ .row = 0, .col = 0 }};
    const nodes_before = tree.node_list.items.len;
    try testing.expect(generated.prism_grid_new(t, &cols, cols.len, &rows, rows.len, &children, children.len, &placement, placement.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expectEqual(nodes_before, tree.node_list.items.len);
    // the child was not parented: a valid grid can still take it
    const ok_cols = [_]generated.PrismGridTrack{.{ .kind = 1, .v = 0 }};
    try testing.expect(generated.prism_grid_new(t, &ok_cols, ok_cols.len, &rows, rows.len, &children, children.len, &placement, placement.len) != null);
}

test "01M970B8F: a refused fallible ctor allocates no Node in the tree arena" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const nodes_before = tree.node_list.items.len;
    // The arena bumps upward: two 1-byte probes either side of the refusal are adjacent iff nothing was allocated between.
    const probe_a = try tree.arena.allocator().create(u8);
    try testing.expect(generated.prism_slider_new(t, 10, 0, 1, 5) == null); // min > max
    const probe_b = try tree.arena.allocator().create(u8);
    try testing.expectEqual(@intFromPtr(probe_a) + 1, @intFromPtr(probe_b));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expectEqual(nodes_before, tree.node_list.items.len);
    // and it is the Node the refusal would have leaked: an accepted one does grow the arena's use
    try testing.expect(generated.prism_slider_new(t, 0, 1, 1, 0.5) != null);
    try testing.expectEqual(nodes_before + 1, tree.node_list.items.len);
}

test "BUG-C: re-binding the SAME signal a control is already bound to does not kill the binding" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const pb = generated.prism_progressbar_new(t, "p", 1).?;
    const sig = cabi.prism_signal_f32_new(t, 0.1).?;
    try testing.expectEqual(PRISM_OK, generated.prism_progressbar_bind_value(pb, sig));
    // Re-bind the IDENTICAL signal a second time -- trySubscribe is idempotent (no new entry), so the
    // OLD buggy `if (old) |o| o.unsubscribe(ctrl)` unconditionally removed the control's only entry.
    try testing.expectEqual(PRISM_OK, generated.prism_progressbar_bind_value(pb, sig));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, pb, 24, 12));
    var before: [512]u8 = undefined;
    const blen = readRow(t, 0, &before);
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_f32_set(sig, 0.9));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted); // the binding is STILL live after the re-bind
    var after: [512]u8 = undefined;
    const alen = readRow(t, 0, &after);
    try testing.expect(!std.mem.eql(u8, before[0..blen], after[0..alen])); // the value visibly changed
}

test "BUG-D: copyStrArray treats a NULL individual ptr with a nonzero len as empty (no panic)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ptrs = [_]?[*]const u8{ null, "b" };
    const lens = [_]usize{ 5, 1 }; // lens[0] > 0 but ptrs[0] == null -- must not `.?`-panic
    const h = generated.prism_combobox_new(t, "c", 1, &ptrs, &lens, ptrs.len);
    try testing.expect(h != null);
}

test "BUG-E: a later child-bearing ctor arg's failure does not strand an earlier arg's already-valid child" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const first = generated.prism_textblock_new(t, "first", 5).?;
    // `second` is NULL -- SplitView's ctor must fail validation for BOTH args before parenting either,
    // or `first` would be left `parented = true` forever with no owning control ever created.
    const h = generated.prism_splitview_new(t, first, null);
    try testing.expect(h == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    // `first` must be STILL UNPARENTED -- provable by successfully parenting it into a fresh control.
    const second = generated.prism_textblock_new(t, "second", 6).?;
    const h2 = generated.prism_splitview_new(t, first, second);
    try testing.expect(h2 != null);
}

test "parentChildren rejects the SAME handle appearing twice in one children array" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const c0 = generated.prism_textblock_new(t, "x", 1).?;
    const kids = [_]?*cabi.PrismControl{ c0, c0 };
    const h = generated.prism_stackpanel_new(t, 0, &kids, kids.len);
    try testing.expect(h == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── BUG-2 (01M1TAHM6C): a duplicate child WITHIN one items_struct array, or ACROSS two separate
// child-bearing ctor args, used to strand the EARLIER occurrence `parented = true` forever (its
// PASS-0 check ran before either occurrence committed, so both passed individually) ────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

test "BUG-2: TabControl rejects the SAME content handle repeated across two pages (within-array duplicate), and the child is still usable afterward" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const shared = generated.prism_textblock_new(t, "body", 4).?;
    const pages = [_]generated.PrismTabPage{
        .{ .title_ptr = "A", .title_len = 1, .content = shared },
        .{ .title_ptr = "B", .title_len = 1, .content = shared }, // same handle as page 0
    };
    const h = generated.prism_tabcontrol_new(t, &pages, pages.len);
    try testing.expect(h == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    // Without the seen-set, page 0 would have committed `shared.parented = true` before page 1's
    // duplicate check ever ran, stranding it forever. Prove it's still unparented: reuse it as a
    // fresh Border's child (parentOneChild would reject an already-parented handle).
    const b = generated.prism_border_new(t, shared);
    try testing.expect(b != null);
}

test "BUG-2: TabControl accepts distinct pages sharing NO content (control case for the dedup above)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const c0 = generated.prism_textblock_new(t, "zero", 4).?;
    const c1 = generated.prism_textblock_new(t, "one", 3).?;
    const pages = [_]generated.PrismTabPage{
        .{ .title_ptr = "A", .title_len = 1, .content = c0 },
        .{ .title_ptr = "B", .title_len = 1, .content = c1 },
    };
    const h = generated.prism_tabcontrol_new(t, &pages, pages.len);
    try testing.expect(h != null);
}

test "BUG-2: SplitView rejects the SAME handle for first AND second (cross-arg duplicate), and the child is still usable afterward" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const shared = generated.prism_textblock_new(t, "x", 1).?;
    const h = generated.prism_splitview_new(t, shared, shared);
    try testing.expect(h == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    // `first`'s PASS-0 check alone can't see this (neither occurrence is parented until commit) --
    // without the cross-arg seen-set, `first`'s commit would succeed before `second`'s commit-time
    // `parentOneChild` rejected the already-parented duplicate, stranding `first` forever.
    const other = generated.prism_textblock_new(t, "y", 1).?;
    const h2 = generated.prism_splitview_new(t, shared, other);
    try testing.expect(h2 != null);
}

test "BUG-2: Accordion rejects the SAME content handle repeated across two sections, and the child is still usable afterward" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const shared = generated.prism_textblock_new(t, "body", 4).?;
    const secs = [_]generated.PrismSectionDesc{
        .{ .title_ptr = "A", .title_len = 1, .content = shared },
        .{ .title_ptr = "B", .title_len = 1, .content = shared },
    };
    const h = generated.prism_accordion_new(t, &secs, secs.len, 0);
    try testing.expect(h == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    const b = generated.prism_border_new(t, shared);
    try testing.expect(b != null);
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── the last 6 class-C controls (01M1SZMYSK) — Accordion/TreeView/List/TableView/Breadcrumb/ContextMenu
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

test "Accordion: ctor parents each section's content, toggle expands/collapses, expanded reads back" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const c0 = generated.prism_textblock_new(t, "body0", 5).?;
    const c1 = generated.prism_textblock_new(t, "body1", 5).?;
    const secs = [_]generated.PrismSectionDesc{
        .{ .title_ptr = "Alpha", .title_len = 5, .content = c0 },
        .{ .title_ptr = "Beta", .title_len = 4, .content = c1 },
    };
    const h = generated.prism_accordion_new(t, &secs, secs.len, 0).?;
    var exp: u8 = 1;
    try testing.expectEqual(PRISM_OK, generated.prism_accordion_expanded(h, 0, &exp));
    try testing.expectEqual(@as(u8, 0), exp); // starts collapsed
    try testing.expectEqual(PRISM_OK, generated.prism_accordion_toggle(h, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_accordion_expanded(h, 0, &exp));
    try testing.expectEqual(@as(u8, 1), exp);
    // The header/back-pointer fixup: layout + render must not crash (the whole point of the fixup —
    // a dangling `_accordion` would garbage-read on ANY subsequent toggle through the header path).
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 40, 10));
    try testing.expectEqual(cabi.PRISM_ERR_ARG, generated.prism_accordion_toggle(h, 99));
}

test "Accordion: over AccordionMaxSections is rejected" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    var secs: [prism.AccordionMaxSections + 1]generated.PrismSectionDesc = undefined;
    for (&secs) |*s| {
        const c = generated.prism_textblock_new(t, "x", 1).?;
        s.* = .{ .title_ptr = "T", .title_len = 1, .content = c };
    }
    const h = generated.prism_accordion_new(t, &secs, secs.len, 0);
    try testing.expect(h == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "TreeView: built from a flattened pre-order+depth desc renders the expected indented rows" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    // src (depth0, expanded) -> a (depth1), b(depth1); docs (depth0, collapsed, has a hidden child)
    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "src", .label_len = 3, .depth = 0, .expanded = 1 },
        .{ .label_ptr = "a", .label_len = 1, .depth = 1, .expanded = 0 },
        .{ .label_ptr = "b", .label_len = 1, .depth = 1, .expanded = 0 },
        .{ .label_ptr = "docs", .label_len = 4, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "hidden", .label_len = 6, .depth = 1, .expanded = 0 },
    };
    const h = generated.prism_treeview_new(t, &nodes, nodes.len).?;
    var count: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_row_count(h, &count));
    try testing.expectEqual(@as(u32, 4), count); // src, a, b, docs -- "hidden" pruned (docs collapsed)
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 20, 10));
    var row0: [64]u8 = undefined;
    const r0len = readRow(t, 0, &row0);
    try testing.expect(std.mem.find(u8, row0[0..r0len], "src") != null);
    var row1: [64]u8 = undefined;
    const r1len = readRow(t, 1, &row1);
    try testing.expect(std.mem.find(u8, row1[0..r1len], "a") != null);
}

test "TreeView: prism_treeview_key drives real expand/collapse + cursor nav through the control's own on_keystroke" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "one", .label_len = 3, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "kid", .label_len = 3, .depth = 1, .expanded = 0 },
    };
    const h = generated.prism_treeview_new(t, &nodes, nodes.len).?;
    var count: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_row_count(h, &count));
    try testing.expectEqual(@as(u32, 1), count); // collapsed: only "one"
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_key(h, kw(Keystroke.key(.arrow_right)), &consumed)); // Right: expand
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_row_count(h, &count));
    try testing.expectEqual(@as(u32, 2), count); // "one" + "kid"
    const tv = cabi.nodeOf(h).?.bodyOf(.treeview).?;
    try testing.expectEqual(@as(usize, 0), tv.cursor);
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_set_cursor(h, 1));
    try testing.expectEqual(@as(usize, 1), tv.cursor);
}

test "TreeView: an empty forest is a valid, zero-row control" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = generated.prism_treeview_new(t, null, 0).?;
    var count: u32 = 1;
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_row_count(h, &count));
    try testing.expectEqual(@as(u32, 0), count);
}

// ── 01M28K41M: the §3a strict depth-sequence rule (cabi.checkDepthSeq) ────────────────────────────────

test "TreeView: §3a rejects a nonzero first-row depth (was silently accepted as a depth-1 root)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "a", .label_len = 1, .depth = 1, .expanded = 0 },
    };
    try testing.expect(generated.prism_treeview_new(t, &nodes, nodes.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "TreeView: §3a rejects a child-group jump of +2 (was silently accepted, skipping level 1)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "a", .label_len = 1, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "b", .label_len = 1, .depth = 2, .expanded = 0 },
    };
    try testing.expect(generated.prism_treeview_new(t, &nodes, nodes.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "TreeView: §3a still rejects a shape that strands rows ([0,2,1]-shaped, R3's own case)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "a", .label_len = 1, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "b", .label_len = 1, .depth = 2, .expanded = 0 },
        .{ .label_ptr = "c", .label_len = 1, .depth = 1, .expanded = 0 },
    };
    try testing.expect(generated.prism_treeview_new(t, &nodes, nodes.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "List: ctor, set_selected round trip, bind/unbind, on_confirm fires with the right index" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const strs = [_][]const u8{ "aa", "bb", "cc" };
    const sa = ts.strArray(&strs);
    const h = generated.prism_list_new(t, &sa.ptrs, &sa.lens, strs.len).?;
    try testing.expectEqual(PRISM_OK, generated.prism_list_set_selected(h, 1, 1, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 20, 10));

    var hits: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*PrismControl, index: u32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* = index + 1000; // encode the fired index for the assertion below
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_list_on_confirm(h, Impl.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &hits));
    try testing.expectEqual(PRISM_OK, generated.prism_list_set_selected(h, 1, 2, 1)); // confirm=1 -> fires
    try testing.expectEqual(@as(u32, 1002), hits);

    const sig = cabi.prism_signal_u32_new(t, 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_list_bind_selected(h, sig));
    try testing.expectEqual(cabi.PRISM_ERR_STATE, generated.prism_list_set_selected(h, 1, 0, 0)); // R5 guard
    try testing.expectEqual(PRISM_OK, generated.prism_list_unbind_selected(h));
    try testing.expectEqual(PRISM_OK, generated.prism_list_set_selected(h, 0, 0, 0)); // clears, no longer guarded
}

test "TableView: ctor from a flat cell array, row cursor, header-click sort, key nav" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const cols = [_]generated.PrismTableColumnDesc{
        .{ .title_ptr = "Name", .title_len = 4, .width = 8 },
        .{ .title_ptr = "Val", .title_len = 3, .width = 4 },
    };
    const cells = [_][]const u8{ "b", "2", "a", "1" }; // 2 rows x 2 cols, row-major
    const sa = ts.strArray(&cells);
    const h = generated.prism_tableview_new(t, &cols, cols.len, &sa.ptrs, &sa.lens, cells.len, 2, null, 0).?;
    const tv = cabi.nodeOf(h).?.bodyOf(.tableview).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_row_cursor(h, 1));
    try testing.expectEqual(@as(usize, 1), tv.row_cursor.index());
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(h, 0)); // sort by Name asc
    try testing.expectEqual(@as(?usize, 0), tv.sort_col);
    try testing.expect(tv.sort_asc);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));
    // sorted: the data row "a/1" is shown above "b/2" (row 0 is the header)
    var r1: [64]u8 = undefined;
    var r2: [64]u8 = undefined;
    const r1len = readRow(t, 1, &r1);
    const r2len = readRow(t, 2, &r2);
    try testing.expect(std.mem.startsWith(u8, std.mem.trim(u8, r1[0..r1len], " "), "a"));
    try testing.expect(std.mem.startsWith(u8, std.mem.trim(u8, r2[0..r2len], " "), "b"));
    // key nav moves the DISPLAY cursor and reports it consumed
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_row_cursor(h, 0));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_key(h, kw(Keystroke.key(.arrow_down)), &consumed)); // Down
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(usize, 1), tv.row_cursor.index());
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_key(h, kw(Keystroke.key(.arrow_up)), &consumed));
    try testing.expectEqual(@as(usize, 0), tv.row_cursor.index());
}

test "TableView: cells_n must equal rows_n * cols_n" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const cols = [_]generated.PrismTableColumnDesc{.{ .title_ptr = "A", .title_len = 1, .width = 4 }};
    const cells = [_][]const u8{"x"};
    var ptrs: [1]?[*]const u8 = .{cells[0].ptr};
    var lens: [1]usize = .{cells[0].len};
    const h = generated.prism_tableview_new(t, &cols, cols.len, &ptrs, &lens, 1, 2, null, 0); // claims 2 rows, only 1 cell
    try testing.expect(h == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

// ── TableView control columns: the per-CELL invoke callback (01M28J533, ABI major 4) ─────────────────
// Fixture: 3 rows x 2 columns, column 1 a CONTROL column (one cell button per row). Every test below
// drives the SAME shape so a failure names the behavior, not the setup.

const CellFire = struct {
    var n: usize = 0;
    var last_row: u32 = 0xFFFF_FFFF;
    var last_col: u32 = 0xFFFF_FFFF;
    var last_user: ?*anyopaque = null;
    fn reset() void {
        n = 0;
        last_row = 0xFFFF_FFFF;
        last_col = 0xFFFF_FFFF;
        last_user = null;
    }
    fn cb(_: ?*PrismControl, row: u32, col: u32, user: ?*anyopaque) callconv(.c) void {
        n += 1;
        last_row = row;
        last_col = col;
        last_user = user;
    }
};

const TV_COLS = [_]generated.PrismTableColumnDesc{
    .{ .title_ptr = "Name", .title_len = 4, .width = 6 },
    .{ .title_ptr = "Do", .title_len = 2, .width = 6 },
};
/// 3 rows x 2 cols, row-major; column 0 deliberately NOT in sorted order, so a `click_header` sort
/// really permutes (the sort-related assertions below would be vacuous on pre-sorted data).
const TV_CELLS = [_][]const u8{ "c", "x", "a", "y", "b", "z" };

fn tvNew(t: ?*cabi.PrismTree, buttons: []const generated.PrismCellButtonDesc) !?*PrismControl {
    const sa = ts.strArray(&TV_CELLS);
    return generated.prism_tableview_new(
        t,
        &TV_COLS,
        TV_COLS.len,
        &sa.ptrs,
        &sa.lens,
        TV_CELLS.len,
        3,
        if (buttons.len > 0) buttons.ptr else null,
        buttons.len,
    );
}

/// The three cell buttons of column 1, one per data row.
fn tvButtons() [3]generated.PrismCellButtonDesc {
    return .{
        .{ .row = 0, .col = 1, .label_ptr = "R0", .label_len = 2, .cap = 0, .invoke_caps_ptr = null, .invoke_caps_len = 0 },
        .{ .row = 1, .col = 1, .label_ptr = "R1", .label_len = 2, .cap = 0, .invoke_caps_ptr = null, .invoke_caps_len = 0 },
        .{ .row = 2, .col = 1, .label_ptr = "R2", .label_len = 2, .cap = 0, .invoke_caps_ptr = null, .invoke_caps_len = 0 },
    };
}

/// The x of column `ci`'s first cell (col 0 starts at 0; each column advances width + the 1-cell gutter).
fn tvColX(ci: u16) u16 {
    return if (ci == 0) 0 else (TV_COLS[0].width + 1);
}

/// Press at (x, y) on the table, presenting `caps` — the routing a POINTER backend performs
/// (`prism.pointerDown`: hit-test the arranged tree, then cap-checked `.invoke` on the hit). The ABI's
/// own click route, `prism_tree_pointer`, needs a PIXEL layout (c-abi.md §9c) while this fixture is on
/// the CELL seam, so a cell button's CLICK path is exercised through the library call both that export
/// and the native backend make — the same `Control` tree, reached through this node's handle.
fn tvPress(h: ?*PrismControl, x: u16, y: u16, caps: prism.CapSet) void {
    _ = prism.pointerDown(cabi.nodeOf(h).?.control(), x, y, caps);
}

test "TableView cell buttons: a click fires on_cell_invoke with THAT cell's (row, col)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btns = tvButtons();
    const h = (try tvNew(t, &btns)).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_cell_invoke(h, CellFire.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));

    // Row 1's button (display row 1 == data row 1: no sort is active), at the control column's x.
    CellFire.reset();
    tvPress(h, tvColX(1), 2, .{});
    try testing.expectEqual(@as(usize, 1), CellFire.n);
    try testing.expectEqual(@as(u32, 1), CellFire.last_row);
    try testing.expectEqual(@as(u32, 1), CellFire.last_col);

    // The PAIRED positive that defeats a constant: a DIFFERENT cell reports a different row.
    CellFire.reset();
    tvPress(h, tvColX(1), 3, .{});
    try testing.expectEqual(@as(usize, 1), CellFire.n);
    try testing.expectEqual(@as(u32, 2), CellFire.last_row);
    try testing.expectEqual(@as(u32, 1), CellFire.last_col);
}

test "TableView cell buttons: a press OUTSIDE the button fires nothing (with the inside press as its positive)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btns = tvButtons();
    const h = (try tvNew(t, &btns)).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_cell_invoke(h, CellFire.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));

    // The TEXT cell of the same row (column 0): inside the table, inside the row, outside every button.
    CellFire.reset();
    tvPress(h, tvColX(0), 2, .{});
    try testing.expectEqual(@as(usize, 0), CellFire.n);

    // The HEADER line (y = 0) — the control column's x, but chrome, not a data row.
    CellFire.reset();
    tvPress(h, tvColX(1), 0, .{});
    try testing.expectEqual(@as(usize, 0), CellFire.n);

    // BELOW the last data row (3 rows: y = 1..3), still inside the laid-out table rect.
    CellFire.reset();
    tvPress(h, tvColX(1), 5, .{});
    try testing.expectEqual(@as(usize, 0), CellFire.n);

    // The paired positive, same tree and same callback: the button ITSELF still fires. Without this an
    // implementation that never wired the callback at all would pass every assertion above.
    CellFire.reset();
    tvPress(h, tvColX(1), 2, .{});
    try testing.expectEqual(@as(usize, 1), CellFire.n);
    try testing.expectEqual(@as(u32, 1), CellFire.last_row);
}

test "TableView cell buttons: Enter on the cell cursor fires the cell the cursor LIGHTS, under a sort too" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btns = tvButtons();
    const h = (try tvNew(t, &btns)).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_cell_invoke(h, CellFire.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_key(h, kw(Keystroke.key(.arrow_right)), &consumed)); // Right → col 1

    // UNSORTED: display 1 == data 1.
    CellFire.reset();
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_row_cursor(h, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_key(h, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(usize, 1), CellFire.n);
    try testing.expectEqual(@as(u32, 1), CellFire.last_row);

    // SORTED ascending on column 0 ("c","a","b" → display 0,1,2 = data 1,2,0): the cursor still names
    // display row 1, which is now data row 2. The keyboard must fire the cell the cursor LIGHTS
    // (refreshCellFocus lights sortedRow(row_cursor)), not the same-numbered data row.
    CellFire.reset();
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(h, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_row_cursor(h, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_key(h, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(usize, 1), CellFire.n);
    try testing.expectEqual(@as(u32, 2), CellFire.last_row);
    try testing.expectEqual(@as(u32, 1), CellFire.last_col);
}

test "TableView cell buttons: a cap-gated cell is DENIED without the cap and fires WITH it (both paths)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ADMIN: u16 = 7;
    const admin_caps = [_]u16{ADMIN};
    var btns = tvButtons();
    btns[1].cap = ADMIN; // row 1's button needs ADMIN…
    btns[1].invoke_caps_ptr = &admin_caps; // …and PRESENTS it on keyboard activation (per cell)
    btns[1].invoke_caps_len = admin_caps.len;
    const h = (try tvNew(t, &btns)).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_cell_invoke(h, CellFire.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));

    // Pointer with NO caps: the cap-check denies it, silently by design.
    CellFire.reset();
    tvPress(h, tvColX(1), 2, .{});
    try testing.expectEqual(@as(usize, 0), CellFire.n);

    // The same press presenting ADMIN fires it (the paired positive — otherwise "never fires" passes).
    CellFire.reset();
    tvPress(h, tvColX(1), 2, .{ .held = cabi.capsOf(&admin_caps) });
    try testing.expectEqual(@as(usize, 1), CellFire.n);
    try testing.expectEqual(@as(u32, 1), CellFire.last_row);

    // …and the KEYBOARD is not weaker than the pointer (the BUG-3 class, CHANGELOG 2026-09-14): row 1's
    // own invoke_caps present ADMIN, so Enter on it fires. Row 0 has no cap to need — its Enter fires too,
    // which is the negative's paired positive: this assertion pair fails an implementation that ignores
    // per-cell invoke_caps in EITHER direction.
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_key(h, kw(Keystroke.key(.arrow_right)), &consumed)); // Right → col 1
    CellFire.reset();
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_row_cursor(h, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_key(h, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(usize, 1), CellFire.n);
    try testing.expectEqual(@as(u32, 1), CellFire.last_row);
    CellFire.reset();
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_row_cursor(h, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_key(h, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(usize, 1), CellFire.n);
    try testing.expectEqual(@as(u32, 0), CellFire.last_row);
}

test "TableView cell buttons: a callback that MUTATES the model leaves the table's own iteration intact" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btns = tvButtons();
    const h = (try tvNew(t, &btns)).?;
    // The callback re-enters the control it fired from and changes the very state the table iterates by:
    // it re-sorts (rebuilding the row permutation and every cell's focus bit) and moves the row cursor,
    // from INSIDE the activation the table is still unwinding.
    const Mutating = struct {
        var handle: ?*PrismControl = null;
        var fires: usize = 0;
        var rows: [4]u32 = .{ 0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF };
        fn cb(_: ?*PrismControl, row: u32, _: u32, _: ?*anyopaque) callconv(.c) void {
            if (fires < rows.len) rows[fires] = row;
            fires += 1;
            _ = generated.prism_tableview_click_header(handle, 0); // re-sort under our own feet
            _ = generated.prism_tableview_set_row_cursor(handle, 0);
        }
    };
    Mutating.handle = h;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_cell_invoke(h, Mutating.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_key(h, kw(Keystroke.key(.arrow_right)), &consumed)); // Right → the
    // control column, so the cell-focus invariant below has a cell to name at all.

    tvPress(h, tvColX(1), 2, .{});
    try testing.expectEqual(@as(usize, 1), Mutating.fires); // fired ONCE — the re-sort did not re-enter it
    try testing.expectEqual(@as(u32, 1), Mutating.rows[0]); // …for the cell that was actually pressed

    // The mutation REALLY happened (without this the test proves nothing about re-entrancy): the sort is
    // active, so display order is now the sorted one — row_text reads the permuted rows. The re-sort ran
    // inside the callback and only invalidated, so repaint first (and assert it DID repaint: a frame that
    // painted nothing would let the pre-sort surface answer the question).
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    var buf: [64]u8 = undefined;
    var needed: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_row_text(t, 1, &buf, buf.len, &needed));
    try testing.expect(std.mem.startsWith(u8, buf[0..needed], "a")); // "c","a","b" sorted → "a" first
    // …and the table still agrees with itself: exactly ONE cell button is focused, and it is the one the
    // (re-sorted) cursor names — the invariant a corrupted iteration breaks.
    const node = cabi.nodeOf(h).?;
    const tv = node.bodyOf(.tableview).?;
    var focused: usize = 0;
    var focused_ri: prism.DataRow = .at(0);
    for (0..3) |ri| {
        if (tv.items[ri].fields[1].focused) {
            focused += 1;
            focused_ri = .at(ri);
        }
    }
    try testing.expectEqual(@as(usize, 1), focused);
    try testing.expectEqual(tv.sortedRow(tv.row_cursor), focused_ri);

    // And the control still ROUTES correctly afterwards: the next press on a laid-out cell fires exactly
    // once more, for the row under the pointer in the NEW display order (display 1 → data 2 after the
    // ascending sort of "c","a","b").
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));
    Mutating.fires = 0;
    tvPress(h, tvColX(1), 2, .{});
    try testing.expectEqual(@as(usize, 1), Mutating.fires);
    try testing.expectEqual(@as(u32, 2), Mutating.rows[0]);
}

test "TableView cell buttons: a mis-keyed descriptor array is PRISM_ERR_ARG, never a silently misplaced cell" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const base = tvButtons();

    { // a column index past the schema
        var bad = base;
        bad[2].col = 9;
        try testing.expect((try tvNew(t, &bad)) == null);
        try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    }
    { // a row index past the data rows
        var bad = base;
        bad[2].row = 3;
        try testing.expect((try tvNew(t, &bad)) == null);
        try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    }
    { // a HOLE: rows 0 and 2 of a column, no row 1 — `Column.buttons` cannot express the gap
        const holed = [_]generated.PrismCellButtonDesc{ base[0], base[2] };
        try testing.expect((try tvNew(t, &holed)) == null);
        try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    }
    { // the same (row, col) twice
        const dup = [_]generated.PrismCellButtonDesc{ base[0], base[0] };
        try testing.expect((try tvNew(t, &dup)) == null);
        try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    }
    { // a caps (ptr, len) pair with a NULL pointer and a nonzero length
        var bad = base;
        bad[1].invoke_caps_len = 2;
        try testing.expect((try tvNew(t, &bad)) == null);
        try testing.expectEqual(cabi.PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    }
    // The paired positive: the SAME fixture, correctly keyed, constructs — so the rejections above are
    // the keying being checked, not the fixture being broken.
    try testing.expect((try tvNew(t, &base)) != null);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_last_error(t));
    // …and a PARTIAL column (rows 0..k-1 with k < rows_n) is legal — the tail rows stay text cells.
    const partial = [_]generated.PrismCellButtonDesc{ base[0], base[1] };
    try testing.expect((try tvNew(t, &partial)) != null);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_last_error(t));
}

test "TableView cell buttons: on_cell_invoke is PRISM_ERR_KIND on a wrong-kind handle, and the user pointer rides through" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const other = generated.prism_avatar_new(t, "Z", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_tableview_on_cell_invoke(other, CellFire.cb));

    const btns = tvButtons();
    const h = (try tvNew(t, &btns)).?;
    var owner: u32 = 0xC0FFEE;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &owner));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_cell_invoke(h, CellFire.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));
    CellFire.reset();
    tvPress(h, tvColX(1), 1, .{});
    try testing.expectEqual(@as(usize, 1), CellFire.n);
    try testing.expectEqual(@as(?*anyopaque, @ptrCast(&owner)), CellFire.last_user);
}

test "Breadcrumb: activate fires on_invoke with the right index; a denied cap does not fire" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const segs = [_]generated.PrismSegmentDesc{
        .{ .label_ptr = "Home", .label_len = 4, .cap = cabi.PRISM_CAP_PUBLIC },
        .{ .label_ptr = "Docs", .label_len = 4, .cap = 42 },
    };
    const h = generated.prism_breadcrumb_new(t, &segs, segs.len).?;
    var last_index: u32 = 999;
    const Impl = struct {
        fn cb(_: ?*PrismControl, index: u32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* = index;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_breadcrumb_on_invoke(h, Impl.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &last_index));
    try testing.expectEqual(PRISM_OK, generated.prism_breadcrumb_activate(h, 0, null, 0)); // PUBLIC segment
    try testing.expectEqual(@as(u32, 0), last_index);
    // segment 1 needs cap 42 -- PUBLIC-only caller is denied, and on_invoke must NOT fire.
    try testing.expectEqual(PRISM_ERR_DENIED, generated.prism_breadcrumb_activate(h, 1, null, 0));
    try testing.expectEqual(@as(u32, 0), last_index); // unchanged
    const held = [_]u16{42};
    try testing.expectEqual(PRISM_OK, generated.prism_breadcrumb_activate(h, 1, &held, held.len));
    try testing.expectEqual(@as(u32, 1), last_index);
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_breadcrumb_activate(h, 9, null, 0));
}

test "ContextMenu: separator is skipped by highlight/move; activate fires on_invoke; cap-denied does not" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Open", .label_len = 4, .cap = cabi.PRISM_CAP_PUBLIC, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "", .label_len = 0, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 1, .depth = 0 },
        .{ .label_ptr = "Delete", .label_len = 6, .cap = 7, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const h = generated.prism_contextmenu_new(t, &items, items.len).?;
    var hi: u32 = 999;
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_highlight(h, &hi));
    try testing.expectEqual(@as(u32, 0), hi); // starts on the first selectable row ("Open")

    var fired: u32 = 0;
    const Impl = struct {
        fn cb(_: ?*PrismControl, index: u32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* = index + 1;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_on_invoke(h, Impl.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &fired));

    var out_fired: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_activate(h, null, 0, &out_fired));
    try testing.expectEqual(@as(u8, 1), out_fired);
    try testing.expectEqual(@as(u32, 1), fired); // "Open" (index 0) fired

    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(h, 1)); // skips the separator -> "Delete"
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_highlight(h, &hi));
    try testing.expectEqual(@as(u32, 2), hi);
    out_fired = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_activate(h, null, 0, &out_fired)); // no cap 7
    try testing.expectEqual(@as(u8, 0), out_fired);
    try testing.expectEqual(@as(u32, 1), fired); // unchanged
    const held = [_]u16{7};
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_activate(h, &held, held.len, &out_fired));
    try testing.expectEqual(@as(u8, 1), out_fired);
    try testing.expectEqual(@as(u32, 3), fired); // "Delete" (index 2) fired
}

// ── ContextMenu submenu cascade (01M28J4MT, c-abi.md §9b) ──────────────────────────────────────────────

test "ContextMenu cascade: a 3-level menu builds the right tree and on_invoke reports the flat index at any depth" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    // 0 File(branch) -> 1 "Open Recent"(branch) -> 2 doc1.txt(leaf), 3 doc2.txt(leaf); 4 Edit(leaf, sibling of File)
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "File", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Open Recent", .label_len = 11, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
        .{ .label_ptr = "doc1.txt", .label_len = 8, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 2 },
        .{ .label_ptr = "doc2.txt", .label_len = 8, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 2 },
        .{ .label_ptr = "Edit", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const root = generated.prism_contextmenu_new(t, &items, items.len).?;
    var fired: u32 = 999;
    const Impl = struct {
        fn cb(_: ?*PrismControl, index: u32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* = index;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_on_invoke(root, Impl.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(root, &fired));

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, root, 40, 20));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(root, 2, 2));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(root, 1)); // opened without the keyboard: nothing highlighted, Down lands on the first row

    // root.highlight starts on "File" (first selectable) -- open its submenu.
    const file_sub = generated.prism_contextmenu_open_submenu(root, null, 0).?;
    // "Open Recent" is the only row at this level -- itself a branch -- open ITS submenu.
    const openrecent_sub = generated.prism_contextmenu_open_submenu(file_sub, null, 0).?;
    // "doc1.txt" is highlighted first; activating it fires on_invoke with its FLAT index (2), even
    // though it's two levels deep.
    var out_fired: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_activate(openrecent_sub, null, 0, &out_fired));
    try testing.expectEqual(@as(u8, 1), out_fired);
    try testing.expectEqual(@as(u32, 2), fired);

    // move to doc2.txt and activate -- flat index 3.
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(openrecent_sub, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_activate(openrecent_sub, null, 0, &out_fired));
    try testing.expectEqual(@as(u32, 3), fired);

    // on_invoke is root-only: registering/reading it against a cascade child is PRISM_ERR_STATE.
    try testing.expectEqual(PRISM_ERR_STATE, generated.prism_contextmenu_on_invoke(file_sub, Impl.cb));
    // opening a root a second time (already open) is PRISM_ERR_STATE.
    try testing.expectEqual(PRISM_ERR_STATE, generated.prism_contextmenu_open(root, 3, 3));
    // opening the ROOT itself as if it were a cascade child target is meaningless; opening on the child
    // handle directly (a cascade child) is refused too.
    try testing.expectEqual(PRISM_ERR_STATE, generated.prism_contextmenu_open(file_sub, 0, 0));
}

test "ContextMenu open: before any projection has composited (no layer bounds) is PRISM_ERR_STATE, and nothing is pushed" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "File", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const root = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_ERR_STATE, generated.prism_contextmenu_open(root, 1, 1));
    try testing.expectEqual(@as(usize, 0), tree.overlay.count);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, root, 40, 20));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(root, 1, 1));
    try testing.expectEqual(@as(usize, 1), tree.overlay.count);
}

test "prism_tree_semantic projects tree.overlay: an open menu and its cascade float after the root as layers, the top one owning the keys; an owner-only menu stays out of a PUBLIC stream" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "OK", 2).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "File", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Open", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
        .{ .label_ptr = "Quit", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, btn, 40, 20));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(menu, 1, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(menu, 1)); // a pointer open highlights nothing: Down lands on "File"
    _ = generated.prism_contextmenu_open_submenu(menu, null, 0).?; // "File" -> its child, above the root menu

    const Scan = struct { layers: usize = 0, keys_at: usize = 0, names: [8][]const u8 = undefined, n: usize = 0 };
    const scan = struct {
        fn run(bytes: []const u8) !Scan {
            try testing.expect(prism.streamWellFormed(bytes));
            var s = Scan{};
            var rd = prism.SemWireReader.init(bytes);
            while (rd.next()) |e| switch (e.kind) {
                .layer => {
                    s.layers += 1;
                    if (e.keys) s.keys_at = s.layers;
                },
                .open => if (e.name.len > 0 and s.n < s.names.len) {
                    s.names[s.n] = e.name;
                    s.n += 1;
                },
                else => {},
            };
            return s;
        }
    }.run;

    var buf: [1024]u8 = undefined;
    var len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, btn, null, 0, &buf, buf.len, &len));
    var s = try scan(buf[0..len]);
    try testing.expectEqual(@as(usize, 2), s.layers); // the root menu, then its cascade child
    try testing.expectEqual(@as(usize, 2), s.keys_at); // the child — the topmost — owns the keys
    try testing.expectEqualStrings("OK", s.names[0]); // the root first…
    try testing.expectEqualStrings("File", s.names[1]); // …then the menu…
    try testing.expectEqualStrings("Quit", s.names[2]);
    try testing.expectEqualStrings("Open", s.names[3]); // …then the child it cascades into

    // Owner-only root menu: a PUBLIC stream carries neither it NOR the child floating from it; the
    // holder of the cap sees both.
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_observe_cap(menu, 9, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, btn, null, 0, &buf, buf.len, &len));
    s = try scan(buf[0..len]);
    try testing.expectEqual(@as(usize, 0), s.layers);
    try testing.expect(std.mem.find(u8, buf[0..len], "Open") == null);
    const held = [_]u16{9};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, btn, &held, held.len, &buf, buf.len, &len));
    s = try scan(buf[0..len]);
    try testing.expectEqual(@as(usize, 2), s.layers);
}

test "ContextMenu cascade: reopening the branch already open returns the SAME child handle unchanged" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Edit", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Undo", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
    };
    const root = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, root, 40, 20));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(root, 0, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(root, 1)); // opened without the keyboard: nothing highlighted, Down lands on the first row
    const first = generated.prism_contextmenu_open_submenu(root, null, 0).?;
    const second = generated.prism_contextmenu_open_submenu(root, null, 0).?;
    try testing.expectEqual(first, second);
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_close_submenu(root));
    // Re-opening after a close re-inits in place but REUSES the same Node -- same handle again.
    const third = generated.prism_contextmenu_open_submenu(root, null, 0).?;
    try testing.expectEqual(first, third);
}

test "ContextMenu cascade: a pointer press on a root leaf under an open child closes the child too (01M93YAKB)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    // 0 Edit (branch) -> 1 Undo; 2 View (leaf of the ROOT)
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Edit", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Undo", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
        .{ .label_ptr = "View", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const root = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, root, 60, 20));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(root, 2, 2));
    const r = tree.overlay.entries[0].rect;
    tree.overlay.entries[0].control.arrange(r);
    // The C ABI exposes no cell-pointer export (prism_tree_pointer_event is the pixel seam), so route through a
    // library router over the tree's own overlay, as a cell host does.
    var inert = prism.ContextMenu.init(&.{});
    var router = prism.PointerRouter{};
    const scene = prism.PointerScene{ .root = &inert.control, .overlay = &tree.overlay };
    // "Edit": the press opens the child.
    _ = router.input(scene, .{ .move = .{ .x = r.x + 2, .y = r.y + 1 } });
    _ = router.input(scene, .{ .down = .{ .x = r.x + 2, .y = r.y + 1, .button = .primary } });
    _ = router.input(scene, .{ .up = .{ .x = r.x + 2, .y = r.y + 1, .button = .primary } });
    try testing.expectEqual(@as(usize, 2), tree.overlay.count);
    // "View", a leaf of the root, under the open child.
    _ = router.input(scene, .{ .move = .{ .x = r.x + 2, .y = r.y + 2 } });
    _ = router.input(scene, .{ .down = .{ .x = r.x + 2, .y = r.y + 2, .button = .primary } });
    _ = router.input(scene, .{ .up = .{ .x = r.x + 2, .y = r.y + 2, .button = .primary } });
    try testing.expectEqual(@as(usize, 0), tree.overlay.count);
    try testing.expectEqual(@as(?usize, null), tree.overlay.keyOwner());
}

test "ContextMenu cascade: §3a rejects a separator followed by a deeper row (a separator can't be a branch)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "", .label_len = 0, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 1, .depth = 0 },
        .{ .label_ptr = "kid", .label_len = 3, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
    };
    try testing.expect(generated.prism_contextmenu_new(t, &items, items.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "ContextMenu cascade: §3a rejects a nonzero first-row depth and a +2 jump" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const bad_first = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "a", .label_len = 1, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
    };
    try testing.expect(generated.prism_contextmenu_new(t, &bad_first, bad_first.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));

    const bad_jump = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "a", .label_len = 1, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "b", .label_len = 1, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 2 },
    };
    try testing.expect(generated.prism_contextmenu_new(t, &bad_jump, bad_jump.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "ContextMenu cascade: a branch with 65 direct children is PRISM_ERR_ARG (PRISM_MAX_SUB_ITEMS = 64)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    var items: [66]generated.PrismMenuItemDesc = undefined;
    items[0] = .{ .label_ptr = "root", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 };
    var i: usize = 0;
    while (i < 65) : (i += 1) {
        items[i + 1] = .{ .label_ptr = "k", .label_len = 1, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 };
    }
    try testing.expect(generated.prism_contextmenu_new(t, &items, items.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));

    // 64 direct children is exactly the cap -- accepted.
    var items64: [65]generated.PrismMenuItemDesc = undefined;
    items64[0] = .{ .label_ptr = "root", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 };
    i = 0;
    while (i < 64) : (i += 1) {
        items64[i + 1] = .{ .label_ptr = "k", .label_len = 1, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 };
    }
    try testing.expect(generated.prism_contextmenu_new(t, &items64, items64.len) != null);
}

test "ContextMenu cascade: per-child cap attenuation is baked in at construction (an over-broad child cap leaves the row unfireable)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    // branch cap=5; child declares cap=9 (not <=5, not PUBLIC) -> attenuated to no cap -> never fires.
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Branch", .label_len = 6, .cap = 5, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Over", .label_len = 4, .cap = 9, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
    };
    const root = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, root, 40, 20));
    const held5 = [_]u16{5};
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(root, 0, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(root, 1)); // opened without the keyboard: nothing highlighted, Down lands on the first row
    const child = generated.prism_contextmenu_open_submenu(root, &held5, held5.len).?;
    var out_fired: u8 = 0;
    // Holding cap 5 (the branch's own cap, NOT 9) still can't fire "Over" -- it was attenuated to no cap.
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_activate(child, &held5, held5.len, &out_fired));
    try testing.expectEqual(@as(u8, 0), out_fired);
}

// ── review-3 fixes (01M28T85G) ────────────────────────────────────────────────────────────────────

test "ContextMenu cascade: a REOPENED child keeps its Node-owned control fields -- ctx, name, actions" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Edit", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Undo", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
        .{ .label_ptr = "Redo", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
    };
    const root = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, root, 40, 20));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(root, 0, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(root, 1)); // opened without the keyboard: nothing highlighted, Down lands on the first row
    const child = generated.prism_contextmenu_open_submenu(root, null, 0).?;
    // A binding adopts the child once (c-abi.md §9b): a name, a user pointer, a caller action.
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_name(child, "Sub", 3));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(child, @backingInt(prism.Verb.invoke), 0, countingCb));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(child, 1)); // highlight "Redo"
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_close_submenu(root));

    const again = generated.prism_contextmenu_open_submenu(root, null, 0).?;
    try testing.expectEqual(child, again);
    const node = cabi.nodeOf(again).?;
    // Every Node-owned field survives the reopen -- a re-init used to null `ctx` (the trampoline's only
    // way back to the Node) and drop the name and the action slot the caller registered.
    try testing.expectEqualStrings("Sub", node.control().name); // (`ctx` is proved by the invoke below firing through it)
    try testing.expectEqual(@as(usize, 1), node.control().actions.len);
    g_invoke_hits = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(again, @backingInt(prism.Verb.invoke), null, 0));
    try testing.expectEqual(@as(u32, 1), g_invoke_hits);
    // What a reopen DOES reset: the highlight is back on the first row, as for a fresh open.
    var hi: u32 = 99;
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_highlight(again, &hi));
    try testing.expectEqual(@as(u32, 0), hi);
}

test "ContextMenu cascade child and the Repl-owned popup are born parented -- no layout ctor can adopt them" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Edit", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Undo", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
    };
    const root = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, root, 40, 20));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(root, 0, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(root, 1)); // opened without the keyboard: nothing highlighted, Down lands on the first row
    const child = generated.prism_contextmenu_open_submenu(root, null, 0).?;
    const kids = [_]?*PrismControl{child};
    try testing.expect(generated.prism_stackpanel_new(t, 0, &kids, kids.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));

    const repl = generated.prism_repl_new(t).?;
    const Impl = struct {
        fn cb(_: ?*PrismControl, _: ?[*]const u8, _: usize, sink: ?*cabi.PrismStrSink, _: ?*anyopaque) callconv(.c) u8 {
            _ = cabi.prism_strsink_push(sink, "one", 3);
            return 1;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_candidates(repl, Impl.cb));
    const popup = generated.prism_repl_popup(repl).?;
    const pkids = [_]?*PrismControl{popup};
    try testing.expect(generated.prism_stackpanel_new(t, 0, &pkids, pkids.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

/// The fg of the menu row at surface row `y` (its first interior cell) — the highlight is inked in the
/// theme accent, so this reads which row the LAST PAINT highlighted.
fn menuRowFg(t: ?*PrismTree, x: u16, y: u16) prism.Color {
    return cabi.treeOf(t).?.surface.?.at(x, y).fg;
}

test "ContextMenu: a highlight move alone repaints -- the entry's own invalidation reaches the frame" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const base = generated.prism_textblock_new(t, "base", 4).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Cut", .label_len = 3, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Copy", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, base, 20, 6));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(menu, 2, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(menu, 1)); // opened without the keyboard: nothing highlighted, Down lands on the first row
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    const accent = cabi.treeOf(t).?.surface.?.theme.color(.accent);
    try testing.expectEqual(accent, menuRowFg(t, 3, 2)); // row 0 ("Cut") highlighted
    try testing.expect(menuRowFg(t, 3, 3) != accent);

    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(menu, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted); // the move alone dirties the frame (was: 0, stale highlight)
    try testing.expectEqual(accent, menuRowFg(t, 3, 3)); // the highlight MOVED on the surface
    try testing.expect(menuRowFg(t, 3, 2) != accent);
}

test "OverlayLayer: a headless frame polled during a run can't steal the loop's change, and the running loop's bounds win" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const base = generated.prism_textblock_new(t, "base", 4).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Cut", .label_len = 3, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, base, 10, 4));
    // Simulate `prism_tree_run` being up: its loop has published an 80x30 terminal and seen the layer.
    tree.running = true;
    defer tree.running = false;
    tree.overlay.bounds = .{ .w = 80, .h = 30 };
    var loop_seen: u32 = 0;
    _ = tree.overlay.changedSince(&loop_seen);
    // A host's on_tick opens a menu far to the right, then polls the headless seam.
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(menu, 60, 20));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, base, 10, 4)); // a headless poll mid-run
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    // The loop still sees the open (it had its own generation, not a shared bit the frame just cleared)…
    try testing.expect(tree.overlay.changedSince(&loop_seen));
    // …and the menu clamped against the LIVE 80x30 surface, not the 10x4 headless one.
    const r = tree.overlay.entries[0].rect;
    try testing.expectEqual(@as(u16, 60), r.x);
    try testing.expectEqual(@as(u16, 20), r.y);
    try testing.expectEqual(prism.Size{ .w = 80, .h = 30 }, tree.overlay.bounds.?);
}

test "ContextMenu owns the keyboard as the top overlay entry: Down/Right/Enter/Escape through prism_tree_key, caps via set_invoke_caps" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const base_btn = generated.prism_button_new(t, "Base", 4).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(base_btn, @backingInt(prism.Verb.invoke), 0, countingCb));
    var focus_items = [_]?*PrismControl{base_btn};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &focus_items, 1));
    // 0 Open(leaf) 1 More(branch, cap 7) -> 2 Deep(leaf, cap 7)
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Open", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "More", .label_len = 4, .cap = 7, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Deep", .label_len = 4, .cap = 7, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
    };
    const root = generated.prism_contextmenu_new(t, &items, items.len).?;
    var fired: u32 = 999;
    const Impl = struct {
        fn cb(_: ?*PrismControl, index: u32, ctx: ?*anyopaque) callconv(.c) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* = index;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_on_invoke(root, Impl.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(root, &fired));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, base_btn, 40, 20));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(root, 2, 2));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(root, 1)); // opened without the keyboard: nothing highlighted, Down lands on the first row
    var consumed: u8 = 0;
    const key = struct {
        fn press(tt: ?*PrismTree, k: u32) !u8 {
            var c: u8 = 0;
            try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(tt, k, &c));
            return c;
        }
    }.press;
    // Down moves the MENU's highlight; the base button behind it sees nothing.
    try testing.expectEqual(@as(u8, 1), try key(t, kw(Keystroke.key(.arrow_down))));
    var hi: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_highlight(root, &hi));
    try testing.expectEqual(@as(u32, 1), hi);
    // Right on the cap-7 branch without the cap: nothing opens (still consumed — the menu owns the key).
    try testing.expectEqual(@as(u8, 1), try key(t, kw(Keystroke.key(.arrow_right))));
    try testing.expectEqual(@as(usize, 1), tree.overlay.count);
    // Grant the keyboard cap 7, then Right opens the branch's child and it becomes the key owner.
    const held = [_]u16{7};
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(root, &held, held.len));
    try testing.expectEqual(@as(u8, 1), try key(t, kw(Keystroke.key(.arrow_right))));
    try testing.expectEqual(@as(usize, 2), tree.overlay.count);
    // Escape closes ONLY the child (the root is the top again) — and does not reach the base button.
    g_invoke_hits = 0;
    try testing.expectEqual(@as(u8, 1), try key(t, kw(Keystroke.key(.escape))));
    try testing.expectEqual(@as(usize, 1), tree.overlay.count);
    // Re-enter and fire the deep leaf with Enter: on_invoke reports its flat index and the WHOLE cascade closes.
    try testing.expectEqual(@as(u8, 1), try key(t, kw(Keystroke.key(.arrow_right))));
    try testing.expectEqual(@as(u8, 1), try key(t, kw(Keystroke.key(.enter))));
    try testing.expectEqual(@as(u32, 2), fired);
    try testing.expectEqual(@as(usize, 0), tree.overlay.count);
    try testing.expectEqual(@as(u32, 0), g_invoke_hits); // nothing leaked to the base button
    // With the menu gone, Enter reaches the focused base button again.
    consumed = try key(t, kw(Keystroke.key(.enter)));
    try testing.expectEqual(@as(u32, 1), g_invoke_hits);
}

test "ContextMenu: a level whose semantic face would silently drop rows or labels is PRISM_ERR_ARG, the root included" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    // 65 root rows (the semantic face holds 64): was accepted, with row 65 silently missing from the face.
    var rows65: [65]generated.PrismMenuItemDesc = undefined;
    for (&rows65) |*d| d.* = .{ .label_ptr = "k", .label_len = 1, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 };
    try testing.expect(generated.prism_contextmenu_new(t, &rows65, rows65.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_contextmenu_new(t, &rows65, 64) != null); // exactly the cap: fine
    // Labels past the name arena (64 rows x 65 bytes > 4096) on one level.
    const long: [65]u8 = @splat('x');
    var fat: [64]generated.PrismMenuItemDesc = undefined;
    for (&fat) |*d| d.* = .{ .label_ptr = &long, .label_len = long.len, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 };
    try testing.expect(generated.prism_contextmenu_new(t, &fat, fat.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    // A separator row costs nothing in the face: 64 rows + separators still fit.
    var with_sep: [66]generated.PrismMenuItemDesc = undefined;
    for (&with_sep, 0..) |*d, i| d.* = .{ .label_ptr = "k", .label_len = 1, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = @intFromBool(i % 33 == 32), .depth = 0 };
    try testing.expect(generated.prism_contextmenu_new(t, &with_sep, with_sep.len) != null);
}

test "Repl: a FOCUSED Repl gets Tab through prism_tree_key, and a bottom-row Repl's popup opens ABOVE its input row, on the surface" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = generated.prism_repl_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_candidates(h, oneCandidateCb));
    var focus_items = [_]?*PrismControl{h};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &focus_items, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 8)); // the Repl fills the surface
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.tab)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    const repl_node = cabi.nodeOf(h).?;
    try testing.expect(repl_node.body.repl.isPopupOpen()); // Tab reached the Repl (was: eaten by the ring)
    const r = tree.overlay.entries[0].rect;
    try testing.expect(r.y + r.h <= 7); // wholly above the input row (row 7)…
    try testing.expect(r.y + r.h <= 8); // …and on the 8-row surface, not below it
}

/// Candidates for the Repl popup-lifecycle tests below: one fixed row, so a Tab always opens the popup.
fn oneCandidateCb(_: ?*PrismControl, _: ?[*]const u8, _: usize, sink: ?*cabi.PrismStrSink, _: ?*anyopaque) callconv(.c) u8 {
    _ = cabi.prism_strsink_push(sink, "alpha", 5);
    return 1;
}

test "Repl popup: unwiring the seam while the popup is open is a COMPLETE close -- after a re-wire the next key reaches the Console" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = generated.prism_repl_new(t).?;
    const repl_node = cabi.nodeOf(h).?;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_candidates(h, oneCandidateCb));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_key(h, kw(Keystroke.key(.tab)), &consumed));
    try testing.expect(repl_node.body.repl.isPopupOpen());

    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_candidates(h, null)); // unwire while open
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_candidates(h, oneCandidateCb)); // re-wire
    try testing.expect(!repl_node.body.repl.isPopupOpen());
    try testing.expectEqual(PRISM_OK, generated.prism_repl_key(h, 'a', &consumed));
    try testing.expectEqualStrings("a", repl_node.body.repl.console.inputSlice()); // not swallowed by an invisible popup
}

test "Repl popup: a generic prism_tree_overlay_pop is a complete close -- the next key reaches the Console; Tab-then-Escape still closes via the Repl" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = generated.prism_repl_new(t).?;
    const repl_node = cabi.nodeOf(h).?;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_candidates(h, oneCandidateCb));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_key(h, kw(Keystroke.key(.tab)), &consumed));
    try testing.expect(repl_node.body.repl.isPopupOpen());

    // The negative: a host's generic pop (its own Escape policy) closes the popup completely.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_pop(t));
    try testing.expect(!repl_node.body.repl.isPopupOpen());
    try testing.expectEqual(PRISM_OK, generated.prism_repl_key(h, 'a', &consumed));
    try testing.expectEqualStrings("a", repl_node.body.repl.console.inputSlice());

    // The positive: the Repl's own Escape path still closes it, and leaves the input untouched.
    try testing.expectEqual(PRISM_OK, generated.prism_repl_key(h, kw(Keystroke.key(.tab)), &consumed));
    try testing.expect(repl_node.body.repl.isPopupOpen());
    try testing.expectEqual(PRISM_OK, generated.prism_repl_key(h, kw(Keystroke.key(.escape)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    var empty: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_is_empty(t, &empty));
    try testing.expectEqual(@as(u8, 1), empty);
    try testing.expectEqual(PRISM_OK, generated.prism_repl_key(h, 'b', &consumed));
    try testing.expectEqualStrings("ab", repl_node.body.repl.console.inputSlice());
}

/// Parse `#define <name> <digits>u` out of the committed header text.
fn headerDefine(header: []const u8, comptime name: []const u8) !u32 {
    const key = "#define " ++ name ++ " ";
    const at = std.mem.find(u8, header, key) orelse return error.MissingDefine;
    var p = at + key.len;
    while (p < header.len and header[p] == ' ') p += 1;
    const start = p;
    while (p < header.len and std.ascii.isDigit(header[p])) p += 1;
    return std.fmt.parseInt(u32, header[start..p], 10);
}

test "cabi: include/prism_c.h's PRISM_ABI_MAJOR/MINOR agree with prism_abi_version" {
    // The header is what a C/C# caller compiles against; the library is what it links. Nothing tied the
    // two -- the header said minor 0 while the library reported 1. This reads the COMMITTED header (the
    // cabi-check keeps it byte-equal to the generator's output) and fails the build on any disagreement.
    const header = @embedFile("prism_c_h");
    try testing.expectEqual(cabi.PRISM_ABI_MAJOR, try headerDefine(header, "PRISM_ABI_MAJOR"));
    try testing.expectEqual(cabi.PRISM_ABI_MINOR, try headerDefine(header, "PRISM_ABI_MINOR"));
    try testing.expectEqual(cabi.PRISM_SEM_WIRE_VERSION, try headerDefine(header, "PRISM_SEM_WIRE_VERSION"));
    // 01M970B84: the keystroke wire form replaced the translated-key table (c-abi.md §9j).
    try testing.expect(std.mem.indexOf(u8, header, "#define PRISM_CHORD(") != null);
    try testing.expect(std.mem.indexOf(u8, header, "PRISM_KEY_UP") == null);
}

test "cabi: include/prism_c.h ends with its extern \"C\" and include-guard close, so every declaration is inside both" {
    // The pointer stream's three exports once followed `#endif /* PRISM_C_H */`: outside the guard, and
    // outside `extern "C"`, so a C++ host compiled them with C++ linkage and could not link them.
    const header = @embedFile("prism_c_h");
    try testing.expect(std.mem.endsWith(u8, header, "#ifdef __cplusplus\n}\n#endif\n#endif /* PRISM_C_H */\n"));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, header, "#endif /* PRISM_C_H */"));
}

/// Parse `public const uint AbiMajor = <digits>u;` out of the C# binding's generated NativeMethods.Generated.cs.
fn csAbiMajor(src: []const u8) !u32 {
    const key = "public const uint AbiMajor = ";
    const at = std.mem.find(u8, src, key) orelse return error.MissingConst;
    var p = at + key.len;
    const start = p;
    while (p < src.len and std.ascii.isDigit(src[p])) p += 1;
    if (p == start) return error.MissingConst;
    return std.fmt.parseInt(u32, src[start..p], 10);
}

test "cabi: the C# binding's NativeMethods.AbiMajor agrees with prism_abi_version" {
    // The SAME failure the header check above exists for, one binding further out: `AbiMajor` was hand-written, and
    // the major-3 bump left it at 2 — so every `new PrismTree()` threw PrismAbiException, and nothing caught it until
    // the wrapper was run on a real Windows desktop (CHANGELOG 2026-09-14). The generator now takes it from the header
    // preamble's define; this reads the committed generated .cs so a stale one is still a BUILD failure.
    const src = @embedFile("native_methods_generated_cs");
    try testing.expectEqual(cabi.PRISM_ABI_MAJOR, try csAbiMajor(src));
    // The paired positive for the parser itself: a nonexistent constant is an ERROR, not a silent 0 that
    // would make the assertion above pass for the wrong reason on any parse drift.
    try testing.expectError(error.MissingConst, csAbiMajor("public const uint AbiMinor = 4u;"));
}

test "cabi: the generated C# NativeMethods.AbiMinor is the library's PRISM_ABI_MINOR (the minor gate's required value)" {
    // EnsureLoaded rejects a native whose minor is below this constant, so a stale one would either let
    // an older library through (missing exports fail late) or refuse the current one.
    const src = @embedFile("native_methods_generated_cs");
    const key = "public const uint AbiMinor = ";
    const at = std.mem.find(u8, src, key) orelse return error.MissingConst;
    var p = at + key.len;
    const start = p;
    while (p < src.len and std.ascii.isDigit(src[p])) p += 1;
    try testing.expectEqual(cabi.PRISM_ABI_MINOR, try std.fmt.parseInt(u32, src[start..p], 10));
}

test "cabi: prism_abi_stamp is the marker the NuGet pack step reads out of the native binary" {
    // `PrismVerifyNatives` (bindings/csharp/Prism/Prism.csproj) searches the raw bytes of each native it
    // is about to package for "PRISM_ABI_STAMP=<major>.<minor>" and refuses to pack one whose numbers
    // disagree with include/prism_c.h. That is the check standing between a consumer and a package whose
    // Prism.dll and libprism_c.so/prism_c.dll came from different ABI majors, so the exact text it parses
    // is pinned here — and pinned to the LIBRARY'S OWN constants, not to a literal that could drift past
    // them on the next bump.
    const s = std.mem.sliceTo(&cabi.prism_abi_stamp, 0);
    try testing.expectEqualStrings(cabi.abi_stamp, s);
    try testing.expectEqual(@as(usize, cabi.abi_stamp.len), s.len); // NUL-terminated, for a C-string reader
    const prefix = "PRISM_ABI_STAMP=";
    try testing.expect(std.mem.startsWith(u8, s, prefix));
    const rest = s[prefix.len..];
    const dot = std.mem.findScalar(u8, rest, '.') orelse return error.MalformedStamp;
    try testing.expectEqual(cabi.PRISM_ABI_MAJOR, try std.fmt.parseInt(u32, rest[0..dot], 10));
    try testing.expectEqual(cabi.PRISM_ABI_MINOR, try std.fmt.parseInt(u32, rest[dot + 1 ..], 10));
}

test "Repl.on_candidates: unwiring the seam from INSIDE its own callback is PRISM_ERR_STATE and the Tab survives [crash-red]" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = generated.prism_repl_new(t).?;
    const State = struct {
        var unwire_status: i32 = PRISM_OK;
    };
    const Impl = struct {
        fn cb(control: ?*PrismControl, _: ?[*]const u8, _: usize, sink: ?*cabi.PrismStrSink, _: ?*anyopaque) callconv(.c) u8 {
            State.unwire_status = generated.prism_repl_on_candidates(control, null);
            _ = cabi.prism_strsink_push(sink, "one", 3);
            return 1;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_candidates(h, Impl.cb));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_key(h, kw(Keystroke.key(.tab)), &consumed));
    try testing.expectEqual(PRISM_ERR_STATE, State.unwire_status); // the seam cannot be torn down mid-call
    try testing.expect(cabi.nodeOf(h).?.body.repl.isPopupOpen()); // …so this Tab's result still shows
}

// ── PrismStrSink (01M28J4W2, c-abi.md §4a) ──────────────────────────────────────────────────────────

test "PrismStrSink: push outside its callback window is PRISM_ERR_STATE, including after the window closes" {
    var sink = cabi.StrSinkNode{ .alloc = testing.allocator };
    defer {
        sink.bytes.deinit(testing.allocator);
        sink.spans.deinit(testing.allocator);
        sink.items_buf.deinit(testing.allocator);
    }
    const s: *cabi.PrismStrSink = @ptrCast(&sink);

    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_strsink_push(s, "x", 1));

    sink.beginCall();
    try testing.expectEqual(PRISM_OK, cabi.prism_strsink_push(s, "alpha", 5));
    try testing.expectEqual(PRISM_OK, cabi.prism_strsink_push(s, "beta", 4));
    const committed = sink.endCall(true).?;
    try testing.expectEqual(@as(usize, 2), committed.len);
    try testing.expectEqualStrings("alpha", committed[0]);
    try testing.expectEqualStrings("beta", committed[1]);

    // push-after-return: the window closed with endCall above.
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_strsink_push(s, "late", 4));
}

test "PrismStrSink: a failed push discards the whole list (all-or-nothing); a 0 return discards too" {
    var sink = cabi.StrSinkNode{ .alloc = testing.allocator };
    defer {
        sink.bytes.deinit(testing.allocator);
        sink.spans.deinit(testing.allocator);
        sink.items_buf.deinit(testing.allocator);
    }
    const s: *cabi.PrismStrSink = @ptrCast(&sink);

    sink.beginCall();
    try testing.expectEqual(PRISM_OK, cabi.prism_strsink_push(s, "gamma", 5));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_strsink_push(s, null, 3)); // NULL ptr, len > 0
    try testing.expectEqual(@as(?[]const []const u8, null), sink.endCall(true)); // committed=true, but sink.failed

    sink.beginCall();
    try testing.expectEqual(PRISM_OK, cabi.prism_strsink_push(s, "delta", 5));
    try testing.expectEqual(@as(?[]const []const u8, null), sink.endCall(false)); // 0 return -> discard
}

// ── Repl popup-completion + suffix seams (01M28J4W2, 01M28K4A8) ───────────────────────────────────────

test "Repl.on_candidates: candidates cross via the sink, a nested call while open yields NO result (no re-entrant call)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = generated.prism_repl_new(t).?;

    const State = struct {
        var reentry_got_result: bool = true;
    };
    const Impl = struct {
        fn cb(control: ?*PrismControl, in_ptr: ?[*]const u8, in_len: usize, sink: ?*cabi.PrismStrSink, _: ?*anyopaque) callconv(.c) u8 {
            _ = in_ptr;
            _ = in_len;
            // Re-enter the SAME consumer's hook while its own sink is still open: §4a says this yields
            // NO result without calling back -- prove it by observing the trampoline's return.
            const node = cabi.nodeOf(control).?;
            const reentrant = node.body.repl.on_candidates.?(node.control(), "x", node.control().ctx);
            State.reentry_got_result = reentrant != null;
            _ = cabi.prism_strsink_push(sink, "one", 3);
            _ = cabi.prism_strsink_push(sink, "two", 3);
            return 1;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_candidates(h, Impl.cb));

    // Adopt the Repl-owned popup and confirm the seam is wired to IT (same handle every call).
    const popup1 = generated.prism_repl_popup(h).?;
    const popup2 = generated.prism_repl_popup(h).?;
    try testing.expectEqual(popup1, popup2);
    // The seam owns this popup's accept hook.
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_completionpopup_on_accept(popup1, null));

    // Drive Tab through the real Repl input path (candidates seam fires, popup opens).
    const repl_node = cabi.nodeOf(h).?;
    _ = repl_node.control().keystroke(Keystroke.key(.tab));
    try testing.expect(repl_node.body.repl.isPopupOpen());
    // The candidates the popup borrows ARE the sink's committed storage -- content round-trips correctly.
    const popup = repl_node.body.repl.popup.?.popup;
    try testing.expectEqual(@as(usize, 2), popup.candidates.len);
    try testing.expectEqualStrings("one", popup.candidates[0]);
    try testing.expectEqualStrings("two", popup.candidates[1]);
    // The nested re-entrant call (fired synchronously inside Impl.cb, before this Tab's own commit)
    // observed no result.
    try testing.expect(!State.reentry_got_result);
}

test "Repl.on_candidates: prism_repl_key drives Tab directly, bypassing prism_tree_key's FocusRing Tab-cycle" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = generated.prism_repl_new(t).?;
    const Impl = struct {
        fn cb(_: ?*PrismControl, _: ?[*]const u8, _: usize, sink: ?*cabi.PrismStrSink, _: ?*anyopaque) callconv(.c) u8 {
            _ = cabi.prism_strsink_push(sink, "one", 3);
            return 1;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_candidates(h, Impl.cb));

    // Through the GENERIC prism_tree_key seam, Tab is consumed by the (empty) FocusRing's own cycling
    // rule and NEVER reaches Repl's on_keystroke at all -- the popup never opens this way.
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.tab)), &consumed));
    const repl_node = cabi.nodeOf(h).?;
    try testing.expect(!repl_node.body.repl.isPopupOpen());

    // prism_repl_key drives the control's own on_keystroke directly -- the popup opens.
    try testing.expectEqual(PRISM_OK, generated.prism_repl_key(h, kw(Keystroke.key(.tab)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expect(repl_node.body.repl.isPopupOpen());
}

test "Repl.on_complete: the suffix seam reuses prism_eval_fn's out-buffer convention on a SEPARATE slot from on_eval" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = generated.prism_repl_new(t).?;

    const EvalImpl = struct {
        fn cb(_: ?*PrismControl, _: ?[*]const u8, _: usize, out: ?[*]u8, out_cap: usize, out_len: ?*usize, _: ?*anyopaque) callconv(.c) u8 {
            const r = "EVAL";
            const n = @min(r.len, out_cap);
            @memcpy(out.?[0..n], r[0..n]);
            out_len.?.* = n;
            return 1;
        }
    };
    const CompleteImpl = struct {
        fn cb(_: ?*PrismControl, _: ?[*]const u8, _: usize, out: ?[*]u8, out_cap: usize, out_len: ?*usize, _: ?*anyopaque) callconv(.c) u8 {
            const r = "llo";
            const n = @min(r.len, out_cap);
            @memcpy(out.?[0..n], r[0..n]);
            out_len.?.* = n;
            return 1;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_eval(h, EvalImpl.cb));
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_complete(h, CompleteImpl.cb));

    const repl_node = cabi.nodeOf(h).?;
    _ = repl_node.control().keystroke(Keystroke.char('h'));
    _ = repl_node.control().keystroke(Keystroke.char('e'));
    _ = repl_node.control().keystroke(Keystroke.key(.tab)); // no popup seam wired -> suffix seam fires
    try testing.expectEqualStrings("hello", repl_node.body.repl.console.inputSlice());

    _ = repl_node.control().keystroke(Keystroke.key(.enter)); // submit -> on_eval (a SEPARATE hook)
    var count: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_line_count(h, &count));
    try testing.expectEqual(@as(u32, 2), count);
    try testing.expectEqualStrings("EVAL", repl_node.body.repl.console.lineSlice(1).?); // on_eval ran, not on_complete's "llo"
}

// ── smaller class-C omissions (01M1SZMYSK) ─────────────────────────────────────────────────────────

test "CompletionPopup.on_accept fires via the ctx-first trampoline" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const cand = [_][]const u8{ "alpha", "beta" };
    const sa = ts.strArray(&cand);
    const h = generated.prism_completionpopup_new(t, &sa.ptrs, &sa.lens, cand.len).?;
    var got_buf: [32]u8 = undefined;
    const Impl = struct {
        fn cb(_: ?*PrismControl, ptr: ?[*]const u8, len: usize, ctx: ?*anyopaque) callconv(.c) void {
            const dst: [*]u8 = @ptrCast(@alignCast(ctx.?));
            if (len > 0) @memcpy(dst[0..len], ptr.?[0..len]);
        }
    };
    try testing.expectEqual(PRISM_OK, cabi.prism_completionpopup_on_accept(h, Impl.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &got_buf));
    // Drive the popup's own accept() directly (Zig-side) -- it calls on_accept(ctx, chosen).
    cabi.nodeOf(h).?.body.completionpopup.accept();
    try testing.expectEqualStrings("alpha", got_buf[0..5]);
}

test "StatusBar.initWidths — widths are layout units; PRISM_PANE_FIT (0xFFFF) sizes a pane to its text" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const panes = [_][]const u8{ "abc", "B", "C" };
    const sa = ts.strArray(&panes);
    const widths = [_]u16{ cabi.PRISM_PANE_FIT, 4 };
    const h = cabi.prism_statusbar_new_widths(t, &sa.ptrs, &sa.lens, panes.len, &widths, widths.len).?;
    const sb = &cabi.nodeOf(h).?.body.statusbar;
    var edges: [3]u16 = undefined;
    _ = sb.control.measure(.{ .w = 40, .h = 1 }, prism.layout.cell); // fit widths resolve at measure
    _ = sb.paneEdges(40, &edges);
    try testing.expectEqual(@as(u16, 4), edges[0]); // "abc" fit: 3 cols + 1 gap (cell projection)
    try testing.expectEqual(@as(u16, 8), edges[1]); // units 4 (cells: unit_w 1) after the fit pane
    try testing.expectEqual(@as(u16, 40), edges[2]);
}

test "PropertyGrid.set_selected + on_commit fires with (row, new_value)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const rows = [_]generated.PrismPropertyRow{
        .{ .name_ptr = "Width", .name_len = 5, .value_ptr = "100", .value_len = 3 },
    };
    const h = generated.prism_propertygrid_new(t, &rows, rows.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_propertygrid_set_selected(h, 1, 0));

    var got_row: u32 = 999;
    var got_buf: [16]u8 = undefined;
    var got_len: usize = 0;
    const Ctx = struct { row: *u32, buf: []u8, len: *usize };
    const Impl = struct {
        fn cb(_: ?*PrismControl, row: u32, ptr: ?[*]const u8, len: usize, ctx: ?*anyopaque) callconv(.c) void {
            const p: *Ctx = @ptrCast(@alignCast(ctx.?));
            p.row.* = row;
            p.len.* = len;
            if (len > 0) @memcpy(p.buf[0..len], ptr.?[0..len]);
        }
    };
    var ctx = Ctx{ .row = &got_row, .buf = &got_buf, .len = &got_len };
    try testing.expectEqual(PRISM_OK, cabi.prism_propertygrid_on_commit(h, Impl.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &ctx));
    // Drive the real editing flow: Enter begins edit, keys overwrite the value, Enter commits.
    const pg_node = cabi.nodeOf(h).?;
    _ = pg_node.control().keystroke(Keystroke.key(.enter));
    _ = pg_node.control().keystroke(Keystroke.key(.enter)); // no keys changed => same text, still commits
    try testing.expectEqual(@as(u32, 0), got_row);
    try testing.expectEqualStrings("100", got_buf[0..got_len]);
}

test "Repl.on_eval — the out-buffer convention round-trips a real result" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = generated.prism_repl_new(t).?;
    const Impl = struct {
        fn cb(_: ?*PrismControl, in_ptr: ?[*]const u8, in_len: usize, out: ?[*]u8, out_cap: usize, out_len: ?*usize, _: ?*anyopaque) callconv(.c) u8 {
            _ = in_ptr;
            _ = in_len;
            const result = "42";
            const n = @min(result.len, out_cap);
            @memcpy(out.?[0..n], result[0..n]);
            out_len.?.* = n;
            return 1;
        }
    };
    try testing.expectEqual(PRISM_OK, generated.prism_repl_on_eval(h, Impl.cb));
    const repl_node = cabi.nodeOf(h).?;
    _ = repl_node.control().keystroke(Keystroke.char('x'));
    _ = repl_node.control().keystroke(Keystroke.key(.enter)); // submit -> invokes on_eval -> appends "42"
    // exactly the echoed input line and the callback's one result line, in that order
    var count: u32 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_repl_line_count(h, &count));
    try testing.expectEqual(@as(u32, 2), count);
    try testing.expectEqualStrings("42", repl_node.body.repl.console.lineSlice(1).?);
}

// ── OverlayLayer C surface (01M1TT62Z) ─────────────────────────────────────────────────────────────

test "OverlayLayer: push/pop mechanics — PRISM_ERR_FULL beyond MAX_OVERLAYS, PRISM_ERR_STATE popping empty, cross-tree PRISM_ERR_ARG" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    var other_tree = ts.tree();
    defer other_tree.deinit();
    const other_t = ts.treePtr(&other_tree);

    var v: u8 = 99;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_is_empty(t, &v));
    try testing.expectEqual(@as(u8, 1), v);
    try testing.expectEqual(@as(?*PrismControl, null), cabi.prism_tree_overlay_top(t));
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_overlay_pop(t)); // nothing to pop

    // A control belonging to a DIFFERENT tree may not be pushed.
    const foreign = generated.prism_textblock_new(other_t, "x", 1).?;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_overlay_push(t, foreign, 0, 0, 1, 1));

    // Push exactly MAX_OVERLAYS entries, then one more is PRISM_ERR_FULL.
    var i: usize = 0;
    while (i < prism.MAX_OVERLAYS) : (i += 1) {
        const tb = generated.prism_textblock_new(t, "x", 1).?;
        try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_push(t, tb, 0, 0, 1, 1));
    }
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_is_empty(t, &v));
    try testing.expectEqual(@as(u8, 0), v);
    const overflow_tb = generated.prism_textblock_new(t, "y", 1).?;
    try testing.expectEqual(PRISM_ERR_FULL, cabi.prism_tree_overlay_push(t, overflow_tb, 0, 0, 1, 1));

    // Pop all the way back to empty, then one more pop is PRISM_ERR_STATE again.
    i = 0;
    while (i < prism.MAX_OVERLAYS) : (i += 1) {
        try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_pop(t));
    }
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_overlay_pop(t));
}

test "OverlayLayer: the headless seam composites a pushed overlay OVER the base tree, and popping restores it (last-painted-wins)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const base = generated.prism_textblock_new(t, "MAIN", 4).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, base, 10, 1));
    try testing.expect(try ts.rowsContain(t, 1, "MAIN"));

    // Pushing an overlay over the SAME cells, then re-framing, must composite it on top even though the
    // base tree itself is clean (overlay_dirty forces the repaint — the bug this mechanism guards against).
    const pop = generated.prism_textblock_new(t, "POP", 3).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_push(t, pop, 0, 0, 3, 1));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted); // an overlay push alone forces a repaint
    try testing.expect(try ts.rowsContain(t, 1, "POP"));
    try testing.expect(!try ts.rowsContain(t, 1, "MAIN")); // the overlay's 3 cells overwrote "MAI", breaking the substring

    // Popping must ALSO force a repaint (or the overlay's stale pixels would never be erased) and restore
    // the base tree's own render.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_pop(t));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expect(try ts.rowsContain(t, 1, "MAIN"));
    try testing.expect(!try ts.rowsContain(t, 1, "POP"));
}

test "OverlayLayer: hit_test/top return the pushed handle; hit_test misses outside the overlay's rect" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const base = generated.prism_textblock_new(t, "base", 4).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, base, 20, 5));

    const pop = generated.prism_textblock_new(t, "pop", 3).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_push(t, pop, 2, 2, 4, 2));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted)); // arranges the entry (needed for hit_test)

    try testing.expectEqual(pop, cabi.prism_tree_overlay_top(t));
    try testing.expectEqual(pop, cabi.prism_tree_overlay_hit_test(t, 2, 2)); // inside the pushed rect
    try testing.expectEqual(@as(?*PrismControl, null), cabi.prism_tree_overlay_hit_test(t, 0, 0)); // outside it

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_pop(t));
    try testing.expectEqual(@as(?*PrismControl, null), cabi.prism_tree_overlay_top(t));
    try testing.expectEqual(@as(?*PrismControl, null), cabi.prism_tree_overlay_hit_test(t, 2, 2));
}

var g_overlay_hits: u32 = 0;
fn overlayCountingCb(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_overlay_hits += 1;
}

test "OverlayLayer: prism_tree_key routes to the topmost overlay's on_keystroke BEFORE the FocusRing; popping restores FocusRing routing" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    // Base: a focused Button wired to bump g_invoke_hits, living in the FocusRing.
    const base_btn = generated.prism_button_new(t, "Base", 4).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(base_btn, @backingInt(prism.Verb.invoke), 5, countingCb));
    var caps = [_]u16{5};
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(base_btn, &caps, 1));
    var focus_items = [_]?*PrismControl{base_btn};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &focus_items, 1));

    // Overlay: a SECOND Button, pushed but never added to the focus ring, wired to bump g_overlay_hits.
    const overlay_btn = generated.prism_button_new(t, "Pop", 3).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(overlay_btn, @backingInt(prism.Verb.invoke), 5, overlayCountingCb));
    try testing.expectEqual(PRISM_OK, generated.prism_control_set_invoke_caps(overlay_btn, &caps, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_push(t, overlay_btn, 0, 0, 3, 1));

    g_invoke_hits = 0;
    g_overlay_hits = 0;
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_overlay_hits); // the OVERLAY button fired ...
    try testing.expectEqual(@as(u32, 0), g_invoke_hits); // ... not the base one behind it

    // Pop the overlay — Enter now reaches the base (FocusRing) button again.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_pop(t));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u32, 1), g_invoke_hits);
    try testing.expectEqual(@as(u32, 1), g_overlay_hits); // unchanged
}

// ── the host-embed pixel seam (c-abi.md §9c, 01M1TT63N) ─────────────────────────────────────────────
// The third hosting mode: the host owns the window and the loop, prism hands back pixels and takes the
// host's pointer. Every test below asserts BOTH directions of the thing it checks (Enix's debugging.md rule 5):
// a probe that can only come out one way proves nothing about the mechanism under it.

const PRISM_THEME_DEFAULT: u8 = @backingInt(cabi.ThemeTag.default);
const PRISM_THEME_LIGHT: u8 = @backingInt(cabi.ThemeTag.light);
const PRISM_THEME_NATIVE: u8 = @backingInt(cabi.ThemeTag.native);

/// The painted background for a theme, derived the way the library derives it rather than transcribed —
/// a hardcoded literal here would still pass if the seam ignored its `theme` argument.
fn pxBgOf(t: prism.Theme) u32 {
    return prism.pixel_surface.pixelThemeFrom(&t).bg;
}

/// Read one pixel out of a borrowed `prism_tree_pixels` buffer.
fn pxAt(pixels: [*]const u32, pitch: u32, x: u32, y: u32) u32 {
    return pixels[y * pitch + x];
}

/// Does ANY pixel in the half-open rect differ from `bg`? "prism drew something here."
fn pxAnyNonBg(pixels: [*]const u32, pitch: u32, x: u16, y: u16, w: u16, h: u16, bg: u32) bool {
    var yy: u32 = y;
    while (yy < @as(u32, y) + h) : (yy += 1) {
        var xx: u32 = x;
        while (xx < @as(u32, x) + w) : (xx += 1) {
            if (pxAt(pixels, pitch, xx, yy) != bg) return true;
        }
    }
    return false;
}

/// How MANY pixels in the half-open rect differ from `bg` — the "more ink than before" probe. A count,
/// not a bool, because "the tree repainted at all" is satisfied by a stale frame: only a count can say
/// that a LONGER string put more ink on the surface than the shorter one it replaced.
fn pxCountNonBg(pixels: [*]const u32, pitch: u32, x: u16, y: u16, w: u16, h: u16, bg: u32) u32 {
    var n: u32 = 0;
    var yy: u32 = y;
    while (yy < @as(u32, y) + h) : (yy += 1) {
        var xx: u32 = x;
        while (xx < @as(u32, x) + w) : (xx += 1) {
            if (pxAt(pixels, pitch, xx, yy) != bg) n += 1;
        }
    }
    return n;
}

/// The RIGHTMOST column of the half-open rect that carries ink, relative to `x` (0 if none does) — the
/// horizontal twin of `pxCountNonBg`, for a claim about ADVANCE WIDTH. An arranged rect cannot carry
/// that claim under a stretching panel (every child gets the panel's width whatever the font), so the
/// drawn extent is what says a wider glyph really is wider.
fn pxInkRight(pixels: [*]const u32, pitch: u32, x: u16, y: u16, w: u16, h: u16, bg: u32) u32 {
    var right: u32 = 0;
    var yy: u32 = y;
    while (yy < @as(u32, y) + h) : (yy += 1) {
        var xx: u32 = x;
        while (xx < @as(u32, x) + w) : (xx += 1) {
            if (pxAt(pixels, pitch, xx, yy) != bg and xx - x > right) right = xx - x;
        }
    }
    return right;
}

/// The borrowed buffer descriptor, unwrapped.
const PxView = struct { pixels: [*]const u32, w: u32, h: u32, pitch: u32 };
fn pxView(t: ?*PrismTree) !PxView {
    var p: ?[*]const u32 = null;
    var w: u32 = 0;
    var h: u32 = 0;
    var pitch: u32 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pixels(t, &p, &w, &h, &pitch));
    return .{ .pixels = p orelse return error.NullPixels, .w = w, .h = h, .pitch = pitch };
}

fn ctrlRect(c: ?*PrismControl) !struct { x: u16, y: u16, w: u16, h: u16 } {
    var x: u16 = 0;
    var y: u16 = 0;
    var w: u16 = 0;
    var h: u16 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_rect(c, &x, &y, &w, &h));
    return .{ .x = x, .y = y, .w = w, .h = h };
}

test "pixel seam: a host-owned surface receives the pixels prism drew" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const btn = generated.prism_button_new(t, "OK", 2).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;

    // NEGATIVE half #1: nothing is painted yet, so the borrow is refused rather than handing back a
    // stale/empty pointer a host would blit as garbage.
    var p: ?[*]const u32 = null;
    var w: u32 = 0;
    var h: u32 = 0;
    var pitch: u32 = 0;
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_pixels(t, &p, &w, &h, &pitch));
    // …and so is a pointer route (nothing is arranged to hit-test).
    var hit: ?*PrismControl = null;
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_pointer(t, 1, 1, null, 0, &hit));

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_NATIVE));
    const v = try pxView(t);
    try testing.expectEqual(@as(u32, 240), v.w);
    try testing.expectEqual(@as(u32, 120), v.h);
    try testing.expectEqual(@as(u32, 240), v.pitch); // a host's blit stride

    const bg = pxBgOf(prism.theme.native);
    const r = try ctrlRect(btn);
    try testing.expect(r.w > 0 and r.h > 0); // the button was arranged at all (pixel units)

    // POSITIVE: the button's own rect carries pixels that are NOT the background — prism painted a
    // widget there, not an empty field.
    try testing.expect(pxAnyNonBg(v.pixels, v.pitch, r.x, r.y, r.w, r.h, bg));
    // NEGATIVE half #2 (what makes the positive mean something): the bottom row, well below the
    // arranged content, is untouched background. Without it, "some pixel differs from bg" would also be
    // true of a buffer full of noise, or of a bg constant that simply never occurs.
    try testing.expect(!pxAnyNonBg(v.pixels, v.pitch, 0, @intCast(v.h - 1), @intCast(v.w), 1, bg));

    // The theme argument is REALLY consulted: the same tree under `default` (black field) paints a
    // different background from `light` (white field). A seam that ignored `theme` fails one half.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_DEFAULT));
    const dark = try pxView(t);
    const dark_corner = pxAt(dark.pixels, dark.pitch, 0, dark.h - 1);
    try testing.expectEqual(pxBgOf(prism.theme.default), dark_corner);

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_LIGHT));
    const bright = try pxView(t);
    const bright_corner = pxAt(bright.pixels, bright.pitch, 0, bright.h - 1);
    try testing.expectEqual(pxBgOf(prism.theme.light), bright_corner);
    try testing.expect(dark_corner != bright_corner);

    // An unknown theme tag is a status code, never an `@fromBackingInt` (c-abi.md §5); so is a zero extent.
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px(t, panel, 240, 120, 99));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px(t, panel, 0, 120, PRISM_THEME_NATIVE));
}

const dark_system = [8]u32{ 0x121212, 0xEEEEEE, 0x3584E4, 0xFF6B6B, 0x9EB1FF, 0x8E8E8E, 0x3A3A3A, 0x000000 };

test "pixel seam: PRISM_THEME_SYSTEM paints the host's colours, repaints on prism_tree_set_system_colors with no layout, and a fixed theme does not react (Y2)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "OK", 2).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const PRISM_THEME_SYSTEM: u8 = @backingInt(cabi.ThemeTag.system);

    // Before the host reports: the built-in classic light set (BTNFACE grey).
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_SYSTEM));
    var v = try pxView(t);
    try testing.expectEqual(prism.theme.classic_system_colors.bg, pxAt(v.pixels, v.pitch, 0, v.h - 1));

    // The host reports a dark set: the next frame repaints in it, and no layout ran.
    const r_before = try ctrlRect(btn);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_system_colors(t, &dark_system, cabi.PRISM_SYSTEM_COLORS_DARK));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    v = try pxView(t);
    try testing.expectEqual(@as(u32, 0x121212), pxAt(v.pixels, v.pitch, 0, v.h - 1));
    const r_after = try ctrlRect(btn);
    try testing.expectEqual(r_before, r_after);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted); // idle again

    // A set the host reports BEFORE the first layout is taken by the session it creates.
    var tree2 = ts.tree();
    defer tree2.deinit();
    const t2 = ts.treePtr(&tree2);
    const b2 = generated.prism_button_new(t2, "OK", 2).?;
    const kids2 = [_]?*PrismControl{b2};
    const panel2 = generated.prism_stackpanel_new(t2, 0, &kids2, 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_system_colors(t2, &dark_system, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t2, panel2, 240, 120, PRISM_THEME_SYSTEM));
    v = try pxView(t2);
    try testing.expectEqual(@as(u32, 0x121212), pxAt(v.pixels, v.pitch, 0, v.h - 1));

    // A tree on a fixed theme: byte-identical before and after a report.
    var tree3 = ts.tree();
    defer tree3.deinit();
    const t3 = ts.treePtr(&tree3);
    const b3 = generated.prism_button_new(t3, "OK", 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t3, b3, 120, 60, PRISM_THEME_NATIVE));
    v = try pxView(t3);
    const snap = try testing.allocator.dupe(u32, v.pixels[0 .. v.pitch * v.h]);
    defer testing.allocator.free(snap);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_system_colors(t3, &dark_system, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t3, &painted));
    v = try pxView(t3);
    try testing.expectEqualSlices(u32, snap, v.pixels[0 .. v.pitch * v.h]);

    // Arguments: NULL tree / colours, an unknown flag bit (nothing changes).
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_set_system_colors(null, &dark_system, 0));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_set_system_colors(t, null, 0));
    var other = dark_system;
    other[0] = 0x445566;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_set_system_colors(t, &other, 4));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);
}

test "pixel seam: a fixed theme's sys_* colours are the host's PUSHED colours (F1)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "xxxxxxxx", 8).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_bg(tb, @backingInt(prism.Color.sys_accent)));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_system_colors(t, &dark_system, cabi.PRISM_SYSTEM_COLORS_DARK));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, tb, 120, 40, PRISM_THEME_NATIVE));
    var v = try pxView(t);
    try testing.expectEqual(@as(u32, 0x3584E4), pxAt(v.pixels, v.pitch, 0, 0));
    // A later push repaints the accent with no layout.
    var other = dark_system;
    other[2] = 0x11AA33;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_system_colors(t, &other, 0));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    v = try pxView(t);
    try testing.expectEqual(@as(u32, 0x11AA33), pxAt(v.pixels, v.pitch, 0, 0));
}

test "pixel seam: Themed(SYSTEM) inside a fixed theme paints the host's bg and fg (F2)" {
    const PRISM_THEME_SYSTEM: u8 = @backingInt(cabi.ThemeTag.system);
    for ([_]u8{ PRISM_THEME_DEFAULT, PRISM_THEME_NATIVE }) |tag| {
        var tree = ts.tree();
        defer tree.deinit();
        const t = ts.treePtr(&tree);
        const tb = generated.prism_textblock_new(t, "xxxxxxxx", 8).?;
        const th = generated.prism_themed_new(t, tb, PRISM_THEME_SYSTEM).?;
        try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_system_colors(t, &dark_system, cabi.PRISM_SYSTEM_COLORS_DARK));
        try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, th, 120, 40, tag));
        const v = try pxView(t);
        const n = v.pitch * v.h;
        var host_bg: u32 = 0;
        var host_fg: u32 = 0;
        for (v.pixels[0..n]) |p| {
            if (p == 0x121212) host_bg += 1;
            if (p == 0xEEEEEE) host_fg += 1;
        }
        try testing.expect(host_bg > 0); // the scope's field is the host's bg, not DEFAULT's black / NATIVE's grey
        try testing.expect(host_fg > 0); // and the ink the host's fg
    }
}

test "pixel seam: a resize is reflected in the buffer, the stride, and the arranged geometry" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const btn = generated.prism_button_new(t, "Resize", 6).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const bg = pxBgOf(prism.theme.native);

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 200, 80, PRISM_THEME_NATIVE));
    const small = try pxView(t);
    try testing.expectEqual(@as(u32, 200), small.w);
    try testing.expectEqual(@as(u32, 80), small.h);
    try testing.expectEqual(@as(u32, 200), small.pitch);
    const small_root = try ctrlRect(panel);
    try testing.expectEqual(@as(u16, 200), small_root.w);
    try testing.expectEqual(@as(u16, 80), small_root.h);

    // Grow. The buffer, the stride the host blits with, and the tree's arranged geometry all move.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 320, 140, PRISM_THEME_NATIVE));
    const big = try pxView(t);
    try testing.expectEqual(@as(u32, 320), big.w);
    try testing.expectEqual(@as(u32, 140), big.h);
    try testing.expectEqual(@as(u32, 320), big.pitch);
    const big_root = try ctrlRect(panel);
    try testing.expectEqual(@as(u16, 320), big_root.w);
    try testing.expectEqual(@as(u16, 140), big_root.h);
    // The PAIRED halves: the new numbers actually DIFFER from the old ones, and the far corner of the
    // GROWN buffer is real, addressable, painted memory — not a short allocation the new stride indexes
    // past (which is what a resize that forgot to reallocate would look like).
    try testing.expect(big.w != small.w and big.h != small.h and big.pitch != small.pitch);
    try testing.expectEqual(bg, pxAt(big.pixels, big.pitch, big.w - 1, big.h - 1));
    // …and the content was REPAINTED at the new size, not merely reallocated.
    const r2 = try ctrlRect(btn);
    try testing.expect(pxAnyNonBg(big.pixels, big.pitch, r2.x, r2.y, r2.w, r2.h, bg));

    // Shrink: the same, downward — the reallocation path is exercised in both directions.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 120, 48, PRISM_THEME_NATIVE));
    const tiny = try pxView(t);
    try testing.expectEqual(@as(u32, 120), tiny.w);
    try testing.expectEqual(@as(u32, 48), tiny.h);
    try testing.expectEqual(@as(u16, 120), (try ctrlRect(panel)).w);
}

var g_px_hits_a: u32 = 0;
var g_px_hits_b: u32 = 0;
fn pxCbA(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_px_hits_a += 1;
}
fn pxCbB(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_px_hits_b += 1;
}

test "pixel seam: a pointer routed from the host reaches the RIGHT control" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    // TWO distinct buttons with TWO distinct counters: "the right control" is only assertable when a
    // wrong route shows up somewhere (one shared counter would pass on any hit at all).
    const a = generated.prism_button_new(t, "Alpha", 5).?;
    const b = generated.prism_button_new(t, "Bravo", 5).?;
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(a, pxCbA));
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(b, pxCbB));
    const kids = [_]?*PrismControl{ a, b };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 160, PRISM_THEME_NATIVE));

    const ra = try ctrlRect(a);
    const rb = try ctrlRect(b);
    try testing.expect(ra.y != rb.y); // the two really are at different places to aim at

    g_px_hits_a = 0;
    g_px_hits_b = 0;
    var hit: ?*PrismControl = null;

    // Click the middle of Alpha: Alpha fires, Bravo does not, and the reported hit is Alpha's handle.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, ra.x + ra.w / 2, ra.y + ra.h / 2, null, 0, &hit));
    try testing.expectEqual(a, hit.?);
    try testing.expectEqual(@as(u32, 1), g_px_hits_a);
    try testing.expectEqual(@as(u32, 0), g_px_hits_b);

    // Click the middle of Bravo: the counters swap roles — the route follows the coordinate.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, rb.x + rb.w / 2, rb.y + rb.h / 2, null, 0, &hit));
    try testing.expectEqual(b, hit.?);
    try testing.expectEqual(@as(u32, 1), g_px_hits_a);
    try testing.expectEqual(@as(u32, 1), g_px_hits_b);

    // A point past the surface misses everything: NULL hit, nothing fired.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, 60000, 60000, null, 0, &hit));
    try testing.expect(hit == null);
    try testing.expectEqual(@as(u32, 1), g_px_hits_a);
    try testing.expectEqual(@as(u32, 1), g_px_hits_b);
}

var g_px_gated: u32 = 0;
fn pxGatedCb(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_px_gated += 1;
}

test "pixel seam: a host click is cap-checked by the SAME invokeAction an agent's verb is" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const ADMIN: u16 = 7;
    const btn = generated.prism_button_new(t, "Danger", 6).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(btn, @backingInt(prism.Verb.invoke), ADMIN, pxGatedCb));
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 200, 80, PRISM_THEME_NATIVE));
    const r = try ctrlRect(btn);
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;

    g_px_gated = 0;
    var hit: ?*PrismControl = null;
    // NEGATIVE: an unheld cap denies the invoke. The hit is still REPORTED (a host wants to move focus
    // or show a denial), but the handler does not run — a click is enforcement, not just discovery.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, cx, cy, null, 0, &hit));
    try testing.expectEqual(btn, hit.?);
    try testing.expectEqual(@as(u32, 0), g_px_gated);

    // POSITIVE: presenting the cap fires the very same click.
    var caps = [_]u16{ADMIN};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, cx, cy, &caps, 1, &hit));
    try testing.expectEqual(btn, hit.?);
    try testing.expectEqual(@as(u32, 1), g_px_gated);
}

var g_px_overlay: u32 = 0;
fn pxOverlayCb(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_px_overlay += 1;
}

test "pixel seam: prism_contextmenu_open sizes the menu in pixels, not cells (01M9RQX5H: a 8x4 sliver in the embed sample)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const base = generated.prism_button_new(t, "Base", 4).?;
    const kids = [_]?*PrismControl{base};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Open", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "o", .id_len = 1 },
        .{ .label_ptr = "Rename", .label_len = 6, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "r", .id_len = 1 },
    };
    const menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 400, 300, PRISM_THEME_NATIVE));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(menu, 10, 10));
    const top = tree.overlay.entries[0].rect;
    // Two rows of a 16px face plus a border each side, and "Rename" is 6 glyphs of 8px: far above the cell sizing's 8x4.
    try testing.expect(top.w >= 6 * 8);
    try testing.expect(top.h >= 2 * 16);
}

test "pixel seam: the pointer consults the overlay stack BEFORE the main tree" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const base = generated.prism_button_new(t, "Base", 4).?;
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(base, pxCbA));
    const kids = [_]?*PrismControl{base};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const pop = generated.prism_button_new(t, "Pop", 3).?;
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(pop, pxOverlayCb));

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_NATIVE));
    const rb = try ctrlRect(base);
    const cx = rb.x + rb.w / 2;
    const cy = rb.y + rb.h / 2;

    g_px_hits_a = 0;
    g_px_overlay = 0;
    var hit: ?*PrismControl = null;

    // NEGATIVE half: with an EMPTY overlay the same point routes to the main tree.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, cx, cy, null, 0, &hit));
    try testing.expectEqual(base, hit.?);
    try testing.expectEqual(@as(u32, 1), g_px_hits_a);
    try testing.expectEqual(@as(u32, 0), g_px_overlay);

    // POSITIVE half: float an entry OVER that same point — it takes the click, and the base button
    // behind it does not fire (last-painted-wins, the order prism_tree_key already routes keys in).
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_push(t, pop, rb.x, rb.y, rb.w, rb.h));
    // An overlay change does not dirty the ROOT, so the INCREMENTAL frame must still composite it —
    // that is what `px_overlay_seen` + the forced `invalidateAll` are for. Driving this half through
    // `frame_px` rather than a fresh `layout_px` is what makes that path asserted at all (a host opens a
    // menu from a click handler and then repaints; it does not relayout).
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, cx, cy, null, 0, &hit));
    try testing.expectEqual(pop, hit.?);
    try testing.expectEqual(@as(u32, 1), g_px_overlay);
    try testing.expectEqual(@as(u32, 1), g_px_hits_a); // unchanged — nothing leaked to the tree behind

    // …and the entry is VISIBLE, not merely hit-testable: the arrange half of the composite is what puts
    // absolute rects on an entry's CHILDREN, so a layer that was pushed but never composited would still
    // pass every routing assertion above (`hitTest` falls back to the entry root) while painting nothing.
    // `pop`'s own arranged rect is the proof it was laid out at the rect it was pushed at.
    const rp = try ctrlRect(pop);
    try testing.expectEqual(rb.x, rp.x);
    try testing.expectEqual(rb.y, rp.y);
    const bg = pxBgOf(prism.theme.native);
    const v = try pxView(t);
    try testing.expect(pxAnyNonBg(v.pixels, v.pitch, rp.x, rp.y, rp.w, rp.h, bg));

    // NEGATIVE, closing the loop: pop the entry, frame again, and the click goes back to the base tree.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_pop(t));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted); // a CLOSE repaints too, or the popup is never erased
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, cx, cy, null, 0, &hit));
    try testing.expectEqual(base, hit.?);
    try testing.expectEqual(@as(u32, 2), g_px_hits_a);
    try testing.expectEqual(@as(u32, 1), g_px_overlay);
}

var g_px_destroy_status: i32 = 0;
var g_px_destroy_tree: ?*PrismTree = null;
fn pxDestroyingCb(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_px_destroy_status = cabi.prism_tree_destroy(g_px_destroy_tree);
}

test "pixel seam: prism_tree_destroy is REFUSED while a pointer-routed callback is on the stack" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const btn = generated.prism_button_new(t, "Boom", 4).?;
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(btn, pxDestroyingCb));
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 200, 80, PRISM_THEME_NATIVE));
    const r = try ctrlRect(btn);

    // POSITIVE: the click reaches the callback at all (a refusal proves nothing if nothing ran — the
    // status below would still read PRISM_OK's seed if the route never fired, so it is seeded to OK).
    g_px_destroy_status = PRISM_OK;
    g_px_destroy_tree = t;
    defer g_px_destroy_tree = null;
    var hit: ?*PrismControl = null;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, r.x + r.w / 2, r.y + r.h / 2, null, 0, &hit));
    try testing.expectEqual(btn, hit.?);
    // NEGATIVE: …and the destroy it attempted from inside was refused, so the `defer tree.deinit()`
    // above frees a LIVE tree rather than double-freeing one the callback tore down under the router.
    // The `in_callback` bracket lives on the action trampoline, which is exactly why this seam needs no
    // guard of its own (cabi.zig, `prism_tree_pointer`'s doc comment).
    try testing.expectEqual(PRISM_ERR_STATE, g_px_destroy_status);
}

test "pixel seam: frame_px is incremental — idle skips, a bound signal change repaints" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const sig = cabi.prism_signal_str_new(t, "idle", 4).?;
    const tb = generated.prism_textblock_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_bind_text(tb, sig));
    const kids = [_]?*PrismControl{tb};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;

    // NEGATIVE: before any layout_px there is nothing to frame.
    var painted: u8 = 3;
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_frame_px(t, &painted));

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 200, 60, PRISM_THEME_NATIVE));
    const bg = pxBgOf(prism.theme.native);
    const v = try pxView(t);
    const r = try ctrlRect(tb);
    try testing.expect(pxAnyNonBg(v.pixels, v.pitch, r.x, r.y, r.w, r.h, bg)); // "idle" is on screen
    const ink_before = pxCountNonBg(v.pixels, v.pitch, r.x, r.y, r.w, r.h, bg);

    // A clean tree paints nothing — the whole point of an incremental frame in a host's paint handler.
    painted = 3;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);

    // A real change repaints. (The borrow survives a frame_px — only layout_px may reallocate.)
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_set(sig, "a much longer status line", 25));
    painted = 3;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    const after = try pxView(t);
    try testing.expectEqual(v.pixels, after.pixels); // same borrow, repainted in place
    const r2 = try ctrlRect(tb);
    // The pixels genuinely CHANGED, and changed in the direction the longer string implies: strictly
    // more ink than "idle" put there. A repaint that re-blitted the old text would leave the count equal
    // — which is the half that makes `painted == 1` above mean the surface, not just the flag, moved.
    const ink_after = pxCountNonBg(after.pixels, after.pitch, r2.x, r2.y, r2.w, r2.h, bg);
    try testing.expect(ink_after > ink_before);
}

// ── the pointer half that is not a click, and a caller's own theme (c-abi.md §9d, 01M2M8MQ7) ────────
// `prism_tree_pointer_move` + `prism_tree_layout_px_opts`. Same rule as the block above: every probe is
// asserted in BOTH directions, and every "the seam consulted my value" claim is paired with a case where
// a seam that IGNORED it would come out differently.

const PRISM_FONT_8X16: u8 = @backingInt(cabi.FontTag.font_8x16);
const PRISM_FONT_8X8: u8 = @backingInt(cabi.FontTag.font_8x8);

/// A default-filled options value — what `prism_tree_layout_px` itself forwards.
fn pxOpts(theme: u8) cabi.PrismPixelOptions {
    return .{ .struct_size = @sizeOf(cabi.PrismPixelOptions), .theme = theme };
}

/// Is `c` flagged `hovered`? Read through the ABI's OWN observable (the semantic stream's state byte),
/// not by reaching into the Zig control: the flag is only worth moving if a caller can see it moved.
fn pxHovered(t: ?*PrismTree, c: ?*PrismControl) !bool {
    var buf: [512]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, c, null, 0, &buf, buf.len, &out_len));
    var rd = prism.SemWireReader.init(buf[0..out_len]);
    const e = rd.next() orelse return error.EmptyProjection;
    return e.state.tree.hovered;
}

test "pointer move: the TRANSITION contract — onto A, within A, onto B, off the tree" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const a = generated.prism_button_new(t, "Alpha", 5).?;
    const b = generated.prism_button_new(t, "Bravo", 5).?;
    const kids = [_]?*PrismControl{ a, b };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;

    // NEGATIVE: before any layout_px nothing is arranged, so there is nothing to hit-test.
    var hit: ?*PrismControl = null;
    var changed: u8 = 9;
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_pointer_move(t, 1, 1, &hit, &changed));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_pointer_move(null, 1, 1, &hit, &changed));

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 160, PRISM_THEME_NATIVE));
    const ra = try ctrlRect(a);
    const rb = try ctrlRect(b);
    try testing.expect(ra.y != rb.y); // two distinct targets to move between

    // Onto A: a transition, A is the hit, and A carries the flag while B does not.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, ra.x + ra.w / 2, ra.y + ra.h / 2, &hit, &changed));
    try testing.expectEqual(@as(u8, 1), changed);
    try testing.expectEqual(a, hit.?);
    try testing.expect(try pxHovered(t, a));
    try testing.expect(!(try pxHovered(t, b)));

    // WITHIN A (a different pixel of the same control): NOT a transition — the contract that makes a
    // high-rate move stream cheap. The hit is still reported, so a tooltip host keeps its target.
    changed = 9;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, ra.x + ra.w / 2 + 1, ra.y + ra.h / 2, &hit, &changed));
    try testing.expectEqual(@as(u8, 0), changed);
    try testing.expectEqual(a, hit.?);
    try testing.expect(try pxHovered(t, a));

    // Onto B: a transition, and A's flag is CLEARED. Both halves — a router that only ever SET the new
    // hover would leave every control it ever touched flagged and still pass the positive half.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, rb.x + rb.w / 2, rb.y + rb.h / 2, &hit, &changed));
    try testing.expectEqual(@as(u8, 1), changed);
    try testing.expectEqual(b, hit.?);
    try testing.expect(try pxHovered(t, b));
    try testing.expect(!(try pxHovered(t, a)));

    // Off the tree entirely: a transition to NOTHING — hit is NULL and no control is left flagged.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, 60000, 60000, &hit, &changed));
    try testing.expectEqual(@as(u8, 1), changed);
    try testing.expect(hit == null);
    try testing.expect(!(try pxHovered(t, a)));
    try testing.expect(!(try pxHovered(t, b)));

    // …and a second miss is NOT a transition (null == null), so a pointer wandering outside the surface
    // does not report a change per message.
    changed = 9;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, 60001, 60001, &hit, &changed));
    try testing.expectEqual(@as(u8, 0), changed);
    try testing.expect(hit == null);

    // Both out-params are optional; passing neither is a legal "just move the flag" call.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, ra.x + ra.w / 2, ra.y + ra.h / 2, null, null));
    try testing.expect(try pxHovered(t, a));
}

test "pointer move: a transition dirties the surface and a same-control move does NOT" {
    // `changed` is a claim about REPAINTS, so it is asserted against the repaint: frame_px's own
    // painted flag, which is what a host actually branches on.
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const a = generated.prism_button_new(t, "Alpha", 5).?;
    const b = generated.prism_button_new(t, "Bravo", 5).?;
    const kids = [_]?*PrismControl{ a, b };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 160, PRISM_THEME_NATIVE));
    const ra = try ctrlRect(a);
    const rb = try ctrlRect(b);

    var painted: u8 = 9;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted); // settle: the tree is clean

    // A transition marks BOTH the gainer and (on the second leg) the loser visual-dirty.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, ra.x + ra.w / 2, ra.y + ra.h / 2, null, null));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);

    // A move WITHIN the same control dirties nothing — N moves over one control cost ONE repaint.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, ra.x + ra.w / 2 + 1, ra.y + ra.h / 2 + 1, null, null));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 0), painted);

    // …and crossing to the other control dirties again (so the 0 above is "no transition", not "hover
    // never dirties anything").
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, rb.x + rb.w / 2, rb.y + rb.h / 2, null, null));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
}

var g_px_move_click: u32 = 0;
fn pxMoveClickCb(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {
    g_px_move_click += 1;
}

test "pointer move: hovering INVOKES NOTHING — the enforcement asymmetry that keeps it a separate export" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const btn = generated.prism_button_new(t, "Fire", 4).?;
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(btn, pxMoveClickCb));
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 200, 80, PRISM_THEME_NATIVE));
    const r = try ctrlRect(btn);
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;

    g_px_move_click = 0;
    // NEGATIVE: moving over the button — repeatedly, and across a transition each way — runs nothing.
    var i: u32 = 0;
    while (i < 5) : (i += 1) {
        try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, cx, cy, null, null));
        try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, 60000, 60000, null, null));
    }
    try testing.expectEqual(@as(u32, 0), g_px_move_click);
    // POSITIVE, on the SAME coordinate: the click route does fire it. Without this half, "0 invokes"
    // would also be satisfied by a coordinate that never hit the button at all.
    var hit: ?*PrismControl = null;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, cx, cy, null, 0, &hit));
    try testing.expectEqual(btn, hit.?);
    try testing.expectEqual(@as(u32, 1), g_px_move_click);
}

test "pointer move: an overlay entry takes the hover from the main tree, top-down" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const under = generated.prism_button_new(t, "Under", 5).?;
    const kids = [_]?*PrismControl{under};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const over = generated.prism_button_new(t, "Over", 4).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 160, PRISM_THEME_NATIVE));

    const ru = try ctrlRect(under);
    const cx = ru.x + ru.w / 2;
    const cy = ru.y + ru.h / 2;

    // BEFORE the push, that coordinate hovers the main tree's button.
    var hit: ?*PrismControl = null;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, cx, cy, &hit, null));
    try testing.expectEqual(under, hit.?);

    // Float an entry over exactly that point; the same coordinate now hovers the ENTRY, and the main
    // tree's control loses the flag — the same top-down order prism_tree_pointer routes clicks in.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_push(t, over, ru.x, ru.y, ru.w, ru.h));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, null)); // composite: entries get arranged
    // The frame ran a layout pass, so the session re-resolved the hover under the still pointer: the
    // entry already holds it, and the next move at the same point reports no further transition.
    try testing.expect(try pxHovered(t, over));
    try testing.expect(!(try pxHovered(t, under)));
    var changed: u8 = 9;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, cx, cy, &hit, &changed));
    try testing.expectEqual(@as(u8, 0), changed);
    try testing.expectEqual(over, hit.?);
    try testing.expect(!(try pxHovered(t, under)));

    // Pop it and the hover falls back through to the main tree — so the entry CLAIMED the point rather
    // than the coordinate simply having stopped hitting anything.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_overlay_pop(t));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, null));
    try testing.expect(try pxHovered(t, under)); // the same re-resolve, back onto the main tree
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, cx, cy, &hit, &changed));
    try testing.expectEqual(@as(u8, 0), changed);
    try testing.expectEqual(under, hit.?);
}

test "pointer move: a relayout DROPS the routed hover, flag and all" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const btn = generated.prism_button_new(t, "Hover", 5).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 200, 80, PRISM_THEME_NATIVE));
    const r = try ctrlRect(btn);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, r.x + r.w / 2, r.y + r.h / 2, null, null));
    try testing.expect(try pxHovered(t, btn)); // POSITIVE: it really was hovered first

    // A resize moves every rect and this seam keeps no pointer position, so the hover is dropped —
    // the FLAG too, or the semantic projection would keep claiming a pointer is over it.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 320, 140, PRISM_THEME_NATIVE));
    try testing.expect(!(try pxHovered(t, btn)));

    // …and the dropped `prev` is really dropped: the next move onto the same control reports a
    // TRANSITION (a stale prev would report 0 and leave the flag off forever).
    var changed: u8 = 9;
    const r2 = try ctrlRect(btn);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, r2.x + r2.w / 2, r2.y + r2.h / 2, null, &changed));
    try testing.expectEqual(@as(u8, 1), changed);
    try testing.expect(try pxHovered(t, btn));
}

test "layout_px_opts: a caller's OWN palette replaces the preset's, per role" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const btn = generated.prism_button_new(t, "Themed", 6).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;

    // Baseline: the NATIVE preset through the options form with no overrides — the background is the
    // preset's, derived the way the library derives it (a literal here would pass on an ignored theme).
    const W: u16 = 96;
    const H: u16 = 48;
    var o = pxOpts(PRISM_THEME_NATIVE);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, W, H, &o));
    const preset = try pxView(t);
    const preset_bg = pxBgOf(prism.theme.native);
    try testing.expectEqual(preset_bg, pxAt(preset.pixels, preset.pitch, 0, preset.h - 1));

    // Now a palette of the caller's own. `0x00123456` is nothing any preset contains, so a seam that
    // ignored `colors` cannot accidentally produce it.
    const MINE: u32 = 0x00123456;
    o.flags = cabi.PRISM_PIXEL_OPT_COLORS;
    o.colors = .{ MINE, 0x00FFEE00, 0x00FF00FF, 0x00FF0000, 0x0000FFFF, 0x00888888, 0x00CCCCCC, 0x00222222 };
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, W, H, &o));
    const mine = try pxView(t);
    try testing.expectEqual(MINE, pxAt(mine.pixels, mine.pitch, 0, mine.h - 1));
    try testing.expect(MINE != preset_bg); // the two halves really differ
    // COPY the frame out: `prism_tree_pixels` borrows ONE buffer that the next layout repaints IN
    // PLACE, so two views taken across a relayout are the same memory and comparing them compares a
    // frame with itself (a check that can only come out equal — Enix's debugging.md rule 5).
    var themed_copy: [@as(usize, W) * @as(usize, H)]u32 = undefined;
    @memcpy(&themed_copy, mine.pixels[0..themed_copy.len]);
    const r = try ctrlRect(btn);

    // The override is per-CALL, not sticky: clearing the flag returns the preset's palette. (A seam that
    // latched the caller's colors onto the tree would pass every check above and fail here.)
    o.flags = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, W, H, &o));
    const back = try pxView(t);
    try testing.expectEqual(preset_bg, pxAt(back.pixels, back.pitch, 0, back.h - 1));

    // A non-`bg` ROLE is consulted too — and named precisely, not merely "something differs". The
    // button's top-left corner sits on both the top and the left bevel band, so it is the LIT edge,
    // which resolves through the `bevel_light` role (index 6). That is the assertion that would have
    // caught a palette reaching only the surface clear: overriding the PixelTheme's role fields alone
    // leaves this pixel at the preset's 0xAAAAAA, because a paint body resolves by cell color through
    // the 8-entry palette, not from those fields.
    const BEVEL_LIGHT = o.colors[6];
    try testing.expectEqual(BEVEL_LIGHT, themed_copy[@as(usize, r.y) * W + r.x]);
    // …and the preset's own lit edge is a DIFFERENT value, restored once the flag is cleared.
    const preset_lit = pxAt(back.pixels, back.pitch, r.x, r.y);
    try testing.expect(preset_lit != BEVEL_LIGHT);
    try testing.expectEqual(prism.pixel_surface.default_palette[7], preset_lit); // native's bevel_light = white
}

test "layout_px_opts: caller metrics and DPI change the ARRANGED geometry, not just the paint" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const btn = generated.prism_button_new(t, "Metrics", 7).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;

    var o = pxOpts(PRISM_THEME_NATIVE);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 160, &o));
    const base = try ctrlRect(btn);
    try testing.expect(base.h > 0);

    // A FATTER box model: a control's native height is bevel + pad inclusive, so a button measured
    // against these is taller than the preset's.
    o.flags = cabi.PRISM_PIXEL_OPT_METRICS;
    o.control_pad = 12;
    o.control_gap = 4;
    o.bevel_width = 6;
    o.button_pad_v = 10;
    o.button_pad_h = 10;
    o.checkbox_box_px = 13;
    o.scrollbar_thick = 16;
    o.focus_ring_inset = 1;
    o.focus_ring_width = 2;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 160, &o));
    const fat = try ctrlRect(btn);
    try testing.expect(fat.h > base.h);

    // …and a THINNER one is shorter than the fat one — the direction follows the numbers rather than
    // "any override makes it bigger".
    o.control_pad = 0;
    o.bevel_width = 1;
    o.button_pad_v = 0;
    o.button_pad_h = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 160, &o));
    const thin = try ctrlRect(btn);
    try testing.expect(thin.h < fat.h);

    // Clearing the flag restores the preset's geometry exactly (per-call, not latched).
    o.flags = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 160, &o));
    try testing.expectEqual(base.h, (try ctrlRect(btn)).h);

    // DPI rescales the box model per field. 192 dpi (2x) is taller than the unscaled default…
    o.dpi = 192;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 160, &o));
    const hidpi = try ctrlRect(btn);
    try testing.expect(hidpi.h > base.h);
    // …while 96 — the reference density — is IDENTICAL to leaving it 0, which is the half that says the
    // scale is a real per-field rescale and not "any nonzero dpi inflates something".
    o.dpi = 96;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 160, &o));
    try testing.expectEqual(base.h, (try ctrlRect(btn)).h);
}

test "layout_px_opts: the font selection is measured AND drawn with" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const tb = generated.prism_textblock_new(t, "MMMM", 4).?;
    const kids = [_]?*PrismControl{tb};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;

    // 8x16 (the seam's default face) vs 8x8: same advance, DOUBLE the line height.
    var o = pxOpts(PRISM_THEME_NATIVE);
    o.font = PRISM_FONT_8X16;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 200, &o));
    const tall = try ctrlRect(tb);
    o.font = PRISM_FONT_8X8;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 200, &o));
    const short = try ctrlRect(tb);
    try testing.expect(tall.h > short.h); // the LINE metric follows the face
    // (Width is deliberately NOT asserted from the arranged rect: a StackPanel stretches every child to
    // the panel's width, so `rect.w` is the panel's number whatever the font — an equality there would
    // hold for a seam that ignored the face entirely. The ADVANCE claim is made below, from the ink.)

    // font_scale is the size lever a bitmap face HAS: 2x grows the measured line…
    o.font = PRISM_FONT_8X8;
    o.font_scale = 2;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 200, &o));
    const scaled = try ctrlRect(tb);
    try testing.expect(scaled.h > short.h);

    // …and the INK follows the measurement, not just the rect: a 2x face puts more non-background
    // pixels inside the control, and puts them FURTHER RIGHT (the advance really doubled). A partially
    // scaled FontMetrics — a bigger box laid out around 1x glyphs — fails exactly these two.
    const bg = pxBgOf(prism.theme.native);
    const v2 = try pxView(t);
    const ink2 = pxCountNonBg(v2.pixels, v2.pitch, scaled.x, scaled.y, scaled.w, scaled.h, bg);
    const right2 = pxInkRight(v2.pixels, v2.pitch, scaled.x, scaled.y, scaled.w, scaled.h, bg);
    o.font_scale = 1;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 300, 200, &o));
    const r1 = try ctrlRect(tb);
    const v1 = try pxView(t);
    const ink1 = pxCountNonBg(v1.pixels, v1.pitch, r1.x, r1.y, r1.w, r1.h, bg);
    const right1 = pxInkRight(v1.pixels, v1.pitch, r1.x, r1.y, r1.w, r1.h, bg);
    try testing.expect(ink1 > 0); // the 1x face drew SOMETHING (so the comparison is between two draws)
    try testing.expect(ink2 > ink1);
    try testing.expect(right2 > right1);
}

test "layout_px_opts: every rejectable field is a status code, and a rejection writes NOTHING" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const btn = generated.prism_button_new(t, "Guard", 5).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;

    // Establish a surface to protect: LIGHT, so a rejected call that half-applied a DEFAULT-based
    // options struct would be visible as a changed background.
    var o = pxOpts(PRISM_THEME_LIGHT);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &o));
    const light_bg = pxBgOf(prism.theme.light);
    const v0 = try pxView(t);
    try testing.expectEqual(light_bg, pxAt(v0.pixels, v0.pitch, 0, v0.h - 1));
    const geom0 = try ctrlRect(btn);

    // A required pointer.
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, null));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_layout_px_opts(null, panel, 200, 80, &o));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_layout_px_opts(t, null, 200, 80, &o));

    // An unrecognized struct_size — §10a's whole mechanism. BOTH directions: too small AND too large,
    // because a `<` check and an `==` check differ exactly there.
    var bad = pxOpts(PRISM_THEME_DEFAULT);
    bad.struct_size = @sizeOf(cabi.PrismPixelOptions) - 4;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &bad));
    bad.struct_size = @sizeOf(cabi.PrismPixelOptions) + 4;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &bad));
    bad.struct_size = 0;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &bad));

    // An unknown flag bit: a caller asking for a group this library does not implement is told so.
    bad = pxOpts(PRISM_THEME_DEFAULT);
    bad.flags = 0x80000000;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &bad));
    bad.flags = cabi.PRISM_PIXEL_OPT_COLORS | 0x04;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &bad));

    // Unknown tags, and an out-of-range font scale (rejected, never silently clamped).
    bad = pxOpts(99);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &bad));
    bad = pxOpts(PRISM_THEME_DEFAULT);
    bad.font = 99;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &bad));
    bad = pxOpts(PRISM_THEME_DEFAULT);
    bad.font_scale = prism.pixel_surface.max_font_scale + 1;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &bad));
    // …and a zero extent, the check the preset form already had.
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, panel, 0, 80, &o));

    // THE POINT OF THE BLOCK: after all of those refusals the surface a host is blitting is untouched —
    // same palette, same geometry. Validation-before-commit, not validation-as-you-go.
    const v1 = try pxView(t);
    try testing.expectEqual(light_bg, pxAt(v1.pixels, v1.pitch, 0, v1.h - 1));
    try testing.expectEqual(geom0.h, (try ctrlRect(btn)).h);

    // POSITIVE closing half: every one of those fields at a LEGAL value is accepted, so the rejections
    // above are about the values and not about the export refusing work in general.
    var good = pxOpts(PRISM_THEME_DEFAULT);
    good.flags = cabi.PRISM_PIXEL_OPT_COLORS | cabi.PRISM_PIXEL_OPT_METRICS;
    good.font = PRISM_FONT_8X8;
    good.font_scale = prism.pixel_surface.max_font_scale;
    good.dpi = 144;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 200, 80, &good));
}

test "layout_px_opts: prism_tree_layout_px IS this call with defaults — byte-identical output" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const btn = generated.prism_button_new(t, "Same", 4).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const W: u16 = 64;
    const H: u16 = 32;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, W, H, PRISM_THEME_LIGHT));
    var via_tag: [@as(usize, W) * @as(usize, H)]u32 = undefined;
    const a = try pxView(t);
    @memcpy(&via_tag, a.pixels[0..via_tag.len]);

    const o = pxOpts(PRISM_THEME_LIGHT);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, W, H, &o));
    const b = try pxView(t);
    try testing.expectEqualSlices(u32, &via_tag, b.pixels[0..via_tag.len]);

    // The negative half: a DIFFERENT preset through the same options form is NOT byte-identical, so the
    // equality above is a real agreement and not two calls that both ignored their theme.
    const d = pxOpts(PRISM_THEME_DEFAULT);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, W, H, &d));
    const c = try pxView(t);
    try testing.expect(!std.mem.eql(u32, &via_tag, c.pixels[0..via_tag.len]));
}

test "cabi: PrismPixelOptions' layout is the one prism_c.h documents" {
    // The struct crosses the boundary by LAYOUT, and the header states a size a C caller writes into
    // `struct_size`. The comptime assert in cabi.zig pins the size; this pins the OFFSETS a hand-written
    // C or C# mirror has to reproduce, and the header's stated number against the real one.
    const P = cabi.PrismPixelOptions;
    try testing.expectEqual(@as(usize, 72), @sizeOf(P));
    try testing.expectEqual(@as(usize, 0), @offsetOf(P, "struct_size"));
    try testing.expectEqual(@as(usize, 4), @offsetOf(P, "flags"));
    try testing.expectEqual(@as(usize, 8), @offsetOf(P, "theme"));
    try testing.expectEqual(@as(usize, 9), @offsetOf(P, "font"));
    try testing.expectEqual(@as(usize, 10), @offsetOf(P, "font_scale"));
    try testing.expectEqual(@as(usize, 12), @offsetOf(P, "dpi"));
    try testing.expectEqual(@as(usize, 16), @offsetOf(P, "colors"));
    try testing.expectEqual(@as(usize, 48), @offsetOf(P, "control_pad"));
    try testing.expectEqual(@as(usize, 68), @offsetOf(P, "bevel_depth"));
    try testing.expectEqual(@as(usize, 69), @offsetOf(P, "hover_mix"));

    // The header's own `sizeof(PrismPixelOptions) == 72` claim, read out of the committed header rather
    // than restated here (the same embed the ABI-version agreement test reads).
    const header = @embedFile("prism_c_h");
    try testing.expect(std.mem.find(u8, header, "its sizeof, 72) is the same on 32- and 64-bit targets") != null);
    try testing.expectEqual(@as(u32, prism.pixel_surface.max_font_scale), try headerDefine(header, "PRISM_MAX_FONT_SCALE"));
}

// ── the pixel seam's keyboard and Image pixels (c-abi.md §9e, 01M8QEP4D) ────────────────────────────
// Every probe is paired with the check that would catch the opposite bug: an edge reaches a handler AND
// an unknown tag does not; set_pixels paints the source AND clear_pixels un-paints it; a short buffer is
// refused AND leaves the previous source showing.

var g_edge_downs: u32 = 0;
var g_edge_ups: u32 = 0;
var g_edge_last_synthetic: bool = false;
fn edgeCounter(_: *prism.Control, e: prism.KeyEdge) bool {
    switch (e.action) {
        .down, .repeat => g_edge_downs += 1,
        .up => {
            g_edge_ups += 1;
            g_edge_last_synthetic = e.synthetic;
        },
    }
    return true;
}

fn edgeFixture(tree: *cabi.Tree) !struct { t: ?*PrismTree, btn: ?*PrismControl } {
    const t = ts.treePtr(tree);
    const btn = generated.prism_button_new(t, "Edge", 4).?;
    cabi.nodeOf(btn).?.control().on_key_edge = edgeCounter;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    var items = [_]?*PrismControl{btn};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 200, 80, PRISM_THEME_NATIVE));
    g_edge_downs = 0;
    g_edge_ups = 0;
    g_edge_last_synthetic = false;
    return .{ .t = t, .btn = btn };
}

test "key edge: a known key reaches the focused control's handler; an unknown tag is ERR_ARG and routes nothing" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try edgeFixture(&tree);
    const A: u8 = @backingInt(prism.Key.a);
    const DOWN: u8 = @backingInt(prism.KeyAction.down);
    const UP: u8 = @backingInt(prism.KeyAction.up);
    var consumed: u8 = 0;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key_edge(f.t, A, DOWN, 0, &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_edge_downs);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key_edge(f.t, A, UP, 0, &consumed));
    try testing.expectEqual(@as(u32, 1), g_edge_ups);

    // Out-of-range key, action, and a reserved mod bit: each PRISM_ERR_ARG, handler counts unchanged.
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_key_edge(f.t, @intCast(prism.Key.count), DOWN, 0, &consumed));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_key_edge(f.t, 255, DOWN, 0, &consumed));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_key_edge(f.t, A, @typeInfo(prism.KeyAction).@"enum".field_names.len, 0, &consumed));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_key_edge(f.t, A, DOWN, MODS_PAST, &consumed));
    try testing.expectEqual(@as(u32, 1), g_edge_downs);
    try testing.expectEqual(@as(u32, 1), g_edge_ups);

    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_key_edge(f.t, A, DOWN, 0, null));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_key_edge(null, A, DOWN, 0, &consumed));
}

test "key edge: before the first layout_px it is ERR_STATE" {
    var tree = ts.tree();
    defer tree.deinit();
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_key_edge(ts.treePtr(&tree), 0, 0, 0, &consumed));
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_host_focus(ts.treePtr(&tree), 0));
}

test "host_focus(0) after a consumed down delivers exactly one synthetic up; focus(1) delivers none" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try edgeFixture(&tree);
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key_edge(f.t, @backingInt(prism.Key.a), @backingInt(prism.KeyAction.down), 0, &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);

    // NEGATIVE half: gaining focus releases nothing.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_host_focus(f.t, 1));
    try testing.expectEqual(@as(u32, 0), g_edge_ups);

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_host_focus(f.t, 0));
    try testing.expectEqual(@as(u32, 1), g_edge_ups);
    try testing.expect(g_edge_last_synthetic);

    // Already released: a second loss delivers no second up.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_host_focus(f.t, 0));
    try testing.expectEqual(@as(u32, 1), g_edge_ups);
}

fn imageFixture(tree: *cabi.Tree, img_out: *?*PrismControl) !?*PrismTree {
    const t = ts.treePtr(tree);
    const img = generated.prism_image_new(t, "alt", 3).?;
    img_out.* = img;
    const kids = [_]?*PrismControl{img};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 200, 120, PRISM_THEME_NATIVE));
    return t;
}

fn imageCentre(t: ?*PrismTree, img: ?*PrismControl) !u32 {
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    const r = try ctrlRect(img);
    const v = try pxView(t);
    return pxAt(v.pixels, v.pitch, r.x + r.w / 2, r.y + r.h / 2);
}

test "image pixels: set_pixels paints the source colour at the blit centre; clear_pixels un-paints it" {
    var tree = ts.tree();
    defer tree.deinit();
    var img: ?*PrismControl = null;
    const t = try imageFixture(&tree, &img);

    const src: [16]u32 = @splat(0x00ABCDEF);
    try testing.expectEqual(PRISM_OK, cabi.prism_image_set_pixels(img, &src, src.len, 4, 4));
    try testing.expectEqual(@as(u32, 0x00ABCDEF), try imageCentre(t, img));

    try testing.expectEqual(PRISM_OK, cabi.prism_image_clear_pixels(img));
    try testing.expect(try imageCentre(t, img) != 0x00ABCDEF);
}

test "image pixels: bad arguments are refused and the previous source keeps showing" {
    var tree = ts.tree();
    defer tree.deinit();
    var img: ?*PrismControl = null;
    const t = try imageFixture(&tree, &img);

    const src: [16]u32 = @splat(0x00ABCDEF);
    try testing.expectEqual(PRISM_OK, cabi.prism_image_set_pixels(img, &src, src.len, 4, 4));

    const other: [16]u32 = @splat(0x00112233);
    // w * h larger than the stated length.
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_image_set_pixels(img, &other, 15, 4, 4));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_image_set_pixels(img, &other, other.len, 0, 4));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_image_set_pixels(img, &other, other.len, 4, 0));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_image_set_pixels(img, null, 16, 4, 4));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_image_set_pixels(null, &other, other.len, 4, 4));
    try testing.expectEqual(@as(u32, 0x00ABCDEF), try imageCentre(t, img));

    // A non-Image is ERR_KIND, for both exports.
    const btn = generated.prism_button_new(t, "B", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, cabi.prism_image_set_pixels(btn, &other, other.len, 4, 4));
    try testing.expectEqual(PRISM_ERR_KIND, cabi.prism_image_clear_pixels(btn));
}

// ── the pointer stream over the pixel seam (c-abi.md §9d, 01M8QSBE5) ────────────────────────────────
// Each probe is paired with its opposite: a drag moves the value AND a move with no button held does not;
// a bad tag delivers nothing AND the same call with good tags does; a wheel is consumed over a scroller AND
// not over a label; release_input ends a capture AND the late real up delivers nothing.

const PK_MOVE: u8 = @backingInt(prism.PointerKind.move);
const PK_DOWN: u8 = @backingInt(prism.PointerKind.down);
const PK_UP: u8 = @backingInt(prism.PointerKind.up);
const PK_LEAVE: u8 = @backingInt(prism.PointerKind.leave);
const BTN_PRIMARY: u8 = @backingInt(prism.MouseButton.primary);
const MASK_PRIMARY: u8 = @bitCast(prism.MouseButtons{ .primary = true });
const PF_HIT: u32 = @bitCast(prism.PointerFlags{ .hit = true });
const PF_CONSUMED: u32 = @bitCast(prism.PointerFlags{ .consumed = true });
const PF_CAPTURED: u32 = @bitCast(prism.PointerFlags{ .captured = true });
/// The first ordinal / bit past each pointer vocabulary, which the ABI refuses.
const PK_PAST: u8 = @typeInfo(prism.PointerKind).@"enum".field_names.len;
const BTN_PAST: u8 = @typeInfo(prism.MouseButton).@"enum".field_names.len;
const MASK_PAST: u8 = prism.MouseButtons.known_mask + 1;
const MODS_PAST: u8 = prism.Mods.known_mask + 1;

var g_slider_value: f32 = -1;
var g_slider_changes: u32 = 0;
fn sliderCb(_: ?*PrismControl, v: f32, _: ?*anyopaque) callconv(.c) void {
    g_slider_value = v;
    g_slider_changes += 1;
}

const SliderRig = struct {
    t: ?*PrismTree,
    slider: ?*PrismControl,
    label: ?*PrismControl,
    r: @typeInfo(@typeInfo(@TypeOf(ctrlRect)).@"fn".return_type.?).error_union.payload,
};

fn sliderRig(tree: *cabi.Tree) !SliderRig {
    const t = ts.treePtr(tree);
    const label = generated.prism_textblock_new(t, "label", 5).?;
    const slider = generated.prism_slider_new(t, 0, 100, 1, 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_slider_on_change(slider, sliderCb));
    const kids = [_]?*PrismControl{ label, slider };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_NATIVE));
    g_slider_value = -1;
    g_slider_changes = 0;
    return .{ .t = t, .slider = slider, .label = label, .r = try ctrlRect(slider) };
}

test "range and date constructors: an invalid range or date is NULL with PRISM_ERR_ARG, a valid one clears the error" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    try testing.expect(generated.prism_slider_new(t, 10, 0, 1, 5) == null); // min > max
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_slider_new(t, 0, 1, 1, 0.5) != null);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_slider_new(t, nan, 1, 1, 0) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_slider_new(t, 0, inf, 1, 0) == null);
    try testing.expect(generated.prism_numericupdown_new(t, nan, 10, 1, 0) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_numericupdown_new(t, 5, 1, 1, 0) == null);
    try testing.expect(generated.prism_numericupdown_new(t, 0, 10, nan, 0) == null);
    try testing.expect(generated.prism_numericupdown_new(t, 0, 10, 1, nan) != null); // a NaN value clamps, it is not a bad range
    try testing.expect(generated.prism_calendar_new(t, 2026, 0) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_calendar_new(t, 2026, 13) == null);
    try testing.expect(generated.prism_calendar_new(t, 0, 1) == null);
    try testing.expect(generated.prism_calendar_new(t, 2026, 12) != null);
    try testing.expect(generated.prism_datepicker_new(t, 40000, 1, 1) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_datepicker_new(t, 10000, 1, 1) == null);
    try testing.expect(generated.prism_datepicker_new(t, 2026, 2, 29) == null); // 2026 is no leap year
    try testing.expect(generated.prism_datepicker_new(t, 2026, 2, 0) != null); // day 0: no selection
    try testing.expect(generated.prism_datepicker_new(t, 2024, 2, 29) != null);
}

fn pev(t: ?*PrismTree, kind: u8, x: i32, y: i32, buttons: u8, flags: *u32) i32 {
    return cabi.prism_tree_pointer_event(t, kind, x, y, BTN_PRIMARY, buttons, 0, null, 0, flags, null);
}

test "pointer stream: a slider drag through down/move/up moves its value, outside the surface too" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try sliderRig(&tree);
    const cx: i32 = f.r.x + f.r.w / 2;
    const cy: i32 = f.r.y + f.r.h / 2;
    var flags: u32 = 0;
    var hit: ?*PrismControl = null;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(f.t, PK_DOWN, cx, cy, BTN_PRIMARY, MASK_PRIMARY, 0, null, 0, &flags, &hit));
    try testing.expectEqual(f.slider, hit.?);
    try testing.expect(flags & PF_CONSUMED != 0); // consumed
    try testing.expect(flags & PF_CAPTURED != 0); // captured: the host holds platform capture
    try testing.expect(g_slider_changes >= 1);
    try testing.expect(g_slider_value > 30 and g_slider_value < 70);

    // A move far right of the surface still drags the value to its maximum (capture).
    try testing.expectEqual(PRISM_OK, pev(f.t, PK_MOVE, 5000, cy, MASK_PRIMARY, &flags));
    try testing.expectEqual(@as(f32, 100), g_slider_value);
    // And far left to its minimum, with a negative coordinate.
    try testing.expectEqual(PRISM_OK, pev(f.t, PK_MOVE, -5000, cy, MASK_PRIMARY, &flags));
    try testing.expectEqual(@as(f32, 0), g_slider_value);

    try testing.expectEqual(PRISM_OK, pev(f.t, PK_UP, 5000, cy, 0, &flags));
    try testing.expect(flags & PF_CAPTURED == 0); // capture ended with the last button
    // The opposite: with no button held and no capture, a move changes no value.
    const before = g_slider_changes;
    try testing.expectEqual(PRISM_OK, pev(f.t, PK_MOVE, cx, cy, 0, &flags));
    try testing.expectEqual(before, g_slider_changes);
}

test "pointer stream: a mask lacking the held button is the up the host missed; it ends the drag" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try sliderRig(&tree);
    const cx: i32 = f.r.x + f.r.w / 2;
    const cy: i32 = f.r.y + f.r.h / 2;
    var flags: u32 = 0;
    try testing.expectEqual(PRISM_OK, pev(f.t, PK_DOWN, cx, cy, MASK_PRIMARY, &flags));

    // A move that reports the button still held keeps dragging...
    try testing.expectEqual(PRISM_OK, pev(f.t, PK_MOVE, 5000, cy, MASK_PRIMARY, &flags));
    try testing.expectEqual(@as(f32, 100), g_slider_value);
    try testing.expect(flags & PF_CAPTURED != 0);
    // ...one that reports no button held recovers the missed up first: capture ends, nothing is dragged.
    try testing.expectEqual(PRISM_OK, pev(f.t, PK_MOVE, -5000, cy, 0, &flags));
    try testing.expectEqual(@as(f32, 100), g_slider_value);
    try testing.expect(flags & PF_CAPTURED == 0);
}

test "pointer stream: an out-of-range kind, button, buttons bit or mods bit is ERR_ARG and delivers nothing" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try sliderRig(&tree);
    const cx: i32 = f.r.x + f.r.w / 2;
    const cy: i32 = f.r.y + f.r.h / 2;
    var flags: u32 = 0xFFFF;
    var hit: ?*PrismControl = null;

    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_pointer_event(f.t, PK_PAST, cx, cy, BTN_PRIMARY, MASK_PRIMARY, 0, null, 0, &flags, &hit));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_pointer_event(f.t, 255, cx, cy, BTN_PRIMARY, MASK_PRIMARY, 0, null, 0, &flags, &hit));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_pointer_event(f.t, PK_DOWN, cx, cy, BTN_PAST, MASK_PRIMARY, 0, null, 0, &flags, &hit));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_pointer_event(f.t, PK_DOWN, cx, cy, BTN_PRIMARY, MASK_PAST, 0, null, 0, &flags, &hit));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_pointer_event(f.t, PK_DOWN, cx, cy, BTN_PRIMARY, MASK_PRIMARY, MODS_PAST, null, 0, &flags, &hit));
    try testing.expectEqual(@as(u32, 0), g_slider_changes);
    try testing.expectEqual(@as(u32, 0xFFFF), flags); // an out-param is not written on an error
    // Nothing was routed: no capture exists, so a move with the button "held" drags nothing.
    try testing.expectEqual(PRISM_OK, pev(f.t, PK_MOVE, 5000, cy, 0, &flags));
    try testing.expectEqual(@as(u32, 0), g_slider_changes);
    // The same call with good tags delivers.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(f.t, PK_DOWN, cx, cy, BTN_PRIMARY, MASK_PRIMARY, 0, null, 0, &flags, &hit));
    try testing.expect(g_slider_changes >= 1);

    // NULL and state guards.
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_pointer_event(f.t, PK_MOVE, 0, 0, 0, 0, 0, null, 0, null, &hit));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_pointer_event(null, PK_MOVE, 0, 0, 0, 0, 0, null, 0, &flags, &hit));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_pointer_event(f.t, PK_MOVE, 0, 0, 0, 0, 0, null, 3, &flags, &hit));
    var fresh = ts.tree();
    defer fresh.deinit();
    try testing.expectEqual(PRISM_ERR_STATE, pev(ts.treePtr(&fresh), PK_MOVE, 0, 0, 0, &flags));
    var consumed: u8 = 7;
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_pointer_wheel(ts.treePtr(&fresh), 0, 0, 0, 120, 0, 0, &consumed));
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_release_input(ts.treePtr(&fresh)));
}

test "pointer stream: caps passed per call gate a drag (a slider offering set_value needs it held)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const slider = generated.prism_slider_new(t, 0, 100, 1, 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_slider_on_change(slider, sliderCb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, slider, 240, 60, PRISM_THEME_NATIVE));
    const r = try ctrlRect(slider);
    const cx: i32 = r.x + r.w / 2;
    const cy: i32 = r.y + r.h / 2;
    // The slider's built-in `set_value` is gated through the public surface (a NULL callback re-gates it).
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(slider, @backingInt(prism.Verb.set_value), 7, null));
    g_slider_changes = 0;
    var flags: u32 = 0;
    // Unheld: nothing changes. Held (passed per call): the same press moves it.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(t, PK_DOWN, cx, cy, BTN_PRIMARY, MASK_PRIMARY, 0, null, 0, &flags, null));
    try testing.expectEqual(@as(u32, 0), g_slider_changes);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(t, PK_UP, cx, cy, BTN_PRIMARY, 0, 0, null, 0, &flags, null));
    const caps = [_]u16{7};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(t, PK_DOWN, cx, cy, BTN_PRIMARY, MASK_PRIMARY, 0, &caps, 1, &flags, null));
    try testing.expect(g_slider_changes >= 1);
}

var g_img_ups: u32 = 0;
var g_img_synth_ups: u32 = 0;
var g_img_downs: u32 = 0;
fn imgHook(_: *prism.Control, e: prism.PointerEvent, _: prism.CapSet) bool {
    switch (e.phase) {
        .down => {
            g_img_downs += 1;
            return true;
        },
        .up => {
            g_img_ups += 1;
            if (e.synthetic) g_img_synth_ups += 1;
            return true;
        },
        else => return false,
    }
}

test "pointer stream: release_input mid-drag delivers exactly one synthetic up; the late real up delivers nothing" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const img = generated.prism_image_new(t, null, 0).?;
    cabi.nodeOf(img).?.control().on_pointer_event = imgHook;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, img, 120, 80, PRISM_THEME_NATIVE));
    g_img_ups = 0;
    g_img_synth_ups = 0;
    g_img_downs = 0;
    var flags: u32 = 0;

    try testing.expectEqual(PRISM_OK, pev(t, PK_DOWN, 10, 10, MASK_PRIMARY, &flags));
    try testing.expectEqual(@as(u32, 1), g_img_downs);
    try testing.expect(flags & PF_CAPTURED != 0);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_release_input(t));
    try testing.expectEqual(@as(u32, 1), g_img_ups);
    try testing.expectEqual(@as(u32, 1), g_img_synth_ups);
    // The host's own up arrives late: it reaches no one. And a second release is a no-op.
    try testing.expectEqual(PRISM_OK, pev(t, PK_UP, 10, 10, 0, &flags));
    try testing.expectEqual(@as(u32, 1), g_img_ups);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_release_input(t));
    try testing.expectEqual(@as(u32, 1), g_img_ups);

    // The opposite: a real up with no release delivers one real (not synthetic) up.
    try testing.expectEqual(PRISM_OK, pev(t, PK_DOWN, 10, 10, MASK_PRIMARY, &flags));
    try testing.expectEqual(PRISM_OK, pev(t, PK_UP, 10, 10, 0, &flags));
    try testing.expectEqual(@as(u32, 2), g_img_ups);
    try testing.expectEqual(@as(u32, 1), g_img_synth_ups);
}

test "pointer stream: a wheel is consumed over a scroller and not over a label; bad unit or mods deliver nothing" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const label = generated.prism_textblock_new(t, "label", 5).?;
    var rows: [30]?*PrismControl = undefined;
    for (&rows) |*r| r.* = generated.prism_textblock_new(t, "row", 3).?;
    const inner = generated.prism_stackpanel_new(t, 0, &rows, rows.len).?;
    const sv = generated.prism_scrollviewer_new(t, inner).?;
    const kids = [_]?*PrismControl{ label, sv };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 200, 100, PRISM_THEME_NATIVE));
    const rl = try ctrlRect(label);
    const rs = try ctrlRect(sv);
    const LINE: u8 = @backingInt(prism.WheelUnit.line);
    var consumed: u8 = 9;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_wheel(t, rs.x + rs.w / 2, rs.y + rs.h / 2, 0, 360, LINE, 0, &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_wheel(t, rl.x + 2, rl.y + rl.h / 2, 0, 360, LINE, 0, &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);

    consumed = 9;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_pointer_wheel(t, rs.x + 2, rs.y + 2, 0, 360, @typeInfo(prism.WheelUnit).@"enum".field_names.len, 0, &consumed));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_pointer_wheel(t, rs.x + 2, rs.y + 2, 0, 360, LINE, MODS_PAST, &consumed));
    try testing.expectEqual(@as(u8, 9), consumed);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_pointer_wheel(t, 0, 0, 0, 0, LINE, 0, null));
}

test "pointer stream: prism_tree_pointer and prism_tree_pointer_move behave as before" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const a = generated.prism_button_new(t, "Alpha", 5).?;
    const b = generated.prism_button_new(t, "Bravo", 5).?;
    const kids = [_]?*PrismControl{ a, b };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 160, PRISM_THEME_NATIVE));
    const ra = try ctrlRect(a);
    const rb = try ctrlRect(b);
    var hit: ?*PrismControl = null;
    var changed: u8 = 9;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, ra.x + 1, ra.y + 1, &hit, &changed));
    try testing.expectEqual(a, hit.?);
    try testing.expectEqual(@as(u8, 1), changed);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, rb.x + 1, rb.y + 1, null, 0, &hit));
    try testing.expectEqual(b, hit.?);
    // The stream's hover and the old pair's hover are one router.
    var flags: u32 = 0;
    try testing.expectEqual(PRISM_OK, pev(t, PK_MOVE, ra.x + 1, ra.y + 1, 0, &flags));
    try testing.expect(flags & PF_HIT != 0);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, ra.x + 2, ra.y + 1, &hit, &changed));
    try testing.expectEqual(@as(u8, 0), changed);
    try testing.expectEqual(PRISM_OK, pev(t, PK_LEAVE, 0, 0, 0, &flags));
}

// ── review of 0b01886..f997edd: a callback must not free the session the export is still routing into ──

var g_relayout_t: ?*PrismTree = null;
var g_relayout_root: ?*PrismControl = null;
var g_relayout_status: i32 = 99;
fn relayoutCb(_: ?*PrismControl, _: f32, _: ?*anyopaque) callconv(.c) void {
    g_relayout_status = cabi.prism_tree_layout_px(g_relayout_t, g_relayout_root, 240, 120, PRISM_THEME_NATIVE);
}

test "pointer stream: a callback that relayouts the tree mid-route is refused with ERR_STATE (the export keeps its session)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const slider = generated.prism_slider_new(t, 0, 100, 1, 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_slider_on_change(slider, relayoutCb));
    const kids = [_]?*PrismControl{slider};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_NATIVE));
    g_relayout_t = t;
    g_relayout_root = panel;
    g_relayout_status = 99;
    const r = try ctrlRect(slider);
    const cx: i32 = r.x + r.w / 2;
    const cy: i32 = r.y + r.h / 2;
    const live = tree.px.?;
    var flags: u32 = 0;

    // Every routing export that can reach the handler: the drag's down, its move, the wheel and the up.
    try testing.expectEqual(PRISM_OK, pev(t, PK_DOWN, cx, cy, MASK_PRIMARY, &flags));
    try testing.expectEqual(PRISM_ERR_STATE, g_relayout_status);
    try testing.expect(tree.px.? == live); // the session the export is writing to was not replaced
    g_relayout_status = 99;
    try testing.expectEqual(PRISM_OK, pev(t, PK_MOVE, cx + 5, cy, MASK_PRIMARY, &flags));
    try testing.expectEqual(PRISM_ERR_STATE, g_relayout_status);
    try testing.expect(tree.px.? == live);
    try testing.expectEqual(PRISM_OK, pev(t, PK_UP, cx + 5, cy, 0, &flags));

    // The opposite: outside any route the same relayout succeeds and replaces the session.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_NATIVE));
}

test "pointer stream: caps are per call; a call after a held-caps one with caps=NULL runs nothing gated (review of 0b01886..f997edd)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const slider = generated.prism_slider_new(t, 0, 100, 1, 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_slider_on_change(slider, sliderCb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, slider, 240, 60, PRISM_THEME_NATIVE));
    const r = try ctrlRect(slider);
    const cx: i32 = r.x + r.w / 2;
    const cy: i32 = r.y + r.h / 2;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(slider, @backingInt(prism.Verb.set_value), 7, null));
    g_slider_changes = 0;
    var flags: u32 = 0;
    const caps = [_]u16{7};
    // Held: the press moves the value.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(t, PK_DOWN, cx, cy, BTN_PRIMARY, MASK_PRIMARY, 0, &caps, 1, &flags, null));
    try testing.expect(g_slider_changes >= 1);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(t, PK_UP, cx, cy, BTN_PRIMARY, 0, 0, &caps, 1, &flags, null));
    // The very next call passes NO caps: the previous call's grant must not linger on the session.
    g_slider_changes = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(t, PK_DOWN, cx + 3, cy, BTN_PRIMARY, MASK_PRIMARY, 0, null, 0, &flags, null));
    try testing.expectEqual(@as(u32, 0), g_slider_changes);
    // And an export that takes no caps at all (a bare move) while a drag is captured: the router reads the
    // session's caps, so a grant left behind by the held-caps down would keep moving the value here. The
    // per-call `setCaps(.{})` on the way out is what this pins (the next caps-taking call overwrites, so
    // only a caps-free route can see the leak).
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(t, PK_UP, cx, cy, BTN_PRIMARY, 0, 0, null, 0, &flags, null));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(t, PK_DOWN, cx, cy, BTN_PRIMARY, MASK_PRIMARY, 0, &caps, 1, &flags, null));
    g_slider_changes = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, @intCast(r.x + r.w - 2), @intCast(cy), null, null));
    try testing.expectEqual(@as(u32, 0), g_slider_changes);
}

// ── word wrap (01M8SDEFG): prism_textblock_set_wrap / prism_richtext_set_wrap ────────────────────────
// Each probe pairs the "wrap on" check with the opposite ones: off by default (one clipped row), back to
// one row when cleared, nonzero means on, and a wrong-kind handle / NULL is refused.

/// How many of the rows `[0, h)` render any text.
fn nonEmptyRows(t: ?*PrismTree, h: u16) u16 {
    var n: u16 = 0;
    var y: u16 = 0;
    while (y < h) : (y += 1) {
        var row: [256]u8 = undefined;
        var row_len: usize = 0;
        if (cabi.prism_tree_row_text(t, y, &row, row.len, &row_len) != PRISM_OK) continue;
        if (std.mem.trim(u8, row[0..row_len], " ").len > 0) n += 1;
    }
    return n;
}

test "cabi: prism_textblock_set_wrap word-wraps to the arranged width and re-measures" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "aaa bbb ccc ddd", 15).?;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 8, 6));
    try testing.expectEqual(@as(u16, 1), nonEmptyRows(t, 6)); // default: one clipped row

    try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_wrap(tb, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 8, 6));
    try testing.expect(nonEmptyRows(t, 6) > 1); // wrapped: measures and renders more than one row

    try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_wrap(tb, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 8, 6));
    try testing.expectEqual(@as(u16, 1), nonEmptyRows(t, 6)); // cleared: back to one row

    try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_wrap(tb, 7)); // any nonzero is on
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 8, 6));
    try testing.expect(nonEmptyRows(t, 6) > 1);

    const other = generated.prism_button_new(t, "B", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_textblock_set_wrap(other, 1));
    try testing.expectEqual(PRISM_ERR_NULL, generated.prism_textblock_set_wrap(null, 1));
}

test "cabi: prism_richtext_set_wrap word-wraps across runs and re-measures" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const runs = [_]generated.PrismRichTextRun{
        .{ .text_ptr = "aaa bbb ", .text_len = 8, .fg = 0, .bg = 0 },
        .{ .text_ptr = "ccc ddd", .text_len = 7, .fg = 0, .bg = 0 },
    };
    const rt = generated.prism_richtext_new(t, &runs, runs.len).?;

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, rt, 8, 6));
    try testing.expectEqual(@as(u16, 1), nonEmptyRows(t, 6));

    try testing.expectEqual(PRISM_OK, generated.prism_richtext_set_wrap(rt, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, rt, 8, 6));
    try testing.expect(nonEmptyRows(t, 6) > 1);

    try testing.expectEqual(PRISM_OK, generated.prism_richtext_set_wrap(rt, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, rt, 8, 6));
    try testing.expectEqual(@as(u16, 1), nonEmptyRows(t, 6));

    const other = generated.prism_button_new(t, "B", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_richtext_set_wrap(other, 1));
    try testing.expectEqual(PRISM_ERR_NULL, generated.prism_richtext_set_wrap(null, 1));
}

// ── PrismPixelOptions.hover_mix (01M8QEP4J): the caller's value reaches the paint ───────────────────

/// A hovered Button repaints different pixels than the unhovered one when `hover_mix` is nonzero, and the
/// SAME pixels when it is 0, so the field is read from the caller's struct (a seam that dropped it would
/// take the 64 default in both legs, and the zero leg would differ).
fn hoverMixRepaintDiffers(mix: u8) !bool {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const a = generated.prism_button_new(t, "Alpha", 5).?;
    const kids = [_]?*PrismControl{a};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    var o = pxOpts(PRISM_THEME_NATIVE);
    o.flags = cabi.PRISM_PIXEL_OPT_METRICS;
    o.control_pad = 4;
    o.control_gap = 4;
    o.bevel_width = 2;
    o.button_pad_h = 8;
    o.button_pad_v = 4;
    o.checkbox_box_px = 13;
    o.scrollbar_thick = 16;
    o.focus_ring_inset = 1;
    o.focus_ring_width = 2;
    o.hover_mix = mix;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 240, 80, &o));
    const v = try pxView(t);
    const n: usize = @as(usize, v.pitch) * v.h;
    const before = try testing.allocator.dupe(u32, v.pixels[0..n]);
    defer testing.allocator.free(before);
    const ra = try ctrlRect(a);
    var changed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(t, ra.x + ra.w / 2, ra.y + ra.h / 2, null, &changed));
    try testing.expectEqual(@as(u8, 1), changed);
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    const after = try pxView(t);
    return !std.mem.eql(u32, before, after.pixels[0..n]);
}

test "pixel seam: hover_mix is read from the caller's metrics - nonzero repaints a hover face, 0 repaints the same pixels" {
    try testing.expect(try hoverMixRepaintDiffers(64));
    try testing.expect(!(try hoverMixRepaintDiffers(0)));
}

// ── TableView context request (01M8XMBKFP, ABI minor 7) ──────────────────────────────────────────────────

const RowCtx = struct {
    var n: usize = 0;
    var last_row: u32 = 0;
    var last_x: u16 = 0xFFFF;
    var last_y: u16 = 0xFFFF;
    var last_user: ?*anyopaque = null;
    fn reset() void {
        n = 0;
        last_row = 0;
        last_x = 0xFFFF;
        last_y = 0xFFFF;
        last_user = null;
    }
    fn cb(_: ?*PrismControl, row: u32, x: u16, y: u16, user: ?*anyopaque) callconv(.c) void {
        n += 1;
        last_row = row;
        last_x = x;
        last_y = y;
        last_user = user;
    }
};

const PK_CONTEXT: u8 = @backingInt(prism.PointerKind.context);

fn ctxPointer(t: ?*PrismTree, kind: u8, button: u8, buttons: u8, x: i32, y: i32, flags: *u32) i32 {
    return cabi.prism_tree_pointer_event(t, kind, x, y, button, buttons, 0, null, 0, flags, null);
}

/// Pixel y inside a TableView's header band, display row `n`'s band, and the blank area below its rows: from the body's own
/// `geo.inset` / `geo.pitch` (read after a layout_px), like the TreeView twin below, so a metrics change moves the probe too.
fn tvHeaderY(h: ?*PrismControl) i32 {
    const b = cabi.nodeOf(h).?.bodyOf(.tableview).?;
    return @as(i32, b.geo.inset) + @divTrunc(@as(i32, b.geo.pitch), 2);
}
fn tvRowY(h: ?*PrismControl, display_row: i32) i32 {
    const b = cabi.nodeOf(h).?.bodyOf(.tableview).?;
    return @as(i32, b.geo.inset) + @as(i32, b.geo.pitch) * (display_row + 1) + @divTrunc(@as(i32, b.geo.pitch), 2);
}

test "TableView context, pointer kind 5: the data row under a sort, the cursor follows, header and blank are PRISM_ROW_NONE" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = (try tvNew(t, &.{})).?;
    var tag: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_context(h, RowCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 120, 140, PRISM_THEME_NATIVE));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(h, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(h, 0)); // descending: c, b, a = data 0, 2, 1
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 120, 140, PRISM_THEME_NATIVE));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &tag));
    const body = cabi.nodeOf(h).?.bodyOf(.tableview).?;
    var flags: u32 = 0;

    // Pixel rows: the header band, then one `geo.pitch` band per row; display row 1 is the second.
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, tvRowY(h, 1), &flags));
    try testing.expect(flags & PF_CONSUMED != 0); // consumed
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    try testing.expectEqual(@as(u32, 2), RowCtx.last_row); // the data row, not display index 1
    try testing.expectEqual(@as(u16, 10), RowCtx.last_x);
    try testing.expectEqual(@as(u16, @intCast(tvRowY(h, 1))), RowCtx.last_y);
    try testing.expect(RowCtx.last_user == @as(?*anyopaque, &tag));
    try testing.expectEqual(@as(usize, 1), body.row_cursor.index()); // the right-clicked row is selected

    // The header and the blank area below the rows: PRISM_ROW_NONE, the cursor stays.
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, tvHeaderY(h), &flags));
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    try testing.expectEqual(cabi.PRISM_ROW_NONE, RowCtx.last_row);
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, tvRowY(h, 3), &flags));
    try testing.expectEqual(cabi.PRISM_ROW_NONE, RowCtx.last_row);
    try testing.expectEqual(@as(usize, 1), body.row_cursor.index());

    // Cleared (NULL): the request is not taken.
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_context(h, null));
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, tvRowY(h, 1), &flags));
    try testing.expect(flags & PF_CONSUMED == 0);
    try testing.expectEqual(@as(usize, 0), RowCtx.n);
}

test "TableView context, a secondary press and release is ONE request at the release point (the router synthesizes)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = (try tvNew(t, &.{})).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_context(h, RowCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 120, 140, PRISM_THEME_NATIVE));
    const BTN_SECONDARY: u8 = @backingInt(prism.MouseButton.secondary);
    var flags: u32 = 0;
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_DOWN, BTN_SECONDARY, @bitCast(prism.MouseButtons{ .secondary = true }), 10, tvRowY(h, 1), &flags));
    try testing.expectEqual(@as(usize, 0), RowCtx.n); // nothing on the press
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_UP, BTN_SECONDARY, 0, 10, tvRowY(h, 1), &flags));
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    try testing.expectEqual(@as(u32, 1), RowCtx.last_row); // unsorted: display row 1 is data row 1
}

test "prism_tree_set_context_synthesis(0): a host sending kind 5 and the secondary button gets ONE request a gesture, across a relayout" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = (try tvNew(t, &.{})).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_context(h, RowCtx.cb));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_set_context_synthesis(null, 0));
    // Set before the first layout: the session it creates starts with synthesis off.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_context_synthesis(t, 0));
    const BTN_SECONDARY: u8 = @backingInt(prism.MouseButton.secondary);
    var flags: u32 = 0;
    for (0..2) |_| {
        try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 120, 140, PRISM_THEME_NATIVE));
        // One right-click as a WinForms host reports it: MouseDown, MouseUp, then its ContextMenu event as kind 5.
        RowCtx.reset();
        try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_DOWN, BTN_SECONDARY, @bitCast(prism.MouseButtons{ .secondary = true }), 10, tvRowY(h, 1), &flags));
        try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_UP, BTN_SECONDARY, 0, 10, tvRowY(h, 1), &flags));
        try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, tvRowY(h, 1), &flags));
        try testing.expectEqual(@as(usize, 1), RowCtx.n);
        try testing.expectEqual(@as(u32, 1), RowCtx.last_row);
    }
    // On again, on the live session: the buttons alone make the request.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_context_synthesis(t, 1));
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_DOWN, BTN_SECONDARY, @bitCast(prism.MouseButtons{ .secondary = true }), 10, tvRowY(h, 1), &flags));
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_UP, BTN_SECONDARY, 0, 10, tvRowY(h, 1), &flags));
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
}

/// A row-context callback that opens `OpenFromCtx.menu` the way a C host does: a plain `prism_contextmenu_open`.
const OpenFromCtx = struct {
    var menu: ?*PrismControl = null;
    fn cb(_: ?*PrismControl, _: u32, x: u16, y: u16, _: ?*anyopaque) callconv(.c) void {
        _ = generated.prism_contextmenu_open(menu, x, y);
    }
    fn highlight() ?usize {
        return cabi.nodeOf(menu).?.bodyOf(.contextmenu).?.highlight;
    }
};

/// A row-context callback that itself makes a POINTER context request on the same view (a nested request), then opens
/// `NestedCtx.menu` the way a C host does.
const NestedCtx = struct {
    var menu: ?*PrismControl = null;
    var tree: ?*PrismTree = null;
    var view: ?*PrismControl = null;
    var depth: u32 = 0;
    var after_nested: ?prism.ContextRequest.Source = null;
    fn cb(_: ?*PrismControl, _: u32, x: u16, y: u16, _: ?*anyopaque) callconv(.c) void {
        depth += 1;
        defer depth -= 1;
        if (depth != 1) return; // the nested request: nothing
        var flags: u32 = 0;
        _ = ctxPointer(tree, PK_CONTEXT, @backingInt(prism.MouseButton.primary), 0, 10, tvRowY(view, 1), &flags);
        after_nested = cabi.treeOf(tree).?.pending_context_source;
        _ = generated.prism_contextmenu_open(menu, x, y);
    }
};

test "F4: a nested row-context request restores the outer request's source, not null" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = (try tvNew(t, &.{})).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Copy", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Paste", .label_len = 5, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    NestedCtx.menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    NestedCtx.tree = t;
    NestedCtx.view = h;
    NestedCtx.depth = 0;
    NestedCtx.after_nested = null;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_context(h, NestedCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 120, 140, PRISM_THEME_NATIVE));
    var focus = [_]?*PrismControl{h};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &focus, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.context_menu)), &consumed));
    // Back in the outer (keyboard) callback after the nested pointer request: still a keyboard request, so its open highlights row 0.
    try testing.expectEqual(@as(?prism.ContextRequest.Source, .keyboard), NestedCtx.after_nested);
    try testing.expectEqual(@as(?usize, 0), cabi.nodeOf(NestedCtx.menu).?.bodyOf(.contextmenu).?.highlight);
    try testing.expect(cabi.treeOf(t).?.pending_context_source == null); // and cleared once the outermost returns
}

test "prism_contextmenu_open from a row-context callback carries the request's source: the Menu key opens on the first item, a pointer request on none (fix-menus 3)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = (try tvNew(t, &.{})).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Copy", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Paste", .label_len = 5, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    OpenFromCtx.menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    defer OpenFromCtx.menu = null;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_context(h, OpenFromCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));
    var focus = [_]?*PrismControl{h};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &focus, 1));

    // The key path (Menu key) is a keyboard request: the callback's plain open highlights row 0.
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.context_menu)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(?usize, 0), OpenFromCtx.highlight());
    try testing.expect(cabi.nodeOf(OpenFromCtx.menu).?.tree.pending_context_source == null); // cleared after the callback

    // Close and reopen from a pointer request: nothing highlighted.
    cabi.nodeOf(OpenFromCtx.menu).?.bodyOf(.contextmenu).?.close(); // the model close (no C export)
    var flags: u32 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 120, 140, PRISM_THEME_NATIVE));
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, tvRowY(h, 1), &flags));
    try testing.expect(flags & PF_CONSUMED != 0);
    try testing.expect(cabi.nodeOf(OpenFromCtx.menu).?.bodyOf(.contextmenu).?.layer != null);
    try testing.expectEqual(@as(?usize, null), OpenFromCtx.highlight());

    // A plain open outside any callback is a pointer open.
    cabi.nodeOf(OpenFromCtx.menu).?.bodyOf(.contextmenu).?.close(); // the model close (no C export)
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(OpenFromCtx.menu, 1, 1));
    try testing.expectEqual(@as(?usize, null), OpenFromCtx.highlight());
}

fn listRowY(h: ?*PrismControl, row: i32) i32 {
    const b = cabi.nodeOf(h).?.bodyOf(.list).?;
    return @as(i32, b.geo.inset) + @as(i32, b.geo.pitch) * row + @divTrunc(@as(i32, b.geo.pitch), 2);
}

test "List context (01M9VDHAT): the Menu key reports the selected row and opens a menu on its first item, a pointer request the row under it on none; no hook is not taken" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const strs = [_][]const u8{ "aa", "bb", "cc" };
    const sa = ts.strArray(&strs);
    const h = generated.prism_list_new(t, &sa.ptrs, &sa.lens, strs.len).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Copy", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Paste", .label_len = 5, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    OpenFromCtx.menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    defer OpenFromCtx.menu = null;
    try testing.expectEqual(PRISM_OK, generated.prism_list_on_context(h, RowCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 20, 10));
    var focus = [_]?*PrismControl{h};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &focus, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_list_set_selected(h, 1, 1, 0));

    var consumed: u8 = 0;
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.context_menu)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    try testing.expectEqual(@as(u32, 1), RowCtx.last_row);

    // The same hook opening a menu: a keyboard request highlights row 0, a pointer request none.
    try testing.expectEqual(PRISM_OK, generated.prism_list_on_context(h, OpenFromCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.context_menu)), &consumed));
    try testing.expectEqual(@as(?usize, 0), OpenFromCtx.highlight());
    try testing.expect(cabi.nodeOf(OpenFromCtx.menu).?.tree.pending_context_source == null);
    cabi.nodeOf(OpenFromCtx.menu).?.bodyOf(.contextmenu).?.close();

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 120, 140, PRISM_THEME_NATIVE));
    var flags: u32 = 0;
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, listRowY(h, 2), &flags));
    try testing.expect(flags & PF_CONSUMED != 0);
    try testing.expect(cabi.nodeOf(OpenFromCtx.menu).?.bodyOf(.contextmenu).?.layer != null);
    try testing.expectEqual(@as(?usize, null), OpenFromCtx.highlight());
    try testing.expectEqual(@as(?usize, 2), cabi.nodeOf(h).?.bodyOf(.list).?.selectedIndex()); // the right-clicked row is selected

    // A pointer request below the rows reports PRISM_ROW_NONE.
    try testing.expectEqual(PRISM_OK, generated.prism_list_on_context(h, RowCtx.cb));
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, 130, &flags));
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    try testing.expectEqual(cabi.PRISM_ROW_NONE, RowCtx.last_row);

    // No hook: not taken.
    try testing.expectEqual(PRISM_OK, generated.prism_list_on_context(h, null));
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.context_menu)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
    try testing.expectEqual(@as(usize, 0), RowCtx.n);

    try testing.expectEqual(cabi.PRISM_ERR_NULL, generated.prism_list_on_context(null, RowCtx.cb));
    const other = generated.prism_textblock_new(t, "x", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_list_on_context(other, RowCtx.cb));
}

test "TableView context, the Menu-key chord through prism_tree_key: the cursor's data row at its shown bottom-left" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = (try tvNew(t, &.{})).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_context(h, RowCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));
    var items = [_]?*PrismControl{h};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(h, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(h, 0)); // descending: data rows 0, 2, 1
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 10));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_row_cursor(h, 1));

    var consumed: u8 = 0;
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.context_menu)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    try testing.expectEqual(@as(u32, 2), RowCtx.last_row);
    try testing.expectEqual(@as(u16, 0), RowCtx.last_x);
    try testing.expectEqual(@as(u16, 3), RowCtx.last_y); // header y 0, display row 1 at y 2: bottom-left (0, 3)

    // No hook: the key is not taken.
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_context(h, null));
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.context_menu)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
    try testing.expectEqual(@as(usize, 0), RowCtx.n);
}

test "prism_tableview_on_context: NULL handle and wrong kind" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, generated.prism_tableview_on_context(null, RowCtx.cb));
    const other = generated.prism_textblock_new(t, "x", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_tableview_on_context(other, RowCtx.cb));
}

// ── TreeView context request (01M93RDVZ, ABI minor 11) ────────────────────────────────────────────────────

fn tvTreeNew(t: ?*PrismTree) !?*PrismControl {
    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "src", .label_len = 3, .depth = 0, .expanded = 1 },
        .{ .label_ptr = "a", .label_len = 1, .depth = 1, .expanded = 0 },
        .{ .label_ptr = "b", .label_len = 1, .depth = 1, .expanded = 0 },
        .{ .label_ptr = "docs", .label_len = 4, .depth = 0, .expanded = 0 },
    };
    return generated.prism_treeview_new(t, &nodes, nodes.len);
}

test "TreeView context, pointer kind 5: the VISIBLE row under the point, the cursor follows, the blank area is PRISM_ROW_NONE" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = (try tvTreeNew(t)).?;
    var tag: u8 = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_on_context(h, RowCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 120, 140, PRISM_THEME_NATIVE));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &tag));
    const body = cabi.nodeOf(h).?.bodyOf(.treeview).?;
    const pad: i32 = body.geo.inset;
    const lh: i32 = body.geo.pitch;
    try testing.expect(lh > 0);
    var flags: u32 = 0;

    // Row 3 ("docs") shows at pad + 3 * lh.
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, pad + 3 * lh + 1, &flags));
    try testing.expect(flags & PF_CONSUMED != 0); // consumed
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    try testing.expectEqual(@as(u32, 3), RowCtx.last_row);
    try testing.expectEqual(@as(u16, 10), RowCtx.last_x);
    try testing.expect(RowCtx.last_user == @as(?*anyopaque, &tag));
    try testing.expectEqual(@as(usize, 3), body.cursor); // the right-clicked row is selected
    try testing.expect(!body.roots[1].expanded); // and not toggled

    // Below the last row: PRISM_ROW_NONE, the cursor stays.
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, pad + 4 * lh + 1, &flags));
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    try testing.expectEqual(cabi.PRISM_ROW_NONE, RowCtx.last_row);
    try testing.expectEqual(@as(usize, 3), body.cursor);

    // Cleared (NULL): the request is not taken.
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_on_context(h, null));
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, ctxPointer(t, PK_CONTEXT, BTN_PRIMARY, 0, 10, pad + 3 * lh + 1, &flags));
    try testing.expect(flags & PF_CONSUMED == 0);
    try testing.expectEqual(@as(usize, 0), RowCtx.n);
}

test "TreeView context, the Menu-key chord through prism_tree_key: the cursor's visible row at its shown bottom-left" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = (try tvTreeNew(t)).?;
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_on_context(h, RowCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 20, 10));
    var items = [_]?*PrismControl{h};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_set_cursor(h, 1));

    var consumed: u8 = 0;
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.context_menu)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    try testing.expectEqual(@as(u32, 1), RowCtx.last_row);
    try testing.expectEqual(@as(u16, 2), RowCtx.last_x); // row "a" is one indent in
    try testing.expectEqual(@as(u16, 2), RowCtx.last_y); // shown at y 1: its bottom-left is (2, 2)

    // No hook: the key is not taken.
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_on_context(h, null));
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.context_menu)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
    try testing.expectEqual(@as(usize, 0), RowCtx.n);
}

test "prism_treeview_on_context: NULL handle and wrong kind" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    try testing.expectEqual(cabi.PRISM_ERR_NULL, generated.prism_treeview_on_context(null, RowCtx.cb));
    const other = generated.prism_textblock_new(t, "x", 1).?;
    try testing.expectEqual(cabi.PRISM_ERR_KIND, generated.prism_treeview_on_context(other, RowCtx.cb));
}

// ── keystroke wire form (01M970B84, c-abi.md §9j) ────────────────────────────────────────────────

fn twoButtonRing(t: ?*PrismTree) ![2]*prism.Control {
    const b1 = generated.prism_button_new(t, "A", 1).?;
    const b2 = generated.prism_button_new(t, "B", 1).?;
    var items = [_]?*PrismControl{ b1, b2 };
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 2));
    return .{ cabi.nodeOf(b1).?.control(), cabi.nodeOf(b2).?.control() };
}

/// A TextInput bound to a signal, focused; returns the signal.
fn focusedField(t: ?*PrismTree) !?*PrismSignal {
    const ti = generated.prism_textinput_new(t).?;
    const sig = cabi.prism_signal_str_new(t, "", 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_bind_output(ti, sig));
    var items = [_]?*PrismControl{ti};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    return sig;
}

fn sigText(sig: ?*PrismSignal, buf: []u8) ![]const u8 {
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_signal_str_get(sig, &out_ptr, &out_len));
    @memcpy(buf[0..out_len], out_ptr.?[0..out_len]);
    return buf[0..out_len];
}

test "prism_tree_key: text is never a command" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btns = try twoButtonRing(t);
    var c: u8 = 7;
    try testing.expect(tree.ring.focused().? == btns[0]);
    // The text U+F003 was Down; it is text now, and a Button does not take text.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 0xF003, &c));
    try testing.expectEqual(@as(u8, 0), c);
    try testing.expect(tree.ring.focused().? == btns[0]);

    // U+F004 was Left (caret left); typing after it must still append at the end.
    var tree2 = ts.tree();
    defer tree2.deinit();
    const t2 = ts.treePtr(&tree2);
    const sig = try focusedField(t2);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t2, 'a', &c));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t2, 'b', &c));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t2, 0xF004, &c));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t2, 'x', &c));
    var buf: [32]u8 = undefined;
    const got = try sigText(sig, &buf);
    try testing.expect(std.mem.startsWith(u8, got, "ab") and std.mem.endsWith(u8, got, "x"));
}

test "prism_tree_key: refused wire values" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btns = try twoButtonRing(t);
    var c: u8 = 0;
    const bad = [_]u32{ 0x0D, 0x09, 0x19, 0x1B, 0x7F, 0xD800, 0x110000, 0x8000_1000, 0x8000_00FF, kw(Keystroke{ .chord = .{ .key = .shift_left } }) };
    for (bad) |w| {
        try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_key(t, w, &c));
        try testing.expect(tree.ring.focused().? == btns[0]);
    }
    // The text input is unchanged by a refused value.
    var tree2 = ts.tree();
    defer tree2.deinit();
    const t2 = ts.treePtr(&tree2);
    const sig = try focusedField(t2);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t2, 'a', &c));
    for (bad) |w| try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_key(t2, w, &c));
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("a", try sigText(sig, &buf));

    // The same four against the three per-control exports.
    const four = [_]u32{ 0x0D, 0x8000_00FF, 0xD800, 0x8000_1000 };
    const repl = generated.prism_repl_new(t).?;
    const nodes = [_]generated.PrismTreeNodeDesc{.{ .label_ptr = "a", .label_len = 1, .depth = 0, .expanded = 0 }};
    const tv = generated.prism_treeview_new(t, &nodes, nodes.len).?;
    const tb = (try tvNew(t, &.{})).?;
    for (four) |w| {
        try testing.expectEqual(PRISM_ERR_ARG, generated.prism_repl_key(repl, w, &c));
        try testing.expectEqual(PRISM_ERR_ARG, generated.prism_treeview_key(tv, w, &c));
        try testing.expectEqual(PRISM_ERR_ARG, generated.prism_tableview_key(tb, w, &c));
    }
}

test "prism_tree_key: chords written as the header spells them" {
    comptime {
        std.debug.assert(@backingInt(prism.Key.tab) == 49);
        std.debug.assert(@backingInt(prism.Key.f10) == 61);
        std.debug.assert(@backingInt(prism.Key.numpad_enter) == 98);
    }
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const b1 = generated.prism_button_new(t, "A", 1).?;
    const b2 = generated.prism_button_new(t, "B", 1).?;
    try testing.expectEqual(PRISM_OK, generated.prism_button_on_click(b2, onEnterCb));
    var items = [_]?*PrismControl{ b1, b2 };
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 2));
    const c1 = cabi.nodeOf(b1).?.control();
    const c2 = cabi.nodeOf(b2).?.control();
    var c: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 0x8000_0000 | 49, &c)); // Tab
    try testing.expectEqual(@as(u8, 1), c);
    try testing.expect(tree.ring.focused().? == c2);
    g_enter_hits = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 0x8000_0000 | 98, &c)); // numpad Enter
    try testing.expectEqual(@as(u32, 1), g_enter_hits);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, 0x8000_0100 | 49, &c)); // Shift+Tab
    try testing.expect(tree.ring.focused().? == c1);

    // Shift+F10: a keyboard context request on a TableView with the hook.
    var tree2 = ts.tree();
    defer tree2.deinit();
    const t3 = ts.treePtr(&tree2);
    const h = (try tvNew(t3, &.{})).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_on_context(h, RowCtx.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t3, h, 30, 10));
    var one = [_]?*PrismControl{h};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t3, &one, 1));
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t3, 0x8000_0100 | 61, &c));
    try testing.expectEqual(@as(u8, 1), c);
    try testing.expectEqual(@as(usize, 1), RowCtx.n);
    // Plain F10 is not a context request.
    RowCtx.reset();
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t3, 0x8000_0000 | 61, &c));
    try testing.expectEqual(@as(usize, 0), RowCtx.n);
}

// ── C ABI input hardening (01M970B8B) ──────────────────────────────────────────────────────────────
// Every NULL / OOM / out-of-range path answers with a status, and a refused constructor strands no child.

/// `child` is still adoptable: owned by `tree` and not parented.
fn expectAdoptable(tree: *cabi.Tree, child: ?*PrismControl) !void {
    try cabi.checkChild(tree, child);
}

test "cabi: statusOf maps Null, OutOfMemory and everything else" {
    try testing.expectEqual(PRISM_ERR_NULL, cabi.statusOf(error.Null));
    try testing.expectEqual(cabi.PRISM_ERR_OOM, cabi.statusOf(error.OutOfMemory));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.statusOf(error.Arg));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.statusOf(error.TooLong));
}

test "cabi: sliceOf is an error on (NULL, n > 0) and the empty slice on len 0" {
    try testing.expectError(error.Null, cabi.sliceOf(null, 3));
    try testing.expectError(error.Null, cabi.sliceOfU16(null, 1));
    try testing.expectError(error.Null, cabi.sliceOfControls(null, 1));
    try testing.expectError(error.Null, cabi.capSetOf(null, 2));
    try testing.expectEqual(@as(usize, 0), (try cabi.sliceOf(null, 0)).len);
    try testing.expectEqualStrings("ab", try cabi.sliceOf("abc", 2));
}

test "cabi: a .children ctor given (NULL, n > 0) is PRISM_ERR_NULL, not an abort" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    try testing.expect(generated.prism_canvas_new(t, null, 3) == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_stackpanel_new(t, 0, null, 3) == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "cabi: frozen descriptor ctors reject a NULL string with a count and parent nothing" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const c0 = generated.prism_textblock_new(t, "a", 1).?;
    const c1 = generated.prism_textblock_new(t, "b", 1).?;

    // accordion: the SECOND section's title is bad; the first section's content must not be left parented.
    const secs = [_]generated.PrismSectionDesc{
        .{ .title_ptr = "One", .title_len = 3, .content = c0 },
        .{ .title_ptr = null, .title_len = 5, .content = c1 },
    };
    try testing.expect(generated.prism_accordion_new(t, &secs, secs.len, 0) == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try expectAdoptable(&tree, c0);
    try expectAdoptable(&tree, c1);

    const segs = [_]generated.PrismSegmentDesc{.{ .label_ptr = null, .label_len = 5, .cap = 0 }};
    try testing.expect(generated.prism_breadcrumb_new(t, &segs, segs.len) == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));

    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "ok", .label_len = 2, .depth = 0, .expanded = 0 },
        .{ .label_ptr = null, .label_len = 5, .depth = 0, .expanded = 0 },
    };
    try testing.expect(generated.prism_treeview_new(t, &nodes, nodes.len) == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));

    const cols = [_]generated.PrismTableColumnDesc{.{ .title_ptr = null, .title_len = 5, .width = 4 }};
    try testing.expect(generated.prism_tableview_new(t, &cols, cols.len, null, null, 0, 0, null, 0) == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));

    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = null, .label_len = 5, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "x", .id_len = 1 },
    };
    try testing.expect(generated.prism_contextmenu_new(t, &items, items.len) == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    const items_id = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Open", .label_len = 4, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = null, .id_len = 3 },
    };
    try testing.expect(generated.prism_contextmenu_new(t, &items_id, items_id.len) == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
}

test "cabi: prism_tree_layout whose new surface fails to allocate keeps the old surface usable" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
    var tree = cabi.Tree.initWith(failing.allocator());
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "hello", 5).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 20, 4));
    // The very next allocation (the resized surface) fails.
    failing.fail_index = failing.alloc_index;
    try testing.expectEqual(cabi.PRISM_ERR_OOM, cabi.prism_tree_layout(t, tb, 30, 6));
    failing.fail_index = std.math.maxInt(usize);
    // The old surface is intact: frame and row_text read it, and destroy frees it exactly once.
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expect(try ts.rowsContain(t, 4, "hello"));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 30, 6));
}

/// Run `ctor` with the Nth allocation failing, for N = 0, 1, ... until it succeeds. Every refusal must be PRISM_ERR_OOM
/// and leave every child adoptable; the sweep ends at the first success.
fn sweepCtorOom(comptime ctor: fn (?*PrismTree, []const ?*PrismControl) ?*PrismControl) !void {
    var k: usize = 0;
    while (k < 64) : (k += 1) {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
        var tree = cabi.Tree.initWith(failing.allocator());
        defer tree.deinit();
        const t = ts.treePtr(&tree);
        const a = generated.prism_textblock_new(t, "a", 1).?;
        const b = generated.prism_textblock_new(t, "b", 1).?;
        const kids = [_]?*PrismControl{ a, b };
        failing.fail_index = failing.alloc_index + k;
        const got = ctor(t, &kids);
        failing.fail_index = std.math.maxInt(usize);
        if (got != null) return;
        try testing.expectEqual(cabi.PRISM_ERR_OOM, cabi.prism_tree_last_error(t));
        try expectAdoptable(&tree, a);
        try expectAdoptable(&tree, b);
    }
    return error.NeverSucceeded;
}
fn canvasCtor(t: ?*PrismTree, kids: []const ?*PrismControl) ?*PrismControl {
    return generated.prism_canvas_new(t, kids.ptr, kids.len);
}
fn stackCtor(t: ?*PrismTree, kids: []const ?*PrismControl) ?*PrismControl {
    return generated.prism_stackpanel_new(t, 0, kids.ptr, kids.len);
}
fn borderCtor(t: ?*PrismTree, kids: []const ?*PrismControl) ?*PrismControl {
    return generated.prism_border_new(t, kids[0]);
}
fn scrollCtor(t: ?*PrismTree, kids: []const ?*PrismControl) ?*PrismControl {
    return cabi_scroll(t, kids[0]);
}
const cabi_scroll = generated.prism_scrollviewer_new;
fn accordionCtor(t: ?*PrismTree, kids: []const ?*PrismControl) ?*PrismControl {
    const secs = [_]generated.PrismSectionDesc{
        .{ .title_ptr = "One", .title_len = 3, .content = kids[0] },
        .{ .title_ptr = "Two", .title_len = 3, .content = kids[1] },
    };
    return generated.prism_accordion_new(t, &secs, secs.len, 0);
}

test "cabi: a ctor that runs out of memory reports PRISM_ERR_OOM and strands no child (mechanical and frozen)" {
    try sweepCtorOom(canvasCtor);
    try sweepCtorOom(stackCtor);
    try sweepCtorOom(borderCtor);
    try sweepCtorOom(scrollCtor);
    try sweepCtorOom(accordionCtor);
}

test "cabi: parentChildren reports OutOfMemory, never Arg, and parents nothing" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const a = generated.prism_textblock_new(t, "a", 1).?;
    const b = generated.prism_textblock_new(t, "b", 1).?;
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    const saved = tree.arena;
    tree.arena = std.heap.ArenaAllocator.init(failing.allocator());
    const kids = [_]?*PrismControl{ a, b };
    const r = cabi.parentChildren(&tree, &kids);
    tree.arena.deinit();
    tree.arena = saved;
    try testing.expectError(error.OutOfMemory, r);
    try expectAdoptable(&tree, a);
    try expectAdoptable(&tree, b);
}

test "cabi: prism_textarea_set_text keeps leading empty lines" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const ta = generated.prism_textarea_new(t).?;
    const cases = [_][]const u8{ "\nb", "\n", "\n\nx", "a\n\nb\n", "", "one" };
    for (cases) |text| {
        try testing.expectEqual(PRISM_OK, generated.prism_textarea_set_text(ta, text.ptr, text.len));
        var out_ptr: ?[*]const u8 = null;
        var out_len: usize = 0;
        try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
        try testing.expectEqualStrings(text, if (out_ptr) |p| p[0..out_len] else "");
    }
    // A rejected set leaves the document untouched.
    const keep = "keep";
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_set_text(ta, keep.ptr, keep.len));
    var many: [4097]u8 = undefined;
    @memset(&many, '\n'); // over the byte capacity
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_textarea_set_text(ta, &many, many.len));
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textarea_get_text(ta, &out_ptr, &out_len));
    try testing.expectEqualStrings("keep", out_ptr.?[0..out_len]);
    try testing.expectEqual(PRISM_ERR_NULL, generated.prism_textarea_set_text(ta, null, 3));
}

test "cabi: a TableView header click retains one sort permutation, not one per click" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
    var tree = cabi.Tree.initWith(failing.allocator());
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const rows = 1000;
    var cells: [rows][4]u8 = undefined;
    var ptrs: [rows]?[*]const u8 = undefined;
    var lens: [rows]usize = undefined;
    for (&cells, 0..) |*c, i| {
        _ = std.fmt.bufPrint(c, "{d:0>4}", .{(i * 7919) % rows}) catch unreachable;
        ptrs[i] = c;
        lens[i] = 4;
    }
    const cols = [_]generated.PrismTableColumnDesc{.{ .title_ptr = "N", .title_len = 1, .width = 6 }};
    const h = generated.prism_tableview_new(t, &cols, cols.len, &ptrs, &lens, rows, rows, null, 0).?;
    // Two clicks reach the steady state (asc then desc); the next 98 must not grow the allocator's footprint.
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(h, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(h, 0));
    const steady = failing.allocated_bytes;
    var i: usize = 0;
    while (i < 98) : (i += 1) try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(h, 0));
    // One perm + perm_rows is 24 KB here; 98 leaked ones would be over 2 MB.
    try testing.expect(failing.allocated_bytes - steady <= rows * @sizeOf(usize) + rows * @sizeOf([]const []const u8));
}

test "cabi: prism_tableview_new rejects a rows_n * cols_n that overflows usize" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const cols = [_]generated.PrismTableColumnDesc{
        .{ .title_ptr = "A", .title_len = 1, .width = 4 },
        .{ .title_ptr = "B", .title_len = 1, .width = 4 },
    };
    const huge: usize = std.math.maxInt(usize) / 2 + 1;
    try testing.expect(generated.prism_tableview_new(t, &cols, cols.len, null, null, 0, huge, null, 0) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

test "cabi: an out-of-range index is PRISM_ERR_ARG and changes nothing (treeview, tableview, pagination, stepper, timepicker)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "a", .label_len = 1, .depth = 0, .expanded = 0 },
        .{ .label_ptr = "b", .label_len = 1, .depth = 0, .expanded = 0 },
    };
    const tv = generated.prism_treeview_new(t, &nodes, nodes.len).?;
    try testing.expectEqual(PRISM_OK, generated.prism_treeview_set_cursor(tv, 1));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_treeview_set_cursor(tv, 2));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_treeview_set_cursor(tv, 99));
    try testing.expectEqual(@as(usize, 1), cabi.nodeOf(tv).?.bodyOf(.treeview).?.cursor);

    const tb = (try tvNew(t, &.{})).?;
    const tbl = cabi.nodeOf(tb).?.bodyOf(.tableview).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_row_cursor(tb, 2));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_tableview_set_row_cursor(tb, 3));
    try testing.expectEqual(@as(usize, 2), tbl.row_cursor.index());
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_tableview_click_header(tb, 2));
    try testing.expectEqual(@as(?usize, null), tbl.sort_col);
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(tb, 1));
    try testing.expectEqual(@as(?usize, 1), tbl.sort_col);

    const pg = generated.prism_pagination_new(t, 5, 1).?;
    const pgb = cabi.nodeOf(pg).?.bodyOf(.pagination).?;
    try testing.expectEqual(PRISM_OK, generated.prism_pagination_set_page(pg, 4));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_pagination_set_page(pg, 5));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_pagination_set_page(pg, 99));
    try testing.expectEqual(@as(usize, 4), pgb.idx.b.local);
    try testing.expect(generated.prism_pagination_new(t, 5, 5) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));

    const st = generated.prism_stepper_new(t, 4, 0).?;
    const stb = cabi.nodeOf(st).?.bodyOf(.stepper).?;
    try testing.expectEqual(PRISM_OK, generated.prism_stepper_set_current(st, 3));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_stepper_set_current(st, 4));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_stepper_set_current(st, 99));
    try testing.expectEqual(@as(usize, 3), stb.idx.b.local);
    try testing.expect(generated.prism_stepper_new(t, 4, 9) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));

    const tp = generated.prism_timepicker_new(t, 9, 30).?;
    const tpb = cabi.nodeOf(tp).?.bodyOf(.timepicker).?;
    try testing.expectEqual(PRISM_OK, generated.prism_timepicker_set_hour(tp, 23));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_timepicker_set_hour(tp, 24));
    try testing.expectEqual(PRISM_OK, generated.prism_timepicker_set_minute(tp, 59));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_timepicker_set_minute(tp, 60));
    try testing.expectEqual(@as(u8, 23), tpb.currentHour());
    try testing.expectEqual(@as(u8, 59), tpb.currentMinute());
    try testing.expect(generated.prism_timepicker_new(t, 24, 0) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_timepicker_new(t, 0, 60) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
}

var g_nested_status: i32 = 0;
var g_nested_tree: ?*PrismTree = null;
var g_nested_root: ?*PrismControl = null;
fn nestedLayoutCb(_: ?*PrismControl, _: f32, _: ?*anyopaque) callconv(.c) void {
    g_nested_status = cabi.prism_tree_layout_px(g_nested_tree, g_nested_root, 240, 120, PRISM_THEME_NATIVE);
}

test "cabi: prism_tree_pointer_move during a slider drag is bracketed: a nested layout_px is PRISM_ERR_STATE" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try sliderRig(&tree);
    try testing.expectEqual(PRISM_OK, generated.prism_slider_on_change(f.slider, nestedLayoutCb));
    // The panel is the slider's parent: take it from the rig's layout call by laying out the same root again later.
    const cx: i32 = f.r.x + f.r.w / 2;
    const cy: i32 = f.r.y + f.r.h / 2;
    var flags: u32 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_event(f.t, PK_DOWN, cx, cy, BTN_PRIMARY, MASK_PRIMARY, 0, null, 0, &flags, null));
    // Root of the session's tree: the panel (the control that has no parent in this rig).
    var root: ?*PrismControl = null;
    for (tree.node_list.items) |n| {
        if (n.kind() == .stackpanel) root = @ptrCast(n);
    }
    g_nested_tree = f.t;
    g_nested_root = root;
    g_nested_status = PRISM_OK;
    var hit: ?*PrismControl = null;
    var changed: u8 = 0;
    // Drag the still-held slider with the router's own move export.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(f.t, @intCast(cx + 3), @intCast(cy), &hit, &changed));
    try testing.expectEqual(PRISM_ERR_STATE, g_nested_status);
}

test "cabi: prism_control_set_state rejects unknown bits and never writes hovered" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try sliderRig(&tree);
    const cx: i32 = f.r.x + f.r.w / 2;
    const cy: i32 = f.r.y + f.r.h / 2;
    var hit: ?*PrismControl = null;
    var changed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer_move(f.t, @intCast(cx), @intCast(cy), &hit, &changed));
    const ctrl = cabi.nodeOf(f.slider).?.control();
    try testing.expect(ctrl.sem_state.hovered);

    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_set_state(f.slider, 0x10));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_set_state(f.slider, 0xF0 | 0x01));
    try testing.expect(!ctrl.sem_state.disabled);

    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_state(f.slider, 0x01)); // DISABLED, HOVERED bit clear
    try testing.expect(ctrl.sem_state.disabled);
    try testing.expect(ctrl.sem_state.hovered); // the router's flag survives
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_state(f.slider, 0x08)); // HOVERED is ignored, not applied
    try testing.expect(!ctrl.sem_state.disabled);
    try testing.expect(ctrl.sem_state.hovered);
}

test "cabi: prism_tree_layout_px rejects a bevel_depth past 1" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    var o = pxOpts(PRISM_THEME_NATIVE);
    o.bevel_depth = 1;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, tb, 120, 40, &o));
    o.bevel_depth = 2;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, tb, 120, 40, &o));
    o.bevel_depth = 255;
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_layout_px_opts(t, tb, 120, 40, &o));
}

test "cabi: moveDelta reduces a delta below the item count so ContextMenu.move cannot overflow isize" {
    try testing.expectEqual(@as(isize, 0), cabi.moveDelta(5, 0));
    try testing.expectEqual(@as(isize, 1), cabi.moveDelta(1, 3));
    try testing.expectEqual(@as(isize, -1), cabi.moveDelta(-1, 3));
    const big = [_]i32{ std.math.maxInt(i32), std.math.minInt(i32) };
    for (big) |d| {
        for ([_]usize{ 1, 2, 3, 7, 100 }) |n| {
            const r = cabi.moveDelta(d, n);
            try testing.expect(r > -@as(isize, @intCast(n)) and r < @as(isize, @intCast(n)));
            // Same landing row as the raw delta, computed wide.
            try testing.expectEqual(@mod(@as(i64, 1) + d, @as(i64, @intCast(n))), @mod(@as(i64, 1) + r, @as(i64, @intCast(n))));
        }
    }
}

test "cabi: prism_contextmenu_move with an extreme delta lands on the same row as the wide arithmetic" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "a", .label_len = 1, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "a", .id_len = 1 },
        .{ .label_ptr = "b", .label_len = 1, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "b", .id_len = 1 },
        .{ .label_ptr = "c", .label_len = 1, .cap = 0, .is_separator = 0, .depth = 0, .id_ptr = "c", .id_len = 1 },
    };
    const m = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(m, std.math.maxInt(i32)));
    var h: u32 = 99;
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_highlight(m, &h));
    try testing.expectEqual(@as(u32, @intCast(@mod(@as(i64, std.math.maxInt(i32)), 3))), h);
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(m, std.math.minInt(i32)));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_highlight(m, &h));
    try testing.expectEqual(@as(u32, @intCast(@mod(@as(i64, std.math.maxInt(i32)) + std.math.minInt(i32), 3))), h);
}

fn noopAction(_: ?*PrismControl, _: ?*anyopaque) callconv(.c) void {}

test "cabi: control surface error paths: action table full, bad verb, bad role, long id, bad selection index" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;

    // Fill the action table with distinct verbs, then one more is FULL.
    const verbs = @typeInfo(prism.Verb).@"enum".field_names.len;
    try testing.expect(verbs > cabi.PRISM_MAX_ACTIONS);
    var v: u8 = 0;
    while (v < cabi.PRISM_MAX_ACTIONS) : (v += 1) {
        try testing.expectEqual(PRISM_OK, cabi.prism_control_add_action(tb, v, 0, noopAction));
    }
    try testing.expectEqual(PRISM_ERR_FULL, cabi.prism_control_add_action(tb, v, 0, noopAction));

    // A verb outside the enum is ARG, to add and to invoke.
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_add_action(tb, 200, 0, noopAction));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_invoke(tb, 200, null, 0));

    // A role outside the enum is ARG.
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_set_role(tb, 200));

    // An id past ID_MAX is ARG and the id is unchanged.
    var long: [prism.ID_MAX + 1]u8 = undefined;
    @memset(&long, 'a');
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_id(tb, "ok", 2));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_set_id(tb, &long, long.len));
    try testing.expectEqualStrings("ok", cabi.nodeOf(tb).?.control().id);

    // PropertyGrid's selection index must name a row.
    const rows = [_]generated.PrismPropertyRow{.{ .name_ptr = "n", .name_len = 1, .value_ptr = "v", .value_len = 1 }};
    const pg = generated.prism_propertygrid_new(t, &rows, rows.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_propertygrid_set_selected(pg, 1, 0));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_propertygrid_set_selected(pg, 1, 1));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_propertygrid_set_selected(pg, 1, 99));
}

// ── IME composition on the pixel seam (c-abi.md §9j "Composition", 01M972P74) ─────────────────────────

fn pxHash(t: ?*PrismTree) !u64 {
    const v = try pxView(t);
    var hsh: u64 = 0xcbf29ce484222325;
    var y: u32 = 0;
    while (y < v.h) : (y += 1) {
        var x: u32 = 0;
        while (x < v.w) : (x += 1) hsh = (hsh ^ pxAt(v.pixels, v.pitch, x, y)) *% 0x100000001b3;
    }
    return hsh;
}

fn pxFrame(t: ?*PrismTree) !void {
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
}

/// A pixel tree: a TextInput holding "ab" (focused) above a Button.
fn preeditFixture(tree: *cabi.Tree) !struct { t: ?*PrismTree, ti: ?*PrismControl, btn: ?*PrismControl } {
    const t = ts.treePtr(tree);
    const ti = generated.prism_textinput_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_set_text(ti, "ab", 2));
    const btn = generated.prism_button_new(t, "Go", 2).?;
    const kids = [_]?*PrismControl{ ti, btn };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;
    var items = [_]?*PrismControl{ ti, btn };
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 2));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_NATIVE));
    try pxFrame(t);
    return .{ .t = t, .ti = ti, .btn = btn };
}

test "prism_tree_preedit draws in the focused TextInput and is absent from get_text" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try preeditFixture(&tree);
    const before = try pxHash(f.t);

    var taken: u8 = 0;
    const ni = "\xE3\x81\xAB"; // に
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, ni.ptr, ni.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, &taken));
    try testing.expectEqual(@as(u8, 1), taken);
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_get_text(f.ti, &out_ptr, &out_len));
    try testing.expectEqualStrings("ab", out_ptr.?[0..out_len]);
    try pxFrame(f.t);
    try testing.expect(try pxHash(f.t) != before);

    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, null, 0, cabi.PRISM_PREEDIT_NO_CURSOR, 0, &taken));
    try testing.expectEqual(@as(u8, 1), taken);
    try pxFrame(f.t);
    try testing.expectEqual(before, try pxHash(f.t));

    // Invalid UTF-8 is a clear, not an error; out_taken is optional.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, ni.ptr, ni.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, null));
    const bad = "\xFF\xFE";
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, bad.ptr, bad.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, null));
    try pxFrame(f.t);
    try testing.expectEqual(before, try pxHash(f.t));
}

test "prism_tree_preedit: no text control focused -> taken 0; a cell-seam tree -> the pixel-only status; start > end -> ARG; NULL ptr with len -> NULL" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try preeditFixture(&tree);
    var taken: u8 = 9;
    const ni = "\xE3\x81\xAB";

    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_preedit(f.t, ni.ptr, ni.len, 2, 1, &taken));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_preedit(f.t, null, 3, cabi.PRISM_PREEDIT_NO_CURSOR, 0, &taken));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_preedit(null, ni.ptr, ni.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, &taken));
    // A cursor past u16 clamps (no error).
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, ni.ptr, ni.len, 1, 0x7FFF_FFFF, &taken));
    try testing.expectEqual(@as(u8, 1), taken);

    // Focus the button: no text control, taken 0.
    var key_consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(f.t, kw(Keystroke.key(.tab)), &key_consumed));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, ni.ptr, ni.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, &taken));
    try testing.expectEqual(@as(u8, 0), taken);

    // A cell-seam tree (no layout_px) has no session.
    var cell = ts.tree();
    defer cell.deinit();
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_preedit(ts.treePtr(&cell), ni.ptr, ni.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, &taken));
    var active: u8 = 0;
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_tree_text_anchor(ts.treePtr(&cell), null, null, null, null, &active));
}

test "prism_tree_text_anchor: active inside the control while a textinput is focused, inactive on a button; the rect grows with the preedit" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try preeditFixture(&tree);
    var x: i32 = -1;
    var y: i32 = -1;
    var w: u32 = 77;
    var h: u32 = 77;
    var active: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_text_anchor(f.t, &x, &y, &w, &h, &active));
    try testing.expectEqual(@as(u8, 1), active);
    const r = try ctrlRect(f.ti);
    try testing.expect(x >= r.x and x <= @as(i32, r.x) + r.w);
    try testing.expect(y >= r.y and y < @as(i32, r.y) + r.h);
    try testing.expect(h > 0);
    // The caret is NOT the control's whole rect.
    try testing.expect(w < r.w);

    var taken: u8 = 0;
    const ni = "\xE3\x81\xAB";
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, ni.ptr, ni.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, &taken));
    try pxFrame(f.t);
    var x2: i32 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_text_anchor(f.t, &x2, null, null, null, null));
    try testing.expect(x2 > x);

    var key_consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(f.t, kw(Keystroke.key(.tab)), &key_consumed));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_text_anchor(f.t, &x, &y, &w, &h, &active));
    try testing.expectEqual(@as(u8, 0), active);
    try testing.expectEqual(@as(i32, 0), x);
    try testing.expectEqual(@as(u32, 0), h);
}

test "prism_tree_take_composition_cancel: preedit, internal focus move, layout -> 1 then 0" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try preeditFixture(&tree);
    try testing.expectEqual(@as(u8, 0), cabi.prism_tree_take_composition_cancel(f.t));
    var taken: u8 = 0;
    const ni = "\xE3\x81\xAB";
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, ni.ptr, ni.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, &taken));
    var key_consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(f.t, kw(Keystroke.key(.tab)), &key_consumed));
    try pxFrame(f.t);
    try testing.expectEqual(@as(u8, 1), cabi.prism_tree_take_composition_cancel(f.t));
    try testing.expectEqual(@as(u8, 0), cabi.prism_tree_take_composition_cancel(f.t));
    var out_ptr: ?[*]const u8 = null;
    var out_len: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_get_text(f.ti, &out_ptr, &out_len));
    try testing.expectEqualStrings("abに", out_ptr.?[0..out_len]);
    try testing.expectEqual(@as(u8, 0), cabi.prism_tree_take_composition_cancel(null));
}

/// A pixel tree of two TextInputs (the first focused, holding "ab").
fn twoFieldFixture(tree: *cabi.Tree) !struct { t: ?*PrismTree, a: ?*PrismControl, b: ?*PrismControl } {
    const t = ts.treePtr(tree);
    const a = generated.prism_textinput_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_set_text(a, "ab", 2));
    const b = generated.prism_textinput_new(t).?;
    const kids = [_]?*PrismControl{ a, b };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 2).?;
    var items = [_]?*PrismControl{ a, b };
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 2));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 240, 120, PRISM_THEME_NATIVE));
    try pxFrame(t);
    return .{ .t = t, .a = a, .b = b };
}

fn textOf(c: ?*PrismControl) ![]const u8 {
    var p: ?[*]const u8 = null;
    var n: usize = 0;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_get_text(c, &p, &n));
    return if (p) |q| q[0..n] else "";
}

test "prism_tree_key: a text key on the pixel seam ends the composition (b12 L1)" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try twoFieldFixture(&tree);
    const ni = "\xE3\x81\xAB";
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, ni.ptr, ni.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, null));
    try testing.expect(tree.px.?.preedit_owner != null);
    var consumed: u8 = 0;
    // The host commits without clearing the preedit first.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(f.t, kw(Keystroke.char(0x306B)), &consumed));
    try testing.expect(tree.px.?.preedit_owner == null);
    try testing.expectEqualStrings("ab\xE3\x81\xAB", try textOf(f.a));
}

test "prism_tree_key: a host's scalar-by-scalar commit of what a focus move committed does not land in the new field (b12 L1, L3)" {
    var tree = ts.tree();
    defer tree.deinit();
    const f = try twoFieldFixture(&tree);
    const nihon = "\xE3\x81\xAB\xE3\x81\xBB";
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_preedit(f.t, nihon.ptr, nihon.len, cabi.PRISM_PREEDIT_NO_CURSOR, 0, null));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(f.t, kw(Keystroke.key(.tab)), &consumed)); // the field loses focus mid-composition
    try pxFrame(f.t); // the frame commits the composition into it
    try testing.expectEqualStrings("ab\xE3\x81\xAB\xE3\x81\xBB", try textOf(f.a)); // committed into it by prism
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(f.t, kw(Keystroke.char(0x306B)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(f.t, kw(Keystroke.char(0x307B)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqualStrings("", try textOf(f.b));
    // Typing after the swallowed commit is real.
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(f.t, kw(Keystroke.char('x')), &consumed));
    try testing.expectEqualStrings("x", try textOf(f.b));
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── 01M970B9J: typed hooks and setters read back, not just registered ────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

var g_cp_hits: u32 = 0;
var g_cp_last: u8 = 255;
fn cpChangeCb(_: ?*PrismControl, v: u8, _: ?*anyopaque) callconv(.c) void {
    g_cp_hits += 1;
    g_cp_last = v;
}

test "ColorPicker on_change fires through prism_tree_key with the colour's own wire ordinal" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const cp = generated.prism_colorpicker_new(t, @backingInt(prism.Color.red)).?;
    try testing.expectEqual(PRISM_OK, generated.prism_colorpicker_on_change(cp, cpChangeCb));
    var items = [_]?*PrismControl{cp};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, cp, 30, 3));
    g_cp_hits = 0;
    g_cp_last = 255;
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.arrow_right)), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_cp_hits);
    try testing.expectEqual(@backingInt(prism.Color.green), g_cp_last); // red -> green
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.arrow_left)), &consumed));
    try testing.expectEqual(@backingInt(prism.Color.red), g_cp_last);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.end)), &consumed));
    try testing.expectEqual(@backingInt(prism.Color.white), g_cp_last);
    try testing.expectEqual(@as(u32, 3), g_cp_hits);
    // Enter selects nothing new: the picker does not take it, and no hook fires
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.key(.enter)), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
    try testing.expectEqual(@as(u32, 3), g_cp_hits);
}

test "TimePicker set_hour and set_minute each change only their own half of the rendered time" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tp = generated.prism_timepicker_new(t, 1, 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tp, 24, 3));
    try testing.expect(try ts.rowsContain(t, 3, "01:02"));
    try testing.expectEqual(PRISM_OK, generated.prism_timepicker_set_hour(tp, 17));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expectEqual(@as(u8, 1), painted);
    try testing.expect(try ts.rowsContain(t, 3, "17:02")); // the minute is untouched
    try testing.expectEqual(PRISM_OK, generated.prism_timepicker_set_minute(tp, 45));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame(t, &painted));
    try testing.expect(try ts.rowsContain(t, 3, "17:45")); // and the hour
}

// ── every callback trampoline brackets `in_callback` through `fire` (01M970B9J) ────────────────────

var g_fire_status: [3]i32 = .{ PRISM_OK, PRISM_OK, PRISM_OK };
var g_fire_tree: ?*PrismTree = null;
fn fireBoolCb(_: ?*PrismControl, _: u8, _: ?*anyopaque) callconv(.c) void {
    g_fire_status[0] = cabi.prism_tree_destroy(g_fire_tree);
}
fn fireStrCb(_: ?*PrismControl, _: ?[*]const u8, _: usize, _: ?*anyopaque) callconv(.c) void {
    g_fire_status[1] = cabi.prism_tree_destroy(g_fire_tree);
}
fn fireF32Cb(_: ?*PrismControl, _: f32, _: ?*anyopaque) callconv(.c) void {
    g_fire_status[2] = cabi.prism_tree_destroy(g_fire_tree);
}

test "a bool, str or f32 callback cannot destroy its own tree: fire holds the in_callback bracket" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    g_fire_tree = t;
    g_fire_status = .{ PRISM_OK, PRISM_OK, PRISM_OK };

    const cb = generated.prism_checkbox_new(t, "c", 1, 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_checkbox_on_change(cb, fireBoolCb));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_invoke(cb, @backingInt(prism.Verb.toggle), null, 0));
    try testing.expectEqual(PRISM_ERR_STATE, g_fire_status[0]);

    const ti = generated.prism_textinput_new(t).?;
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_on_change(ti, fireStrCb));
    try testing.expectEqual(PRISM_OK, generated.prism_textinput_set_text(ti, "x", 1));
    var items = [_]?*PrismControl{ti};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.char('y')), &consumed));
    try testing.expectEqual(PRISM_ERR_STATE, g_fire_status[1]);

    const sl = generated.prism_slider_new(t, 0, 100, 1, 0).?;
    try testing.expectEqual(PRISM_OK, generated.prism_slider_on_change(sl, fireF32Cb));
    try testing.expectEqual(PRISM_OK, generated.prism_slider_set_value(sl, 5));
    try testing.expectEqual(PRISM_ERR_STATE, g_fire_status[2]);
    g_fire_tree = null;
}

test "pixel seam: a TreeView under a 216 dpi / font_scale 2 stack paints its row labels (01M9RW7GS)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);

    const title = generated.prism_textblock_new(t, "title", 5).?;
    const btn = generated.prism_button_new(t, "Press me", 8).?;
    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "Documents", .label_len = 9, .depth = 0, .expanded = 1 },
        .{ .label_ptr = "notes.txt", .label_len = 9, .depth = 1, .expanded = 0 },
        .{ .label_ptr = "Pictures", .label_len = 8, .depth = 0, .expanded = 0 },
    };
    const tv = generated.prism_treeview_new(t, &nodes, nodes.len).?;
    const kids = [_]?*PrismControl{ title, btn, tv };
    const panel = generated.prism_stackpanel_new(t, 0, &kids, kids.len).?;

    var o = pxOpts(PRISM_THEME_NATIVE);
    o.dpi = 216;
    o.font_scale = 2;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 640, 480, &o));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));

    const r = try ctrlRect(tv);
    const v = try pxView(t);
    const bg = pxBgOf(prism.theme.native);
    // The TreeView paints its rows itself; the walk must not then flush its (cell-look) row children over
    // them, which wiped every marker and label and left only the guide column left of a child row. Each
    // 32px row band (frame inset 14px at 216 dpi) must carry label ink to the right of the marker box.
    const lh: u16 = 32;
    var row: u16 = 0;
    while (row < 3) : (row += 1) {
        const y = r.y + 14 + row * lh;
        try testing.expect(pxCountNonBg(v.pixels, v.pitch, r.x + 36, y, 120, lh, bg) > 20);
    }
    // And the branch marker of row 0 (a 16px box, its bar on the row's middle line).
    try testing.expect(pxAnyNonBg(v.pixels, v.pitch, r.x + 14, r.y + 14 + 8, 16, 16, bg));
}

test "pixel seam: a root menu opened from C cascades its submenu in PIXELS (01M9RW7GS item 2)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "Anchor", 6).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "File", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Open", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
        .{ .label_ptr = "Close", .label_len = 5, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 1 },
        .{ .label_ptr = "Edit", .label_len = 4, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const menu = generated.prism_contextmenu_new(t, &items, items.len).?;

    var o = pxOpts(PRISM_THEME_NATIVE);
    o.dpi = 216;
    o.font_scale = 2;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 640, 480, &o));
    // Opened BEFORE any frame has measured the menu in the tree: its own last_ctx is still unset.
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(menu, 40, 40));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_move(menu, 1)); // a pointer open highlights nothing
    const sub = generated.prism_contextmenu_open_submenu(menu, null, 0).?;
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted)); // the entries are arranged at their pushed rects
    const rm = try ctrlRect(menu);
    const rs = try ctrlRect(sub);
    // The root is four pixel rows tall; the submenu's two rows are about half that, not two CELL rows (4).
    try testing.expect(rm.h >= 64);
    try testing.expect(rs.h >= rm.h / 3);
    try testing.expect(rs.w >= 40);
}

var g_menu_px_fired: [4]u32 = .{ 0, 0, 0, 0 };
fn menuPxCb(_: ?*PrismControl, index: u32, _: ?*anyopaque) callconv(.c) void {
    g_menu_px_fired[@min(index, 3)] += 1;
}

test "ContextMenu open: a hit over a menu row is the menu's handle, never NULL (a semantic stub is not a hit target)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "Anchor", 6).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Copy ID", .label_len = 7, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Rename", .label_len = 6, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    var o = pxOpts(PRISM_THEME_NATIVE);
    o.dpi = 216;
    o.font_scale = 2;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 640, 480, &o));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(menu, 40, 40));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    const r = try ctrlRect(menu);
    const u = tree.px.?.gate.sched.ctx;
    // the rows' semantic stubs carry rects (01M9RY7G1); a hit over a row must still be the menu
    for ([_]i32{ 0, 1 }) |row| {
        const x: u16 = @intCast(r.x + @as(i32, u.boxInset()) + 4);
        const y: u16 = @intCast(r.y + @as(i32, u.boxInset()) + row * @as(i32, u.line_height) + u.line_height / 2);
        try testing.expectEqual(@as(?*PrismControl, menu), cabi.prism_tree_overlay_hit_test(t, x, y));
        var hit: ?*PrismControl = null;
        try testing.expectEqual(PRISM_OK, cabi.prism_tree_pointer(t, x, y, null, 0, &hit));
        try testing.expectEqual(@as(?*PrismControl, menu), hit);
        try testing.expectEqual(@as(usize, 1), tree.overlay.count); // a press on a row without release does not close it
    }
}

test "pixel seam: a primary press and release over menu row N fires that leaf once; hover highlights N (H1: rows were cell-sized)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "Anchor", 6).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Copy ID", .label_len = 7, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Rename", .label_len = 6, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
        .{ .label_ptr = "Delete", .label_len = 6, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_on_invoke(menu, menuPxCb));
    var o = pxOpts(PRISM_THEME_NATIVE);
    o.dpi = 216;
    o.font_scale = 2;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px_opts(t, panel, 640, 480, &o));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(menu, 40, 40));
    var painted: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_frame_px(t, &painted));
    const r = try ctrlRect(menu);
    const u = tree.px.?.gate.sched.ctx;
    try testing.expect(u.line_height > 8); // pixels, not cells
    g_menu_px_fired = .{ 0, 0, 0, 0 };
    var flags: u32 = 0;
    const rowY = struct {
        fn at(rr: anytype, uu: prism.LayoutContext, row: u32) i32 {
            return rr.y + @as(i32, uu.boxInset()) + @as(i32, @intCast(row * uu.line_height)) + uu.line_height / 2;
        }
    }.at;
    const x: i32 = r.x + @as(i32, u.boxInset()) + 4;
    for ([_]u32{ 0, 1, 2 }) |row| {
        try testing.expectEqual(PRISM_OK, pev(t, PK_MOVE, x, rowY(r, u, row), 0, &flags));
        var hi: u32 = 99;
        try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_highlight(menu, &hi));
        try testing.expectEqual(row, hi);
    }
    const y = rowY(r, u, 1);
    try testing.expectEqual(PRISM_OK, pev(t, PK_DOWN, x, y, MASK_PRIMARY, &flags));
    try testing.expectEqual(PRISM_OK, pev(t, PK_UP, x, y, 0, &flags));
    try testing.expectEqual(@as(u32, 1), g_menu_px_fired[1]);
    try testing.expectEqual(@as(u32, 0), g_menu_px_fired[0] + g_menu_px_fired[2]);
    try testing.expectEqual(@as(usize, 0), tree.overlay.count);
}

test "pixel seam: an open menu stays in prism_tree_semantic of a root that is not the px root (M2)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "Anchor", 6).?;
    const other = generated.prism_button_new(t, "Other", 5).?;
    const kids = [_]?*PrismControl{btn};
    const panel = generated.prism_stackpanel_new(t, 0, &kids, 1).?;
    const items = [_]generated.PrismMenuItemDesc{
        .{ .label_ptr = "Copy ID", .label_len = 7, .cap = 0, .id_ptr = null, .id_len = 0, .is_separator = 0, .depth = 0 },
    };
    const menu = generated.prism_contextmenu_new(t, &items, items.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, panel, 400, 300, PRISM_THEME_NATIVE));
    try testing.expectEqual(PRISM_OK, generated.prism_contextmenu_open(menu, 10, 10));
    const top = tree.overlay.entries[0].rect;
    try testing.expect(top.h >= 16); // still sized in pixels
    var buf: [1024]u8 = undefined;
    var len: usize = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_semantic(t, other, null, 0, &buf, buf.len, &len));
    var layers: usize = 0;
    var rd = prism.SemWireReader.init(buf[0..len]);
    while (rd.next()) |e| if (e.kind == .layer) {
        layers += 1;
    };
    try testing.expectEqual(@as(usize, 1), layers);
}

var g_mnemonic_hits: u32 = 0;
fn mnemonicProbeLabel(_: *const prism.Control) []const u8 {
    return "&Save";
}
fn mnemonicProbeAct(_: *prism.Control) void {
    g_mnemonic_hits += 1;
}

test "cabi: prism_tree_key runs the access-key step: a claimed Alt chord is consumed, an unclaimed one is not" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "Go", 1).?;
    var items = [_]?*PrismControl{btn};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    // A probe face over the button: label "&Save" with an activation (the labelled controls take this face in M3).
    const c = cabi.nodeOf(btn).?.control();
    var vt = c.vtable.*;
    vt.label = mnemonicProbeLabel;
    vt.on_mnemonic = .{ .activate = mnemonicProbeAct };
    c.vtable = &vt;
    c.mnemonics = true;
    const alt_s = Keystroke.with(.s, .{ .alt = true });
    const alt_q = Keystroke.with(.q, .{ .alt = true });

    g_mnemonic_hits = 0;
    var consumed: u8 = 9;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(alt_s), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(@as(u32, 1), g_mnemonic_hits);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(alt_q), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed); // nobody's chord: the host may use it
    try testing.expectEqual(@as(u32, 1), g_mnemonic_hits);
    c.mnemonics = false;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(alt_s), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed); // opted out
}

// ═══════════════════════════════════════════════════════════════════════════════════════════════════
// ── A1 (01M9V871N): style, mnemonics and copy across the C ABI (5.3 batch) ────────────────────────────
// ═══════════════════════════════════════════════════════════════════════════════════════════════════

const COLOR_RED: u8 = @backingInt(prism.Color.red);
const COLOR_BLUE: u8 = @backingInt(prism.Color.blue);
const COLOR_GREEN: u8 = @backingInt(prism.Color.green);
const COLOR_MAGENTA: u8 = @backingInt(prism.Color.magenta);
const ELEV_FLAT: u8 = 1;
const ELEV_RAISED: u8 = 2;
const ELEV_RECESSED: u8 = 3;

fn cellAt(t: ?*PrismTree, x: u16, y: u16) prism.Cell {
    return cabi.treeOf(t).?.surface.?.at(x, y);
}

/// True when some cell of surface row `y` (x in [0, w)) inks with `color` and shows a glyph.
fn rowHasInk(t: ?*PrismTree, y: u16, w: u16, color: prism.Color) bool {
    var x: u16 = 0;
    while (x < w) : (x += 1) {
        const c = cellAt(t, x, y);
        if (c.fg == color and c.bytes[0] != ' ') return true;
    }
    return false;
}

test "A1 style: prism_control_set_fg/bg/elevation write Control.style on any kind; 0 unsets; a garbage byte is PRISM_ERR_ARG" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    const btn = generated.prism_button_new(t, "OK", 2).?;
    inline for (.{ tb, btn }) |h| {
        const ctl = cabi.nodeOf(h).?.control();
        try testing.expectEqual(PRISM_OK, cabi.prism_control_set_fg(h, COLOR_RED));
        try testing.expectEqual(PRISM_OK, cabi.prism_control_set_bg(h, COLOR_BLUE));
        try testing.expectEqual(PRISM_OK, cabi.prism_control_set_elevation(h, ELEV_RECESSED));
        try testing.expectEqual(@as(?prism.Color, .red), ctl.style.fg);
        try testing.expectEqual(@as(?prism.Color, .blue), ctl.style.bg);
        try testing.expectEqual(@as(?prism.theme.Elevation, .recessed), ctl.style.elevation);
        try testing.expectEqual(PRISM_OK, cabi.prism_control_set_elevation(h, ELEV_FLAT));
        try testing.expectEqual(@as(?prism.theme.Elevation, .flat), ctl.style.elevation);
        try testing.expectEqual(PRISM_OK, cabi.prism_control_set_elevation(h, ELEV_RAISED));
        try testing.expectEqual(@as(?prism.theme.Elevation, .raised), ctl.style.elevation);
        try testing.expectEqual(PRISM_OK, cabi.prism_control_set_fg(h, 0));
        try testing.expectEqual(PRISM_OK, cabi.prism_control_set_bg(h, 0));
        try testing.expectEqual(PRISM_OK, cabi.prism_control_set_elevation(h, 0));
        try testing.expect(ctl.style.isUnset());
        try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_set_fg(h, 250));
        try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_set_bg(h, 250));
        try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_set_elevation(h, 4));
        try testing.expect(ctl.style.isUnset()); // a refused byte writes nothing
    }
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_control_set_fg(null, COLOR_RED));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_control_set_bg(null, COLOR_RED));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_control_set_elevation(null, ELEV_FLAT));
    // The eight sys_* roles are valid ink on every control.
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_fg(tb, @backingInt(prism.Color.sys_accent)));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_bg(tb, @backingInt(prism.Color.sys_bevel_dark)));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_set_fg(tb, @backingInt(prism.Color.sys_fg) + 1));
}

test "A1 style: the legacy per-kind set_fg and the generic one write the same field" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    const ctl = cabi.nodeOf(tb).?.control();
    try testing.expectEqual(PRISM_OK, generated.prism_textblock_set_fg(tb, COLOR_RED));
    try testing.expectEqual(@as(?prism.Color, .red), ctl.style.fg);
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_fg(tb, 0)); // the generic setter clears what the legacy one set
    try testing.expectEqual(@as(?prism.Color, null), ctl.style.fg);
}

test "A1 style: set_fg and set_bg colour the cells; unsetting restores them" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "hi", 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 6, 1));
    const base_fg = cellAt(t, 0, 0).fg;
    const base_bg = cellAt(t, 3, 0).bg;
    try testing.expect(base_fg != .red and base_bg != .blue);

    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_fg(tb, COLOR_RED));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_bg(tb, COLOR_BLUE));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 6, 1));
    try testing.expectEqual(prism.Color.red, cellAt(t, 0, 0).fg);
    try testing.expectEqual(prism.Color.blue, cellAt(t, 3, 0).bg); // the empty cell right of the text: the surface fill

    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_fg(tb, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_bg(tb, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 6, 1));
    try testing.expectEqual(base_fg, cellAt(t, 0, 0).fg);
    try testing.expectEqual(base_bg, cellAt(t, 3, 0).bg);
}

test "A1 style: set_bg and set_elevation reach the pixels (pixel seam bytes)" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const btn = generated.prism_button_new(t, "OK", 2).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, btn, 120, 40, PRISM_THEME_NATIVE));
    const r = try ctrlRect(btn);
    var v = try pxView(t);
    const before = pxAt(v.pixels, v.pitch, r.x + 2, r.y + 2);
    const raised_edge = pxAt(v.pixels, v.pitch, r.x, r.y);

    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_bg(btn, COLOR_RED));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, btn, 120, 40, PRISM_THEME_NATIVE));
    v = try pxView(t);
    const painted = pxAt(v.pixels, v.pitch, r.x + 2, r.y + 2);
    try testing.expect(painted != before);

    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_bg(btn, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_elevation(btn, ELEV_FLAT));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, btn, 120, 40, PRISM_THEME_NATIVE));
    v = try pxView(t);
    try testing.expect(pxAt(v.pixels, v.pitch, r.x, r.y) != raised_edge); // a flat button has no lit bevel edge
}

test "A1 Themed: prism_themed_new scopes a preset palette over its child; prism_themed_new_colors takes the eight colours" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "hi", 2).?;
    const th = generated.prism_themed_new(t, tb, @backingInt(cabi.ThemeTag.light)).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, th, 6, 1));
    try testing.expectEqual(prism.theme.light.color(.fg), cellAt(t, 0, 0).fg);
    try testing.expectEqual(prism.theme.light.color(.bg), cellAt(t, 3, 0).bg);

    const tb2 = generated.prism_textblock_new(t, "hi", 2).?;
    // bg, fg, accent, danger, hover, border, bevel_light, bevel_dark (prism_color_token order)
    const cols = [_]u8{ COLOR_BLUE, COLOR_RED, COLOR_GREEN, 1, 1, 1, 1, 1 };
    const th2 = generated.prism_themed_new_colors(t, tb2, &cols, cols.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, th2, 6, 1));
    try testing.expectEqual(prism.Color.red, cellAt(t, 0, 0).fg);
    try testing.expectEqual(prism.Color.blue, cellAt(t, 3, 0).bg);

    // Refusals: a garbage preset, a short palette, a garbage colour, a NULL child, a child that is already parented.
    const tb3 = generated.prism_textblock_new(t, "z", 1).?;
    try testing.expect(generated.prism_themed_new(t, tb3, 200) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_themed_new_colors(t, tb3, &cols, 7) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    const bad = [_]u8{ 1, 1, 1, 1, 1, 1, 1, 250 };
    try testing.expect(generated.prism_themed_new_colors(t, tb3, &bad, bad.len) == null);
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_themed_new_colors(t, tb3, null, 8) == null);
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tree_last_error(t));
    try testing.expect(generated.prism_themed_new(t, null, 0) == null);
    try testing.expect(generated.prism_themed_new(t, tb, 0) == null); // tb is already Themed's child
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tree_last_error(t));
    // A refused ctor strands nothing: tb3 can still be parented.
    try testing.expect(generated.prism_themed_new(t, tb3, 0) != null);
}

test "A1 style: prism_tabcontrol_set_selected_tab_style inks only the selected tab" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const p0 = generated.prism_textblock_new(t, "p0", 2).?;
    const p1 = generated.prism_textblock_new(t, "p1", 2).?;
    const pages = [_]generated.PrismTabPage{
        .{ .title_ptr = "Tab0", .title_len = 4, .content = p0 },
        .{ .title_ptr = "Tab1", .title_len = 4, .content = p1 },
    };
    const tc = generated.prism_tabcontrol_new(t, &pages, pages.len).?;
    try testing.expectEqual(PRISM_OK, cabi.prism_tabcontrol_set_selected_tab_style(tc, COLOR_RED, COLOR_BLUE));
    const body = cabi.nodeOf(tc).?.bodyOf(.tabcontrol).?;
    try testing.expectEqual(@as(?prism.Color, .red), body.selected_tab_style.fg);
    try testing.expectEqual(@as(?prism.Color, .blue), body.selected_tab_style.bg);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tc, 30, 4));
    try testing.expect(rowHasInk(t, 0, 30, .red));
    try testing.expectEqual(PRISM_OK, cabi.prism_tabcontrol_set_selected_tab_style(tc, 0, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tc, 30, 4));
    try testing.expect(!rowHasInk(t, 0, 30, .red));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tabcontrol_set_selected_tab_style(tc, 250, 0));
    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_tabcontrol_set_selected_tab_style(tc, 0, 250));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_tabcontrol_set_selected_tab_style(null, 0, 0));
    try testing.expectEqual(PRISM_ERR_KIND, cabi.prism_tabcontrol_set_selected_tab_style(p0, 0, 0));
}

test "A1 style: prism_tableview_set_column_style and _set_header_style colour their parts; refusals" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const h = (try tvNew(t, &.{})).?;
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_header_style(h, COLOR_RED, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 6));
    try testing.expect(rowHasInk(t, 0, 30, .red)); // the header row
    try testing.expect(!rowHasInk(t, 1, 30, .red)); // no data row
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_column_style(h, 1, COLOR_MAGENTA, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 6));
    try testing.expect(cellAt(t, tvColX(1), 2).fg == .magenta); // column 1's data cell, row 1 (row 0 is the cursor row: accent)
    try testing.expect(cellAt(t, tvColX(0), 2).fg != .magenta); // column 0 keeps the table's ink
    const body = cabi.nodeOf(h).?.bodyOf(.tableview).?;
    try testing.expectEqual(@as(?prism.Color, .magenta), body.columns[1].style.fg);
    try testing.expectEqual(@as(?prism.Color, .red), body.header_style.fg);
    // Unset, and the refusals.
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_set_header_style(h, 0, 0));
    try testing.expectEqual(@as(?prism.Color, null), body.header_style.fg);
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_tableview_set_column_style(h, 2, COLOR_RED, 0)); // two columns
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_tableview_set_column_style(h, 0, 250, 0));
    try testing.expectEqual(PRISM_ERR_ARG, generated.prism_tableview_set_header_style(h, 0, 250));
    try testing.expectEqual(PRISM_ERR_NULL, generated.prism_tableview_set_header_style(null, 0, 0));
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_tableview_set_column_style(tb, 0, 0, 0));
    try testing.expectEqual(PRISM_ERR_KIND, generated.prism_tableview_set_header_style(tb, 0, 0));
}

const RowStyleProbe = struct {
    var calls: u32 = 0;
    var red_row: u32 = 0;
    var last_user: ?*anyopaque = null;
    fn cb(_: ?*PrismControl, row: u32, out: ?*cabi.PrismStyle, user: ?*anyopaque) callconv(.c) void {
        calls += 1;
        last_user = user;
        if (row == red_row) out.?.fg = COLOR_RED;
    }
    fn garbage(_: ?*PrismControl, _: u32, out: ?*cabi.PrismStyle, _: ?*anyopaque) callconv(.c) void {
        out.?.fg = 250; // not a colour: treated as unset, never a crash
        out.?.elevation = 9;
    }
};

test "A1 style: prism_control_on_row_style colours a List row" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const strs = [_][]const u8{ "aa", "bb", "cc" };
    const sa = ts.strArray(&strs);
    const h = generated.prism_list_new(t, &sa.ptrs, &sa.lens, strs.len).?;
    var tag: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &tag));
    RowStyleProbe.red_row = 2;
    RowStyleProbe.calls = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_row_style(h, RowStyleProbe.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 20, 5));
    try testing.expect(RowStyleProbe.calls > 0);
    try testing.expect(RowStyleProbe.last_user == @as(?*anyopaque, &tag));
    try testing.expect(rowHasInk(t, 2, 20, .red));
    try testing.expect(!rowHasInk(t, 1, 20, .red));
    try testing.expect(!rowHasInk(t, 0, 20, .red));
    // A garbage byte from the callback is an unset field.
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_row_style(h, RowStyleProbe.garbage));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 20, 5));
    try testing.expect(!rowHasInk(t, 2, 20, .red));
    // Cleared: the hook is gone.
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_row_style(h, null));
    RowStyleProbe.calls = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 20, 5));
    try testing.expectEqual(@as(u32, 0), RowStyleProbe.calls);
    // Kind and null.
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    try testing.expectEqual(PRISM_ERR_KIND, cabi.prism_control_on_row_style(tb, RowStyleProbe.cb));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_control_on_row_style(null, RowStyleProbe.cb));
}

const DrawReentry = struct {
    var tree: ?*PrismTree = null;
    var root: ?*PrismControl = null;
    var calls: u32 = 0;
    var st: [9]i32 = @splat(-1000);
    fn cb(_: ?*PrismControl, _: u32, _: ?*cabi.PrismStyle, _: ?*anyopaque) callconv(.c) void {
        calls += 1;
        if (calls != 1) return; // the first draw-time call records; later ones (the re-entry's own paint, if any) do not recurse
        const t = tree;
        st[0] = cabi.prism_tree_layout(t, root, 30, 9); // a DIFFERENT size: the surface would be freed mid-render
        st[1] = cabi.prism_tree_layout_px(t, root, 200, 100, PRISM_THEME_NATIVE);
        var painted: u8 = 0;
        st[2] = cabi.prism_tree_frame(t, &painted);
        st[3] = cabi.prism_tree_frame_px(t, &painted);
        const focus = [_]?*PrismControl{root};
        st[4] = cabi.prism_tree_set_focus(t, &focus, 1);
        st[5] = cabi.prism_tree_set_system_colors(t, &dark_system, 0);
        st[6] = cabi.prism_tree_destroy(t);
        const o = cabi.PrismPixelOptions{ .struct_size = @sizeOf(cabi.PrismPixelOptions), .theme = PRISM_THEME_NATIVE };
        st[7] = cabi.prism_tree_layout_px_opts(t, root, 200, 100, &o);
        st[8] = PRISM_OK;
    }
};

test "F3 style: a row-style callback that re-enters layout / frame / set_focus / set_system_colors / destroy is refused (PRISM_ERR_STATE), the render survives, and the guard lifts after" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const strs = [_][]const u8{ "aa", "bb", "cc" };
    const sa = ts.strArray(&strs);
    const h = generated.prism_list_new(t, &sa.ptrs, &sa.lens, strs.len).?;
    DrawReentry.tree = t;
    DrawReentry.root = h;
    DrawReentry.calls = 0;
    DrawReentry.st = @splat(-1000);
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_row_style(h, DrawReentry.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 20, 5));
    try testing.expect(DrawReentry.calls > 0);
    for (DrawReentry.st[0..8]) |s| try testing.expectEqual(PRISM_ERR_STATE, s);
    try testing.expectEqual(@as(u16, 20), tree.surface.?.w); // untouched: the refused layout never replaced it
    // The same from a callback fired by a pixel-seam paint (a session now exists, so frame_px would otherwise run on it).
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 200, 100, PRISM_THEME_NATIVE));
    DrawReentry.calls = 0;
    DrawReentry.st = @splat(-1000);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout_px(t, h, 200, 100, PRISM_THEME_NATIVE));
    try testing.expect(DrawReentry.calls > 0);
    for (DrawReentry.st[0..8]) |s| try testing.expectEqual(PRISM_ERR_STATE, s);
    // The bracket is released: a layout from outside any callback works, at a new size.
    try testing.expectEqual(@as(u32, 0), tree.in_draw);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 30, 9));
    try testing.expectEqual(@as(u16, 30), tree.surface.?.w);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_system_colors(t, &dark_system, 0));
}

test "A1 style: prism_control_on_row_style on a TableView is the DATA row (right under a sort), on a TreeView the visible row" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tv = (try tvNew(t, &.{})).?;
    RowStyleProbe.red_row = 2; // data row 2 is "b"
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_row_style(tv, RowStyleProbe.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tv, 30, 6));
    try testing.expect(rowHasInk(t, 3, 30, .red)); // unsorted: display row 2 is surface row 3
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(tv, 0));
    try testing.expectEqual(PRISM_OK, generated.prism_tableview_click_header(tv, 0)); // descending: c, b, a = data 0, 2, 1
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tv, 30, 6));
    try testing.expect(rowHasInk(t, 2, 30, .red)); // data row 2 moved to display row 1
    try testing.expect(!rowHasInk(t, 3, 30, .red));

    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "src", .label_len = 3, .depth = 0, .expanded = 1 },
        .{ .label_ptr = "a", .label_len = 1, .depth = 1, .expanded = 0 },
        .{ .label_ptr = "b", .label_len = 1, .depth = 1, .expanded = 0 },
        .{ .label_ptr = "docs", .label_len = 4, .depth = 0, .expanded = 0 },
    };
    const th = generated.prism_treeview_new(t, &nodes, nodes.len).?;
    RowStyleProbe.red_row = 2; // the visible row of "b"
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_row_style(th, RowStyleProbe.cb));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, th, 20, 6));
    try testing.expect(rowHasInk(t, 2, 20, .red));
    try testing.expect(!rowHasInk(t, 1, 20, .red));
    try testing.expect(!rowHasInk(t, 3, 20, .red));
}

test "A1 mnemonics: prism_control_set_mnemonics strips &, underlines through the router, and honours && and the opt-out" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "&Go && Stop", 11).?;
    const ctl = cabi.nodeOf(tb).?.control();
    try testing.expect(!ctl.mnemonics); // a TextBlock is plain text until told otherwise
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 20, 1));
    try testing.expect(try ts.rowsContain(t, 1, "&Go && Stop"));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_mnemonics(tb, 1));
    try testing.expect(ctl.mnemonics);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 20, 1));
    try testing.expect(try ts.rowsContain(t, 1, "Go & Stop")); // marker stripped, && is one literal &
    try testing.expect(!try ts.rowsContain(t, 1, "&Go"));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_mnemonics(tb, 0));
    try testing.expect(!ctl.mnemonics);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tb, 20, 1));
    try testing.expect(try ts.rowsContain(t, 1, "&Go && Stop"));

    // A default-on kind (Button) takes its marker from the label, and opts out per control.
    const btn = generated.prism_button_new(t, "&Save", 5).?;
    try testing.expect(cabi.nodeOf(btn).?.control().mnemonics);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, btn, 20, 1));
    try testing.expect(try ts.rowsContain(t, 1, "Save"));
    try testing.expect(!try ts.rowsContain(t, 1, "&Save"));
    var items = [_]?*PrismControl{btn};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    var consumed: u8 = 9;
    const alt_s = Keystroke.with(.s, .{ .alt = true });
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(alt_s), &consumed));
    try testing.expectEqual(@as(u8, 1), consumed);
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_mnemonics(btn, 0));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(alt_s), &consumed));
    try testing.expectEqual(@as(u8, 0), consumed);
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, btn, 20, 1));
    try testing.expect(try ts.rowsContain(t, 1, "&Save")); // opted out: shown as typed
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_control_set_mnemonics(null, 1));
}

fn copyCtrlC(t: ?*PrismTree) !u8 {
    var consumed: u8 = 9;
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_key(t, kw(Keystroke.with(.c, .{ .ctrl = true })), &consumed));
    return consumed;
}

const CopyProbe = struct {
    var calls: u32 = 0;
    var write_empty = false;
    var user: ?*anyopaque = null;
    var put_status: i32 = 0;
    fn cb(_: ?*PrismControl, out: ?*cabi.PrismCopyOut, u: ?*anyopaque) callconv(.c) void {
        calls += 1;
        user = u;
        if (write_empty) return;
        put_status = cabi.prism_copy_put(out, "xy", 2);
        _ = cabi.prism_copy_put(out, "z", 1);
        _ = cabi.prism_copy_put(out, null, 0); // empty: fine
    }
    var copied_n: u32 = 0;
    var copied_result: u8 = 99;
    fn copied(_: ?*PrismControl, result: u8, _: ?*anyopaque) callconv(.c) void {
        copied_n += 1;
        copied_result = result;
    }
};

test "A1 copy: set_copy, on_copy + prism_copy_put and on_copied on a List; bytes reach the clipboard sink" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const strs = [_][]const u8{ "aa", "bb", "cc" };
    const sa = ts.strArray(&strs);
    const h = generated.prism_list_new(t, &sa.ptrs, &sa.lens, strs.len).?;
    try testing.expectEqual(PRISM_OK, generated.prism_list_set_selected(h, 1, 1, 0));
    var items = [_]?*PrismControl{h};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, h, 20, 5));
    var f = ClipFake{ .answer = .sent };
    prism.clipboard.install(.{ .ctx = &f, .set = ClipFake.set });
    defer prism.clipboard.uninstall(&f);
    CopyProbe.copied_n = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_copied(h, CopyProbe.copied));

    // Default: the built-in text, reported as sent.
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqualStrings("bb", f.got[0..f.got_len]);
    try testing.expectEqual(@as(u32, 1), CopyProbe.copied_n);
    try testing.expectEqual(@as(u8, @backingInt(prism.clipboard.Result.sent)), CopyProbe.copied_result);

    // Off: the chord is not consumed and nothing is written.
    f.calls = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_copy(h, 1));
    try testing.expectEqual(@as(u8, 0), try copyCtrlC(t));
    try testing.expectEqual(@as(u32, 0), f.calls);
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_copy(h, 0));
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqual(@as(u32, 1), f.calls);

    // Custom: the callback's bytes (and only those) reach the sink; its user pointer is the control's.
    var tag: u8 = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_user(h, &tag));
    CopyProbe.calls = 0;
    CopyProbe.write_empty = false;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_copy(h, CopyProbe.cb));
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqual(@as(u32, 1), CopyProbe.calls);
    try testing.expectEqual(PRISM_OK, CopyProbe.put_status);
    try testing.expect(CopyProbe.user == @as(?*anyopaque, &tag));
    try testing.expectEqualStrings("xyz", f.got[0..f.got_len]);
    try testing.expectEqual(@as(u32, 3), CopyProbe.copied_n);

    // Custom that writes nothing: consumed, no clipboard write, no on_copied.
    CopyProbe.write_empty = true;
    f.calls = 0;
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqual(@as(u32, 0), f.calls);
    try testing.expectEqual(@as(u32, 3), CopyProbe.copied_n);

    // A NULL on_copy restores the built-in text; set_copy(selection) does too.
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_copy(h, null));
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqualStrings("bb", f.got[0..f.got_len]);
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_copy(h, CopyProbe.cb));
    CopyProbe.write_empty = false;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_copy(h, 0));
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqualStrings("bb", f.got[0..f.got_len]);

    // on_copy after off turns copy back on (it installs a writer); on_copied cleared.
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_copy(h, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_copy(h, CopyProbe.cb));
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqualStrings("xyz", f.got[0..f.got_len]);
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_copied(h, null));
    const n = CopyProbe.copied_n;
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqual(n, CopyProbe.copied_n);
}

test "A1 copy: prism_copy_put outside a copy callback is PRISM_ERR_STATE; refusals; non-list kinds are PRISM_ERR_KIND" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    const tb = generated.prism_textblock_new(t, "x", 1).?;
    const strs = [_][]const u8{"aa"};
    const sa = ts.strArray(&strs);
    const h = generated.prism_list_new(t, &sa.ptrs, &sa.lens, 1).?;

    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_copy_put(null, "a", 1));
    var stale: u8 = 0;
    try testing.expectEqual(PRISM_ERR_STATE, cabi.prism_copy_put(@ptrCast(&tree.copy_out), "a", 1)); // the record is closed
    _ = &stale;

    try testing.expectEqual(PRISM_ERR_ARG, cabi.prism_control_set_copy(h, 2));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_control_set_copy(null, 0));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_control_on_copy(null, CopyProbe.cb));
    try testing.expectEqual(PRISM_ERR_NULL, cabi.prism_control_on_copied(null, CopyProbe.copied));
    try testing.expectEqual(PRISM_ERR_KIND, cabi.prism_control_set_copy(tb, 0));
    try testing.expectEqual(PRISM_ERR_KIND, cabi.prism_control_on_copy(tb, CopyProbe.cb));
    try testing.expectEqual(PRISM_ERR_KIND, cabi.prism_control_on_copied(tb, CopyProbe.copied));
}

test "A1 copy: a TableView copies the TAB-joined row, a TreeView the label; both take the generic copy exports" {
    var tree = ts.tree();
    defer tree.deinit();
    const t = ts.treePtr(&tree);
    var f = ClipFake{};
    prism.clipboard.install(.{ .ctx = &f, .set = ClipFake.set });
    defer prism.clipboard.uninstall(&f);

    const tv = (try tvNew(t, &.{})).?;
    var items = [_]?*PrismControl{tv};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, tv, 30, 6));
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_copy(tv, 0));
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqualStrings("c\tx", f.got[0..f.got_len]);
    try testing.expectEqual(PRISM_OK, cabi.prism_control_set_copy(tv, 1));
    try testing.expectEqual(@as(u8, 0), try copyCtrlC(t));

    const nodes = [_]generated.PrismTreeNodeDesc{
        .{ .label_ptr = "src", .label_len = 3, .depth = 0, .expanded = 1 },
        .{ .label_ptr = "a", .label_len = 1, .depth = 1, .expanded = 0 },
    };
    const th = generated.prism_treeview_new(t, &nodes, nodes.len).?;
    items = [_]?*PrismControl{th};
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_set_focus(t, &items, 1));
    try testing.expectEqual(PRISM_OK, cabi.prism_tree_layout(t, th, 20, 4));
    CopyProbe.copied_n = 0;
    try testing.expectEqual(PRISM_OK, cabi.prism_control_on_copied(th, CopyProbe.copied));
    try testing.expectEqual(@as(u8, 1), try copyCtrlC(t));
    try testing.expectEqualStrings("src", f.got[0..f.got_len]);
    try testing.expectEqual(@as(u32, 1), CopyProbe.copied_n);
    try testing.expectEqual(@as(u8, @backingInt(prism.clipboard.Result.ok)), CopyProbe.copied_result);
}
