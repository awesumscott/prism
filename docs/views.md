# prism Views — cohesive, separately-authored UI units

`[built]` — how a chunk of UI becomes a reusable unit written in its own file, bound to a typed
view-model; the View pattern is landed and proven (progman's `ProgmanVM`/`LaunchPaneView`/
`ProcessesPaneView`). Companion to Enix's `semantic-ui.md` (the thesis) and
`rendering-projections.md`. Red-teamed 2026-06-19 (record at the end).

**Follow-ups BUILT 2026-06-19** (the red-team's three blockers/seriouses): `Signal.unsubscribe` +
idempotent `subscribe` + `TextBlock.unbind` (View teardown is now possible → swap unblocked); the
**opaque-context `Action.handler`** (`fn(*Control, ?*anyopaque)` + `Control.ctx` set at wire time, and
`Checkbox.on_change` likewise) — so commands reach the View *regardless of nesting*, retiring the
two-hop `@fieldParentPtr`; and the dynamic **`List`** control (arena-allocated rows — the first
allocator-as-service consumer). The body below reflects these as built.

## The goal + how it refines an existing ruling

prism's first substrate fork ruled **explicit context, no ambient `DataContext`** — "data lives in
closures captured at template-build." That holds for UI built *inline* (it closes over the enclosing
scope's signals — what the demo does, with file-scope `g_*` handles for its commands). A View authored in
*another file* can't capture the program's signals, so "Views as units" forces a refinement, not a
reversal: a View **receives** its data (a typed view-model) instead of capturing it. Still explicit,
still no ambient flow — passed as a parameter, not closed over.

This is prism's WPF/MVVM heritage made literal: **View** (the visual subtree) over a **view-model**
(typed signals + command methods), the control tree doubling as the binding + semantic surface.

## The shape

**A View is a struct that owns its control subtree, stores a typed `*VM`, and exposes `root() *Control`.**

```zig
// counter_view.zig — authored + included independently
const std = @import("std");
const prism = @import("prism");

pub const CounterVM = struct {                 // view-model: typed signals + command methods
    count: prism.Signal(i32),
    text:  prism.Signal([]const u8),
    buf: [2][16]u8 = undefined,                // Signal([]const u8) compares by CONTENT (signal.zig),
    bi: u1 = 0,                                // so the prior value's bytes must survive the compare →
    pub fn increment(self: *CounterVM) void {  // double-buffer (or `Signal.setOwned(buf, &len, bytes)`, which
                                               // compares BEFORE its in-place write and keeps one buffer)
        self.count.set(self.count.get() + 1);
        self.text.set(std.fmt.bufPrint(&self.buf[self.bi], "{d}", .{self.count.get()}) catch "?");
        self.bi ^= 1;
    }
};

pub const CounterView = struct {
    vm: *CounterVM,                             // the received context (stored, not captured)
    value: prism.TextBlock,                     // owns its controls as fields (stable addresses)
    inc:   prism.Button,
    panel: prism.StackPanel,

    pub fn init(self: *CounterView, vm: *CounterVM) !void { // run ONCE, in place — never moved after
        self.vm = vm;
        self.value = prism.TextBlock.init("");
        try self.value.bindText(&vm.text);          // typed binding to the VM's signal
        self.inc = prism.Button.init("+", &.{.{ .verb = .invoke, .handler = onInc }}); // comptime-const slice
        self.inc.control.ctx = self;            // hand the control its owner (the View) — set at wire time
        self.panel = prism.StackPanel.init(&.{ &self.inc.control, &self.value.control }); // built last
    }
    pub fn root(self: *CounterView) *prism.Control { return &self.panel.control; }

    fn onInc(_: *prism.Control, ctx: ?*anyopaque) void { // ctx = the View (no closure, no nesting coupling)
        const self: *CounterView = @ptrCast(@alignCast(ctx.?));
        self.vm.increment();
    }
};
```

Program: `var vm = CounterVM{…}; var view: CounterView = undefined; view.init(&vm);` then drop
`view.root()` into the app tree. This delivers: **cohesive + elsewhere + includable** (a self-contained
struct/file; the host just uses `root()`); **VM type info for bindings** (written against a concrete or
comptime `VM`; `Signal(T)` keeps bindings typed); and **commands without file-scope globals** — the
shared state moves into the VM, reached via `@fieldParentPtr`.

## Bindings + commands (the sharp edges)

- **Why the recovery is safe:** `onInc` is a comptime fn-pointer; nothing dereferences `self.inc` at
  build time. `@fieldParentPtr` runs only at *invoke* time, against `c = &self.inc.control` at its final
  address — so init-order doesn't matter for it.
- **Action slices must be comptime-constant or a stored field.** `&.{ .{ .handler = onInc } }` survives
  because every field is comptime-known, so Zig promotes it to a static constant. The instant a View
  needs a *runtime* value in an action (e.g. `.cap = self.admin_cap`), that literal becomes a stack
  temporary in `init` and `control.actions` **dangles** when `init` returns — store such actions as a
  View field instead.
- **Commands reach the View via `ctx` (built).** Each interactive control gets `control.ctx = self` at
  wire time; its `Action.handler` (`fn(*Control, ?*anyopaque)`) and `Checkbox.on_change` receive that
  opaque pointer and `@ptrCast`/`@alignCast` it back to the View. So a command reaches the right View
  **regardless of where the control is nested**, with no position-coupled `@fieldParentPtr` walk and no
  field-name string. (This replaced the draft's two-hop recovery, which only reached the
  immediately-enclosing struct and was UB-on-typo — the red-team's finding.)
- **Checkbox does NOT use the action path.** `Checkbox.init(label, checked)` takes no actions slice — it
  auto-wires its own `.toggle` action + built-in handler and exposes the change via `on_change:
  fn(*Control, bool)` (checkbox.zig). So a View attaches a checkbox command by setting `cb.on_change`
  (recovered by `@fieldParentPtr` the same way), **not** an action — a second handler shape, and the
  toggle has already self-applied by the time the View hears it (the View reads the new state, can't
  veto). Document both paths; they aren't uniform.

## The context decision: receive a typed VM (not inherit/retrieve)

**A View's context is the `*VM` it is handed and stores.** We do NOT let Views *inherit/retrieve* an
ambient context — that is the rejected `DataContext`, and it reintroduces implicit-data-flow opacity.
Composition stays explicit: a nested View receives a **sub-VM** (`childView.init(&vm.child)`).

**The honest cost: prop-drilling.** Any shared concern a deep View needs — a router, the current
`CapSet`, a non-global theme — must be threaded down the VM tree field by field, *unless* it's already a
library policy seam. And the seams only partly cover it:

- the glyph tier (`prism.glyphs.force`, a process global behind a private `mode`) is a **process global** — there is NO per-View/per-subtree glyph override today
  (forcing ASCII applies library-wide). `LayoutContext` is threaded through `measure` but set once on the
  `Scheduler`, so a View reads ambient metrics but cannot *override* them for its subtree. So "ride the
  seams" gives Views read-only access to root-chosen ambient state, not per-View authority.

So explicitness buys clarity at the cost of prop-drilling; that's the trade, stated plainly.

### Note — the "services bundle" extension (partly needed sooner than a router)

When shared *services* beyond the VM are needed, the extension is a small explicit (still received, still
typed) struct passed alongside the VM:

```zig
pub fn Context(comptime VM: type) type { return struct { vm: *VM, services: *Services }; }
```

**The first real service is an allocator, and it's needed for the first *dynamic* View** (a list of N
rows owns an arena — see constraints). That's an *established* need (lists are table-stakes for the Enix
display-server toolkit), not speculative, so promote it: **the first list View forces a per-View
allocator.** A *router / command bus* is the genuinely speculative part and stays deferred. Either way
the bundle is explicit, not ambient — it must not re-grow a `DataContext` by another name.

## Lifecycle, ownership, and the limits of "swap"

This is where the primitives bite, and the first draft overclaimed.

- **Teardown via unsubscribe (built).** `Signal.unsubscribe(control)` swap-removes a control's
  subscriptions, and `TextBlock.unbind` drops a binding; `subscribe` is now idempotent (no double-entry
  on re-wire) and a genuine overflow past `MAX_SUBS` returns `error.TooManySubscribers` (from `Signal.subscribe`, `bindOptional` and every `bindX`), never silently dropped. So a View can be
  torn down cleanly: unbind its controls before its memory goes away, and the VM's signals no longer
  hold dangling `*Control`. **Invariant still recommended:** the VM outlives the View (the View stores
  `*VM`); with explicit `unbind`, a View *can* now die before its VM.
- **`init` runs once per (View, VM)** — idempotent `subscribe` makes a stray re-wire harmless rather than
  duplicating, but a clean teardown (`unbind`) before re-init is the intended path.
- **Swap is now mechanically supported.** A View is interchangeable by its `root() *Control` (and
  `View(comptime VM: type)` is comptime monomorphization, not a runtime interface). A live in-place swap
  is: `unbind` the old View's controls (drop its subscriptions), rewrite the parent's child slice to the
  new View's `root()`, `init` the new View in place, and `sched.invalidateAll()`. The reactivity layer
  no longer dangles (the prior blocker). A `View.deinit` that walks its controls calling `unbind` is the
  natural convenience to add when the first real swap consumer lands.

## Host-testing a View (a real strength)

A View is headlessly testable with no terminal, because the control tree *is* the semantic tree: build
the View at a fixed address, drive a command (`vm.increment()`), and assert via either path —
`semanticView` into a `SemanticText` sink (roles/state/actions, as the projection tests do), or
`measure`+`render` into a `Surface` and check cells. The same recipe an agent would use to drive it.

## Mechanical constraints (Zig specifics)

- **Wire once, in place** — a View owns controls holding pointers to each other + `self.vm`, so it must
  not move after `init`; construct at the final address (hence `init(self: *View, vm)` over a
  value-returning constructor). Assign every control field *before* building any panel that references
  it (the example's order is load-bearing; `undefined` defeats Zig's set-before-use check).
- **Composition is transitive** — a parent `init`s each child sub-view **in place**
  (`self.child.init(&vm.child)`), never as a local copied into a field (that move dangles the child's
  internal self-pointers).
- **Static vs dynamic** — fixed controls = fields, no allocation; a dynamic/list View owns an arena, and
  its `init` then becomes fallible (`init(...) !void`).
- **Panel arrange contract** — a panel arranges EVERY child on every arrange. A child with no room left (past the
  panel's end, a `Grid` placement outside its tracks, a `UniformGrid` child with no cell, a `WrapPanel` line past the
  height) gets an empty rect at the panel's edge, never last frame's rect, so it neither paints nor hit-tests outside
  the panel. `UniformGrid` desires the largest child's outer size per cell times the count (WPF), not the offered
  space; `Canvas` desires only its children's bounding box. `Grid.init` and a C `prism_grid_new` refuse more than
  `MAX_GRID_TRACKS` tracks or a `placement` that is not parallel to `children` (`error.TooManyTracks` /
  `error.PlacementMismatch`, `PRISM_ERR_ARG`). `ToolBar.spacing` is in abstract units like `StackPanel.spacing`.

## Relationship to the rest

- **Semantic/cap projection** — a View's subtree carries roles/state/`{verb,cap}` actions, so it's a
  unit of capability surface; its VM is the model an agent drives by verb (`invokeAction`). "Swap the
  View" and "drive the View by an agent" are the same tree (and the same headless test recipe above).
- **Render projections** — Views are projection-agnostic (they build a `Control` tree), so they render
  to any present path (cell/framebuffer/native) unchanged.

## Open questions / sequencing

(Command→VM ergonomics, signal teardown, and the list allocator — the doc's original open questions —
are resolved and stated as built where they belong above: "Bindings + commands", "Lifecycle, ownership,
and the limits of 'swap'", and the "services bundle" note; `CHANGELOG.md` 2026-06-19 has the
landed record.)

- **Still open:** reusable generic Views — `View(comptime VM: type)` + a duck-typed VM interface for
  library-provided Views (a generic `Form`, a richer `List(comptime T)` with a per-item row factory), vs
  always app-authored.
- **Sequencing** — the View *pattern* is landed and proven (the `-Dlive` demo is built as a
  `DashboardView`/`DashboardVM`, no `g_*` globals). The first real Enix consumer is **progman**
  (`user/win/progman/`): `ProgmanVM` + `LaunchPaneView`/`ProcessesPaneView`, retained trees, commands via
  `Control.ctx` — the reference for breaking an app's grown subtree out into a View. Remaining: a
  `View.deinit`/swap convenience and the generic-View shape, each when a consumer forces it.
- **`TableView` control columns (a `DataGridViewButtonColumn` equivalent)** — `[candidate]`, forced by its
  first consumer: progman's Processes tab (Enix's `render-mode.md` Arc 1), where each running-
  window row needs interactive focus/close/force affordances, not just text. `TableView` v1 cells are
  caller-supplied **strings** (it mirrors `SysListView32` report mode — which itself has no native button
  cells). This adds a **control column**: a `Column` may declare its cells as an interactive control (a
  `Button`) carrying a **per-row** `Action`, rather than text. The cells participate in `childrenFn` (so
  hit-testing + `pointerDown` reach the button's cap-checked `.invoke`), in the cell cursor (Left/Right to
  the column + Enter activates), in native paint (a real beveled button in the grid cell — the embedded
  `Button` already paints natively, so no new paint mechanism), and in the semantic projection (the cell
  becomes an actionable `field`/`button` child, not chrome). This is the **per-cell `field` children**
  follow-on the v1 `TableView` doc flagged, now built rather than deferred. Scope: a button/control column,
  not a full WPF cell-template — enough for actionable rows, faithful to what `DataGridView` offers over
  raw `ListView`. Rows stay caller-owned + arena-backed; the per-row action handler rides `Control.ctx`
  (the opaque-context command path above), so it reaches the owning View/app without `@fieldParentPtr`.
  A control column crosses the C ABI as construction data keyed by (row, column), reporting through one
  per-control callback — `c-abi.md` §4b owns that shape and its rationale. One invariant the control
  column makes load-bearing: `row_cursor` is a DISPLAY position, so every consumer that reaches a cell by it
  (`refreshCellFocus`, the Enter handler, the cell-mode arrange) maps through `sortedRow` — a consumer
  that skips the mapping lights one record's cell and fires another's under an active sort. The two index
  spaces are distinct opaque types, `DisplayRow` and `DataRow` (the `NsRoot` precedent,
  Enix's vms-without-the-vm.md), with `sortedRow` the one conversion, so skipping it is a compile error rather
  than a comment disagreement; the first thing the types caught was an app-side consumer (progman's
  Processes-tab quick-verbs) reading the cursor as a record index.

## Red-team record (2026-06-19)

Adversarial review (full findings folded above). The three biggest corrections:

1. **Swap was promised but unbacked (blocker).** `Signal` is append-only, `MAX_SUBS=8`, no unsubscribe
   (signal.zig) — swapping/destroying a View dangles its subscriptions. Swap is now scoped to
   VM-coupled / whole-window, with `unsubscribe` named as the prerequisite for in-place sub-view swap.
2. **"Ambient rides the seams" was false per-subtree, and VM-only prop-drills.** `glyphs` is a global,
   `LayoutContext` is root-set; the prop-drilling cost is now stated, and the **allocator** is promoted
   out of the deferred bundle (lists need it now).
3. **Command recovery isn't uniform/general.** It reaches only the immediately-enclosing struct (nested →
   wrong VM), is field-name-UB-on-typo, and **Checkbox uses `on_change`, not actions** — all now
   documented, strengthening the case for a future opaque-context handler.

Preserved as correct: receive-a-typed-VM over ambient DataContext (the only closure-free option, keeps
data flow explicit); View = struct owning controls, `init` in place, no move (the discipline existing
controls already follow); the two-hop recovery being genuinely closure-free for the direct-field case;
the semantic-surface unification (swap = semantic swap = agent-drivable = headlessly testable); and the
sequencing (pattern first as convention, demo as the proving consumer, defer the rest).
