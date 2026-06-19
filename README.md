# prism

A capability-shaped UI tree in Zig — **one retained declarative tree, three projections per node**: a
*render* projection (cells for a terminal / framebuffer-text, or pixels for a GUI compositor) and a
capability-gated *semantic* projection (role / state / `{verb, cap}` actions). The same tree drives a
GUI, shell TUI programs, accessibility, and agent control — without scraping. A WPF/MVVM × SpectreConsole
mash-up, but the semantic face is first-class and the actions are capabilities.

Design + rationale: `../../docs/design/semantic-ui.md` + `docs/` (the projection + Views notes); backlog
in `docs/TODO.md`. Lives in `annex/` (Enix's home for standalone in-between projects); built standalone
first, to be adopted into Enix as the GUI + automation-tree foundation (display-server DM4).

## Source layout

`src/prism.zig` is a thin **barrel** that re-exports the flat public API. The library is organized by
subsystem, one directory each, so it grows control-by-control. Dependencies point inward — every
subsystem imports `core/`, never the barrel back — and each directory has a sub-barrel (`<dir>.zig`);
tests live beside the code they cover.

```
core/         geometry · cell (Color/Cell) · surface · control (protocol + semantic face) · buf · glyphs (tier policy)
reactivity/   signal — explicit-deps Signal(T)
text/         unicode — grapheme segmentation + display width (regen via tools/gen-unicode.py) · cp437 (VGA-text encoding)
render/       draw (paint) · compositor (ANSI diff) · vga_text (CP437 text-mode) · framebuffer (cell→pixels)
controls/     text_block · button · checkbox · list  the widgets (list = dynamic, arena-built)…
  panels/       stack_panel · grid                 …layout containers
  decorators/   border                             …single-child wrappers
input/        focus — FocusRing + routed input
scheduling/   scheduler — the dirty-flag frame scheduler
semantic/     projection (semanticView · invokeAction) · text_sink (SemanticText)
backends/     terminal — the `prism_terminal` runtime (Terminal dispatcher + the frame loop `run`):
                term_posix (Linux/macOS/BSD) · term_windows (Win32 console) · enix (seam → render.vga_text)
              win32 — the `prism_win32` native-widget backend (USER32): window/title bar + `present`
                maps leaf controls → STATIC/BUTTON child HWNDs (layout controls just position them)

examples/     standalone programs (each its own exe + `zig build run-<name>`):
                projections (headless tour — the default `zig build run`) · dashboard (interactive, needs a TTY)
                win32_window (native USER32 widgets from a prism tree — Windows targets only)
```

Builds for Linux, macOS, and Windows from one tree — the library is platform-free, so only the
`backends/` terminal struct differs per OS (comptime-selected by `@import("builtin").os.tag`). Zig
cross-compiles, e.g. `zig build -Dtarget=x86_64-windows-gnu`. Enix presents via the display server
(future) or the VGA text-mode core (`render/vga_text.zig`, host-tested).

The `-Dlive` demo is **confirmed running on Linux, macOS, and Windows** (2026-06-19; Windows in both
`cmd` and PowerShell) — focus/arrows/activation and terminal-resize reflow all working.

## Status

**Slice 1 — the layout keystone (done).** `Surface` (a cell buffer), the `Control`
Measure/Arrange/render vtable protocol, `StackPanel`, `TextBlock`, render-to-cells.

**Slice 2 — the dynamic loop (done).** `Signal(T)` with **explicit bind-time deps** (the ruled model)
+ the three-level invalidation (`measure`/`arrange`/`visual`, cascading); `TextBlock.bindText` reads
through its signal and a changing `set` invalidates only the bound node. The **ANSI-diff compositor**
(`diffToAnsi`) emits the minimal delta between two `Surface`s — only changed cells, skipping unchanged
ones inside a changed region. 9 host tests; `zig build run` shows a `signal.set → invalidate → diff`.

**Slice 3 — the semantic projection (done).** Every `Control` carries a semantic face — `role`, `state`,
and `{verb, cap}` `actions` — and `semanticView(cap_set)` walks the tree emitting only what a holder may
observe + act on: **redaction-default** (unheld ⇒ omitted, with its subtree), **opt-in tombstones**
(unheld-but-sealed ⇒ an acknowledged existence), and **per-action attenuation** (a visible node whose
verbs are individually gated). Native vocabulary, DERIVEd from ARIA, not an interop interface. 11 host
tests; `zig build run` projects one tree through an agent's cap-set and the user's.

**Slice 4 — the interactive loop (done; runs in a real TTY).** `term.zig`: raw mode + alt-screen +
window-size query + the live render loop (lay out → render → diff → present the minimal delta → swap),
re-sizing each frame; every keypress updates a bound `Signal`, so you watch reactivity + the minimal
diff over a real terminal; `q`/Esc/Ctrl-C quits. Kept *out* of `prism.zig` so the library stays
platform-free + host-tested; compiled only under `-Dlive` (the default build/tests don't touch it).

## Slice 5 — correctness floor + the invocation half (done)

**5a — grapheme-cluster + display-width text.** `src/unicode.zig` is the **seam**: a `GraphemeIterator`
+ `charWidth`/`displayWidth` over isolated, regeneration-friendly range tables. A `Cell` now holds a
whole **grapheme cluster** (not one `u21`), so combining marks + wide CJK + emoji (ZWJ sequences, flags)
render correctly; a width-2 glyph owns its cell plus a continuation cell. Measure counts columns, not
bytes. The Unicode data is hand-seeded v1 (Unicode 15.1, common cases) behind the seam;
`tools/gen-unicode.py <UCD-dir>` regenerates the tables to track a Unicode release without touching the
cell grid (full UAX-#29 / a drop-in Unicode lib are the same swap).

**5b — `Grid` + `Border` + focus/routed input.** `Grid` with per-axis `.fixed`/`.auto`/`.star` tracks
(star = weighted share of the leftover) and (row, col) placement; `Border`, a one-cell box-drawing frame
decorator; a `FocusRing` (explicit tab order) that owns the `focused` state and routes keys (Tab cycles,
the rest go to the focused control's `on_key`). `Button` (an interactive leaf) ties these together: it's
focusable, highlights while focused, and on Enter/Space invokes its own cap-checked action.

**5c — dirty-flag frame scheduler.** `Scheduler.frame()` runs only the dirty passes and skips a fully
idle frame entirely (no relayout, no paint, no present); the `-Dlive` loop and a resize drive it.

**5d — invocable cap-checked actions.** `invokeAction(node, verb, caps)` drives the UI by verb: the cap
that the semantic projection uses to *hide* an action is re-checked on invoke, so a guessed hidden verb
is still `Denied`. Handlers write `Signal`s, so a verb produces a reactive update.

**Next:** adoption into Enix as the display-server **DM4** foundation — a window becomes a cap-gated
semantic tree. That's the first *real* second consumer, which fires the design's red-team (see
`docs/design/semantic-ui.md`). Standalone tails: full UAX-#29 (regenerate the Unicode tables / drop in a
lib behind the seam), per-subtree incremental measure, a pixel `Surface` backend.

## Run

```
zig build test           # host unit tests (the library; slices 1-5)
zig build run            # headless: ONE dashboard tree (Border▸StackPanel▸Grid of Buttons + bound
                         #   value + Unicode clusters) shown as cell render, minimal diff, idle-skip,
                         #   column widths, the two semantic projections, and drive-by-verb
zig build run -Dlive     # interactive: the same dashboard in your terminal — Tab moves focus,
                         #   Enter/Space invokes the focused button, the bound counter updates (q quits)
python3 tools/gen-unicode.py <UCD-dir>   # regenerate the Unicode width tables for a new release
```
On WSL, prefix builds with `ZIG_LOCAL_CACHE_DIR=/tmp/prism` (the `/mnt/c` `.zig-cache` can serve stale
binaries). Needs Zig 0.16.
