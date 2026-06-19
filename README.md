# prism

A capability-shaped UI tree in Zig — **one retained declarative tree, three projections per node**: a
*render* projection (cells for a terminal / framebuffer-text, or pixels for a GUI compositor) and a
capability-gated *semantic* projection (role / state / `{verb, cap}` actions). The same tree drives a
GUI, shell TUI programs, accessibility, and agent control — without scraping. A WPF/MVVM × SpectreConsole
mash-up, but the semantic face is first-class and the actions are capabilities.

Design + rationale: `../../docs/design/semantic-ui.md`. Lives in `annex/` (Enix's home for standalone
in-between projects); built standalone first, to be adopted into Enix as the GUI + automation-tree
foundation (display-server DM4).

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

## Slice 5 — correctness floor + the invocation half (in progress)

**5a — grapheme-cluster + display-width text (done).** `src/unicode.zig` is the **seam**: a
`GraphemeIterator` + `charWidth`/`displayWidth` over isolated, regeneration-friendly range tables. A
`Cell` now holds a whole **grapheme cluster** (not one `u21`), so combining marks + wide CJK + emoji
(ZWJ sequences, flags) render correctly; a width-2 glyph owns its cell plus a continuation cell. Measure
counts columns, not bytes. The Unicode data is hand-seeded v1 (Unicode 15.1, common cases) behind the
seam; `tools/gen-unicode.py <UCD-dir>` regenerates the tables to track a Unicode release without
touching the cell grid (full UAX-#29 / a drop-in Unicode lib are the same swap). 5 seam tests + a
wide-glyph render test.

Still to come in slice 5:
- `Grid` (star/auto/fixed), `Border`, focus + routed input.
- A dirty-flag-driven frame scheduler (skip Measure/Arrange when nothing's dirty).
- Semantic actions that actually *invoke* (an agent driving the UI by verb, cap-checked).

## Run

```
zig build test           # host unit tests (slices 1-3)
zig build run            # the headless demo (layout dump + live diff + semantic projection)
zig build run -Dlive     # the interactive raw-mode loop in your terminal (q/Esc/Ctrl-C quits)
```
On WSL, prefix builds with `ZIG_LOCAL_CACHE_DIR=/tmp/prism` (the `/mnt/c` `.zig-cache` can serve stale
binaries). Needs Zig 0.16.
