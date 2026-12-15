//! The SEMANTIC PROJECTION — walk the control tree, emitting to `sink` only what `caps` may observe +
//! act on (the capability-shaped payoff: the same tree yields a different view per holder, safely) —
//! plus `invokeAction`, driving the UI by VERB. The projection HIDES (discovery) and the invoke path
//! RE-CHECKS the same cap (enforcement), so hiding alone never gates.

const std = @import("std");
const core = @import("../core/core.zig");
const mnemonic = @import("../core/mnemonic.zig");
const Keystroke = core.Keystroke;
const overlay_mod = @import("../render/overlay.zig");
const Control = core.Control;
const Verb = core.Verb;
const VerbSet = core.VerbSet;
const CapSet = core.CapSet;
const OverlayLayer = overlay_mod.OverlayLayer;
const MAX_OVERLAYS = overlay_mod.MAX_OVERLAYS;

/// The subtree walk under a cap-set — `projectForest` runs it once per sub-root (the base tree, then each
/// entry). `visitor` sees, in projection order:
///   visitor.open(node)  — an observable node is entering (its subtree is about to be walked)
///   visitor.tomb(node)  — an unobservable-but-tombstoned node (a sealed leaf; no subtree walk)
///   visitor.close(node) — an opened node's children are done
/// A visitor may return `true` from `open`/`tomb` to STOP the walk early (resolve-by-ordinal needs this);
/// `semanticView`'s sink visitor never stops. Observable iff the viewer holds `observe_cap` (PUBLIC =
/// always); unobservable + untombstoned ⇒ omitted with its whole subtree (redaction-default: silence).
fn projectWalk(node: *Control, caps: CapSet, visitor: anytype) bool {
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

/// Would `projectWalk` emit anything for `node` — an `open` (observable) or a `tomb` (sealed)? An entry
/// whose root would emit nothing gets no `layer` marker either: a bare marker would disclose an entry the
/// viewer's projection silences (Enix's semantic-ui.md "What floats above the tree", attenuation).
fn emitsAnything(node: *const Control, caps: CapSet) bool {
    return caps.has(node.observe_cap) or node.tombstone;
}

/// THE ONE PROJECTION WALK — the single source of "which nodes are emitted, in what pre-order" under a
/// cap-set, over the tree's whole semantic face: the FOREST `[root, entry₀ … entryₙ₋₁]` (Enix's semantic-ui.md
/// "What floats above the tree"). `semanticView`, `resolveProjected` and `resolveById` all drive THIS,
/// so the discovery (READ) and address (INVOKE) paths can never apply two divergent redaction predicates
/// — nor disagree on which floating entries exist (the A3 collapse: exactly one walk, parameterized only
/// by what it does at each emitted node).
///
/// The base tree first, then each `overlay` entry in STACK order (bottom first — stream order is
/// z-order), each preceded by `visitor.layer(keys)` where `keys` marks the key owner
/// (`OverlayLayer.keyOwner`). An entry is walked only if
///   (1) its ANCHOR was opened earlier in this same walk (null anchor = `root`) — an entry is never more
///       visible than what it floats from, so a library-built entry (a Repl's popup, a cascade child)
///       inherits its opener's redaction without its author ever setting a cap on it; and
///   (2) its own root would emit something (`emitsAnything`) — otherwise it gets no marker at all.
/// A layer marker is not a node: it consumes no ordinal, so base ordinals do not depend on the overlay.
fn projectForest(root: *Control, overlay: ?*const OverlayLayer, caps: CapSet, visitor: anytype) bool {
    const layer = overlay orelse return projectWalk(root, caps, visitor);
    const n = layer.count;
    // Records, per entry, whether its anchor has been OPENED so far — the one observation the walk makes
    // on the visitor's behalf. A tombed anchor does not count (a sealed node discloses no subtree, so it
    // can own no visible entry either).
    const Gate = struct {
        inner: @TypeOf(visitor),
        anchors: [MAX_OVERLAYS]*const Control,
        seen: [MAX_OVERLAYS]bool = @splat(false),
        n: usize,
        fn open(self: *@This(), node: *const Control) bool {
            for (self.anchors[0..self.n], 0..) |a, i| {
                if (a == node) self.seen[i] = true;
            }
            return self.inner.open(node);
        }
        fn tomb(self: *@This(), node: *const Control) bool {
            return self.inner.tomb(node);
        }
        fn close(self: *@This(), node: *const Control) bool {
            return self.inner.close(node);
        }
    };
    var gate = Gate{ .inner = visitor, .anchors = undefined, .n = n };
    for (layer.entries[0..n], 0..) |e, i| gate.anchors[i] = e.anchor orelse root;
    if (projectWalk(root, caps, &gate)) return true;
    const key_owner = layer.keyOwner();
    for (layer.entries[0..n], 0..) |e, i| {
        if (!gate.seen[i]) continue; // (1) its anchor is not in this viewer's projection
        if (!emitsAnything(e.control, caps)) continue; // (2) silence, marker included
        if (gate.inner.layer(key_owner == i)) return true;
        if (projectWalk(e.control, caps, &gate)) return true;
    }
    return false;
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
    /// manager's live answer (Enix: `window.isFocused()`, a level read — see Enix's `semantic-ui.md` "Window
    /// focus"). An `--embed` role is NOT the focus owner and passes `false`.
    host_focused: bool,
    /// What floats above the projected root — the presenting harness's `OverlayLayer` (the one its render
    /// projection composites and routes keys through), or null when nothing can float over this tree.
    /// NO default, for the reason `host_focused` has none: an omitted layer would drop a visible popup AND
    /// leave the base's focus claimed while a menu owns the keys — forgetting fails OPEN
    /// (Enix's semantic-ui.md "What floats above the tree"; focus-model.md "The forest").
    overlay: ?*const OverlayLayer,
};

/// Project `node` (the root) and every `view.overlay` entry floating above it, under `view`, into `sink`:
///   sink.open(role, name, id, state, verbs, actable, value, typed) — an observable node (`verbs` = the
///     node's actions attenuated ONCE here by the viewer's caps, as a `VerbSet`; `actable` = the node
///     has any action at all, held or not — the wire's id gate asks it; `id` = the author-assigned
///     automation id, "" = none; `value` = the `.edit`-widget live text, see below; `typed` = the
///     control's own declared `SemanticValue`, see below)
///   sink.tomb(role)                                  — an unobservable-but-tombstoned node (a sealed marker)
///   sink.close(role)                                 — end of an opened node's children
///   sink.layer(keys)                                 — a floating entry's subtree follows (after the base
///     tree, in stack order); `keys` = it is the key owner, the entry every projection routes keys to
/// Observable iff the viewer holds `observe_cap` (PUBLIC = always). Unobservable + untombstoned ⇒
/// omitted entirely (silence), and its whole subtree with it. Drives the shared `projectForest`.
///
/// THE GATE (focus-model.md): the emitted `state.focused` is the CONJUNCTION `n.focused and key_target
/// and view.host_focused` — `key_target` true only inside the sub-root the keyboard is routed to (the key
/// owner entry, else the base; focus-model.md "The forest"). Computed HERE, at the one walk every sink
/// rides, never read from a stored per-node copy. A control cannot honour it and cannot forget it,
/// because a control never participates in it (`Control.focused` holds only the tree-local half; see
/// `core/control.zig`).
pub fn semanticView(node: *Control, view: ViewCtx, sink: anytype) void {
    // A sink that declares `at(node)` is told which node the next `open`/`tomb` is for (the mirror's key
    // and rect come from the node; every other sink needs only the arguments).
    const SinkT = switch (@typeInfo(@TypeOf(sink))) {
        .pointer => |p| p.child,
        else => @TypeOf(sink),
    };
    const wants_node = @hasDecl(SinkT, "at");
    const long_name_cap = 16384;
    const Adapter = struct {
        s: @TypeOf(sink),
        view: ViewCtx, // carried in the visitor (Zig has no capturing closures)
        /// Is the sub-root being walked the one the keyboard is routed to? The base until a `layer` event
        /// says otherwise; each entry's own `keys` bit thereafter.
        key_target: bool,
        fn layer(self: *@This(), keys: bool) bool {
            self.key_target = keys;
            self.s.layer(keys);
            return false;
        }
        /// The emitted name: `vtable.semanticName` if the control derives it fresh (Tooltip's `text`), else the plain `name`
        /// field every other control still uses (`control.zig`'s doc); a control whose label is `&`-marked text
        /// (`Control.mnemonics`) emits it stripped. A sink takes one contiguous slice (and copies it), so a stripped
        /// name longer than `display_cap` is built in a larger scratch, up to `long_name_cap` bytes.
        fn open(self: *@This(), n: *const Control) bool {
            const raw_name: []const u8 = if (n.vtable.semanticName) |sn| sn(n) else n.name;
            if (!mnemonic.Spans.applies(raw_name, n.mnemonics)) return self.openNamed(n, raw_name);
            if (mnemonic.strippedLen(raw_name) <= mnemonic.display_cap) {
                var buf: [mnemonic.display_cap]u8 = undefined;
                return self.openNamed(n, mnemonic.display(&buf, raw_name, true).text);
            }
            return self.openLong(n, raw_name);
        }
        /// A stripped name over `display_cap` bytes: the smallest scratch class that holds it (the frame costs nothing
        /// unless a name this long is met).
        noinline fn openLong(self: *@This(), n: *const Control, raw_name: []const u8) bool {
            const need = mnemonic.strippedLen(raw_name);
            if (need <= 1024) {
                var buf: [1024]u8 = undefined;
                return self.openNamed(n, mnemonic.stripInto(&buf, raw_name));
            } else if (need <= 4096) {
                var buf: [4096]u8 = undefined;
                return self.openNamed(n, mnemonic.stripInto(&buf, raw_name));
            }
            var buf: [long_name_cap]u8 = undefined;
            return self.openNamed(n, mnemonic.stripInto(&buf, raw_name));
        }
        fn openNamed(self: *@This(), n: *const Control, name: []const u8) bool {
            // The node's LIVE EDITABLE value ("" if it has none) — DISTINCT from `n.name` (the static
            // author label/identity, which an edit never changes). Restricted to `.edit`-kind widgets
            // (TextInput's typed buffer) rather than every native widget: a Button/CellButton's `.text`
            // is often a cosmetic glyph independently RENAMED from `.name` for the agent-facing identity
            // (progman deliberately sets a close-button's `.name = "close"` while its glyph stays "x") —
            // surfacing that glyph as a second "value" would be redundant noise, not live content. `.edit`
            // is the one kind whose text genuinely changes independent of its static name post-construction (a `.textarea`
            // is the other: its text is live content too).
            // Sourced from the SAME `widgetFn` the pixel/mask paths already trust, so a masked field's
            // value is already starred here, never the secret (text_input.zig's `widgetFn` respects `mask`
            // before this ever sees it).
            const value: []const u8 = if (n.nativeWidget()) |wgt| switch (wgt.payload) {
                .edit, .textarea => wgt.text,
                else => "",
            } else "";
            // The control's own DECLARED value as a typed property (core/control.zig's `SemanticValue`
            // doc) — read fresh on every walk, independent of `.edit`/the native widget entirely (Calendar/
            // Stepper have no native-widget mapping at all). `null` ⇒ `.none`, so an unmigrated control
            // is unaffected.
            const typed: core.SemanticValue = if (n.vtable.semanticValue) |sv| sv(n) else .none;
            // The stored flags copied WHOLE (a flag added to `TreeState` cannot be dropped here); only
            // `checked` has a live source that may differ from its stored copy.
            var tree = n.sem_state;
            if (n.vtable.semChecked) |sc| tree.checked = sc(n);
            // the gate (`focused`) is computed here, never stored
            const state = core.State.of(tree, n.focused and self.key_target and self.view.host_focused);
            // Attenuate ONCE, here: a verb whose cap the viewer does not hold is never handed to any sink.
            var verbs: VerbSet = .empty;
            const acts = n.actionList();
            for (acts) |a| {
                if (self.view.caps.has(a.cap)) verbs.insert(a.verb);
            }
            if (comptime wants_node) self.s.at(n);
            self.s.open(n.role, name, n.id, state, verbs, acts.len > 0, value, typed);
            return false;
        }
        fn tomb(self: *@This(), n: *const Control) bool {
            if (comptime wants_node) self.s.at(n);
            self.s.tomb(n.role);
            return false;
        }
        fn close(self: *@This(), n: *const Control) bool {
            self.s.close(n.role);
            return false;
        }
    };
    const base_is_key_target = if (view.overlay) |l| l.keyOwner() == null else true;
    var adapter = Adapter{ .s = sink, .view = view, .key_target = base_is_key_target };
    _ = projectForest(node, view.overlay, view.caps, &adapter);
}

/// A projection ordinal (see `resolveProjected`) and a mirror key (a control's address, see `resolveByKey`)
/// as distinct, non-numeric types: the two are both "a number off a wire", and swapping them is a compile
/// error. Mint one with `@enumFromInt` at the boundary that received the number.
pub const Ordinal = enum(usize) { _ };
pub const MirrorKey = enum(usize) { _ };

/// The PROJECTION-STABLE node id: a node's 0-based ordinal among the nodes `semanticView` emits as
/// `open`/`tomb` (its position in the projected pre-order stream), under `caps`. This is the SAME order a
/// consumer's `reconstruct` assigns (`semview_core` records one node per open/tomb in stream order), so the
/// agent's natural index INTO the reconstruction IS this ordinal — READ and INVOKE address the identical
/// node set BY CONSTRUCTION (one walk, one predicate). `close` events carry no node and get no ordinal.
///
/// Resolve `ordinal` to its `*Control`, or null if the projection emits fewer nodes (out of range, or a
/// redacted node the viewer can't address). The walk shares `projectForest` with `semanticView` — there
/// is no second redaction predicate to drift (the A3 divergence the hand-rolled name-walk risked), and
/// `overlay` must be the SAME layer the projection was read with, so a node in an open menu resolves at
/// the ordinal the reader saw it at. A tomb node resolves too (it has an ordinal), but it carries no
/// actions, so an invoke on it is `ActionNotFound`.
pub fn resolveProjected(node: *Control, overlay: ?*const OverlayLayer, caps: CapSet, ordinal: Ordinal) ?*Control {
    const Resolver = struct {
        target: usize,
        seen: usize = 0,
        hit: ?*Control = null,
        fn layer(_: *@This(), _: bool) bool {
            return false; // a layer marker is not a node ⇒ no ordinal
        }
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
    var r = Resolver{ .target = @backingInt(ordinal) };
    _ = projectForest(node, overlay, caps, &r);
    return r.hit;
}

/// Resolve an author-assigned automation id to its `*Control` under `caps`, or null. The ACT-address
/// twin of `resolveProjected` for the id-addressed act wire (Enix semantic-ui.md §Relocation, ruled
/// 2026-07-10): the executor resolves the SAME id the gate resolved in the published snapshot, in its
/// own live tree — over the same forest (`overlay` = the layer the publish projected with), so an id in
/// an open popup the gate authorized is one the executor can find. Shares `projectForest` — one walk,
/// one redaction predicate, so a node the viewer can't observe is unresolvable BY CONSTRUCTION (its id
/// never enters the projection). Matching is exact bytes; only OPENED (observable) nodes match — a
/// tombstoned redacted node discloses existence, never its id (the tomb wire event carries role only).
/// An empty `id` never matches (id-less nodes are not act-addressable). First match wins in-process;
/// cross-process ambiguity is unrepresentable because the consumer's stream validator rejects
/// duplicate-id streams wholesale.
pub fn resolveById(node: *Control, overlay: ?*const OverlayLayer, caps: CapSet, id: []const u8) ?*Control {
    if (id.len == 0) return null;
    const Resolver = struct {
        target: []const u8,
        hit: ?*Control = null,
        fn layer(_: *@This(), _: bool) bool {
            return false;
        }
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
    _ = projectForest(node, overlay, caps, &r);
    return r.hit;
}

/// Resolve a mirror key (a control's address, `SemanticMirror`'s node key) to its `*Control` under `caps`,
/// or null. The key is only COMPARED with the address of each node the projection emits, never
/// dereferenced, so a key from a tree that has since been rebuilt resolves to whichever node now sits at
/// that address, or to nothing. Shares `projectForest` (one walk, one redaction predicate): a node the
/// viewer cannot observe is unresolvable, and only an OPENED node matches (a tombstone offers no actions).
pub fn resolveByKey(node: *Control, overlay: ?*const OverlayLayer, caps: CapSet, key: MirrorKey) ?*Control {
    const Resolver = struct {
        target: usize,
        hit: ?*Control = null,
        fn layer(_: *@This(), _: bool) bool {
            return false;
        }
        fn open(self: *@This(), n: *const Control) bool {
            if (@intFromPtr(n) == self.target) {
                self.hit = @constCast(n);
                return true;
            }
            return false;
        }
        fn tomb(_: *@This(), _: *const Control) bool {
            return false;
        }
        fn close(_: *@This(), _: *const Control) bool {
            return false;
        }
    };
    var r = Resolver{ .target = @backingInt(key) };
    _ = projectForest(node, overlay, caps, &r);
    return r.hit;
}

/// Drive the UI by VERB, cap-checked — how an agent/AT acts on the tree instead of synthesizing
/// keystrokes. Find `node`'s action for `verb`; require `caps` to hold its cap; then call its handler.
/// The cap check here is the **enforcement** — the same cap the semantic projection uses to *hide* the
/// action (discovery). So an agent that guesses a hidden verb is still `Denied`: the projection is the
/// boundary, and the invoke path re-checks it (never trusts that hiding alone gates).
///   - `ActionNotFound`: the node offers no action for `verb`.
///   - `Denied`: it does, under a cap `caps` does not hold.
///   - `Disabled`: the node is `sem_state.disabled` — a disabled control refuses every verb, whoever asks.
///   - `NoHandler`: the action exists (discoverable, cap-held) but nothing is wired to it. Callers that
///     swallow errors with `catch {}` behave as before; a caller that reports to a user (the C ABI, the
///     web mirror) now says so instead of claiming the verb ran.
pub const InvokeError = error{ ActionNotFound, Denied, Disabled, NoHandler };
pub fn invokeAction(node: *Control, verb: Verb, caps: CapSet) InvokeError!void {
    for (node.actionList()) |a| {
        if (a.verb != verb) continue;
        if (!caps.has(a.cap)) return error.Denied; // holds for a hidden action AND a guessed one
        if (node.sem_state.disabled) return error.Disabled; // the projection shows `disabled`; the invoke path honours it
        const h = a.handler orelse return error.NoHandler;
        h(node, node.ctx);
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
const Tooltip = controls.Tooltip;
const FocusRing = @import("../input/focus.zig").FocusRing;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Cap = core.Cap;

test "semanticView: redaction-default + opt-in tombstone + per-action attenuation" {
    const ADMIN: Cap = @fromBackingInt(@intCast(1));
    const SECRET: Cap = @fromBackingInt(@intCast(2));
    var save = TextBlock.init("Save");
    save.control.role = .button;
    save.control.actions = &.{.{ .verb = .invoke }}; // public action
    var del = TextBlock.init("Delete");
    del.control.role = .button;
    del.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN }}; // gated action
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "API key";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // sealed, not omitted
    var form = StackPanel.init(&.{ &save.control, &del.control, &pw.control });

    // Viewer with no caps: Save{invoke} shown; Delete visible but its invoke attenuated; field SEALED.
    var v1 = SemanticText{};
    semanticView(&form.control, .{ .host_focused = true, .overlay = null }, &v1);
    try testing.expect(std.mem.find(u8, v1.slice(), "button \"Save\" {invoke}") != null);
    try testing.expect(std.mem.find(u8, v1.slice(), "button \"Delete\"") != null);
    try testing.expect(std.mem.find(u8, v1.slice(), "Delete\" {invoke}") == null); // attenuated away
    try testing.expect(std.mem.find(u8, v1.slice(), "<sealed: field>") != null);
    try testing.expect(std.mem.find(u8, v1.slice(), "API key") == null); // sealed ⇒ name hidden

    // Viewer holding both caps: Delete's invoke appears; the field is fully visible (no seal).
    var v2 = SemanticText{};
    semanticView(&form.control, .{ .caps = .{ .held = &.{ ADMIN, SECRET } }, .host_focused = true, .overlay = null }, &v2);
    try testing.expect(std.mem.find(u8, v2.slice(), "Delete\" {invoke}") != null);
    try testing.expect(std.mem.find(u8, v2.slice(), "field \"API key\"") != null);
    try testing.expect(std.mem.find(u8, v2.slice(), "sealed") == null);
}

test "semanticView: a redacted (non-tombstoned) node is omitted with its whole subtree" {
    const SECRET: Cap = @fromBackingInt(@intCast(9));
    var inner = TextBlock.init("x");
    inner.control.name = "inner-secret";
    var hidden = StackPanel.init(&.{&inner.control});
    hidden.control.observe_cap = SECRET; // NOT tombstoned ⇒ silence
    var shown = TextBlock.init("x");
    shown.control.name = "shown";
    var root = StackPanel.init(&.{ &shown.control, &hidden.control });

    var v = SemanticText{};
    semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expect(std.mem.find(u8, v.slice(), "shown") != null);
    try testing.expect(std.mem.find(u8, v.slice(), "inner-secret") == null); // subtree gone, not walked
    try testing.expect(std.mem.find(u8, v.slice(), "sealed") == null); // not tombstoned ⇒ silent
}

// A projection sink that records each emitted node's POINTER in pre-order — the same order/predicate the
// real READ sinks (SemanticWire/SemanticText) walk. The test uses it as the GROUND TRUTH "node set READ
// saw", then asserts `resolveProjected(ordinal)` returns the identical pointer for every ordinal: ONE walk,
// so discovery (this stream) and address (the resolver) provably target the same nodes (the A3 collapse).
const PtrSink = struct {
    nodes: [16]*const Control = undefined,
    n: usize = 0,
    // `semanticView` calls sink.open(role,name,id,state,verbs,actable,value,typed) — it does NOT pass the node
    // pointer (a sink that wants it declares `at(node)`, as the mirror does), so this test's pointer sink does
    // not ride semanticView. Instead this test drives the SAME projectWalk via a recorder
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
    const SECRET: Cap = @fromBackingInt(@intCast(5));
    var run = TextBlock.init("Run");
    run.control.role = .button;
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
        try testing.expectEqual(pub_seen.nodes[i], resolveProjected(&panel.control, null, .{}, @fromBackingInt(@intCast(i))));
    }
    // The redacted field is unaddressable: its ordinal isn't in the stream (out of range ⇒ null).
    try testing.expect(resolveProjected(&panel.control, null, .{}, @fromBackingInt(@intCast(pub_seen.n))) == null);
    // Run is at ordinal 1 (the panel root is 0) and is the SAME node both paths name.
    try testing.expectEqual(&run.control, resolveProjected(&panel.control, null, .{}, @fromBackingInt(@intCast(1))).?);

    // OWNER viewer: the field now HAS an ordinal (2) — and READ/INVOKE still agree across the longer set.
    var own_seen = PtrSink{};
    _ = projectWalk(&panel.control, .{ .held = &.{SECRET} }, PtrRecorder{ .sink = &own_seen });
    try testing.expectEqual(@as(usize, 3), own_seen.n);
    i = 0;
    while (i < own_seen.n) : (i += 1) {
        try testing.expectEqual(own_seen.nodes[i], resolveProjected(&panel.control, null, .{ .held = &.{SECRET} }, @fromBackingInt(@intCast(i))));
    }
    try testing.expectEqual(&sec.control, resolveProjected(&panel.control, null, .{ .held = &.{SECRET} }, @fromBackingInt(@intCast(2))).?);
}

test "resolveById: the id resolves under the SAME redaction predicate as the projection" {
    const SECRET: Cap = @fromBackingInt(@intCast(5));
    var run = TextBlock.init("Run");
    run.control.role = .button;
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
    try testing.expectEqual(&run.control, resolveById(&panel.control, null, .{}, "run").?);
    try testing.expect(resolveById(&panel.control, null, .{}, "apikey") == null);
    // The SECRET holder resolves it — same walk, same predicate, wider caps.
    try testing.expectEqual(&sec.control, resolveById(&panel.control, null, .{ .held = &.{SECRET} }, "apikey").?);
    // An unknown id and the empty id resolve to nothing (id-less nodes are not act-addressable).
    try testing.expect(resolveById(&panel.control, null, .{}, "nope") == null);
    try testing.expect(resolveById(&panel.control, null, .{}, "") == null);
}

test "resolveById: a tombstoned redacted node's id is NOT addressable (existence-disclosure only)" {
    const SECRET: Cap = @fromBackingInt(@intCast(8));
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "password";
    pw.control.id = "pw";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // sealed marker: role only, never the id
    var panel = StackPanel.init(&.{&pw.control});
    try testing.expect(resolveById(&panel.control, null, .{}, "pw") == null); // sealed ⇒ unaddressable
    try testing.expectEqual(&pw.control, resolveById(&panel.control, null, .{ .held = &.{SECRET} }, "pw").?);
}

test "resolveProjected: same-name nodes are DISAMBIGUATED by ordinal (the name-walk ambiguity is gone)" {
    // Two buttons named "Run" — the old findObservable name-walk returned the FIRST, so READ and INVOKE
    // could disagree on WHICH "Run". The ordinal addresses each unambiguously.
    var a = TextBlock.init("Run");
    a.control.role = .button;
    var b = TextBlock.init("Run");
    b.control.role = .button;
    var panel = StackPanel.init(&.{ &a.control, &b.control });

    // Stream: [panel(0), a(1), b(2)] — ordinals 1 and 2 are DISTINCT nodes despite the shared name.
    try testing.expectEqual(&a.control, resolveProjected(&panel.control, null, .{}, @fromBackingInt(@intCast(1))).?);
    try testing.expectEqual(&b.control, resolveProjected(&panel.control, null, .{}, @fromBackingInt(@intCast(2))).?);
    try testing.expect(resolveProjected(&panel.control, null, .{}, @fromBackingInt(@intCast(1))).? != resolveProjected(&panel.control, null, .{}, @fromBackingInt(@intCast(2))).?);
}

test "resolveProjected: a tombstoned redacted node consumes an ordinal but offers no actions" {
    const SECRET: Cap = @fromBackingInt(@intCast(8));
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "password";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // discloses existence ⇒ gets an ordinal even when redacted
    var panel = StackPanel.init(&.{&pw.control});

    // Capless viewer: stream is [panel(0), tomb(1)] — the tomb HAS ordinal 1 (mirrors the wire's tomb event).
    const tombn = resolveProjected(&panel.control, null, .{}, @fromBackingInt(@intCast(1))) orelse return error.TombMissing;
    try testing.expectEqual(&pw.control, tombn);
    // It carries no actions, so an invoke on it is ActionNotFound (the secret stays inert through addressing).
    try testing.expectError(error.ActionNotFound, invokeAction(tombn, .invoke, .{}));
}

var test_invoke_count: u32 = 0;
fn testInvokeHandler(_: *Control, _: ?*anyopaque) void {
    test_invoke_count += 1;
}

test "invokeAction: held cap invokes the handler, unheld is Denied, unknown verb errors" {
    const ADMIN: Cap = @fromBackingInt(@intCast(1));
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

test "invokeAction: a disabled control refuses every verb and its handler never runs; an action with no handler says so" {
    var btn = Button.init("Go", &.{.{ .verb = .invoke, .handler = testInvokeHandler }});
    test_invoke_count = 0;
    try invokeAction(&btn.control, .invoke, .{});
    try testing.expectEqual(@as(u32, 1), test_invoke_count);

    btn.control.sem_state.disabled = true;
    try testing.expectError(error.Disabled, invokeAction(&btn.control, .invoke, .{}));
    try testing.expectEqual(@as(u32, 1), test_invoke_count); // refused, not run
    // A verb the node never offered stays "not found" (disabled does not turn it into a different answer),
    // and a cap denial is still a denial.
    try testing.expectError(error.ActionNotFound, invokeAction(&btn.control, .toggle, .{}));
    btn.control.sem_state.disabled = false;
    try invokeAction(&btn.control, .invoke, .{});
    try testing.expectEqual(@as(u32, 2), test_invoke_count);

    var bare = Button.init("Bare", &.{.{ .verb = .invoke }});
    try testing.expectError(error.NoHandler, invokeAction(&bare.control, .invoke, .{}));
}

test "every sink receives verbs attenuated once: a verb the viewer's caps do not hold reaches none of them" {
    const ADMIN: Cap = @fromBackingInt(@intCast(4));
    var btn = Button.init("Delete", &.{ .{ .verb = .invoke, .cap = ADMIN }, .{ .verb = .focus } });
    btn.control.id = "del";
    var text = SemanticText{};
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &text);
    try testing.expect(std.mem.find(u8, text.slice(), "{focus}") != null);
    try testing.expect(std.mem.find(u8, text.slice(), "{invoke}") == null);
    var wire = SemanticWire{};
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &wire);
    try testing.expectEqual(@as(usize, 1), wire.slice()[0].verbs.len);
    try testing.expectEqual(Verb.focus, wire.slice()[0].verbs[0]);
    var a11y = @import("a11y_reader.zig").A11yReader{};
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &a11y);
    try testing.expectEqual(@as(usize, 1), a11y.slice()[0].verbs.len);
    var mirror = @import("mirror_sink.zig").SemanticMirror.init(testing.allocator);
    defer mirror.deinit();
    const building = mirror.begin();
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &mirror);
    try testing.expect(mirror.finish(building, 1) != null);
    var rd = @import("mirror_sink.zig").Reader.init(mirror.slice()).?;
    const o = rd.next().?.open;
    try testing.expect(o.has(.focus) and !o.has(.invoke));
}

test "invokeAction enforces the cap the projection hides: a guessed hidden verb is still Denied" {
    const ADMIN: Cap = @fromBackingInt(@intCast(7));
    var btn = TextBlock.init("Delete");
    btn.control.role = .button;
    btn.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN, .handler = testInvokeHandler }};
    // a capless viewer's projection hides the action entirely (discovery)…
    var v = SemanticText{};
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &v);
    try testing.expect(std.mem.find(u8, v.slice(), "{invoke}") == null);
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
    try bound.bindText(&sig); // subscribes at .measure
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
    semanticView(&btn.control, .{ .host_focused = false, .overlay = null }, &neg);
    try testing.expect(std.mem.find(u8, neg.slice(), "*focused") == null);

    // PAIRED POSITIVE: host_focused = true — the button's own event carries `*focused`.
    var pos = SemanticText{};
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &pos);
    try testing.expect(std.mem.find(u8, pos.slice(), "*focused") != null);

    // REVERT-PROOF (documented): delete `and view.host_focused` from the Adapter and the negative leg
    // above finds `*focused` present despite host_focused=false, failing this test.
}

// ── the forest: what floats above the tree is on the semantic face (Enix's semantic-ui.md "What floats above
//    the tree"; focus-model.md "The forest"; 01M28TCAF) ──────────────────────────────────────────────
const wire_sink = @import("wire_sink.zig");
const SemanticWire = wire_sink.SemanticWire;
const WireReader = wire_sink.Reader;
const EventKind = wire_sink.EventKind;
const streamWellFormed = wire_sink.streamWellFormed;
const ContextMenu = controls.ContextMenu;
const ContextMenuItem = controls.ContextMenuItem;

var forest_fired: u32 = 0;
fn forestAction(_: ?*anyopaque) void {
    forest_fired += 1;
}

const PASTE_CAP: Cap = @fromBackingInt(@intCast(5));
const OWNER_CAP: Cap = @fromBackingInt(@intCast(9));

/// A base tree whose FocusRing lights "Go", and a ContextMenu (Cut / Copy / — / Paste, Paste cap-gated)
/// that opens over it. Built IN PLACE (`var f: Forest = undefined; f.init();`): the ring, the panel and
/// the menu hold pointers into the struct.
const Forest = struct {
    go: Button,
    base_items: [1]*Control,
    base: StackPanel,
    ring: FocusRing,
    items: [4]ContextMenuItem,
    menu: ContextMenu,
    layer: OverlayLayer,

    fn init(self: *Forest) void {
        self.go = Button.init("Go", &.{});
        self.base_items = .{&self.go.control};
        self.base = StackPanel.init(&self.base_items);
        self.ring = FocusRing.init(&self.base_items); // lights "Go" — the tree-local half, as a ring does
        self.items = .{
            .{ .menu_item = .{ .label = "&Cut", .action = forestAction } },
            .{ .menu_item = .{ .label = "C&opy", .action = forestAction } },
            .{ .menu_item = .{ .separator = true } },
            .{ .menu_item = .{ .label = "&Paste", .action = forestAction }, .cap = PASTE_CAP },
        };
        self.menu = ContextMenu.init(&self.items);
        self.layer = .{};
    }
    fn open(self: *Forest) !void {
        self.layer.bounds = .{ .w = 40, .h = 12 };
        self.menu.opened_by = .keyboard;
        try self.menu.open(&self.layer, null, 1, 1);
    }
    fn view(self: *const Forest, caps: CapSet, host_focused: bool) ViewCtx {
        return .{ .caps = caps, .host_focused = host_focused, .overlay = &self.layer };
    }
    fn text(self: *Forest, v: ViewCtx) SemanticText {
        var t = SemanticText{};
        semanticView(&self.base.control, v, &t);
        return t;
    }
    /// The serialized wire stream of the forest under `v` — asserted well-formed on the way out, so no
    /// test below reads a stream the consumer-side validator would refuse.
    fn wire(self: *Forest, v: ViewCtx, out: []u8) ![]const u8 {
        var w = SemanticWire{};
        semanticView(&self.base.control, v, &w);
        const n = w.serialize(out);
        try testing.expect(n == w.serializedLen());
        try testing.expect(streamWellFormed(out[0..n]));
        return out[0..n];
    }
};

/// The projected `State` of the first `open` event named `name`, or null when the stream has none.
fn stateOf(stream: []const u8, name: []const u8) ?core.State {
    var rd = WireReader.init(stream);
    while (rd.next()) |e| {
        if (e.kind == .open and std.mem.eql(u8, e.name, name)) return e.state;
    }
    return null;
}

/// How many `layer` records the stream carries, and how many of them carry `keys`.
fn layerCounts(stream: []const u8) struct { layers: usize, keys: usize } {
    var rd = WireReader.init(stream);
    var l: usize = 0;
    var k: usize = 0;
    while (rd.next()) |e| {
        if (e.kind != .layer) continue;
        l += 1;
        if (e.keys) k += 1;
    }
    return .{ .layers = l, .keys = k };
}

test "forest: an open ContextMenu floats AFTER the base tree, behind a keys layer, in the text and wire sinks alike" {
    var f: Forest = undefined;
    f.init();
    try f.open();

    // TEXT: the base tree first, then the menu under its `overlay` heading — the position the forest rules.
    const t = f.text(f.view(.{}, true));
    try testing.expectEqualStrings(
        \\group
        \\  button "Go"
        \\overlay *keys
        \\  list
        \\    menuitem "Cut" *focused {invoke}
        \\    menuitem "Copy" {invoke}
        \\    menuitem "Paste"
        \\
    , t.slice());

    // WIRE: the same order as typed events; the layer is its own record, not a node.
    var buf: [512]u8 = undefined;
    const s = try f.wire(f.view(.{}, true), &buf);
    const Want = struct { kind: EventKind, role: core.Role = .group, name: []const u8 = "", keys: bool = false };
    const want = [_]Want{
        .{ .kind = .open, .role = .group },
        .{ .kind = .open, .role = .button, .name = "Go" },
        .{ .kind = .close, .role = .button },
        .{ .kind = .close, .role = .group },
        .{ .kind = .layer, .keys = true },
        .{ .kind = .open, .role = .list },
        .{ .kind = .open, .role = .menuitem, .name = "Cut" },
        .{ .kind = .close, .role = .menuitem },
        .{ .kind = .open, .role = .menuitem, .name = "Copy" },
        .{ .kind = .close, .role = .menuitem },
        .{ .kind = .open, .role = .menuitem, .name = "Paste" },
        .{ .kind = .close, .role = .menuitem },
        .{ .kind = .close, .role = .list },
    };
    var rd = WireReader.init(s);
    for (want) |w| {
        const e = rd.next() orelse return error.StreamEndedEarly;
        try testing.expectEqual(w.kind, e.kind);
        try testing.expectEqual(w.keys, e.keys);
        if (w.kind != .layer) try testing.expectEqual(w.role, e.role);
        try testing.expectEqualStrings(w.name, e.name);
    }
    try testing.expect(rd.next() == null);
    try testing.expectEqual(s.len, rd.pos);
}

test "forest: the highlighted menu row carries the highlight — selected + focused — and it follows the keys" {
    var f: Forest = undefined;
    f.init();
    try f.open();
    var buf: [512]u8 = undefined;
    var s = try f.wire(f.view(.{}, true), &buf);
    try testing.expect(stateOf(s, "Cut").?.tree.selected and stateOf(s, "Cut").?.focused);
    try testing.expect(!stateOf(s, "Copy").?.tree.selected and !stateOf(s, "Copy").?.focused);

    // Down, through the ONE key rule every projection shares: the menu owns the keyboard.
    try testing.expectEqual(@as(?bool, true), f.layer.routeKey(Keystroke.key(.arrow_down)));
    s = try f.wire(f.view(.{}, true), &buf);
    try testing.expect(!stateOf(s, "Cut").?.tree.selected and !stateOf(s, "Cut").?.focused);
    try testing.expect(stateOf(s, "Copy").?.tree.selected and stateOf(s, "Copy").?.focused);
    const t = f.text(f.view(.{}, true));
    try testing.expect(std.mem.find(u8, t.slice(), "    menuitem \"Copy\" *focused {invoke}\n") != null);
    try testing.expect(std.mem.find(u8, t.slice(), "    menuitem \"Cut\" {invoke}\n") != null);

    // A background window: the row is still the menu's current row (selected), but the keyboard is not
    // there — `focused` is the conjunction, `selected` is not.
    s = try f.wire(f.view(.{}, false), &buf);
    try testing.expect(stateOf(s, "Copy").?.tree.selected and !stateOf(s, "Copy").?.focused);
}

test "forest: focused moves to the key-owning menu while it is open, and back to the base when it closes" {
    var f: Forest = undefined;
    f.init();
    var buf: [512]u8 = undefined;

    // Nothing floats: the ring's target has the keys.
    var s = try f.wire(f.view(.{}, true), &buf);
    try testing.expect(stateOf(s, "Go").?.focused);
    try testing.expectEqual(@as(usize, 0), layerCounts(s).layers);

    // The menu opens and owns the keyboard: the base target still holds its tree-local bit, but the keys
    // go to the menu, so the base projects unfocused and the menu's cursor row focused.
    try f.open();
    try testing.expect(f.go.control.focused); // nothing was written into the tree
    s = try f.wire(f.view(.{}, true), &buf);
    try testing.expect(!stateOf(s, "Go").?.focused);
    try testing.expect(stateOf(s, "Cut").?.focused);
    try testing.expectEqual(@as(usize, 1), layerCounts(s).keys);

    // The window loses the keyboard: nothing is focused, yet the layer still says where keys GO.
    s = try f.wire(f.view(.{}, false), &buf);
    try testing.expect(!stateOf(s, "Go").?.focused and !stateOf(s, "Cut").?.focused);
    try testing.expectEqual(@as(usize, 1), layerCounts(s).keys);

    // Escape, through the key rule — the menu closes itself (open-state is layer membership), and the
    // focus is the base's again with no edge anyone had to deliver.
    try testing.expectEqual(@as(?bool, true), f.layer.routeKey(Keystroke.key(.escape)));
    try testing.expect(f.layer.isEmpty());
    s = try f.wire(f.view(.{}, true), &buf);
    try testing.expect(stateOf(s, "Go").?.focused);
    try testing.expect(stateOf(s, "Cut") == null);
}

test "forest: a cascade parent under its open child keeps its row selected but not focused; the child has the keys" {
    const sub = [_]ContextMenuItem{
        .{ .menu_item = .{ .label = "&Deep", .action = forestAction } },
    };
    var items = [_]ContextMenuItem{
        .{ .menu_item = .{ .label = "&Top", .action = forestAction } },
        .{ .menu_item = .{ .label = "&More" }, .sub_items = &sub },
    };
    var base = TextBlock.init("page");
    var root = ContextMenu.init(&items);
    var layer = OverlayLayer{};
    layer.bounds = .{ .w = 40, .h = 12 };
    root.opened_by = .keyboard;
    try root.open(&layer, null, 0, 0);
    root.move(1); // onto the "More" branch
    var child: ContextMenu = undefined;
    var child_buf: [controls.context_menu.MAX_SUB_ITEMS]ContextMenuItem = undefined;
    try testing.expect(root.openSubmenu(&child, &child_buf, &layer, layer.entries[0].rect, .{ .w = 40, .h = 12 }, .{}));

    var w = SemanticWire{};
    semanticView(&base.control, .{ .host_focused = true, .overlay = &layer }, &w);
    var buf: [512]u8 = undefined;
    const s = buf[0..w.serialize(&buf)];
    try testing.expect(streamWellFormed(s));
    const lc = layerCounts(s);
    try testing.expectEqual(@as(usize, 2), lc.layers);
    try testing.expectEqual(@as(usize, 1), lc.keys);
    try testing.expect(stateOf(s, "More").?.tree.selected and !stateOf(s, "More").?.focused);
    try testing.expect(stateOf(s, "Deep").?.tree.selected and stateOf(s, "Deep").?.focused);
    // The keys layer is the LAST (the child's): stream order is z-order.
    var rd = WireReader.init(s);
    var last_keys = false;
    while (rd.next()) |e| if (e.kind == .layer) {
        last_keys = e.keys;
    };
    try testing.expect(last_keys);
}

test "forest: a key-transparent entry over the open menu does not hand the keys (or the focus) back to the base" {
    var f: Forest = undefined;
    f.init();
    try f.open();
    var tip = TextBlock.init("hint");
    _ = try f.layer.push(&tip.control, .{ .x = 0, .y = 0, .w = 4, .h = 1 }, null);
    var buf: [512]u8 = undefined;
    const s = try f.wire(f.view(.{}, true), &buf);
    try testing.expect(!stateOf(s, "Go").?.focused);
    try testing.expect(stateOf(s, "Cut").?.focused);
    try testing.expectEqual(@as(usize, 2), layerCounts(s).layers);
    try testing.expectEqual(@as(usize, 1), layerCounts(s).keys);
    // …and the routing agrees: Down reaches the menu under the tooltip.
    try testing.expectEqual(@as(?bool, true), f.layer.routeKey(Keystroke.key(.arrow_down)));
    try testing.expectEqual(@as(usize, 1), f.menu.highlight);
}

test "forest: a PUBLIC projection of an owner-only menu redacts it WHOLE — items and marker; the OWNER sees it" {
    var f: Forest = undefined;
    f.init();
    f.menu.control.observe_cap = OWNER_CAP;
    try f.open();

    // PUBLIC: no layer, no item — and the base is NOT focused, because the keys went to a layer this
    // viewer cannot see (the mask stays true; hiding the layer never licenses a false `focused`).
    const pub_text = f.text(f.view(.{}, true));
    try testing.expectEqualStrings("group\n  button \"Go\"\n", pub_text.slice());
    var buf: [512]u8 = undefined;
    const ps = try f.wire(f.view(.{}, true), &buf);
    for ([_][]const u8{ "Cut", "Copy", "Paste" }) |secret| try testing.expect(std.mem.find(u8, ps, secret) == null);
    try testing.expectEqual(@as(usize, 0), layerCounts(ps).layers);

    // PAIRED POSITIVE: the OWNER class sees the whole menu, keys and all.
    const own = CapSet{ .held = &.{OWNER_CAP} };
    const own_text = f.text(f.view(own, true));
    try testing.expect(std.mem.find(u8, own_text.slice(), "overlay *keys\n  list\n    menuitem \"Cut\" *focused {invoke}\n") != null);
    var obuf: [512]u8 = undefined;
    const os = try f.wire(f.view(own, true), &obuf);
    try testing.expect(stateOf(os, "Cut").?.focused);
    try testing.expectEqual(@as(usize, 1), layerCounts(os).keys);

    // Tombstoned: PUBLIC learns a sealed layer owns the keys — existence only, never an item.
    f.menu.control.tombstone = true;
    const tomb_text = f.text(f.view(.{}, true));
    try testing.expectEqualStrings("group\n  button \"Go\"\noverlay *keys\n  <sealed: list>\n", tomb_text.slice());
    const ts = try f.wire(f.view(.{}, true), &buf);
    for ([_][]const u8{ "Cut", "Copy", "Paste" }) |secret| try testing.expect(std.mem.find(u8, ts, secret) == null);
}

test "forest: an entry is never more visible than its anchor — a PUBLIC popup floating from an owner-only control is redacted with it" {
    var title = TextBlock.init("t");
    title.control.name = "title";
    var key = TextBlock.init("k");
    key.control.role = .field;
    key.control.name = "API key";
    key.control.observe_cap = OWNER_CAP; // owner-only, NOT tombstoned
    var root = StackPanel.init(&.{ &title.control, &key.control });
    // A library-built popup: its own observe_cap is the PUBLIC default — nobody gated it.
    var popup = TextBlock.init("p");
    popup.control.name = "suggestions";
    popup.control.id = "sugg";
    var layer = OverlayLayer{};
    _ = try layer.push(&popup.control, .{ .x = 0, .y = 0, .w = 4, .h = 1 }, &key.control);

    const own = CapSet{ .held = &.{OWNER_CAP} };
    var pub_t = SemanticText{};
    semanticView(&root.control, .{ .host_focused = true, .overlay = &layer }, &pub_t);
    try testing.expect(std.mem.find(u8, pub_t.slice(), "suggestions") == null);
    try testing.expect(std.mem.find(u8, pub_t.slice(), "overlay") == null);
    try testing.expect(resolveById(&root.control, &layer, .{}, "sugg") == null);
    var own_t = SemanticText{};
    semanticView(&root.control, .{ .caps = own, .host_focused = true, .overlay = &layer }, &own_t);
    try testing.expect(std.mem.find(u8, own_t.slice(), "overlay\n  label \"suggestions\"\n") != null);
    try testing.expectEqual(&popup.control, resolveById(&root.control, &layer, own, "sugg").?);

    // The gate discriminates by ANCHOR: the same popup floating from the public title is public.
    layer.entries[0].anchor = &title.control;
    var pub2 = SemanticText{};
    semanticView(&root.control, .{ .host_focused = true, .overlay = &layer }, &pub2);
    try testing.expect(std.mem.find(u8, pub2.slice(), "overlay\n  label \"suggestions\"\n") != null);
}

test "forest: READ and INVOKE address the same forest — every emitted ordinal resolves to its node, menu rows included; base ordinals do not move" {
    var f: Forest = undefined;
    f.init();
    f.menu.control.id = "menu";
    // Closed: the base's ordinals.
    try testing.expectEqual(&f.go.control, resolveProjected(&f.base.control, &f.layer, .{}, @fromBackingInt(@intCast(1))).?);
    try testing.expect(resolveProjected(&f.base.control, &f.layer, .{}, @fromBackingInt(@intCast(2))) == null);
    try f.open();
    // Open: the base ordinals are unchanged, and the menu's nodes follow them in stream order.
    try testing.expectEqual(&f.base.control, resolveProjected(&f.base.control, &f.layer, .{}, @fromBackingInt(@intCast(0))).?);
    try testing.expectEqual(&f.go.control, resolveProjected(&f.base.control, &f.layer, .{}, @fromBackingInt(@intCast(1))).?);
    try testing.expectEqual(&f.menu.control, resolveProjected(&f.base.control, &f.layer, .{}, @fromBackingInt(@intCast(2))).?);
    try testing.expectEqualStrings("Cut", resolveProjected(&f.base.control, &f.layer, .{}, @fromBackingInt(@intCast(3))).?.name);
    try testing.expectEqualStrings("Paste", resolveProjected(&f.base.control, &f.layer, .{}, @fromBackingInt(@intCast(5))).?.name);
    try testing.expect(resolveProjected(&f.base.control, &f.layer, .{}, @fromBackingInt(@intCast(6))) == null);
    // The id resolves inside the layer — the executor finds what the gate authorized…
    try testing.expectEqual(&f.menu.control, resolveById(&f.base.control, &f.layer, .{}, "menu").?);
    // …and not without the layer, nor for a viewer the menu is redacted from.
    try testing.expect(resolveById(&f.base.control, null, .{}, "menu") == null);
    f.menu.control.observe_cap = OWNER_CAP;
    try testing.expect(resolveById(&f.base.control, &f.layer, .{}, "menu") == null);
    try testing.expectEqual(&f.menu.control, resolveById(&f.base.control, &f.layer, .{ .held = &.{OWNER_CAP} }, "menu").?);
}

test "semanticView: a control with `mnemonics` emits its name with the '&' marker stripped; one without keeps it" {
    var on = TextBlock.init("x");
    on.control.role = .button;
    on.control.name = "&Save && Exit";
    on.control.mnemonics = true;
    var off = TextBlock.init("x");
    off.control.role = .button;
    off.control.name = "R&D";
    var root = StackPanel.init(&.{ &on.control, &off.control });
    var t = SemanticText{};
    semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &t);
    try testing.expect(std.mem.find(u8, t.slice(), "Save & Exit") != null);
    try testing.expect(std.mem.find(u8, t.slice(), "&Save") == null);
    try testing.expect(std.mem.find(u8, t.slice(), "R&D") != null);
}

test "semanticView: a Tooltip's emitted name is `vtable.semanticName`'s LIVE `.text`, not a baked-in copy" {
    var tip = Tooltip.init("first target");
    var t1 = SemanticText{};
    semanticView(&tip.control, .{ .host_focused = true, .overlay = null }, &t1);
    try testing.expect(std.mem.find(u8, t1.slice(), "first target") != null);

    // The only mutation path Tooltip has: a public field, no setter (the file doc's rejected
    // alternative). The NEXT walk must see it with no render pass or re-construction in between.
    tip.text = "second target";
    var t2 = SemanticText{};
    semanticView(&tip.control, .{ .host_focused = true, .overlay = null }, &t2);
    try testing.expect(std.mem.find(u8, t2.slice(), "second target") != null);
    try testing.expect(std.mem.find(u8, t2.slice(), "first target") == null);
}

test "resolveByKey: an address resolves under the caps that show the node, and never otherwise" {
    const SECRET: Cap = @fromBackingInt(@intCast(3));
    var shown = TextBlock.init("x");
    shown.control.role = .button;
    var hidden = TextBlock.init("x");
    hidden.control.role = .button;
    hidden.control.observe_cap = SECRET;
    var root = StackPanel.init(&.{ &shown.control, &hidden.control });
    try testing.expectEqual(&shown.control, resolveByKey(&root.control, null, .{}, @fromBackingInt(@intCast(@intFromPtr(&shown.control)))).?);
    try testing.expect(resolveByKey(&root.control, null, .{}, @fromBackingInt(@intCast(@intFromPtr(&hidden.control)))) == null); // unobservable
    try testing.expectEqual(&hidden.control, resolveByKey(&root.control, null, .{ .held = &.{SECRET} }, @fromBackingInt(@intCast(@intFromPtr(&hidden.control)))).?);
    try testing.expect(resolveByKey(&root.control, null, .{}, @fromBackingInt(@intCast(0))) == null);
    try testing.expect(resolveByKey(&root.control, null, .{}, @fromBackingInt(@intCast(0x1234_5678))) == null); // compared, never dereferenced
}

test "a TextArea's text is its value" {
    var ta = controls.TextArea.init();
    ta.control.role = .field;
    ta.control.name = "Notes";
    try ta.setText("one\ntwo");
    var b = Button.init("Go", &.{.{ .verb = .invoke }});
    var form = StackPanel.init(&.{ &ta.control, &b.control });
    var v = SemanticText{};
    semanticView(&form.control, .{ .host_focused = true, .overlay = null }, &v);
    const out = v.slice();
    const head = "field \"Notes\" = \"";
    const at = std.mem.find(u8, out, head).? + head.len;
    const end = at + std.mem.find(u8, out[at..], "\"").?;
    try testing.expectEqualStrings("one\ntwo", out[at..end]);
    try testing.expect(std.mem.find(u8, out, "button \"Go\" =") == null); // a caption is not a value
}
