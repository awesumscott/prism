//! What a UI Automation pattern DOES to a prism control (design U3, section 5): platform-free (no COM, no externs), so the
//! provider (`win32_uia.zig`) only resolves the node to its live control and answers with the `Outcome`, and the host tests run
//! under `zig build test` on any host.
//!
//! Nothing here goes around the model. A verb the control offers (`invoke`, `toggle`, a tab stub's `scroll`) runs through
//! `invokeAction` with the caps the user's own activation presents (`win32_activation.activationCaps`, as the keyboard does), so a
//! cap-gated action without its cap is `.denied` and a disabled control `.disabled`, exactly as for a keystroke. An action that
//! carries a value (a number, a text, a row) has no payload in the verb table; those go through the control's own typed setter
//! after the same gate the pointer hooks apply (`Control.verbHeld`) and the disabled flag, never around either.

const std = @import("std");
const prism = @import("prism");
const Control = prism.Control;
const CapSet = prism.CapSet;

pub const Outcome = enum {
    done,
    /// The action exists and its cap is not held.
    denied,
    disabled,
    /// The control offers nothing of this kind (no verb, no setter), or the value cannot be taken.
    unsupported,
};

/// The live control a pattern acts on, with what a row or a stub needs from its container: `parent` is the control above it in
/// the projection and `index` its place among that parent's children (the row of a List, TreeView or TableView, a tab stub).
pub const Target = struct {
    control: *Control,
    parent: ?*Control = null,
    index: usize = 0,
};

fn viaVerb(c: *Control, verb: prism.Verb, caps: CapSet) Outcome {
    prism.invokeAction(c, verb, caps) catch |e| return switch (e) {
        error.Denied => .denied,
        error.Disabled => .disabled,
        error.ActionNotFound, error.NoHandler => .unsupported,
    };
    return .done;
}

/// May the pointer-style hook run a value change? The verb's cap (a control that offers none has nothing to gate) and the
/// disabled flag.
fn gate(c: *Control, verb: prism.Verb, caps: CapSet) ?Outcome {
    if (!c.verbHeld(verb, caps)) return .denied;
    if (c.sem_state.disabled) return .disabled;
    return null;
}

/// Invoke: the control's `invoke` verb (a Button, a Tag's close, a menu item).
pub fn invoke(t: Target, caps: CapSet) Outcome {
    return viaVerb(t.control, .invoke, caps);
}

/// Toggle: the control's `toggle` verb (a Checkbox).
pub fn toggle(t: Target, caps: CapSet) Outcome {
    return viaVerb(t.control, .toggle, caps);
}

/// ExpandCollapse to `want`: already there is done. A disclosure that offers `toggle` (an Accordion header) takes the verb; an
/// Expander has none and flips itself; a TreeView branch row is expanded by its tree, as the keyboard does.
pub fn expandCollapse(t: Target, want: bool, caps: CapSet) Outcome {
    const c = t.control;
    const now = c.sem_state.expanded orelse return .unsupported;
    if (now == want) return .done;
    if (c.sem_state.disabled) return .disabled;
    for (c.actionList()) |a| if (a.verb == .toggle) return viaVerb(c, .toggle, caps);
    if (prism.Expander.fromControl(c)) |e| {
        e.toggle();
        return .done;
    }
    if (t.parent) |p| if (prism.TreeView.fromControl(p)) |tv| {
        if (p.sem_state.disabled) return .disabled;
        tv.setRowExpanded(t.index, want);
        return .done;
    };
    return .unsupported;
}

/// SelectionItem.Select: a radio selects through its `toggle` verb, a tab stub through its `scroll` verb (switch to it), a row
/// through its container (a List selects it, a TreeView or TableView moves its cursor to it).
pub fn select(t: Target, caps: CapSet) Outcome {
    const c = t.control;
    if (prism.RadioButton.fromControl(c) != null) return viaVerb(c, .toggle, caps);
    for (c.actionList()) |a| if (a.verb == .scroll) return viaVerb(c, .scroll, caps);
    const p = t.parent orelse return .unsupported;
    if (p.sem_state.disabled or c.sem_state.disabled) return .disabled;
    if (prism.List.fromControl(p)) |l| {
        if (t.index >= l.rows.len) return .unsupported;
        l.setSelected(t.index, false);
        return .done;
    }
    if (prism.TreeView.fromControl(p)) |tv| {
        if (t.index >= tv.rowCount()) return .unsupported;
        tv.setCursor(t.index);
        return .done;
    }
    if (prism.TableView.fromControl(p)) |tb| {
        if (t.index >= tb.rows.len) return .unsupported;
        tb.setRowCursor(prism.DisplayRow.at(t.index));
        return .done;
    }
    return .unsupported;
}

/// Value.SetValue: a text field or area takes the text through its typed-edit hook (the path a typed key takes: `on_change` and the
/// bound signal fire), gated by the `text` and `set_value` verbs; a ComboBox selects the item whose text it is.
pub fn setText(t: Target, text: []const u8, caps: CapSet) Outcome {
    const c = t.control;
    if (gate(c, .text, caps) orelse gate(c, .set_value, caps)) |o| return o;
    if (c.native_edit) |hook| {
        _ = hook(c, text);
        return .done;
    }
    if (prism.ComboBox.fromControl(c)) |cb| {
        for (cb.items, 0..) |item, i| if (std.mem.eql(u8, item, text)) {
            cb.setIndex(i);
            return .done;
        };
        return .unsupported;
    }
    return .unsupported;
}

/// RangeValue.SetValue: a Slider or NumericUpDown takes the number (clamped to its range), a Stepper or Pagination the index it
/// names. A value that is not finite, or an index below zero, is refused.
pub fn setRange(t: Target, v: f64, caps: CapSet) Outcome {
    const c = t.control;
    if (!std.math.isFinite(v)) return .unsupported;
    if (gate(c, .set_value, caps)) |o| return o;
    if (prism.Slider.fromControl(c)) |s| {
        s.setValue(@floatCast(v));
        return .done;
    }
    if (prism.NumericUpDown.fromControl(c)) |n| {
        n.setValue(@floatCast(v));
        return .done;
    }
    if (v < 0) return .unsupported;
    const idx: usize = @intFromFloat(@min(@round(v), 1e15));
    if (prism.Stepper.fromControl(c)) |s| {
        s.setCurrent(idx);
        return .done;
    }
    if (prism.Pagination.fromControl(c)) |p| {
        p.setPage(idx);
        return .done;
    }
    return .unsupported;
}

/// TextRange.Select: the control puts its selection at `[lo, hi)` and its caret at `hi` through `VTable.semanticSelect` (the model's own
/// selection, as a shifted arrow leaves it). A control with no such hook (a Console's read-only scrollback) offers nothing, and a disabled
/// one is left as it is. Selecting changes no text, so no verb gates it.
pub fn selectText(t: Target, lo: usize, hi: usize) Outcome {
    const c = t.control;
    const f = c.vtable.semanticSelect orelse return .unsupported;
    if (c.sem_state.disabled) return .disabled;
    f(c, lo, hi);
    return .done;
}

/// TextRange.ScrollIntoView: the control scrolls its text so `offset` is at the top of its view or at the bottom (`VTable.semanticScroll`),
/// gated by the `scroll` verb like the other pattern verbs and by the disabled flag. A control with no such hook offers nothing.
pub fn scrollText(t: Target, offset: usize, top: bool, caps: CapSet) Outcome {
    const c = t.control;
    const f = c.vtable.semanticScroll orelse return .unsupported;
    if (gate(c, .scroll, caps)) |o| return o;
    f(c, offset, top);
    return .done;
}

pub const ScrollPlan = enum { act, done, unsupported };

/// What ScrollIntoView does for a text node: a control that scrolls its text (`has_hook`) is asked to; one that cannot is done when the
/// range start is already drawn (`shown`) and cannot otherwise.
pub fn scrollPlan(has_hook: bool, shown: bool) ScrollPlan {
    if (has_hook) return .act;
    return if (shown) .done else .unsupported;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const ADMIN: prism.Cap = @fromBackingInt(@intCast(1));

test "uia act: invoke runs the verb with the caps the control presents, and refuses a gated one without the cap" {
    var closed: u32 = 0;
    const H = struct {
        fn run(_: *Control, ctx: ?*anyopaque) void {
            const n: *u32 = @ptrCast(@alignCast(ctx.?));
            n.* += 1;
        }
    };
    var tag = prism.Tag.initClosable("x", .{ .verb = .invoke, .cap = ADMIN, .handler = H.run });
    tag.control.ctx = &closed;
    try testing.expectEqual(Outcome.denied, invoke(.{ .control = &tag.control }, .{}));
    try testing.expectEqual(@as(u32, 0), closed);
    const held = [_]prism.Cap{ADMIN};
    try testing.expectEqual(Outcome.done, invoke(.{ .control = &tag.control }, .{ .held = &held }));
    try testing.expectEqual(@as(u32, 1), closed);
    tag.control.sem_state.disabled = true;
    try testing.expectEqual(Outcome.disabled, invoke(.{ .control = &tag.control }, .{ .held = &held }));
    var plain = prism.Tag.init("y");
    try testing.expectEqual(Outcome.unsupported, invoke(.{ .control = &plain.control }, .{}));
}

test "uia act: toggle flips a checkbox, expandCollapse an expander, and both are idempotent where UI Automation asks for a state" {
    var cb = prism.Checkbox.init("c", false);
    try testing.expectEqual(Outcome.done, toggle(.{ .control = &cb.control }, .{}));
    try testing.expect(cb.isChecked());
    var inner = prism.TextBlock.init("i");
    var ex = prism.Expander.init("e", &inner.control);
    try testing.expectEqual(Outcome.done, expandCollapse(.{ .control = &ex.control }, true, .{}));
    try testing.expect(ex.expanded);
    try testing.expectEqual(Outcome.done, expandCollapse(.{ .control = &ex.control }, true, .{})); // already: no flip back
    try testing.expect(ex.expanded);
    try testing.expectEqual(Outcome.done, expandCollapse(.{ .control = &ex.control }, false, .{}));
    try testing.expect(!ex.expanded);
    var tb = prism.TextBlock.init("no disclosure");
    try testing.expectEqual(Outcome.unsupported, expandCollapse(.{ .control = &tb.control }, true, .{}));
}

test "uia act: setRange sets a slider, a stepper and a pagination, refuses NaN, and a gated set_value without the cap" {
    var sl = try prism.Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 2 });
    try testing.expectEqual(Outcome.done, setRange(.{ .control = &sl.control }, 7, .{}));
    try testing.expectEqual(@as(f32, 7), sl.currentValue());
    try testing.expectEqual(Outcome.unsupported, setRange(.{ .control = &sl.control }, std.math.nan(f64), .{}));
    var st = prism.Stepper.init(5, 0);
    try testing.expectEqual(Outcome.done, setRange(.{ .control = &st.control }, 3, .{}));
    try testing.expectEqual(@as(usize, 3), st.currentStep());
    var pg = prism.Pagination.init(9, 0);
    try testing.expectEqual(Outcome.done, setRange(.{ .control = &pg.control }, 4, .{}));
    try testing.expectEqual(@as(usize, 4), pg.currentPage());
    try testing.expectEqual(Outcome.unsupported, setRange(.{ .control = &pg.control }, -1, .{}));
    sl.control.actions = &.{.{ .verb = .set_value, .cap = ADMIN }};
    try testing.expectEqual(Outcome.denied, setRange(.{ .control = &sl.control }, 1, .{}));
    try testing.expectEqual(@as(f32, 7), sl.currentValue());
    sl.control.actions = &.{};
    sl.control.sem_state.disabled = true;
    try testing.expectEqual(Outcome.disabled, setRange(.{ .control = &sl.control }, 1, .{}));
}

test "uia act: setText takes text through the typed-edit hook (on_change fires), gated by the text verb; a combo picks its item" {
    var ti = prism.TextInput.init();
    try testing.expectEqual(Outcome.done, setText(.{ .control = &ti.control }, "hello", .{}));
    try testing.expectEqualStrings("hello", ti.slice());
    ti.control.actions = &.{.{ .verb = .text, .cap = ADMIN }};
    try testing.expectEqual(Outcome.denied, setText(.{ .control = &ti.control }, "nope", .{}));
    try testing.expectEqualStrings("hello", ti.slice());
    var cb = prism.ComboBox.initNamed("c", &.{ "red", "green" });
    try testing.expectEqual(Outcome.done, setText(.{ .control = &cb.control }, "green", .{}));
    try testing.expectEqual(@as(usize, 1), cb.selectedIndex());
    try testing.expectEqual(Outcome.unsupported, setText(.{ .control = &cb.control }, "blue", .{}));
}

test "uia act: select picks a radio, a list row, and a tab stub through its verb" {
    var grp = prism.Signal(usize).init(0);
    var r0 = prism.RadioButton.init("a", 0, &grp);
    var r1 = prism.RadioButton.init("b", 1, &grp);
    try testing.expectEqual(Outcome.done, select(.{ .control = &r1.control }, .{}));
    try testing.expectEqual(@as(usize, 1), grp.get());
    _ = &r0;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var list = try prism.List.init(arena.allocator(), &.{ "a", "b", "c" });
    try testing.expectEqual(Outcome.done, select(.{ .control = &list.rows[2].control, .parent = &list.control, .index = 2 }, .{}));
    try testing.expectEqual(@as(?usize, 2), list.selectedIndex());
    try testing.expectEqual(Outcome.unsupported, select(.{ .control = &list.rows[2].control, .parent = &list.control, .index = 9 }, .{}));
}

test "uia act: selectText puts the selection and caret of a field and an area, snaps to scalars, and a Console has none to set" {
    var ti = prism.TextInput.init();
    ti.setText("h\u{e9}llo");
    try testing.expectEqual(Outcome.done, selectText(.{ .control = &ti.control }, 1, 4));
    try testing.expectEqual(@as(usize, 4), ti.ed.caret);
    try testing.expectEqual(@as(?usize, 1), ti.ed.anchor);
    try testing.expectEqual(Outcome.done, selectText(.{ .control = &ti.control }, 2, 2)); // mid-scalar: down to its start; a caret
    try testing.expectEqual(@as(usize, 1), ti.ed.caret);
    try testing.expect(ti.ed.anchor == null);
    var ta = prism.TextArea.init();
    try ta.setText("one\ntwo");
    try testing.expectEqual(Outcome.done, selectText(.{ .control = &ta.control }, 2, 6));
    try testing.expectEqual(@as(usize, 2), ta.selRange().?.lo);
    try testing.expectEqual(@as(usize, 6), ta.selRange().?.hi);
    ta.control.sem_state.disabled = true;
    try testing.expectEqual(Outcome.disabled, selectText(.{ .control = &ta.control }, 0, 1));
    var con = prism.Console.init();
    try testing.expectEqual(Outcome.unsupported, selectText(.{ .control = &con.control }, 0, 0));
}

test "uia act: scrollText scrolls a text area and a Console, is gated by the scroll verb, and a control that cannot scroll offers nothing" {
    var ta = prism.TextArea.init();
    try ta.setText("one\ntwo\nthree\nfour");
    ta.control.last_ctx = prism.layout.cell;
    ta.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 2 };
    var surf = try prism.Surface.init(testing.allocator, 10, 2);
    defer surf.deinit(testing.allocator);
    ta.control.render(&surf);
    try testing.expectEqual(Outcome.done, scrollText(.{ .control = &ta.control }, 8, true, .{})); // "three" first
    try testing.expectEqual(@as(usize, 8), ta.control.vtable.semanticCaret.?(&ta.control).view);
    ta.control.actions = &.{.{ .verb = .scroll, .cap = ADMIN }};
    try testing.expectEqual(Outcome.denied, scrollText(.{ .control = &ta.control }, 0, true, .{}));
    try testing.expectEqual(@as(usize, 8), ta.control.vtable.semanticCaret.?(&ta.control).view);
    ta.control.actions = &.{};
    ta.control.sem_state.disabled = true;
    try testing.expectEqual(Outcome.disabled, scrollText(.{ .control = &ta.control }, 0, true, .{}));
    var con = prism.Console.init();
    for ([_][]const u8{ "a", "b", "c", "d" }) |l| con.appendLine(l);
    con.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 3 };
    try testing.expectEqual(Outcome.done, scrollText(.{ .control = &con.control }, 2, true, .{}));
    try testing.expectEqual(@as(usize, 2), con.control.vtable.semanticCaret.?(&con.control).view);
    var label = prism.TextBlock.init("plain");
    try testing.expectEqual(Outcome.unsupported, scrollText(.{ .control = &label.control }, 0, true, .{}));
}
