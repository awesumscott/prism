//! The SEMANTIC PROJECTION — walk the control tree, emitting to `sink` only what `caps` may observe +
//! act on (the capability-shaped payoff: the same tree yields a different view per holder, safely) —
//! plus `invokeAction`, driving the UI by VERB. The projection HIDES (discovery) and the invoke path
//! RE-CHECKS the same cap (enforcement), so hiding alone never gates.

const std = @import("std");
const core = @import("core.zig");
const AnsiBuf = @import("compositor.zig").AnsiBuf; // reused as a byte appender for the text sink
const Control = core.Control;
const Role = core.Role;
const State = core.State;
const Action = core.Action;
const Verb = core.Verb;
const Cap = core.Cap;
const CapSet = core.CapSet;

/// Project `node` under `caps` into `sink`:
///   sink.open(role, name, state, actions, caps) — an observable node (actions still cap-attenuated)
///   sink.tomb(role)                              — an unobservable-but-tombstoned node (a sealed marker)
///   sink.close(role)                             — end of an opened node's children
/// Observable iff the viewer holds `observe_cap` (PUBLIC = always). Unobservable + untombstoned ⇒
/// omitted entirely (silence), and its whole subtree with it.
pub fn semanticView(node: *const Control, caps: CapSet, sink: anytype) void {
    if (!caps.has(node.observe_cap)) {
        if (node.tombstone) sink.tomb(node.role);
        return; // redaction-default: silence (the subtree is not walked)
    }
    sink.open(node.role, node.name, node.sem_state, node.actions, caps);
    for (node.vtable.children(node)) |child| semanticView(child, caps, sink);
    sink.close(node.role);
}

/// Drive the UI by VERB, cap-checked (slice 5d) — how an agent/AT acts on the tree instead of
/// synthesizing keystrokes. Find `node`'s action for `verb`; require `caps` to hold its cap; then call
/// its handler. The cap check here is the **enforcement** — the same cap the semantic projection uses
/// to *hide* the action (discovery). So an agent that guesses a hidden verb is still `Denied`: the
/// projection is the boundary, and the invoke path re-checks it (never trusts that hiding alone gates).
pub const InvokeError = error{ ActionNotFound, Denied };
pub fn invokeAction(node: *Control, verb: Verb, caps: CapSet) InvokeError!void {
    for (node.actions) |a| {
        if (a.verb != verb) continue;
        if (!caps.has(a.cap)) return error.Denied; // holds for a hidden action AND a guessed one
        if (a.handler) |h| h(node);
        return;
    }
    return error.ActionNotFound;
}

/// A sink that renders the semantic projection as an indented tree (the verifiable demo output). An
/// action shows only if the viewer holds its cap.
pub const SemanticText = struct {
    buf: AnsiBuf = .{},
    depth: usize = 0,

    fn indent(self: *SemanticText) void {
        var i: usize = 0;
        while (i < self.depth) : (i += 1) self.buf.put("  ");
    }
    pub fn open(self: *SemanticText, role: Role, name: []const u8, state: State, actions: []const Action, caps: CapSet) void {
        self.indent();
        self.buf.put(@tagName(role));
        if (name.len > 0) {
            self.buf.put(" \"");
            self.buf.put(name);
            self.buf.put("\"");
        }
        if (state.focused) self.buf.put(" *focused");
        if (state.checked) self.buf.put(" *checked");
        for (actions) |a| if (caps.has(a.cap)) {
            self.buf.put(" {");
            self.buf.put(@tagName(a.verb));
            self.buf.put("}");
        };
        self.buf.put("\n");
        self.depth += 1;
    }
    pub fn tomb(self: *SemanticText, role: Role) void {
        self.indent();
        self.buf.put("<sealed: ");
        self.buf.put(@tagName(role));
        self.buf.put(">\n");
    }
    pub fn close(self: *SemanticText, role: Role) void {
        _ = role;
        self.depth -= 1;
    }
    pub fn slice(self: *const SemanticText) []const u8 {
        return self.buf.slice();
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const TextBlock = @import("text_block.zig").TextBlock;
const StackPanel = @import("stack_panel.zig").StackPanel;
const Signal = @import("signal.zig").Signal;

test "semanticView: redaction-default + opt-in tombstone + per-action attenuation" {
    const ADMIN: Cap = 1;
    const SECRET: Cap = 2;
    var save = TextBlock.init("Save");
    save.control.role = .button;
    save.control.name = "Save";
    save.control.actions = &.{.{ .verb = .invoke }}; // public action
    var del = TextBlock.init("Delete");
    del.control.role = .button;
    del.control.name = "Delete";
    del.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN }}; // gated action
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "API key";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // sealed, not omitted
    var form = StackPanel.init(&.{ &save.control, &del.control, &pw.control });

    // Viewer with no caps: Save{invoke} shown; Delete visible but its invoke attenuated; field SEALED.
    var v1 = SemanticText{};
    semanticView(&form.control, .{}, &v1);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "button \"Save\" {invoke}") != null);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "button \"Delete\"") != null);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "Delete\" {invoke}") == null); // attenuated away
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "<sealed: field>") != null);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "API key") == null); // sealed ⇒ name hidden

    // Viewer holding both caps: Delete's invoke appears; the field is fully visible (no seal).
    var v2 = SemanticText{};
    semanticView(&form.control, .{ .held = &.{ ADMIN, SECRET } }, &v2);
    try testing.expect(std.mem.indexOf(u8, v2.slice(), "Delete\" {invoke}") != null);
    try testing.expect(std.mem.indexOf(u8, v2.slice(), "field \"API key\"") != null);
    try testing.expect(std.mem.indexOf(u8, v2.slice(), "sealed") == null);
}

test "semanticView: a redacted (non-tombstoned) node is omitted with its whole subtree" {
    const SECRET: Cap = 9;
    var inner = TextBlock.init("x");
    inner.control.role = .label;
    inner.control.name = "inner-secret";
    var hidden = StackPanel.init(&.{&inner.control});
    hidden.control.observe_cap = SECRET; // NOT tombstoned ⇒ silence
    var shown = TextBlock.init("x");
    shown.control.role = .label;
    shown.control.name = "shown";
    var root = StackPanel.init(&.{ &shown.control, &hidden.control });

    var v = SemanticText{};
    semanticView(&root.control, .{}, &v);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "shown") != null);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "inner-secret") == null); // subtree gone, not walked
    try testing.expect(std.mem.indexOf(u8, v.slice(), "sealed") == null); // not tombstoned ⇒ silent
}

var test_invoke_count: u32 = 0;
fn testInvokeHandler(_: *Control) void {
    test_invoke_count += 1;
}

test "invokeAction: held cap invokes the handler, unheld is Denied, unknown verb errors" {
    const ADMIN: Cap = 1;
    var btn = TextBlock.init("Delete");
    btn.control.role = .button;
    btn.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN, .handler = testInvokeHandler }};
    test_invoke_count = 0;
    try testing.expectError(error.Denied, invokeAction(&btn.control, .invoke, .{})); // no caps
    try testing.expectEqual(@as(u32, 0), test_invoke_count); // denied ⇒ handler NOT run
    try invokeAction(&btn.control, .invoke, .{ .held = &.{ADMIN} }); // holds ADMIN ⇒ invoked
    try testing.expectEqual(@as(u32, 1), test_invoke_count);
    try testing.expectError(error.ActionNotFound, invokeAction(&btn.control, .toggle, .{ .held = &.{ADMIN} }));
}

test "invokeAction enforces the cap the projection hides: a guessed hidden verb is still Denied" {
    const ADMIN: Cap = 7;
    var btn = TextBlock.init("Delete");
    btn.control.role = .button;
    btn.control.name = "Delete";
    btn.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN, .handler = testInvokeHandler }};
    // a capless viewer's projection hides the action entirely (discovery)…
    var v = SemanticText{};
    semanticView(&btn.control, .{}, &v);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "{invoke}") == null);
    // …and even if the agent guesses the verb anyway, the invoke is Denied (enforcement, not just hiding)
    test_invoke_count = 0;
    try testing.expectError(error.Denied, invokeAction(&btn.control, .invoke, .{}));
    try testing.expectEqual(@as(u32, 0), test_invoke_count);
}

var invoke_sig: ?*Signal([]const u8) = null;
fn flipSignalHandler(_: *Control) void {
    if (invoke_sig) |s| s.set("after");
}

test "invokeAction handler can write a Signal, invalidating the bound view (verb → reactive update)" {
    var sig = Signal([]const u8).init("before");
    var bound = TextBlock.init("");
    bound.bindText(&sig); // subscribes at .measure
    invoke_sig = &sig; // share the signal via a file-scope pointer (no closures)
    var btn = TextBlock.init("Go");
    btn.control.role = .button;
    btn.control.actions = &.{.{ .verb = .invoke, .handler = flipSignalHandler }}; // public action
    bound.control.needs_measure = false; // clear to observe the invalidation
    try invokeAction(&btn.control, .invoke, .{});
    try testing.expect(std.mem.eql(u8, sig.get(), "after"));
    try testing.expect(bound.control.needs_measure); // the bound label was invalidated by the verb
}
