# prism Views — cohesive, separately-authored UI units

`[exploration]` — how a chunk of UI becomes a reusable unit written in its own file, bound to a typed
view-model. Decision record, not a commitment. Companion to `../../../docs/design/semantic-ui.md` (the
thesis) and `rendering-projections.md`. Red-teamed 2026-06-19 (record at the end); the body is the
post-red-team version.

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
    pub fn increment(self: *CounterVM) void {  // double-buffer (the demo's g_count_buf, relocated here)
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

    pub fn init(self: *CounterView, vm: *CounterVM) void { // run ONCE, in place — never moved after
        self.vm = vm;
        self.value = prism.TextBlock.init("");
        self.value.bindText(&vm.text);          // typed binding to the VM's signal
        self.inc = prism.Button.init("+", &.{.{ .verb = .invoke, .handler = onInc }}); // comptime slice!
        self.panel = prism.StackPanel.init(&.{ &self.inc.control, &self.value.control }); // built last
    }
    pub fn root(self: *CounterView) *prism.Control { return &self.panel.control; }

    fn onInc(c: *prism.Control) void {          // command: recover the View, reach its VM — no closure
        const btn: *prism.Button = @fieldParentPtr("control", c);
        const self: *CounterView = @fieldParentPtr("inc", btn); // ⚠ immediately-enclosing struct only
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
- **Recovery reaches the immediately-enclosing struct only.** `@fieldParentPtr("inc", btn)` works because
  `inc` is a *direct field* of `CounterView`. If the button lived in a sub-view (`self.toolbar.inc`),
  the recovery yields a `*Toolbar`, not the `*CounterView` — so a command always targets the VM of the
  struct that directly owns the control. Cross-level commands need an explicit VM→VM reference (a child
  VM holding `*ParentVM`). The field-name string is also unchecked: rename the field, miss the string,
  and you get UB, not a compile error. This is the real motivation for a future opaque-context handler
  (below), not a cosmetic nit.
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

- `prism.glyphs.mode` is a **process global** — there is NO per-View/per-subtree glyph override today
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

- **No unsubscribe.** `Signal.subscribe` only ever appends into a fixed `subs[MAX_SUBS=8]`
  (signal.zig); there is no removal. So a control bound via `bindText` stays subscribed for the signal's
  life. **Consequence:** the VM must outlive the View, and the View's controls must outlive the VM's
  signals — i.e. **VM and View live and die together.** State this as the invariant.
- **`init` runs exactly once per (View, VM).** Re-running it re-subscribes every binding (a second entry
  per control), double-invalidating and, past 8 subscribers, **silently dropping** new subscriptions.
  Re-init/"refresh" is unsupported.
- **"Swappable" is therefore qualified.** A View is interchangeable *at compose time* by its
  `root() *Control` (and `View(comptime VM: type)` makes a *reusable* View — that's comptime
  monomorphization, not a runtime interface). But a **live runtime swap** is NOT just repointing
  `root()`: you'd have to rewrite the parent's `children` slice (often a comptime literal), re-`init` the
  new View, re-subscribe its controls, and **tear down the old View's still-live signal subscriptions**
  — which the reactivity layer can't do (no unsubscribe → dangling `*Control` → use-after-free on the
  next `set`). So realistic swap today = **swap the View together with its VM** (the dead controls'
  signals die with their VM), or **whole-window** swap (the WM hot-swap, which replaces a window + its
  own surface — a different problem from swapping a sub-view inside a live parent). A true in-place
  sub-view swap **earns an `unsubscribe` on `Signal`** first (a core change: stable removal from the
  fixed array, or a different sub structure).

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

## Relationship to the rest

- **Semantic/cap projection** — a View's subtree carries roles/state/`{verb,cap}` actions, so it's a
  unit of capability surface; its VM is the model an agent drives by verb (`invokeAction`). "Swap the
  View" and "drive the View by an agent" are the same tree (and the same headless test recipe above).
- **Render projections** — Views are projection-agnostic (they build a `Control` tree), so they render
  to any present path (cell/framebuffer/native) unchanged.

## Open questions / sequencing

1. **Command→VM ergonomics** — keep two-hop `@fieldParentPtr` (immediately-enclosing only, field-name
   coupled), or evolve `Action.handler` to `fn(*Control, *anyopaque)` carrying a context set at wire
   time? The nested-control and field-rename hazards make this more warranted than the draft implied —
   but it touches the core action model, so earn it with the second painful case.
- **Signal teardown** — add `unsubscribe` (and a non-silent `MAX_SUBS`) before any true in-place View
  swap; until then, View lifetime is VM-coupled.
- **The list allocator** is the near-term service (decoupled from the speculative router/bus).
- **Sequencing** — land the View *pattern* (struct + stored VM + `root()` + recovery) as a documented
  convention (no library change), and **prove it by refactoring the demo onto it** (relocating the `g_*`
  state into a VM). Defer the bundle, the action-handler change, and `unsubscribe` until a consumer
  forces them.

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
