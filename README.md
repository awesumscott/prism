# prism

A capability-shaped UI tree in Zig — **one retained declarative tree, three projections per node**: a
*render* projection (cells for a terminal / framebuffer-text, or pixels for a GUI compositor) and a
capability-gated *semantic* projection (role / state / `{verb, cap}` actions). The same tree drives a
GUI, shell TUI programs, accessibility, and agent control — without scraping. A WPF/MVVM × SpectreConsole
mash-up, but the semantic face is first-class and the actions are capabilities.

Design + rationale: `../../docs/design/semantic-ui.md`. Lives in `annex/` (Enix's home for standalone
in-between projects); built standalone first, to be adopted into Enix as the GUI + automation-tree
foundation (display-server DM4).

## Status — slice 1 (the layout keystone)

- `Surface` (a cell buffer), the `Control` Measure/Arrange/render vtable protocol, `StackPanel`,
  `TextBlock`, render-to-cells. Host-tested; `zig build run` lays out a tree and dumps it.

## Next (slice 2)

- Reactivity: `Signal(T)` with **explicit bind-time deps** (the ruled model) + the three-level
  invalidation.
- Grapheme-cluster + East-Asian-width text measurement (the real `DesiredSize` correctness floor).
- The live ANSI-diff compositor (diff two `Surface`s → minimal delta) + resize handling.
- `Grid` (star/auto/fixed), `Border`, focus + routed input.
- The semantic projection (`role`/`state`/`actions`) + `semanticView(cap_set)` with redaction/tombstones.

```
zig build test   # host unit tests
zig build run    # the layout demo
```
