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

## Next (slice 3)

- The live raw-mode render loop + terminal resize (SIGWINCH → re-measure the root) — make it interactive.
- Grapheme-cluster + East-Asian-width text measurement (the real `DesiredSize` correctness floor).
- `Grid` (star/auto/fixed), `Border`, focus + routed input.
- The semantic projection (`role`/`state`/`actions`) + `semanticView(cap_set)` with redaction/tombstones.
- A dirty-flag-driven frame scheduler (skip Measure/Arrange when nothing's dirty).

```
zig build test   # host unit tests
zig build run    # the layout demo
```
