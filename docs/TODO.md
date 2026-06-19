# prism — TODO

Forward-looking only — **what's not yet built.** Built, verified work is in `../../../docs/CHANGELOG.md`;
design rationale lives beside this file (`rendering-projections.md`, `views.md`). One line per item:
title + state/trigger + pointer. prism = the capability-shaped UI toolkit at `annex/prism`.

## Native-widget projection — more control mappings (`rendering-projections.md`)
- **List → native LISTBOX** — map `List` to a real LISTBOX instead of a column of STATIC rows.

## Native-widget projection — win32 feature surface
Each is ideally a *neutral prism concept* + its win32 mapping (so a future GTK/Cocoa/cell backend maps the
same), not a win32-only bolt-on.
- **MessageBox** — a neutral modal-message API → `MessageBoxW` (and a cell/terminal equivalent).
- **Menus + nested submenus, with hotkeys** — a neutral Menu model → win32 menu bar + popup `HMENU`s,
  mnemonics (`&File`) + an accelerator table.
- **Theming from native OS colors** — drive the win32 backend's palette from the OS theme (`GetSysColor`),
  bridging it to the neutral `Theme` seam now in `core/theme.zig`; the default win32 window/panel
  background should be **`COLOR_BTNFACE`** (BUTTON_FACE), not `COLOR_WINDOW` (currently `COLOR_WINDOW + 1`
  in `win32.zig`). Relates to the WM-side theme axis (`../../../docs/design/theming.md`).
- **Status bar** — a prism StatusBar control → win32 `msctls_statusbar32` (STATUSCLASSNAME), bottom-docked
  with panes.
- **GroupPanel / GroupBox** (VB6 Frame ≈ win32 `BUTTON` + `BS_GROUPBOX`) — a bordered, titled, layout-only
  panel that ALSO maps to a native frame. Generalizes to: a **layout-only-but-themed region** maps to a
  win32 sub-control (a themed child window) so a panel can carry its own background color / grouping.

## Controls — VB6/WPF/Avalonia/GTK/Cocoa parity (neutral concept first, then per-backend mapping)
- **RadioButton + radio group** (BS_AUTORADIOBUTTON / GtkRadioButton / NSButton radio) — mutual exclusion
  via a group owner.
- **ComboBox / DropDown** (COMBOBOX / GtkComboBox / NSPopUpButton) — selection from a list.
- **Slider / TrackBar** (msctls_trackbar32 / GtkScale / NSSlider) — bound numeric value.
- **TabControl** (SysTabControl32 / GtkNotebook / NSTabView) — tabbed page switching.
- **TreeView** (SysTreeView32 / GtkTreeView / NSOutlineView) — hierarchical, expand/collapse.
- **TableView / DataGrid** (SysListView32 report mode / GtkTreeView columns / NSTableView).
- **ScrollViewer + ScrollBar** — clip + scroll an oversized child; the layout dependency for the above.
- **Image / Picture**, **Separator**, **ToolBar**, **NumericUpDown / Spinner** (msctls_updown32),
  **Expander** — the long tail.

## Panels — WPF/Avalonia layout containers (the StackPanel/Grid family)
- **Canvas** (absolute x/y positioning), **DockPanel** (edge docking + fill), **WrapPanel** (flow), and
  **UniformGrid** (equal cells) — neutral layout-only panels, each a measure/arrange combinator.

## Reactivity / text — standalone tails
- **GDI measurement is single-window** — the measure font lives in a module-level global (`win32.zig`);
  multi-window needs the font threaded through `measure` (a layout-protocol change). Trigger: a second
  concurrent native window.
- **Full UAX-#29 / drop-in Unicode lib** behind the `text/unicode.zig` seam; per-subtree incremental
  measure; a pixel `Surface` backend.
- **TextInput** follow-ons: multi-line, selection (shift+arrow), clipboard, mid-text caret rendering.

## Enix adoption — the first real second consumer
- **prism as the display-server DM4 foundation** — a window becomes a cap-gated semantic tree; the VGA
  text-mode present core (`render/vga_text.zig`) is the in-kernel render path. Fires the semantic-UI
  red-team (`../../../docs/design/semantic-ui.md`). See `../../../docs/design/display-server.md`.
