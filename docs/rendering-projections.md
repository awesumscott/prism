# prism rendering projections — cell, self-pixel, native-widget

`[built]` — how prism's one retained tree reaches a screen: cell/terminal, cell-on-framebuffer, and the
native-widget dual-mode arc (Projection 2) are shipped; native OS-hosted widgets (Projection 3) are built
for win32 (`src/backends/win32.zig` — USER32/comctl32; AppKit/GTK unexplored), with the remaining
control-mapping gaps tracked under Enix arc 01KW18; the native projection's overlay contract (§3a) is
`[candidate]`. Companion to the toolkit thesis in
`../../../docs/design/subsystems/semantic-ui.md`. Red-teamed 2026-06-19 (record at the end); the body below is the
post-red-team version.

## Thesis recap

prism is **one retained, declarative `Control` tree** with projections per node: a *render* projection
and a capability-shaped *semantic* projection. Layout, reactivity (`Signal`), and the semantic/cap face
are platform-free. This doc scopes the *render* projection — there is more than one, and they diverge
more than first appears.

## What actually generalizes across projections (and what doesn't)

It's tempting to say "the layout algebra is unit-agnostic; only text measurement is unit-specific." That
is **false as stated**, and the correction drives the rest of this doc. What's true:

- **The layout *combinators* are unit-polymorphic** — `StackPanel` summing heights / taking max width,
  `Grid` resolving fixed/auto/star, all work in any consistent integer unit (`stack_panel.zig`,
  `grid.zig`). This part genuinely ports.
- **Everything that produces a number for them is cell-shaped today:** leaf text width
  (`displayWidth` → columns), the implicit per-line `height = 1` (`text_block.zig`), decorator insets
  (`Border` `+2` / inset `1`), control chrome (`Button` `"[ ]"`+4, `checkbox.zig`'s `max(on,off)` column
  count), the whole **glyph tier** (`ascii7/cp437/unicode` → characters), and — crucially — **app-authored
  `Track.fixed` cell counts** (e.g. `.{ .fixed = 16 }` in app source). Plus two policies: measure-time
  clamping (`@min(w, avail.w)`) and saturating u16 math, both cell habits. And `Cell`/`Color` are a
  character grid + 9-value palette by construction.
- **Per-edge bevel *shading* is a pixel affordance, not a cell one** [ruled 2026-06-21] — `Theme.bevel(elevation)`
  returns distinct lit/shadow colors for a raised/recessed edge, but on the cell/ASCII projection a two-tone
  frame (a `[`/`]` in different colors, or a top/left-lit vs bottom/right-shadowed box) only ever reads as a
  bug — and a `bevel_dark == bg` theme makes the shadow edge *vanish* (the invisible trailing `]` on a black
  background). So the cell projection ignores elevation and inks bevel chrome in **one** color: frame controls
  (`Border`/`GroupBox`/`Card`) in the `border` token, bracket controls (`Button`/`Checkbox`) in `bevel_light`
  — both via `Theme.bevelCell`. The two-tone lit/shadow form is the §2 self-rendered pixel projection's (real
  beveled edges, via the calculated-offset bevel below; VB-for-DOS drop-shadows a later nicety) — cell-unused.

So "make layout unit-polymorphic" is not one injected function — it's re-sourcing **every baked spacing
constant and the per-line height from a metric**, deciding what `Track.fixed`'s *unit* is (it lives in app
code, out of any seam's reach), and accepting the glyph tier is **cell-only and does not port**.

## The render projections

### 1. Cell → terminal (BUILT)
Controls paint grapheme-cluster cells into a `Surface`; the ANSI-diff compositor presents to a terminal.
prism owns rendering. Unit = character cells. The library today.

### 1b. Cell → framebuffer / VGA (PARTLY BUILT — the cheap Enix path)
Same cell `Surface`, presented to memory instead of a terminal: the CP437 VGA-text encoder
(`render/vga_text.zig`, host-tested) already does this for text-mode; a **bitmap-font framebuffer
presenter** is the small remaining piece (draw each cell's glyph from a fixed font into a pixel buffer).
This reuses the *entire* existing render path — no proportional metrics, no shaping, no font stack — and
**serves Enix's console now**. It is the cheapest way to put prism on a framebuffer and the reason
proportional self-pixel (below) is not on the Enix critical path.

### 2. Self-rendered pixel — native widgets (BUILT — see "The native-widget arc" below)
prism rasterizes text and draws frames as strokes (beveled/etched, gradients, focus rings)
into a pixel target — buttons/textboxes/frames that look like native USER32/AppKit widgets, **drawn by
prism** (Enix has no OS widgets to host; that is Projection 3, irrelevant here). prism owns the look,
identical across OSes. Cost is threefold: (a) a font stack — two coexisting paths: a **fixed bitmap font**
(the 8×16 `BitmapFont`, legible in beveled rows) and, opt-in per surface, a **proportional TTF path** — a
runtime TrueType rasterizer + glyph-atlas seam (`render/ttf.zig` + `render/glyph_atlas.zig`,
`atlasLayoutContext`/`drawTextAtlas`) fed by an embedded `prism.ttf` (`render/font.zig`) and threaded into
the present path via the optional `PixelSurface.atlas` (null → bitmap; set → proportional, kerned, variable
advance). Antialiased-blend niceties + shaping (eventually bidi) are the remaining convergence tail (see the
font note below); (b) `Surface`/`Cell` is a
character grid — there is no pixel target type, and the render vtable is `render(*const Control, *Surface)`
with `Surface` concrete, so this needs a `RenderTarget` abstraction (cell + pixel impls) **or a second
`paint(*Painter)` vtable method, and a second render body per control** (you can't rasterize a `Border`
from its cluster output); (c) a frame clock for animation (the scheduler is pull-once-on-dirty with no time
source) — needed only for *animated* affordances (hover/press transitions), not static widgets.

This projection was gated on "a consumer that actually needs a graphical native-widget look" — the Enix
WM — and on the costly pivot prereq, the `LayoutContext` measure-pivot (§"The pivot"). With those in place
it is built as the native-widget arc (below), under a hard constraint from the requestor: **the cell
projection stays a first-class option** — a control renders as *either* a native widget *or* the cell
representation, chosen per program and/or per theme. (Text renders through either the bitmap font or, opt-in
per surface, the proportional TTF path — see the font note below.)

### 3. Native widgets — USER32 / AppKit / GTK (BUILT for win32; a separate framework)
Project the tree onto native OS widgets; the **OS paints**. prism's `Control` is the logical/view-model
element, the native HWND is the view. The win32 host exists: `src/backends/win32.zig` + `win32_theme.zig`,
the per-control `widget` vtable slot (`control.zig` — distinct from Projection 2's `paint`), the leaf
controls mapped onto real HWND classes (button/edit/tree/table/tab/toolbar/rebar/…), the
`win32_window`/`win32_gallery` examples, gated by the `x86_64-windows-gnu` cross-build. A control that
is composite, transparent, or layout-only returns no `widget` **by design** — the unmapped set is a
property of the control's role, not a backlog; read the per-control `widget` slot for the current truth.
A composite with `owner_draw = true` appears as its cell render DIB-blitted into a pixel child window,
with sub-cell click hit-testing — and, since the commlink win face (2026-08-13), with **keyboard**: the
top-level window routes WM_CHAR (+ arrow VKs, mapped to the `enix_term.Key` codes) through an app-installed
`FocusRing` (`Window.setFocusRing`) — the terminal loop's exact dispatch, so a Repl/Console composite is
typeable natively. Native child widgets hold their own OS keyboard focus and never bubble WM_CHAR to the
top level, so the two focus authorities partition rather than fight. `Window.on_tick` (fired from the sync
timer before the dirty-control push) is the native analog of `prism_terminal`'s `RunOptions.on_tick` — the
periodic app pump a networked program needs; `runApp` forwards both focus and tick into the `native` arm.
Still not run on a REAL Windows session, so the struct-layout guess-list stays unverified — the
cross-build proves ABI/link correctness only, never that a widget renders or behaves.
AppKit/GTK remain unexplored. The analysis below is the timeless why-it's-a-separate-framework record. This reuses prism's **layout arithmetic** and **semantic/cap
model** — and almost nothing else. It is honest to call it *a separate per-toolkit host*, not a backend.

What it reuses + supplies (the genuine value — these are what raw USER32 *lacks*):
- **Layout** — Win32 has no layout manager; you `SetWindowPos` children in absolute pixels. prism's
  Measure/Arrange is exactly that missing piece.
- **Reactivity** — `Signal` → push to the HWND (`SetWindowText`, `BM_SETCHECK`).
- **Semantic/cap face** — `invokeAction(verb)` maps cleanly to UIA `InvokePattern`/`TogglePattern` (the
  strongest native binding). Caveat: UIA wants a *retained provider object per element* answering
  navigation/property queries, and a richer `ControlType` vocabulary than prism's 8 `Role`s — so it's a
  real bridge to write, not a free derive.

What it **discards** (why it's a third framework, not cheap reuse):
- **The event loop inverts.** `runLive` owns a poll loop; Win32 owns the message pump (`GetMessage`/
  `DispatchMessage`) and paints on `WM_PAINT` asynchronously. The scheduler, the front/back `Surface`
  swap + ANSI diff, and `runLive` itself are all **dead** here — Windows' own `InvalidateRect` replaces
  the dirty-flag model.
- **Focus conflicts.** prism's `FocusRing` owns tab order + `focused` state; Win32 has its own
  `WM_SETFOCUS`/`IsDialogMessage` traversal. Two focus authorities must be reconciled — the current
  reconciliation is a partition: native children keep OS focus/traversal; the top-level window's
  keyboard routes through the app's `FocusRing` to cell-composites (see §3's owner-draw note).
- **Measure must sometimes *defer*, not compute.** A native button sizes itself (`BCM_GETIDEALSIZE`),
  which needs the live HWND — platform state a control must not hold. So native sizing is a
  **backend-owned preferred-size pass keyed by control identity**, *not* the pure text-metric below.
- **No z-order / clipping / scrolling / hit-testing / DPI** in prism today; native brings all of them
  with its own rules. Coverage gaps: `Border`-as-frame, panels (pure layout), custom widgets → owner-draw
  or container HWNDs. Per-toolkit (USER32/AppKit/GTK share little). **Irrelevant to Enix.**

### 3a. The overlay layer under the native projection

`[candidate]` — promotes to the doc's `[built]` when the reconcile lands (01M28MT3F) and runs on a real
Windows session.

**Problem.** `OverlayLayer` (`render/overlay.zig`) is the tree's model of what floats above it. The cell
projections composite it (the headless cell seam and both terminal loops — `c-abi.md` §9a/§9b — and the
host-embed PIXEL seam, through `OverlayLayer.paintPixels`, §9c). The native
projection cannot: its floating surfaces are OS objects (a menu, an owned popup window), not pixels in the
main surface. So what a pushed entry means there — and how its keys, dismissal, focus and semantic face
behave — needs its own answer. Without one, a pushed entry is invisible under a native run, and a Repl
with the popup seam wired routes every key to a completion popup nobody can see.

**Forces.**
- One tree, many projections: every projection shows the same open-state. Pushing into the overlay
  (directly, via `prism_contextmenu_open`, or a Repl's Tab) is the only way a C ABI program opens anything.
- The native premise (§3): the OS paints, and owns behavior where it has a primitive. A menu is
  `TrackPopupMenuEx` — the OS's modal loop, keyboard navigation and accessibility. A floating transient
  surface is an owned top-level `WS_POPUP`, z-ordered above its owner and free to extend past its client
  area. `MessageBox` → `MessageBoxW` is the standing precedent.
- The OS closes a native surface on its own (a click elsewhere, a menu cancel). In the cell projections only
  a model call closes an entry, so the native projection is the first where the VIEW originates a close.
- Open-state recorded beside the layer (a bool on the control) drifts from it on any close its owner did
  not initiate; `c-abi.md` §9b rules, for ContextMenu, that open-state is read from the overlay so a
  generic pop cannot desync it.
- Native mode has more than one coordinate space: the main tree arranges in window pixels (`layoutPx`), but
  an owner-draw composite's subtree lays out in island-local cells at (0,0), while the composite's own rect
  stays its slot in window pixels. `win32_coords.zig` names each space in the types, so a point in one
  cannot reach a hit test in another. A control inside a composite that anchors an entry to its own rect —
  the Repl — yields a rect in island cells.
- Native has no host-testable gate beyond the cross-build, so logic that can live in model code should.

**Chosen shape: the native host reconciles the overlay into owned native surfaces, one per entry, each
realized by the richest native primitive for its kind — and the overlay stays the one source of open-state
in both directions.**

1. **The layer drives; the view follows.** `runNative` takes `Options.overlay` as the terminal arms do. The
   window reconciles its surfaces against the layer where it already folds model → view (`sync`, after a
   routed key and on the tick), gated on the layer's change generation read through its own last-seen
   value (`OverlayLayer.changedSince`), as each cell projection reads it. Push opens a surface;
   `pop`/`remove`/`clear` closes it. There is no second opening API: the controls keep no open flag
   (open-state is membership, the Invariants), the window's `show*`/`hide*` become the reconcile's private
   realization steps, and a Zig native host opens a
   popup the way every projection does — by pushing it.
2. **Realization by kind** (the entry's `widget` tag), the main tree's own rule — a mapped control gets its
   OS primitive, anything else its cell render in an owner-draw surface:
   - `.context_menu` → `TrackPopupMenuEx`, the whole `sub_items` cascade as one OS object (the existing
     eager-attenuation build). Highlight and submenu expansion become OS-owned view state, as a native
     EDIT's caret already is. A cascade child the model opens above a natively projected root
     (`open_submenu` from a tick, an agent's verb) is subsumed into the root's OS object, never a second
     surface; the projection recognizes it by lineage recorded at open, never by stack position.
   - `.completion_list` → the shell hosting a native LISTBOX, **non-activating**; it mirrors `selected` on
     sync, and a pointer choice runs the control's own accept.
   - `.tooltip` → the shared tracking tooltip, non-activating.
   - `.flyout_popup` and every other control → the shell, the entry realized into it by the main tree's
     realize rule (native HWNDs for mapped leaves, an owner-draw DIB for composites).
3. **Keys: activation follows the model's key authority.** Every projection's rule: the topmost entry with a
   wired `on_key` owns the keyboard (`OverlayLayer.keyOwner`); an entry without one is key-transparent —
   keys pass through it to that owner, or, when no entry owns them, reach the main tree's `FocusRing`,
   whose owner may drive the popup through its own API (Repl → CompletionPopup). The
   native projection realizes that rule rather than replacing it: the top-level key path (`routeKey`)
   offers the key owner's `on_key` first, as `prism_tree_key` and `terminal.zig` do; a key-transparent
   entry's surface never takes activation; a surface holding native focus targets (a realized EDIT, a
   button) activates, the OS's focus being the key authority inside it (§3's partition), and routes its own
   WM_CHAR for owner-draw content to the entry's `on_key`; an OS menu owns the keyboard for its modal
   lifetime, topmost by construction.
4. **Dismissal runs through the model, both ways.** A model close ends the surface (`EndMenu` for an open OS
   menu; the shell hides, kept for reuse). A view-originated close — a menu cancel or choice, a shell losing
   activation, Escape in an activating shell — is a `layer.remove(entry)`; the view never hides a surface
   whose entry stays in the layer. A menu choice first runs the chosen row's action through the existing
   fail-closed recheck of its attenuated cap. A backend never re-implements a control's model step: a
   backend-side accept that fires `on_accept` itself, or a dismiss that hides the control without leaving
   the layer, is exactly how model and view drift. A bare `remove` is a whole close only because open-state
   is overlay membership for every consumer (Invariants; 01M28TBWV).
5. **Modal entry is posted, never nested.** `TrackPopupMenuEx` runs its own message loop. The reconcile marks
   the entry projected and posts itself a message, so the menu opens from the top of the loop — never inside
   the handler or C callback whose mutation asked for it — and a timer `sync` re-entered during the menu's
   loop finds the entry already projected.
6. **Placement.** An entry's rect is in the native layout's unit (client pixels), mapped to screen; a native
   surface may extend past the owner's client area, a top-level popup's affordance the cell projections
   lack. An entry anchored inside an owner-draw composite is in that island's cell space, so an `Entry` names
   the control whose layout space its rect is in — its `anchor` (null = the root's), the same field the
   semantic face gates on (`semantic-ui.md` "What floats above the tree"): every push derives its rect from
   its anchor's rect, or from a root-space point with no anchor, so one field answers both — and the native projection alone
   composes island → owner-draw HWND → screen from the island's HWND, the one place that knows where the
   island sits on screen (the composite's rect is relative to whatever HWND hosts it: the window, a
   scroll host, a popup shell). The cell projections have one space and
   ignore the reference. The OS menu places itself from the anchor point. The menu grays rows against the
   same human-input `CapSet` every other native input path uses, so no row is enabled that a button holding
   the same cap would refuse.
7. **The semantic face is model-derived, so projection-invariant.** The semantic walk reads the model, never a
   render: an open entry projects the same under every projection (`semantic-ui.md` "What floats above the
   tree"), and the native one adds or removes nothing. OS accessibility of the native surfaces — the menu
   and the LISTBOX are readable by the platform's AT; an owner-draw surface is opaque, as owner-draw
   composites already are — is the platform's parallel face, not a substitute. The face reads a menu's
   highlight and its open cascade from the model, so where the OS owns them (item 2) the reconcile folds
   them back: the OS menu's highlighted row into the model's highlight, a submenu the OS opens into a model
   child — or the face shows a stale cursor and misses a cascade the human sees.

**Rejected.**
- **Composite the stack into one layered window over the client area** (`WS_EX_LAYERED`, the overlay's
  cell/pixel render blitted in). Steelman: one mechanism for every entry, pixels identical to the cell
  projections, the overlay's z-order/hit/key rulings carried over untranslated, keys never leaving the main
  window, and the logic in host-tested code — for a projection never run on real Windows. It loses on the
  projection's premise: an entry holding a Button renders as a cell imitation beside real buttons; the
  ContextMenu either gives up its OS menu (native look, OS keyboard behavior, the one popup the platform's
  AT can read) or keeps it and the design is not uniform; and a surface that must extend past the owner is
  an owned popup anyway. Its real merit — composite what has no native primitive — survives per entry:
  an unmapped entry is its owner-draw render in a shell.
- **Child (`WS_CHILD`) windows in the main client area.** No activation to manage, clipped like the cell
  area; but floating siblings over native children need clip-sibling discipline everywhere, cannot host an
  OS menu, and cannot leave the client area. The owned popup is Win32's own idiom for a transient surface.
- **Keep native popups host-imperative (`Window.show*`) and ignore the layer under `.native`.** The shape
  the win32 host was first built with, and the way Win32 programs are written — the host has the pointer
  events that open a menu. But a C ABI caller has no `Window`, an agent opening a menu by verb shows the
  human nothing, the Repl swallows keys for an unseen popup, and open-state lives in two places a
  view-side dismiss lets drift.
- **Refuse overlay pushes under `.native`** (`PRISM_ERR_UNSUPPORTED`). Honest, but the program then branches
  on its projection — the opposite of one tree, many projections.
- **An owner-drawn cell ContextMenu in a shell.** Every submenu an overlay entry and the highlight
  model-owned — parity bought with the native look, OS keyboard behavior and OS accessibility, for state the
  semantic face already reads from the model.
- **An activating CompletionPopup shell** (the shell as first built). It makes the LISTBOX a second key
  authority beside `Repl.onKey`, so Escape and Enter bypass the model — the message-pump Escape/Enter
  intercepts it needed are patches for exactly that.

**Invariants.**
- The overlay is the native projection's only source of open-state: each surface is exactly one entry (a
  subsumed cascade child its root's), and no surface outlives its entry.
- Every close, model- or view-originated, is a `remove`/`pop`/`clear`; open-state is overlay membership for
  every consumer, never a bool beside it.
- A native-originated action runs the control's own model step (accept, activate, the attenuated-cap
  recheck), never a backend copy of it.
- Key routing is one rule in every projection — the topmost entry with an `on_key`, else the `FocusRing`;
  native activation realizes it, never replaces it.
- A modal native primitive is entered from the top of the message loop, never nested in the mutation that
  requested it.
- Each entry's rect is in one named layout space; only the native projection composes island transforms.

## The pivot: a layout-context (the backend-parameterized Measure), done right

The decision that gates projections 1b/2/3 is **what produces layout numbers**. The right shape is a
**`LayoutContext` threaded through `measure`** (and through the spacing constants), not a global:

```
// passed into measure; carries the metric + the unit's spacing tokens
const LayoutContext = struct {
    textExtent: *const fn (str: []const u8, style: TextStyle, avail: Size) Size, // wrapping/ellipsis-aware
    lineHeight: *const fn (style: TextStyle) u16,
    inset:      *const fn (kind: InsetKind) Thickness, // border/padding/chrome in THIS unit
};
```

- **Cell** (default, in the library, pure): `textExtent` = `displayWidth`; `lineHeight` = 1; insets = the
  current cell constants. Every terminal **and the cell-on-framebuffer** backend reuses it unchanged —
  *this is the "most targets reuse one measurer" case.*
- **Self-pixel**: a font measurer (glyph advances, line height) — shared across hosted pixel targets.
- **Native (Win32)**: `textExtent` via `GetTextExtentPoint32`, **plus** the backend's separate
  preferred-size pass for self-sizing controls (see above) — *this is the "Windows uses the Win32 API one"
  case*, but note native needs both a metric **and** an identity-keyed deferral the function can't model.

**Built 2026-06-19 (v1).** The protocol change landed: `measure` now takes a `LayoutContext` by value
(`core/layout.zig`), threaded through every control to its children; `core.layout.cell` is the pure
default (`textWidth` = `displayWidth`, `line_height` = 1), so all behaviour is preserved exactly (52
tests unchanged). `TextBlock`/`Button`/`Checkbox` measure their text *and drawn chrome* via
`ctx.textWidth`; `Border` derives its frame inset from `ctx` (one glyph wide × one line tall) and stores
it for arrange. v1 carries just `textWidth` + `line_height`; the richer signature below (style + avail
for wrapping/ellipsis, explicit `inset`/`lineHeight` queries) is the tail, added when a pixel/native
context needs it.

Why threaded, not global (the `glyphs` precedent cuts the other way): a global mutable metric (like
`glyphs.mode`, a `pub var`) precludes **two projections / windows in one process** (multi-window, mixed
DPI), is non-re-entrant if a measure triggers a signal that triggers a measure, and makes layout tests
non-hermetic (the `glyphs` global already forces `defer mode = .auto` in tests). Threading it means
**changing the `measure` vtable signature** — cheap now at 6 controls, expensive after Enix multiplies
them, so this is the do-it-early call (`known-need-beats-speculation`). The `glyphs` tier is the
*precedent for backend injection*, but is itself a cell-only policy that does **not** carry to pixel/native.

`Track.fixed` is the seam's blind spot: it's an app literal. Lean toward authoring the whole tree in an
**abstract unit** (`.dip(n)`) that the context scales (×1 for cells, ×N for pixels), so one tree serves
all projections without per-projection app rewrites.

## Platform-free purity rule (non-negotiable)

The library core never gains a syscall or an HWND. All platform knowledge — detection, native widgets,
native metrics, the injected `LayoutContext` — lives in `backends/`, which may pattern-match the
(platform-free) control tree. A native backend knowing the control set is fine; a control knowing about
`BUTTON` is not.

## What each projection reuses

| | combinators | reactivity | semantic/cap | prism renders? | needs |
|---|---|---|---|---|---|
| **Cell / terminal** | ✓ | ✓ | ✓ | yes (cells) | — (shipped) |
| **Cell / framebuffer** | ✓ | ✓ | ✓ | yes (cells→bitmap) | a bitmap-font blit |
| **Self-pixel** | ✓ | ✓ | ✓ | yes (rasterized) | font/shaping stack + `RenderTarget` + 2nd render body/control + frame clock |
| **Native** | ✓ (drives `SetWindowPos`) | ✓ (Signal↔HWND) | ✓ (→ UIA, real bridge) | **no — OS paints** | a per-toolkit host: own pump, focus reconcile, preferred-size pass; discards scheduler/diff/FocusRing |

## Recommendation + sequencing

1. **Done:** cell/terminal + cross-platform terminal backends.
2. **Introduce the `LayoutContext` protocol change now**, with the cell context as the pure default —
   cheap at 6 controls, host-testable, and the pivot for everything else. As part of it, re-source the
   baked constants (Border inset, Button chrome, per-line height) from the context and decide
   `Track.fixed`'s unit (lean: abstract `.dip`).
3. **Cell-on-framebuffer** is the Enix console path — reuses the whole render path, no font stack. Do
   this for Enix rather than waiting on proportional pixels.
4. **Self-rendered pixel (native widgets)** — **BUILT** as the native-widget dual-mode arc (below): the
   `LayoutContext` measure-pivot, the per-control `paint` bodies, and the session-wide cell↔native switch
   (`../../../docs/design/subsystems/render-mode.md`). Text renders through the bitmap font by default or the
   proportional TTF path opt-in per surface (the font note below).
5. **Native widgets (OS-hosted, Projection 3)** is a per-toolkit side-arc (native look on Win/mac/Linux),
   off the Enix path — built for win32 as its own framework (§3); AppKit/GTK only if a native app on
   those platforms becomes a goal. NOT what §4 builds: on Enix prism *draws* the widgets
   (Projection 2), it does not host OS widgets.

## The native-widget arc — Projection 2, dual-mode (built)

The requirement: prism controls should render as **graphical native-looking widgets** (beveled buttons,
sunken textboxes, etched frames, proportional text — the USER32/AppKit *look*, drawn by prism), **with the
cell/terminal renderer remaining a first-class option** — a program may render as cell, as native, or have
both available, selected by program and/or theme. There is no good reason to forbid either selection axis,
so both are supported (the purity rule already forbids the global that would block per-window mixing).

**The seam — a second optional `paint` vtable, cell-fallback (the doc's option b).** Controls keep their
existing `render(*Surface)` (cells). A control *may* additionally implement `paint(*PixelPainter, Rect,
*const Theme)` to draw itself as a native widget. The pixel projection: if a control implements `paint`,
call it; otherwise fall back to the existing `CellAdapter` (cell→pixel font blit, the §1b path, already
built in `render/pixel_surface.zig`). This gives **incremental adoption** (port controls one at a time —
an unported control still renders, just cell-rasterized) and **inherent dual-mode** (the cell path is never
removed; it is the fallback *and* a deliberate aesthetic). Chosen over a `RenderTarget` abstraction
threaded through one render body because you cannot rasterize a `Border`/`Button` frame from its cell
output — native needs a *separate* paint body anyway, so a second vtable is the honest shape.

**Mixed-subtree dispatch — the recursion (`paintNode`).** A native container (Border/GroupBox/Card/
TabControl) paints its *frame* natively but must still show its *children* — which may each be native or
cell, independently. So the pixel dispatch is a **recursive tree walk**, not a flat root-only dispatch:
for each node, if it paints native, draw its frame clipped to its arranged pixel rect, then descend into
its children (each resolved native-or-cell afresh); if it's a cell node, rasterize its subtree through the
`CellAdapter`. Three invariants make the interleave correct: **clip nesting** — every node clips to its
ancestor chain's intersected rects (`clip ∩ node.rect`), so a child can never paint outside its parent;
**no double-flush** — a cell region is rasterized by exactly the *topmost* cell node covering it (an
`ancestor_flushed` flag threads "my cells were already flushed", and a cell node so-marked skips its flush
but still recurses, so a *native descendant under a cell parent* can overpaint its pixels — native > cell >
native composites); **dual-mode** — backend selection is per-*surface* (the policy resolves the same for
every node), so a force-cell / cell-theme surface never enters the recursion at all: the root takes the
single whole-surface `CellAdapter.flush()`, byte-identical to the legacy flat path. A cell subtree under a
native parent is rasterized by `CellAdapter.flushRegion(pixelRect)`: the caller renders the whole cell tree
into the adapter's cell surface up front (unchanged contract), and the dispatcher flushes only the cells
covering that node's arranged pixel rect (snapped *outward* to cell boundaries — the adapter is a cell grid,
so a cell child of a native frame must be arranged in the frame's interior, inset off the frame's own
pixels, exactly as the cell `render` already insets it).

**The outward snap chooses which cells to CONSULT; `region` bounds the PIXELS written.** These are two
different rectangles and conflating them breaks the clip-nesting invariant above from underneath. A region
whose height is not a whole multiple of `line_height` covers a partial final cell row: that row must be
consulted (its top rows are genuinely inside the region) but painted only as far as the region reaches.
Painting the cell in full writes up to `cell − 1` pixels outside the node — over whatever the paint order
put there, with no clip to stop it, because `glyphDraw` writes straight into the pixel buffer and is bounded
by the SURFACE, not by the node. The same applies at the top/left edge, where `floor` can start a cell above
the region; there the glyph belongs to a cell whose origin is outside the region, so only its in-region
background may be painted, never the glyph. Metal-found on the 1000HA 2026-08-25 (01M0WYPJQ): progman's
TabControl fill region (h=548, cell 16) spilled `16 − (548 mod 16) = 12` rows onto the bottom-docked
`StatusBar`, erasing the bar's own frame edges and the top of every glyph — "Tab: switch" read
"lab. switch" for as long as that chrome had existed. Nothing in the layout was wrong: measure, arrange,
the paint rect and `inner` all agreed; the pixels were simply repainted afterwards by a sibling that had
been asked to paint a smaller area than it did.

**The content-owning paint leaf (`VTable.paints_subtree`).** A container whose *content* is its rows —
`List`, `TableView` — paints the whole control itself (frame, header, every data row/cell) inside its one
native `paintFn`. For those, the `paintNode` walk **must NOT recurse into the children**, or every row
renders **twice** (once by the container's paintFn, once by the per-child descent) — the doubled-list
hazard. So a node that `paintsNative()` *and* `paintsSubtree()` is a **paint leaf**: `paintNode` paints it
and returns without descending. This is the structural distinction between a *layout* container (frame +
independently-painted children — recurse) and a *content* container (the rows ARE the control — don't
recurse); the flag, not the control type, draws the line, so the walk stays type-agnostic.

**Backend selection — theme-default + program-override.** A `Theme` carries *both* cell tokens (palette,
the one-color bevel `Theme.bevelCell`) *and* native-widget metrics (the bevel edges — see the
calculated-offset bevel below — plus the `PixelMetrics` border/corner/padding widths + a font style). The active
**render backend** (cell-rasterize vs native-paint) is a per-surface choice: a theme implies a default
("terminal" vs "native" theme), and a program may override it (a graphical app forcing native regardless of
the system theme). No conflict — the theme supplies colors/metrics for *whichever* backend runs; selection
is orthogonal. Per-surface, never global (multi-window mixed-mode must work — the purity rule).

**Foundations in place** (why this is buildable, not a from-scratch engine): the `LayoutContext`
measure-pivot is built (per-projection metrics threaded, not global); `render/pixel_surface.zig` +
`CellAdapter` give the pixel target + the cell fallback; `Theme.bevel(elevation)` returns pixel lit/shadow
edges. Text renders through the fixed bitmap font by default, with the proportional TTF/atlas path
available opt-in per surface (embedded `prism.ttf` + `PixelSurface.atlas` → `drawTextAtlas` — see the font
note). The arc was *wiring + per-control paint bodies + a theme metrics extension*, not a new rendering
stack.

**Costs / deferred:** a **frame clock** (Projection-2 cost c) is needed only for *animated* affordances
(hover/press/focus transitions) — static native widgets work without it, so it is a late slice. **Mouse
input** is a hard prereq for *interactive* native widgets (they are mouse-first) — that is the existing
click→invoke wiring (`hit_test.zig` library-half done; the Enix-wiring half is tracked separately) — a
parallel dependency of the interactive demo, not of the render slices themselves. **Maintenance**: this is
a third live render path (cell-terminal, cell-framebuffer, native-pixel) — the cell-fallback keeps the
test surface bounded (an unported control needs no native test), but each ported control carries a golden
pixel-buffer test. **A BEHAVIOR change to a multi-projection control must land — and be TESTED — on
every face it has** (`renderFn`, `paintFn`, the native widget arm): the 2026-08-14 `follow_tail` fix
went to the cell render with a cell test while the consumer's live face was the windowed-PIXEL
`paintFn`, so the fix "passed" and the shipped face stayed broken. The test the gap needed is cheap
and generic — paint the same content under both behavior stances and assert the outputs DIFFER.

**The arrange-unit contract (the mixed-tree invariant).** The mixed-subtree recursion (`paintNode`) is
correct *only given consistent rects*: a native node interprets `control.rect` as raw pixels; a cell node's
region is rasterized by `CellAdapter.flushRegion`, which maps that pixel rect back to the cell grid the cell
`render` wrote into. For those two to agree, a cell child's pixel rect must land on cell boundaries matching
where its cell `render` placed its glyphs. The settled contract: **arrange the whole tree once on the
matching `LayoutContext` for the active mode** — the pixel context in native mode (a Border inset = one glyph
× one line = `cell_w × line_height`, so a child lands at pixel `(8,8) = cell (1,1)`), the cell context in
cell mode — and render the cell tree into the adapter from that *same* arrange. A **single pixel arrange that
serves both a real cell leaf's `render` AND the native `paintSurface` recursion is impossible** — the same
`rect` cannot be cell coords for one and pixel coords for the other. So the resolution is two-pronged: make
every interactive leaf `native_paint` (the recursion paints them in pixels; no leaf participates as a cell
node — the only paintless node left, a layout-only `StackPanel`, contributes only harmless `fillBackground`
blanks), and for the dual-mode toggle **re-arrange on the matching context per mode**, lifting the harness
cell-coord click back into the active unit (`×cell_w` in native, identity in cell). Cell mode then stays
byte-identical to the legacy `CellAdapter` flush. Host-pinned by the S10 byte-identity tests in
`src/render/pixel_surface.zig`.

The slice ladder lives in the tracker (the native-widget render arc); this section is the *why*.

### The native-paint mechanisms — why each has the shape it does

These are the durable shapes the realized native projection settled on; the *why* outlives the build.

- **The calculated-offset bevel (`shade` + `bevelPairPx`).** A bevel needs a lit edge and a shadow edge. A
  theme could name *both* — but two independent color tokens drift (a theme author can pick a "shadow" that
  isn't actually darker than the lit edge, and a bevel that doesn't get darker toward the shadow reads as a
  bug). So a theme names **only the lit edge** and the shadow is **derived**: `PixelPainter.bevelPairPx`
  resolves the lit color (e.g. `bevel_light`) and computes the shadow as `shade(light, bevel_shadow_pct)` (a
  fixed proportional darken). One degree of freedom, not two — the shadow is *always* a correct offset of
  the lit edge, so a bevel reads as a bevel against **any** background (the hacker theme can set
  `bevel_light = green` and the derived darker-green shadow still reads correctly). This is the pixel
  counterpart to the cell projection's one-color `Theme.bevelCell` (cell can't show two tones; pixel derives
  the second from the first).
- **The `PixelMetrics`-aware native measure (`layoutContextNative` / `nativeControlH`).** A native control's
  height is not its text's line-height — it is the text **plus** the bevel walls and control padding. So the
  native measure pivot threads `PixelMetrics` (bevel width, control padding, box sizes) into the
  `LayoutContext` (`layoutContextNative`), and a control sizes itself bevel-inclusive via the shared
  `LayoutContext.nativeControlH` formula. *Why this matters:* a measure that returned only the text height
  would arrange controls too short, so the painted beveled box would overflow its arranged rect — overlapping
  neighbours and breaking hit-testing. Measuring the chrome the paint body draws keeps the arranged rect ==
  the painted rect (so a Processes-tab button hit-tests where it looks).
- **The native-paint primitive toolkit (`pixel_surface`).** Every native `paintFn` is built from a small
  shared vocabulary rather than open-coding pixel math per control: `beginPaint` (resolve painter + clip +
  bevel-aware geometry, returning null when paint is disengaged — the single early-out that makes a
  paint-disabled surface a no-op), `sunkenField`/the bevel helpers (the recessed/raised well), `ink`/`fill`
  (resolve a theme color token to an `Rgba` for stroke vs area), `rowText` (a baseline-placed text row), and
  `centerOffset` (center content within a span). DRY by construction: a bevel/color/centering fix lands once
  in the toolkit, not in N hand-rolled paint bodies, and every control's native look stays consistent.
- **Native scroll / virtualization at cell-parity.** A native `List`/`TableView` paintFn honors the same
  `scroll_top` + cursor-follow the cell renderer uses, and **virtualizes** — it paints only the rows in the
  viewport (from `scroll_top`, minus a small overscan, stopping past the visible band), not the whole model.
  Keeping the native scroll math at *parity* with the cell path (same first-visible/cursor-follow rule) is
  what lets cell and native modes stay interchangeable views of one scrolled model — the mode switch never
  changes *which* rows you see, only how they're drawn.
- **The pixel scroll-origin primitive (`PixelSurface.origin_y`).** A `ScrollViewer` renders its child into a
  private scratch surface and blits the viewport window; the cell path bands that scratch to the *viewport*
  height (not the child's) via `core.Surface.origin_y` so a 100 000-row child costs `viewport_h` rows, not
  `child_h`. The pixel path needs the same memory bound (a pixel scratch is `4 × line_height ×` heavier per
  row), so `PixelSurface` carries an `origin_y`: a write to absolute pixel row `y` folds to buffer row
  `y − origin_y`, rows outside `[origin_y, origin_y + height)` clipped — the pixel twin of the cell primitive,
  honored uniformly by `put`/`get`/`fillRect`/`blit`/the text seam AND by `CellAdapter.flushRegion` (so a
  mixed cell/native child bands correctly). **Why the origin is cell-aligned, not the raw scroll offset:** a
  cell is indivisible, so the cell-adapter buffer can only fold on whole-cell boundaries; the origin is
  therefore snapped down to the nearest line (`⌊scroll_y / line_h⌋ · line_h`), the scratch is sized to
  `viewport_h + line_h` (one extra line of overhang), and the *sub-cell remainder* is applied as the blit
  read-offset. That is what makes a native scroll a **sub-cell pixel** translate (smooth, not row-quantized)
  while keeping the scratch viewport-bounded — the cell path can only ever scroll by whole rows; the pixel
  path gets true pixel-granular origin for free from the same banded scratch.

### Proportional text — the TTF convergence (the two coexisting font paths)

The native projection carries **two font paths**, chosen per surface: a **fixed bitmap font** (the 8×16
`BitmapFont`, the default — legible in beveled rows) and a **proportional TTF path**. Why two, not a
replacement: the bitmap path is allocation-free and freestanding-trivial (it stays first-class for a bare
console), while the proportional path is what reaches the true USER32/AppKit *look*. The seam that keeps
them from forking control code: a control's paint body only ever calls the generic `PixelSurface.drawTextPixel`
(via `PixelPainter.drawText`); that one function branches on the surface's optional `atlas` — `null` → the
fixed-cell `FontMetrics.glyphDraw` bitmap path (byte-identical to before), set → the proportional
`drawTextAtlas` (variable advance + baked kern + AA coverage). So proportional is a per-surface toggle, not a
control rewrite, and multi-window mixed-mode stays possible (per-surface, never global — the purity rule).

The measure side matches via `atlasLayoutContext(atlas, …)` (the atlas's advances + line-height), so a tree
arranged for a proportional surface and one drawn on it agree. The atlas is **codepoint-keyed and
self-contained** — it retains no `TtfFont` — so kerning is baked at build time into a codepoint-pair table
(`GlyphAtlas.kern_pairs`), not looked up live; a font with no `kern` table bakes zero pairs and the path
collapses to pure proportional advance. The default asset is the embedded `prism.ttf` (`render/font.zig`),
with `AtlasCache` memoizing one baked atlas per pixel size (LRU-bounded).

*Remaining tail:* the Enix-side adoption that *selects* the proportional backend per surface/theme
(prismdemo/compositor) is separate tracker work; richer AA compositing, complex-script shaping, and bidi are
the deeper convergence follow-ons (a codepoint-keyed atlas + baked pair-kern does not shape). The threading,
the embedded asset, and kerned proportional advance are built (CHANGELOG 2026-07-03).

## Known omissions (called out so they're not surprises)

- **Pointer input: the POSITIONAL half exists, the STATEFUL half does not.** `input/hit_test.zig` has
  `Rect`-contains, last-painted-wins hit-testing, cap-checked click routing (`pointerDown` →
  `invokeAction`) and hover (`pointerMove`, which moves the `hovered` flag and reports the transition);
  `render/overlay.zig` extends both over the z-stack, and the C ABI hands a host both halves
  (`prism_tree_pointer` / `prism_tree_pointer_move`, `c-abi.md` §9c/§9d). What is still absent is
  everything that needs to REMEMBER a pointer between events: capture/drag, a wheel/scroll event, and
  enter/leave beyond the single `hovered` bit.
- **No time source** — the scheduler is pull-once-on-dirty; animation/blink/transitions need a frame clock.
- **Multi-window / multi-surface** — the stack assumes one root/`Surface`; Enix display-server + "agents
  own windows" is inherently multi-window, which a global metric/policy would block (→ thread, don't
  globalize).
- **RTL/bidi** — `drawText` is strictly L-to-R; cell can punt, proportional "real GUI" cannot.
- **Color/theme model** — `Color` is a 9-value palette; pixel/native want truecolor / OS theme colors.
- **Three+ divergent render paths cost maintenance + test surface** — weigh before committing each.

## Red-team record (2026-06-19)

Adversarial review (full findings folded above). Verdict: the original draft was **directionally right on
timing and purity but overstated reuse**. The three biggest corrections, now applied:

1. **"Only leaf text measurement is unit-specific" was false** — unit assumptions live in decorators,
   control chrome, the implicit per-line height, the glyph tier, *and app-authored `Track.fixed`*; the
   work is re-sourcing all of them, not injecting one `textExtent`.
2. **Native is a separate per-toolkit framework**, not "WPF made literal with cheap reuse" — it discards
   the scheduler, render/`Surface`/diff path, `FocusRing`, and loop ownership; native controls self-size
   (a pure metric can't model it). Re-rated from "comparable/less code."
3. **Cell-on-framebuffer was missing and is the cheaper Enix path**; proportional self-pixel is
   speculative until a consumer needs it (it alone forces the font stack + a second render body/control).

Preserved as correct: the platform-free purity rule; the honest native cost list; the *narrow*
combinator unit-polymorphism; invoke-by-verb → UIA as the strongest native binding; and designing the
metric seam early — corrected from "one pure function" to "a `LayoutContext` protocol change," which is
the form of the backend-parameterized Measure worth committing to.
