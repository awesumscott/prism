# prism — TODO

Forward-looking only — **what's not yet built.** Built, verified work is in `../../../docs/CHANGELOG.md`;
design rationale lives beside this file (`rendering-projections.md`, `views.md`). One line per item:
title + state/trigger + pointer. prism = the capability-shaped UI toolkit at `annex/prism`.

## Layout
- **Spacing / margins** on StackPanel + Grid (inter-child gap + per-side margins) — widgets currently
  abut with no padding. The first real layout polish; wanted before any non-trivial native UI.
- **Per-child cross-axis alignment** (Start / Center / End / Stretch) — so a horizontal StackPanel's
  children don't all stretch to the full cross extent (today's behavior). Pairs with spacing.

## Reactivity / binding
- **Reactive native updates (win32)** — a bound `Signal` change should push to the native widget
  (`SetWindowTextW` on a STATIC, `BM_SETCHECK` on a checkbox), closing the MVVM loop the terminal backend
  already has. Today `present` is one-shot; needs a control→HWND update path fired on invalidation.

## Native-widget projection — more control mappings (`rendering-projections.md`)
- **List → native LISTBOX** — map `List` to a real LISTBOX instead of a column of STATIC rows.
- **Text input / edit** — a neutral prism `TextInput` control (build it first) → win32 EDIT.
- **GDI text measurement** — replace the fixed cell→pixel approximation in `win32.layout_px` with
  `GetTextExtentPoint32W` against the window font, so layout matches the actually-rendered text. (The
  "hard cost" the design flagged.)

## Native-widget projection — win32 feature surface
Each is ideally a *neutral prism concept* + its win32 mapping (so a future GTK/Cocoa/cell backend maps the
same), not a win32-only bolt-on.
- **MessageBox** — a neutral modal-message API → `MessageBoxW` (and a cell/terminal equivalent).
- **Menus + nested submenus, with hotkeys** — a neutral Menu model → win32 menu bar + popup `HMENU`s,
  mnemonics (`&File`) + an accelerator table.
- **Theming from native OS colors** — drive prism's default palette from the OS theme (`GetSysColor`); the
  default win32 window/panel background should be **`COLOR_BTNFACE`** (BUTTON_FACE), not `COLOR_WINDOW`
  (currently `COLOR_WINDOW + 1` in `win32.zig`). Needs a neutral prism theme seam; relates to the WM-side
  theme axis (`../../../docs/design/theming.md`).
- **Status bar** — a prism StatusBar control → win32 `msctls_statusbar32` (STATUSCLASSNAME), bottom-docked
  with panes.
- **GroupPanel / GroupBox** (VB6 Frame ≈ win32 `BUTTON` + `BS_GROUPBOX`) — a bordered, titled, layout-only
  panel that ALSO maps to a native frame. Generalizes to: a **layout-only-but-themed region** maps to a
  win32 sub-control (a themed child window) so a panel can carry its own background color / grouping.
