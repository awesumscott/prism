# prism rendering projections — cell, self-pixel, native-widget

`[exploration]` — captures the design space for how prism's one retained tree reaches a screen, and what
each path costs. Decision record, not a commitment. Companion to the toolkit thesis in
`../../../docs/design/semantic-ui.md`. Red-teamed 2026-06-19 (record at the end); the body below is the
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
  — both via `Theme.bevelCell`. `bevel()`'s light/dark is RESERVED for the §2 self-rendered pixel projection
  (real beveled edges; VB-for-DOS drop-shadows a later nicety), so it stays defined but cell-unused.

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

### 2. Self-rendered pixel — proportional native widgets (COMMITTED 2026-06-26 — see "The native-widget arc" below)
prism rasterizes **proportional** text and draws frames as strokes (beveled/etched, gradients, focus rings)
into a pixel target — buttons/textboxes/frames that look like native USER32/AppKit widgets, **drawn by
prism** (Enix has no OS widgets to host; that is Projection 3, irrelevant here). prism owns the look,
identical across OSes. Cost is threefold: (a) a font rasterization + shaping (+ eventually bidi) stack —
**now present** (`prism.ttf` runtime rasterizer + glyph atlas, landed 2026-06); (b) `Surface`/`Cell` is a
character grid — there is no pixel target type, and the render vtable is `render(*const Control, *Surface)`
with `Surface` concrete, so this needs a `RenderTarget` abstraction (cell + pixel impls) **or a second
`paint(*Painter)` vtable method, and a second render body per control** (you can't rasterize a `Border`
from its cluster output); (c) a frame clock for animation (the scheduler is pull-once-on-dirty with no time
source) — needed only for *animated* affordances (hover/press transitions), not static widgets.

This projection was gated on "a consumer that actually needs proportional text." **That gate is now met**
(2026-06-26): the requirement is a graphical native-widget look for the Enix WM, and the costly prereqs
have since landed — the `LayoutContext` measure-pivot (§"The pivot") and the TTF stack. It is therefore
**committed** as a slice arc (below), with a hard constraint from the requestor: **the cell projection
stays a first-class option** — a control renders as *either* a native widget *or* the cell representation,
chosen per program and/or per theme.

### 3. Native widgets — USER32 / AppKit / GTK (EXPLORATION; a separate framework)
Project the tree onto native OS widgets; the **OS paints**. prism's `Control` is the logical/view-model
element, the native HWND is the view. This reuses prism's **layout arithmetic** and **semantic/cap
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
  `WM_SETFOCUS`/`IsDialogMessage` traversal. Two focus authorities must be reconciled.
- **Measure must sometimes *defer*, not compute.** A native button sizes itself (`BCM_GETIDEALSIZE`),
  which needs the live HWND — platform state a control must not hold. So native sizing is a
  **backend-owned preferred-size pass keyed by control identity**, *not* the pure text-metric below.
- **No z-order / clipping / scrolling / hit-testing / DPI** in prism today; native brings all of them
  with its own rules. Coverage gaps: `Border`-as-frame, panels (pure layout), custom widgets → owner-draw
  or container HWNDs. Per-toolkit (USER32/AppKit/GTK share little). **Irrelevant to Enix.**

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
4. **Proportional self-pixel** — **COMMITTED 2026-06-26** (gate met; the font stack + LayoutContext landed).
   See "The native-widget arc" below for the dual-mode design and slice ladder.
5. **Native widgets (OS-hosted, Projection 3)** is a per-toolkit side-arc (native look on Win/mac/Linux),
   off the Enix path — pursue if a native desktop app becomes a goal, budgeted as its own framework. NOT
   what §4 builds: on Enix prism *draws* the widgets (Projection 2), it does not host OS widgets.

## The native-widget arc — Projection 2, dual-mode (committed 2026-06-26)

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

**Backend selection — theme-default + program-override.** A `Theme` carries *both* cell tokens (palette,
the one-color bevel `Theme.bevelCell`) *and* native-widget metrics (the lit/shadow `Theme.bevel(elevation)`
already RESERVED here for exactly this, plus border/corner/padding widths + a font style). The active
**render backend** (cell-rasterize vs native-paint) is a per-surface choice: a theme implies a default
("terminal" vs "native" theme), and a program may override it (a graphical app forcing native regardless of
the system theme). No conflict — the theme supplies colors/metrics for *whichever* backend runs; selection
is orthogonal. Per-surface, never global (multi-window mixed-mode must work — the purity rule).

**Foundations already in place** (why this is buildable now, not a from-scratch engine): the `LayoutContext`
measure-pivot is built (per-projection metrics threaded, not global); `prism.ttf` gives proportional
rasterization + a glyph atlas; `render/pixel_surface.zig` + `CellAdapter` give the pixel target + the cell
fallback; `Theme.bevel(elevation)` already returns pixel lit/shadow edges. The arc is *wiring + per-control
paint bodies + a theme metrics extension*, not a new rendering stack.

**Costs / deferred:** a **frame clock** (Projection-2 cost c) is needed only for *animated* affordances
(hover/press/focus transitions) — static native widgets work without it, so it is a late slice. **Mouse
input** is a hard prereq for *interactive* native widgets (they are mouse-first) — that is the existing
click→invoke wiring (`hit_test.zig` library-half done; the Enix-wiring half is tracked separately) — a
parallel dependency of the interactive demo, not of the render slices themselves. **Maintenance**: this is
a third live render path (cell-terminal, cell-framebuffer, native-pixel) — the cell-fallback keeps the
test surface bounded (an unported control needs no native test), but each ported control carries a golden
pixel-buffer test.

**Open question — the arrange-unit contract for a REAL mixed tree** (pick-up trigger: S10, the first
real native-container-over-cell-child scene). The mixed-subtree recursion (`paintNode`) is correct *given
consistent rects*: a native node interprets `control.rect` as raw pixels; a cell node's region is rasterized
by `CellAdapter.flushRegion`, which maps that pixel rect back to the cell grid the cell `render` wrote into.
For those two to agree, a cell child's pixel rect must land on cell boundaries matching where its cell
`render` placed its glyphs. With a single arrange pass that holds only if the arrange unit makes cell
positions cell-aligned in pixels — i.e. arrange on the **pixel** `LayoutContext` (a Border inset = one glyph
× one line = `cell_w × line_height`), so the child lands at pixel `(8,8) = cell (1,1)`, AND the cell tree is
rendered into the adapter from that *same* arrange. The container paint bodies (S6) and the recursion are
ready; what S10 must establish is that the scene arranges the whole tree once on the pixel context (not the
cell context) before the up-front `render(&adapter.surface)` + `paintControl`, so the cell-render cell coords
and the native pixel rects coincide. (The stub host-tests pin the recursion by constructing rects that
already satisfy this; the real-control end-to-end proof is S10's.)

The slice ladder lives in the tracker (the native-widget render arc); this section is the *why*.

## Known omissions (called out so they're not surprises)

- **No pointer input at all** — no hit-testing, `Rect`-contains, hover, capture, or mouse. Both pixel and
  native are mouse-first; this is a whole missing input axis (today: keyboard tab via `FocusRing` only).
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
