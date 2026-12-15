# prism focus model — focus is a TWO-FACTOR fact

`[built]` — the projection gate (§The gate), the tree-local-bit-leaves-`State` split (§"The tree-local
bit leaves the wire `State`"), and the visual consumption point's own dedicated paired test have all
landed in `prism`, with their paired host-unit tests (`zig build test` + the
`-Dtarget=x86_64-windows-gnu` cross-build; tracker 01KZTV1BY closed the last of these, 2026-08-15).
Companion to `rendering-projections.md` (the render projections that consume the second factor) and
Enix's `semantic-ui.md` (the Enix-side thesis that owns the `State` vocabulary
and the cross-process publish seam).

## The problem

A control's `focused` field (`Control.focused`, `core/control.zig`) answers **"am I my tree's focus
target?"** — a purely tree-local
question, and the only one prism could ever answer on its own. A consumer of the *published* semantic
tree (a screen reader, an embedding host, an automation agent) is asking a different question:
**"is the user's keyboard on this control right now?"** Those differ by one factor prism does not
own — whether the window/surface presenting the tree currently holds keyboard focus.

Nothing in the library carried that factor, so every emitted `focused` bit was the tree-local answer
wearing the cross-process name. A tree presented in a background window asserted a lit control to
anyone reading it. That is not a cosmetic defect: the semantic projection is a **trust surface**
(Enix's `semantic-ui.md`), and a tree that lies about where the keyboard is, is a tree that lies.

The same second factor is wanted by the render projections. A background window painting a lit cursor
is wrong for the same reason and by the same bit.

## The shape

**One bit, two consumption points, ZERO stored copies.**

- `Control.focused` keeps its tree-local meaning, unchanged and window-independent. Every existing
  writer (`FocusRing`, `TableView`'s row/column cursor, `Repl`/`SplitView`-style ad-hoc focus) stays
  correct as written. No control opts in to anything.
- `Control.on_focus(gained)` is the one optional notification: `FocusRing` calls it on a real change of
  `focused` (init, `replace`, `move`, `focus`, `unlight`, `relight`), after the flag is written. A control with
  focus-relative state uses it (a TimePicker starts each visit on its hour field; a PropertyGrid commits an
  edit in progress when focus leaves). A writer outside the ring does not call it.
- The window-level factor **enters the library as an application-set value, never as an import.**
  prism has no window manager and must never acquire one; the embedding application is the only
  thing that knows, and it says so at each consumption point.
- The **conjunction is computed where the fact leaves the tree**, not stored back into it.

### The gate (the semantic consumption point)

`semanticView` gains a per-call view context, the sibling of the `caps` it already takes:

```zig
pub const ViewCtx = struct {
    caps: CapSet = .{},
    /// Does the surface/window presenting this tree currently hold the keyboard? A standalone
    /// terminal or win32 program that IS the focus owner passes `true`; a windowed client passes
    /// its window manager's live answer. NO DEFAULT — every call site states it.
    host_focused: bool,
    /// What floats above the root (null = nothing can) — "The forest" below. NO DEFAULT either.
    overlay: ?*const OverlayLayer,
};
pub fn semanticView(node: *const Control, view: ViewCtx, sink: anytype) void
```

and the walk's adapter emits the conjunction:

```zig
.focused = n.focused and view.host_focused
```

(extended over the forest by `key_target` — "The forest" below). That one line is the whole gate. It sits in `semantic/projection.zig`'s single `projectWalk` adapter —
the one walk every sink rides (`SemanticWire`, `A11yReader`, `SemanticText`, and any sink not yet
written). **A control cannot honour it and cannot forget it, because a control never participates in
it.** A new focusable control written by an author who has never read this document is correct.

`host_focused` carries **no default** on purpose: an omitted field is a compile error at every call
site, so a new publisher cannot inherit the bug by silence. This is the forgettability axis the ruling
is optimised for — the alternative shapes below all fail on it.

`caps` keeps its default because a defaulted `caps` fails CLOSED (an unstated cap set sees less);
a defaulted `host_focused` would fail OPEN (an unstated window state over-claims focus). Defaults are
allowed exactly where forgetting is safe.

### The forest (what floats above the tree)

The semantic face includes the tree's open overlay entries (Enix's `semantic-ui.md`
"What floats above the tree"), so a tree has several sub-roots — the base, then each entry — but one
keyboard route: the key owner (`OverlayLayer.keyOwner`, the topmost entry that `takesKeys()`) when there is
one, else the base's `FocusRing`. A control is its tree's focus target only inside the sub-root the keys
are routed to, so the tree-local half is computed over the forest and the gate reads

```zig
.focused = n.focused and key_target and view.host_focused
```

`key_target` is true for every node of the key-routed sub-root and false elsewhere, derived by the walk
from the layer at projection time and never stored — the `host_focused` discipline, applied to the
tree's own second route. It is still a two-factor fact: the layer is the tree's model, owned inside
prism; only the window's keyboard is outside it. Consequences:

- While a menu owns the keys, the base's ring target projects unfocused, and it projects focused again the
  moment the entry leaves the layer. Nothing was written into the tree, so there is no edge to miss.
- An entry that does not own the keys projects no focus: a key-transparent tooltip or completion popup,
  and a cascade parent under its open child.
- Inside the key owner, `Control.focused` means what it means in the base — the entry's own cursor. A
  ContextMenu's highlighted row is that cursor (the `TableView` cell precedent; a menu the pointer opened has none highlighted, so none is focused), and it also carries
  `selected`: the row stays the menu's current row while the keyboard is elsewhere (a parent under its
  child, a background window), a window-independent fact like any selection.
- The key owner is read from the ONE function routing reads (`keyOwner`), so the projected focus cannot
  disagree with where a key actually goes.

A focus move inside the tree (the ring moved) or a host focus loss also ends the IME composition drawn in the control
that had focus: a move commits the composition's text into that control first (as a committed `text` would) and asks
the host to discard the IME's copy (`PixelSession.takeCompositionCancel`); a host focus loss only clears the drawing,
because the platform's commit arrives before the loss.

### The visual consumption point

The cell render body already receives a `*Surface`, and `Surface.theme` is the established precedent:
a **per-window policy field on the object every render already holds**, threaded with zero vtable
churn (`core/surface.zig`). `host_focused` joins it there, and its pixel twin joins `PixelSurface`
(which `PixelPainter` wraps). A focus-cue ink site reads the conjunction, not the raw bit.

Two consumption points, two per-call context objects, both owned by the presenting harness. Neither
can go stale, because neither is a copy: each is read from the live source at the moment it is used.

### The tree-local bit leaves the wire `State` (ruled 2026-08-13, LANDED)

The conjunction above closes forgettability on the **semantic** side — a control never participates in
the walk's `and`, so it cannot forget it. Left open on the **visual** side: the tree-local input used to
be a field on the wire-facing `State` (`control.zig`), so a focus-cue ink site could read *that raw bit*
by habit and paint a lit cue in a background window (`host_focused = false` but the stored bit `true`),
and a new control could re-introduce the write-back the conjunction was meant to retire.

**Landed shape:** `control.zig` now declares TWO types where there was one. `TreeState` (`Control.sem_state`'s
type) carries `disabled`/`checked`/`selected`/`hovered` — no `focused` field at all, so `sem_state.focused
= x` and a paint site reading `sem_state.focused` are both compile errors, unrepresentable rather than
merely wrong. The tree-local INPUT moved to a sibling field, `Control.focused: bool`, written by
`FocusRing`/`TableView`'s cursor/an app's ad-hoc focus exactly as before (just not through `sem_state`).
`State` (the WIRE/PROJECTED type — `Event.state` in `wire_sink.zig`, what `SemanticText`/`A11yReader`/
`SemanticWire`/`RemotePane`'s reconstruction all still see) is BYTE-LAYOUT-UNCHANGED, keeping `focused`
as a field: the two consumption points (`semantic/projection.zig`'s `Adapter.open`, the visual ink
sites) synthesize a fresh `State` value with `.focused = n.focused and host_focused` at emission time —
never read back from a stored `Control` field. This makes `State`'s SOURCE asymmetric — `Control`
stores `selected`/`checked`/`hovered` directly but derives `focused` fresh every emission — and the
asymmetry is the type telling the truth: `focused` is the only flag with a factor **outside** the tree
(a background window's list still genuinely *has* a selected row and can be hovered without focus). No
wire-layout change resulted (`stateByte`/`stateFromByte`/`SemVerb`/`MAX_VERBS` all untouched — confirmed
at landing: `SemVerb`/`MAX_VERBS` derive from the unrelated `Verb` enum's cardinality, never from
`State`), so `prism`'s existing sinks and the `RemotePane` reconstruction needed no changes at
the type level — only the ~130 `prism/src` and ~34 Enix call sites that touched the STORED
tree-local bit, all compiler-named, all revisited.
`State` later grew to embed the stored `TreeState` whole (`State{ .focused, .tree }`, 01M970B9J): a flag added to
`TreeState` reaches every sink, and `stateByte` (which names the five it encodes) is guarded at compile time.

This landed **together with** Enix's `semantic-ui.md`'s decoupled-publish ruling: that publish computes
`focused` at the projection walk (never written back), which *is* the derive-only half of this split —
one coherent change across the two repos (tracker 01KZTV4VN/01KZTTZMA/01KZVFJHY).

## Why not the alternatives

**A per-`Control` field set by a tree walk** (`Control.host_focused` + a `setHostFocused(root, b)`
recursion) is the shape the house idiom suggests — it is exactly what the since-deleted
`setNativePaintAll` was. It is rejected because it makes a **stale copy per node**, and that function's
failure mode is the proof: a paint-capable node left false rendered a blank hole. That is survivable for a mode flip run ONCE at init and never
changed. Window focus changes at runtime, and an application that rebuilds a subtree between two focus
edges re-seeds the new nodes at the field's default — over-claiming focus for exactly the subtree that
just changed. The one application with the live bug (Enix's `progman`) rebuilds its process pane on
every running-set change. A shape whose failure mode is "correct except in the app that motivated it"
is not a shape.

**A render-time parameter** threaded into `render`/`paint` is rejected twice over: it changes the
vtable for every control in the library to fix a *visual* problem the `Surface` field already fixes
with no signature at all — and it does not address the semantic half **at all**, because the
projection walk does not go through `render`. It answers the wrong question.

**A state-set-time mirror** — the shape prism ships today via `FocusRing.unlight()`/`relight()`, driven
from the application's focus-lost callback — is rejected on a code trace, not a preference. It writes
the conjunction *into* `sem_state.focused` on the focus edge, and anything that recomputes that field
afterwards silently wins. `TableView` used to recompute it **inside `renderFn` and `paintFn`**
(`cell.sem_state.focused = sel and (ci == self.col_cursor)`, set on every cell every frame so no cell
is left stale). So in a host whose frame is *focus-edge → render → publish*, the clear is issued, the
render overwrites it, and the publish ships `true` — in the same wake, every wake. The gate and the
recompute race; the recompute always wins. **This is the mechanical reason the gate belongs at
consumption time and not at state-set time**, and it generalises: any per-frame-recomputed state
defeats any edge-written mask over it.

(`sem_state` has since dropped its `focused` field entirely (§"The tree-local bit leaves the wire
`State`"), so the quoted write no longer compiles as shown; the illustration is the historical trace.
The `Control.focused` grid-cursor bit it motivated has ALSO since moved: Enix's `progman` (01KZX0GNF)
put semantic publish on `App.on_input_settled`, BEFORE render, which exposed the identical one-wake-
stale race for THIS bit — `renderFn`/`paintFn` were still its sole writer, computed one consumer too
late for the earlier one. Tracker 01M0DSSXS relocated the write to a cursor-move-time
`refreshCellFocus` (`table_view.zig`), called from `refreshItemState`/`onKeystroke`. This is not a reversion
to a state-set-time mask: `row_cursor`/`col_cursor` are the bit's own sole source of truth, and
render/paint no longer write the field at all — one writer, at the fact's real origin, every consumer
reading it fresh regardless of which runs first. (Cursor-move is not the ONLY edge that can change
WHICH cell those cursors name, though — 01M0F4DCZ found `clickHeader`'s sort-permutation rebuild
changes the mapping `refreshCellFocus` reads (`sortedRow(row_cursor)`) without moving the cursors
themselves, so it recomputes at that edge too. The one-writer invariant survives: `refreshCellFocus`
is still the only place the bit is set, just called from a second edge.) The antipattern this section
rejects is a mask racing an INDEPENDENT recompute; here the competing recompute was deleted, not
out-raced.)

`FocusRing.replace(items)` re-points an existing ring at a new list in one step: the current target loses the cue and item 0 gains it, so reused controls never end with two lit (`init` alone lights item 0 and clears nothing; the C ABI's `prism_tree_set_focus` uses `replace`). Shift+Tab is always the ring's, on both key channels: the translated `FocusRing.handleKey` never offers it to a `wants_tab` control, and the edge path no longer does either (Tab itself is offered to a `wants_tab` control on both).

Moving between controls is Tab and Shift+Tab only (owner decision 2026-12-14, 01M9VBGEE). `FocusRing.handleArrow` offers an arrow to the focused control and never moves the ring: the control's answer is the claim, a text control keeps Left/Right (Up/Down too when `text_multiline`), and a declined arrow is not consumed, so the host may use it (`routeLoopKey` answers `LoopKey.declined`; the web host's `translated` answers `declined` and the page leaves the key's default alone; `prism_tree_key` answers 0). A radio group is one Tab stop: the ring skips every member of a group (`VTable.radioGroup`, a RadioButton's shared signal) but the checked one, or the first when none is checked; an arrow on a radio moves to the previous or next enabled radio of its group, wrapping, and selects it through `VTable.radioSelect` (the radio's own cap-checked toggle with its `invoke_caps`, not a synthetic Enter; the input layer names no concrete control). A disabled radio is never the group's stop.

An access key (`Control.mnemonics`, an Alt chord with a letter or digit) is the one other thing that moves focus between controls besides Tab. It moves it through `FocusRing.focus` (the router's `Host.focus` default), never by writing `focused`, so the cue transfer and `on_focus` run as for Tab; a control the ring does not hold cannot take it (a caption's `.focus_next` skips to the first control after it that the ring does, and when that control belongs to a group it focuses the group's stop (`stopOf`: the checked radio, not the first), without selecting, as Tab would). `LoopKey.declined` is the one "nobody consumed this, the host may use it" answer: an arrow nobody keeps and an access-key chord no mnemonic claims both answer it (there is no separate `passed`; the two cases have the same meaning for every host).

A toolbar is a roving-focus group (`VTable.roving`, set on the container, 01M9VBD6K): the ring finds the container through a member's `Control.parent` (wired by `measure`) and makes its children one Tab stop, the last-focused one (the ring records each landing through the hook; the first eligible child before any). Left/Right move to the previous or next eligible child, wrapping, and Home/End to the first or last, without activating; Up/Down are declined. Eligible means it takes keys and is not disabled. The children, not the container, are ring members, so a click focuses the child directly and the child draws its own cue.

Both group kinds run one resolver in `focus.zig`: a member answers its group key, how the group picks its stop (checked / last-focused), its axes (radios both, toolbar horizontal), whether a move selects, whether Home/End apply, and whether it is eligible; `isTabStop`, `move` and `handleArrow` read only that. `FocusRing.isTabStop(i)` is public so a host mirroring the ring (the web projection) reads the same answer Tab uses.

A radio group's name is the name of the container that holds it. `FocusRing.groupHost(key)` finds it: the lowest common ancestor of the group's ring members (a lone member's parent), then up from there the first node with a non-empty projected name (`semanticName` else `name`, `&`-stripped when marked). That node is the host iff it is a plain grouping (role `.group`, no actions, not a disclosure, not roving, no native mapping but a GroupBox's) and exclusive (every ring member beneath it is a member of this group); otherwise the group has no host. A GroupBox framing one group is its host with nothing for the author to write; a GroupBox that also holds other focusable controls is a named group around them, and the radios need their own named container. `radioPosition(i)` answers a radio's 1-based place among the members sharing its key, in ring order with disabled members counted, and the set size, wherever the members sit in the tree. `stopOf(c)` answers the member of `c`'s group that `isTabStop` accepts (`c` when ungrouped; null when `c` is not in the ring or the group has no eligible member).

`unlight`/`relight` are not deleted — they keep their original, still-correct purpose (clearing and
re-asserting the cue across a rebuild that re-initialises controls). What ends is their use as a
*window-focus mirror*: under this ruling an application does not mirror window focus into its tree at
all. It answers the question at the two points the question is asked.

## Invariants + implications

- **`Control.focused` is tree-local, always.** Storing a window-level fact in it is the defect this
  document exists to close; a mask written back into the tree re-creates it — and since 2026-08-13 it
  cannot even be attempted through `sem_state` (that type has no `focused` field to write).
- **The emitted `State.focused` is the conjunction** — tree-local focus, in the sub-root the keys are
  routed to, in a window that holds the keyboard. A consumer reading the wire may take it at face value:
  a `true` means the keyboard is there.
- **A tree with no window is `host_focused = true`.** A standalone terminal or native-widget program
  IS the focus owner; the library's own examples and tests say so explicitly rather than by default.
- **The gate is a mask, never a filter.** A background window still publishes its whole tree — same
  nodes, same verbs, same ids. Only the `focused` bit differs. Focus is not a redaction predicate
  (that is `observe_cap`'s job), and conflating them would make a background window's tree
  unaddressable.
- **The library guarantees the bit at the moment of projection, not afterwards.** What happens to a
  published snapshot after the publishing application stops publishing is the embedding platform's
  problem, and the platform must state its own bound (Enix does, in `semantic-ui.md`).
- **The visual half is per-ink-site — the ruling's one SURVIVING soft edge.** A control that inks a
  focus cue must read the conjunction (`c.focusLit(s.host_focused)`); the semantic half needs no such
  discipline (the walk adapter is the one mandatory chokepoint every sink rides). 2026-08-13 closed the
  *stored-bit* half of this hole — `sem_state` (the type `Control` actually stores) has no `focused`
  field, so a paint site can no longer read a WIRE-shaped raw bit by habit — but `Control.focused`
  itself (the tree-local base field) is an ordinary public field, and a new ink site can still write
  `if (c.focused)` alone, forgetting `and s.host_focused`, and compile clean. That residual is a
  cosmetic defect (a lit cue in a background window), never a lying tree — the semantic wire, the trust
  surface, cannot lie either way.

## Test obligation

**LANDED** (`src/controls/table_view.zig`, `src/semantic/projection.zig`) —
paired positive and negative, at the library gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu`
cross-build), against a tree whose focus state is **recomputed through the control's real mechanism**,
not hand-set once — a fixture that only ever *sets* the bit cannot catch the write-back race that
motivated the ruling. As of 01M0DSSXS that mechanism is a `TableView` cursor-move (`refreshCellFocus`),
not render — the gate test runs NO render pass at all, proving the bit is correct independent of which
consumer runs first this wake (previously it was `renderFn`/`paintFn` themselves, before that same
relocation moved them out of the write path):

- `host_focused = false` ⇒ no emitted event carries `state.focused` (the negative).
- `host_focused = true` ⇒ exactly one does, and it is the cursor cell (the paired positive, without
  which "no focused node ever" would pass a negative-only assertion).
- Revert-proof, empirically confirmed at landing: deleting `and view.host_focused` from the Adapter
  makes both legs below fail (the negative leg finds the cursor cell focused despite `host_focused =
  false`).

A second pair over a `FocusRing`-lit `Button` (`projection.zig`) proves the gate is control-agnostic
rather than `TableView`-special.

The forest's own obligation lives beside them in `projection.zig` ("forest: …"): the ring-lit base
projects focused with nothing floating, unfocused while a ContextMenu owns the keys (its cursor row
focused instead), and focused again after the menu's own Escape closes it; a background window focuses
nothing while the `keys` layer still names the owner; a key-transparent entry pushed over the menu
changes neither the focus nor the routing; a cascade parent keeps its row `selected` but not `focused`.
Empirically red against the pre-change walk (root only, base always the key target).

**LANDED** (tracker 01KZTV1BY, 2026-08-15): the visual half's OWN pair, `src/controls/button.zig` —
one over the cell `Surface` (the same focused `Button` tree, rendered into two `Surface`s differing
only in `host_focused`; the cue-bearing cell DIFFERS between the two, and the `host_focused=false`
cell matches, byte-for-byte, a THIRD render whose control was never focused at all — proof the cue is
genuinely absent, not merely recolored) and one over `PixelSurface` (same shape, over `paintFn`'s focus
ring, comparing whole pixel buffers rather than scanning for one ring pixel). Both revert-proof,
empirically confirmed at landing: deleting either ink site's `and s.host_focused` /
`and painter.ps.host_focused` fails its respective test.
