//! The SEMANTIC PROJECTION — walk the control tree, emitting to `sink` only what `caps` may observe +
//! act on (the capability-shaped payoff: the same tree yields a different view per holder, safely) —
//! plus `invokeAction`, driving the UI by VERB. The projection HIDES (discovery) and the invoke path
//! RE-CHECKS the same cap (enforcement), so hiding alone never gates.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Verb = core.Verb;
const CapSet = core.CapSet;

/// The ONE projection walk — the single source of "which nodes are emitted, in what pre-order" under a
/// cap-set. `semanticView` and `resolveProjected` both drive THIS, so the discovery (READ) and address
/// (INVOKE) paths can never apply two divergent redaction predicates (the A3 collapse: there is exactly
/// one walk, parameterized only by what it does at each emitted node). `visitor` sees, in projection
/// order:
///   visitor.open(node)  — an observable node is entering (its subtree is about to be walked)
///   visitor.tomb(node)  — an unobservable-but-tombstoned node (a sealed leaf; no subtree walk)
///   visitor.close(node) — an opened node's children are done
/// A visitor may return `true` from `open`/`tomb` to STOP the walk early (resolve-by-ordinal needs this);
/// `semanticView`'s sink visitor never stops. Observable iff the viewer holds `observe_cap` (PUBLIC =
/// always); unobservable + untombstoned ⇒ omitted with its whole subtree (redaction-default: silence).
fn projectWalk(node: *const Control, caps: CapSet, visitor: anytype) bool {
    if (!caps.has(node.observe_cap)) {
        if (node.tombstone) return visitor.tomb(node);
        return false; // redaction-default: silence (the subtree is not walked)
    }
    if (visitor.open(node)) return true;
    for (node.vtable.children(node)) |child| {
        if (projectWalk(child, caps, visitor)) return true;
    }
    return visitor.close(node);
}

/// The per-call view context `semanticView` takes, the sibling of the `caps` it already took
/// (focus-model.md "The gate"; tracker 01KZTTZMA). `host_focused` carries NO default: every call site
/// is a compile error until it states one, so a new publisher cannot inherit the window-focus-lying bug
/// by omission (the forgettability axis this shape is optimised for). `caps` keeps its default because
/// an omitted `caps` fails CLOSED (an unstated cap set sees less); a defaulted `host_focused` would fail
/// OPEN (an unstated window state over-claims focus) — defaults are allowed exactly where forgetting is
/// safe.
pub const ViewCtx = struct {
    caps: CapSet = .{},
    /// Does the surface/window presenting this tree currently hold the keyboard? A standalone terminal
    /// or win32 program that IS the focus owner passes `true`; a windowed client passes its window
    /// manager's live answer (Enix: `window.isFocused()`, a level read — see `semantic-ui.md` "Window
    /// focus"). An `--embed` role is NOT the focus owner and passes `false`.
    host_focused: bool,
};

/// Project `node` under `view` into `sink`:
///   sink.open(role, name, id, state, actions, caps, value, typed) — an observable node (actions still
///     cap-attenuated; `id` = the author-assigned automation id, "" = none; `value` = the `.edit`-widget
///     live text, see below; `typed` = the control's own declared `SemanticValue`, see below)
///   sink.tomb(role)                                  — an unobservable-but-tombstoned node (a sealed marker)
///   sink.close(role)                                 — end of an opened node's children
/// Observable iff the viewer holds `observe_cap` (PUBLIC = always). Unobservable + untombstoned ⇒
/// omitted entirely (silence), and its whole subtree with it. Drives the shared `projectWalk`.
///
/// THE GATE (focus-model.md): the emitted `state.focused` is the CONJUNCTION `n.focused and
/// view.host_focused` — computed HERE, at the one walk every sink rides, never read from a stored
/// per-node copy. A control cannot honour it and cannot forget it, because a control never
/// participates in it (`Control.focused` holds only the tree-local half; see `core/control.zig`).
pub fn semanticView(node: *const Control, view: ViewCtx, sink: anytype) void {
    const Adapter = struct {
        s: @TypeOf(sink),
        view: ViewCtx, // carried in the visitor (Zig has no capturing closures)
        fn open(self: @This(), n: *const Control) bool {
            // The node's LIVE EDITABLE value ("" if it has none) — DISTINCT from `n.name` (the static
            // author label/identity, which an edit never changes). Restricted to `.edit`-kind widgets
            // (TextInput's typed buffer) rather than every `vtable.widget`: a Button/CellButton's `.text`
            // is often a cosmetic glyph independently RENAMED from `.name` for the agent-facing identity
            // (progman deliberately sets a close-button's `.name = "close"` while its glyph stays "x") —
            // surfacing that glyph as a second "value" would be redundant noise, not live content. `.edit`
            // is the one kind whose text genuinely changes independent of its static name post-construction.
            // Sourced from the SAME `widgetFn` the pixel/mask paths already trust, so a masked field's
            // value is already starred here, never the secret (text_input.zig's `widgetFn` respects `mask`
            // before this ever sees it).
            const value: []const u8 = if (n.vtable.widget) |w| blk: {
                const wgt = w(n);
                break :blk if (wgt.kind == .edit) wgt.text else "";
            } else "";
            // The control's own DECLARED value as a typed property (core/control.zig's `SemanticValue`
            // doc) — read fresh on every walk, independent of `.edit`/`vtable.widget` entirely (Calendar/
            // Stepper have no native-widget mapping at all). `null` ⇒ `.none`, so an unmigrated control
            // is unaffected.
            const typed: core.SemanticValue = if (n.vtable.semanticValue) |sv| sv(n) else .none;
            const state: core.State = .{
                .focused = n.focused and self.view.host_focused, // the gate — computed here, never stored
                .disabled = n.sem_state.disabled,
                .checked = n.sem_state.checked,
                .selected = n.sem_state.selected,
                .hovered = n.sem_state.hovered,
            };
            self.s.open(n.role, n.name, n.id, state, n.actions, self.view.caps, value, typed);
            return false;
        }
        fn tomb(self: @This(), n: *const Control) bool {
            self.s.tomb(n.role);
            return false;
        }
        fn close(self: @This(), n: *const Control) bool {
            self.s.close(n.role);
            return false;
        }
    };
    _ = projectWalk(node, view.caps, Adapter{ .s = sink, .view = view });
}

/// The PROJECTION-STABLE node id: a node's 0-based ordinal among the nodes `semanticView` emits as
/// `open`/`tomb` (its position in the projected pre-order stream), under `caps`. This is the SAME order a
/// consumer's `reconstruct` assigns (`semview_core` records one node per open/tomb in stream order), so the
/// agent's natural index INTO the reconstruction IS this ordinal — READ and INVOKE address the identical
/// node set BY CONSTRUCTION (one walk, one predicate). `close` events carry no node and get no ordinal.
///
/// Resolve `ordinal` to its `*Control`, or null if the projection emits fewer nodes (out of range, or a
/// redacted node the viewer can't address). The walk shares `projectWalk` with `semanticView` — there is
/// no second redaction predicate to drift (the A3 divergence the hand-rolled name-walk risked). A tomb
/// node resolves too (it has an ordinal), but it carries no actions, so an invoke on it is `ActionNotFound`.
pub fn resolveProjected(node: *Control, caps: CapSet, ordinal: usize) ?*Control {
    const Resolver = struct {
        target: usize,
        seen: usize = 0,
        hit: ?*Control = null,
        // `open`/`tomb` are the node-emitting events — each consumes one ordinal. Return `true` (stop) at
        // the target so the walk halts at the identical node `semanticView` would have emitted there.
        fn open(self: *@This(), n: *const Control) bool {
            return self.mark(n);
        }
        fn tomb(self: *@This(), n: *const Control) bool {
            return self.mark(n);
        }
        fn close(_: *@This(), _: *const Control) bool {
            return false; // closes carry no node ⇒ no ordinal
        }
        fn mark(self: *@This(), n: *const Control) bool {
            if (self.seen == self.target) {
                self.hit = @constCast(n);
                return true; // stop the walk at the target ordinal
            }
            self.seen += 1;
            return false;
        }
    };
    var r = Resolver{ .target = ordinal };
    _ = projectWalk(node, caps, &r);
    return r.hit;
}

/// Resolve an author-assigned automation id to its `*Control` under `caps`, or null. The ACT-address
/// twin of `resolveProjected` for the id-addressed act wire (Enix semantic-ui.md §Relocation, ruled
/// 2026-07-10): the executor resolves the SAME id the gate resolved in the published snapshot, in its
/// own live tree. Shares `projectWalk` — one walk, one redaction predicate, so a node the viewer can't
/// observe is unresolvable BY CONSTRUCTION (its id never enters the projection). Matching is exact
/// bytes; only OPENED (observable) nodes match — a tombstoned redacted node discloses existence, never
/// its id (the tomb wire event carries role only). An empty `id` never matches (id-less nodes are not
/// act-addressable). First match wins in-process; cross-process ambiguity is unrepresentable because
/// the consumer's stream validator rejects duplicate-id streams wholesale.
pub fn resolveById(node: *Control, caps: CapSet, id: []const u8) ?*Control {
    if (id.len == 0) return null;
    const Resolver = struct {
        target: []const u8,
        hit: ?*Control = null,
        fn open(self: *@This(), n: *const Control) bool {
            if (std.mem.eql(u8, n.id, self.target)) {
                self.hit = @constCast(n);
                return true; // stop the walk at the match
            }
            return false;
        }
        fn tomb(_: *@This(), _: *const Control) bool {
            return false; // a sealed node's id is not disclosed, so it is not addressable
        }
        fn close(_: *@This(), _: *const Control) bool {
            return false;
        }
    };
    var r = Resolver{ .target = id };
    _ = projectWalk(node, caps, &r);
    return r.hit;
}

/// Drive the UI by VERB, cap-checked — how an agent/AT acts on the tree instead of synthesizing
/// keystrokes. Find `node`'s action for `verb`; require `caps` to hold its cap; then call its handler.
/// The cap check here is the **enforcement** — the same cap the semantic projection uses to *hide* the
/// action (discovery). So an agent that guesses a hidden verb is still `Denied`: the projection is the
/// boundary, and the invoke path re-checks it (never trusts that hiding alone gates).
pub const InvokeError = error{ ActionNotFound, Denied };
pub fn invokeAction(node: *Control, verb: Verb, caps: CapSet) InvokeError!void {
    for (node.actions) |a| {
        if (a.verb != verb) continue;
        if (!caps.has(a.cap)) return error.Denied; // holds for a hidden action AND a guessed one
        if (a.handler) |h| h(node, node.ctx);
        return;
    }
    return error.ActionNotFound;
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const SemanticText = @import("text_sink.zig").SemanticText;
const controls = @import("../controls/controls.zig");
const TextBlock = controls.TextBlock;
const StackPanel = controls.StackPanel;
const Button = controls.Button;
const FocusRing = @import("../input/focus.zig").FocusRing;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Cap = core.Cap;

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
    semanticView(&form.control, .{ .host_focused = true }, &v1);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "button \"Save\" {invoke}") != null);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "button \"Delete\"") != null);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "Delete\" {invoke}") == null); // attenuated away
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "<sealed: field>") != null);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "API key") == null); // sealed ⇒ name hidden

    // Viewer holding both caps: Delete's invoke appears; the field is fully visible (no seal).
    var v2 = SemanticText{};
    semanticView(&form.control, .{ .caps = .{ .held = &.{ ADMIN, SECRET } }, .host_focused = true }, &v2);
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
    semanticView(&root.control, .{ .host_focused = true }, &v);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "shown") != null);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "inner-secret") == null); // subtree gone, not walked
    try testing.expect(std.mem.indexOf(u8, v.slice(), "sealed") == null); // not tombstoned ⇒ silent
}

// A projection sink that records each emitted node's POINTER in pre-order — the same order/predicate the
// real READ sinks (SemanticWire/SemanticText) walk. The test uses it as the GROUND TRUTH "node set READ
// saw", then asserts `resolveProjected(ordinal)` returns the identical pointer for every ordinal: ONE walk,
// so discovery (this stream) and address (the resolver) provably target the same nodes (the A3 collapse).
const PtrSink = struct {
    nodes: [16]*const Control = undefined,
    n: usize = 0,
    // `semanticView` calls sink.open(role,name,state,actions,caps) — it does NOT pass the node pointer, so a
    // pointer sink can't ride semanticView. Instead this test drives the SAME projectWalk via a recorder
    // visitor below; PtrSink is the typed result it fills.
};
const PtrRecorder = struct {
    sink: *PtrSink,
    fn open(self: @This(), n: *const Control) bool {
        return self.mark(n);
    }
    fn tomb(self: @This(), n: *const Control) bool {
        return self.mark(n);
    }
    fn close(_: @This(), _: *const Control) bool {
        return false;
    }
    fn mark(self: @This(), n: *const Control) bool {
        if (self.sink.n < self.sink.nodes.len) {
            self.sink.nodes[self.sink.n] = n;
            self.sink.n += 1;
        }
        return false;
    }
};

test "resolveProjected: READ and INVOKE address the IDENTICAL node set (one walk, one predicate)" {
    const SECRET: Cap = 5;
    var run = TextBlock.init("Run");
    run.control.role = .button;
    run.control.name = "Run";
    var sec = TextBlock.init("k");
    sec.control.role = .field;
    sec.control.name = "API key";
    sec.control.observe_cap = SECRET; // redacted from a capless viewer
    var panel = StackPanel.init(&.{ &run.control, &sec.control });

    // PUBLIC viewer: the projected node SET is [panel, run] (the secret field is redacted, no ordinal).
    var pub_seen = PtrSink{};
    _ = projectWalk(&panel.control, .{}, PtrRecorder{ .sink = &pub_seen });
    try testing.expectEqual(@as(usize, 2), pub_seen.n);
    // For EVERY ordinal READ emitted, resolveProjected returns the SAME pointer — the collapse proof.
    var i: usize = 0;
    while (i < pub_seen.n) : (i += 1) {
        try testing.expectEqual(pub_seen.nodes[i], resolveProjected(&panel.control, .{}, i));
    }
    // The redacted field is unaddressable: its ordinal isn't in the stream (out of range ⇒ null).
    try testing.expect(resolveProjected(&panel.control, .{}, pub_seen.n) == null);
    // Run is at ordinal 1 (the panel root is 0) and is the SAME node both paths name.
    try testing.expectEqual(&run.control, resolveProjected(&panel.control, .{}, 1).?);

    // OWNER viewer: the field now HAS an ordinal (2) — and READ/INVOKE still agree across the longer set.
    var own_seen = PtrSink{};
    _ = projectWalk(&panel.control, .{ .held = &.{SECRET} }, PtrRecorder{ .sink = &own_seen });
    try testing.expectEqual(@as(usize, 3), own_seen.n);
    i = 0;
    while (i < own_seen.n) : (i += 1) {
        try testing.expectEqual(own_seen.nodes[i], resolveProjected(&panel.control, .{ .held = &.{SECRET} }, i));
    }
    try testing.expectEqual(&sec.control, resolveProjected(&panel.control, .{ .held = &.{SECRET} }, 2).?);
}

test "resolveById: the id resolves under the SAME redaction predicate as the projection" {
    const SECRET: Cap = 5;
    var run = TextBlock.init("Run");
    run.control.role = .button;
    run.control.name = "Run";
    run.control.id = "run";
    run.control.actions = &.{.{ .verb = .invoke }};
    var sec = TextBlock.init("k");
    sec.control.role = .field;
    sec.control.name = "API key";
    sec.control.id = "apikey";
    sec.control.observe_cap = SECRET; // redacted from a capless viewer
    var panel = StackPanel.init(&.{ &run.control, &sec.control });

    // A PUBLIC viewer resolves the public id, and CANNOT resolve a redacted node's id — the id never
    // entered its projection (structurally unaddressable, the same guarantee ordinals had).
    try testing.expectEqual(&run.control, resolveById(&panel.control, .{}, "run").?);
    try testing.expect(resolveById(&panel.control, .{}, "apikey") == null);
    // The SECRET holder resolves it — same walk, same predicate, wider caps.
    try testing.expectEqual(&sec.control, resolveById(&panel.control, .{ .held = &.{SECRET} }, "apikey").?);
    // An unknown id and the empty id resolve to nothing (id-less nodes are not act-addressable).
    try testing.expect(resolveById(&panel.control, .{}, "nope") == null);
    try testing.expect(resolveById(&panel.control, .{}, "") == null);
}

test "resolveById: a tombstoned redacted node's id is NOT addressable (existence-disclosure only)" {
    const SECRET: Cap = 8;
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "password";
    pw.control.id = "pw";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // sealed marker: role only, never the id
    var panel = StackPanel.init(&.{&pw.control});
    try testing.expect(resolveById(&panel.control, .{}, "pw") == null); // sealed ⇒ unaddressable
    try testing.expectEqual(&pw.control, resolveById(&panel.control, .{ .held = &.{SECRET} }, "pw").?);
}

test "resolveProjected: same-name nodes are DISAMBIGUATED by ordinal (the name-walk ambiguity is gone)" {
    // Two buttons named "Run" — the old findObservable name-walk returned the FIRST, so READ and INVOKE
    // could disagree on WHICH "Run". The ordinal addresses each unambiguously.
    var a = TextBlock.init("Run");
    a.control.role = .button;
    a.control.name = "Run";
    var b = TextBlock.init("Run");
    b.control.role = .button;
    b.control.name = "Run";
    var panel = StackPanel.init(&.{ &a.control, &b.control });

    // Stream: [panel(0), a(1), b(2)] — ordinals 1 and 2 are DISTINCT nodes despite the shared name.
    try testing.expectEqual(&a.control, resolveProjected(&panel.control, .{}, 1).?);
    try testing.expectEqual(&b.control, resolveProjected(&panel.control, .{}, 2).?);
    try testing.expect(resolveProjected(&panel.control, .{}, 1).? != resolveProjected(&panel.control, .{}, 2).?);
}

test "resolveProjected: a tombstoned redacted node consumes an ordinal but offers no actions" {
    const SECRET: Cap = 8;
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "password";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // discloses existence ⇒ gets an ordinal even when redacted
    var panel = StackPanel.init(&.{&pw.control});

    // Capless viewer: stream is [panel(0), tomb(1)] — the tomb HAS ordinal 1 (mirrors the wire's tomb event).
    const tombn = resolveProjected(&panel.control, .{}, 1) orelse return error.TombMissing;
    try testing.expectEqual(&pw.control, tombn);
    // It carries no actions, so an invoke on it is ActionNotFound (the secret stays inert through addressing).
    try testing.expectError(error.ActionNotFound, invokeAction(tombn, .invoke, .{}));
}

var test_invoke_count: u32 = 0;
fn testInvokeHandler(_: *Control, _: ?*anyopaque) void {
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
    semanticView(&btn.control, .{ .host_focused = true }, &v);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "{invoke}") == null);
    // …and even if the agent guesses the verb anyway, the invoke is Denied (enforcement, not just hiding)
    test_invoke_count = 0;
    try testing.expectError(error.Denied, invokeAction(&btn.control, .invoke, .{}));
    try testing.expectEqual(@as(u32, 0), test_invoke_count);
}

var invoke_sig: ?*Signal([]const u8) = null;
fn flipSignalHandler(_: *Control, _: ?*anyopaque) void {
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

test "semanticView: the host_focused gate is control-agnostic — a FocusRing-lit Button (not TableView-special)" {
    // The SECOND fixture of 01KZTTZMA's test obligation: proves the gate at the walk adapter, not any
    // one control's render body. `FocusRing.init` lights the tree-local base bit directly (no render
    // pass involved here — table_view.zig's test covers the render-recomputed shape).
    var btn = Button.init("Go", &.{});
    var items = [_]*Control{&btn.control};
    _ = FocusRing.init(&items); // items[0].focused = true
    try testing.expect(btn.control.focused); // sanity: the tree-local base bit IS lit

    // NEGATIVE: host_focused = false — the emitted event never carries `*focused`, though the tree-local
    // bit above is true.
    var neg = SemanticText{};
    semanticView(&btn.control, .{ .host_focused = false }, &neg);
    try testing.expect(std.mem.indexOf(u8, neg.slice(), "*focused") == null);

    // PAIRED POSITIVE: host_focused = true — the button's own event carries `*focused`.
    var pos = SemanticText{};
    semanticView(&btn.control, .{ .host_focused = true }, &pos);
    try testing.expect(std.mem.indexOf(u8, pos.slice(), "*focused") != null);

    // REVERT-PROOF (documented): delete `and view.host_focused` from the Adapter and the negative leg
    // above finds `*focused` present despite host_focused=false, failing this test.
}
