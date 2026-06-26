# prism — TODO

**The forward backlog now lives in the Enix tracker (`tk`), not in this file** (migrated 2026-06-26,
so prism work is queryable alongside Enix tasks instead of drifting in a hand-edited list). Query it:

- `tk list prism` — every open prism task. Add `win32`, `theming`, `render`, `enix` to narrow
  (e.g. `tk list prism win32`, `tk list prism render`).
- `tk tree 01KW17S` — the **native-widget render arc** (Projection 2: graphical widgets drawn by
  prism; the cell/terminal renderer stays a first-class option). Slice ladder S1→S10.
- the **win32 native-widget backend arc** (Projection 3, off the Enix path) — `tk list prism win32`.
- `tk next prism` — the ready frontier (unblocked prism tasks).

Built, verified work is in **`../CHANGELOG.md`** (prism's own changelog; the Enix-side adoption is in
`../../../docs/CHANGELOG.md`). Design rationale lives beside this file — `rendering-projections.md`
(the three render projections + the native-widget arc design) and `views.md`.
