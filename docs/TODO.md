# prism — TODO

Forward-looking only — **what's not yet built.** Built, verified work is in `../../../docs/CHANGELOG.md`;
design rationale lives beside this file (`rendering-projections.md`, `views.md`). One line per item:
title + state/trigger + pointer. prism = the capability-shaped UI toolkit at `annex/prism`.

## Native-widget projection — win32 enrich (still pending)
- **Native mappings for the composite controls** — TreeView→SysTreeView32, TableView→SysListView32
  (report mode), NumericUpDown→msctls_updown32, ToolBar→a rebar/toolbar. These render compositely today
  (`widget` null); a native mapping needs new `WidgetKind` variants + richer descriptors (the node forest /
  column schema). Trigger: a native-fidelity pass.
- **win32 control enrich** — TabControl page-content HWND swap on `TCN_SELCHANGE`; slider `WM_HSCROLL`
  change events; combo/listbox `CBN_/LBN_SELCHANGE` selection routing; `TabControl.widget()` populating
  `items` from its pages (one-line additive edit); Menu accelerator table; per-pane StatusBar widths +
  `SB_SETPARTS` re-divide on WM_SIZE; terminal modal *input* loop for MessageBox (draw half shipped).
- **ScrollBar** as a standalone control (the visible gutter) — ScrollViewer composites scrolling but draws
  no scrollbar gutter yet.

## Theming — deepen the contract (`../../../docs/design/theming.md`)
- **Owner-draw themed path** — standard win32 controls draw their own colors from the OS visual style;
  to honor a *prism* theme natively needs owner-draw (WM_DRAWITEM / NM_CUSTOMDRAW). The `GetSysColor`→
  prism-`Color` bridge is in place; the draw path is not. Trigger: a theme that must override OS colors.
- **Fonts / atlas** — build-time TTF→atlas per the theming doc's ruled rung; the pixel-backend
  convergence point (a pixel `LayoutContext` built from the theme font). Trigger: a pixel `Surface` backend.

## Reactivity / text — standalone tails
- **GDI measurement is single-window** — the measure font lives in a module-level global (`win32.zig`);
  multi-window needs the font threaded through `measure` (a layout-protocol change). Trigger: a second
  concurrent native window.
- **Full UAX-#29 / drop-in Unicode lib** behind the `text/unicode.zig` seam; per-subtree incremental
  measure; a pixel `Surface` backend.
- **TextInput** follow-ons: multi-line, selection (shift+arrow), clipboard, mid-text caret rendering.
- **ScrollViewer** follow-ons: row-band scratch for very huge children (avoid a full-extent scratch alloc);
  visible scrollbar gutter rendering.
- **WrapPanel** arrange uses a fixed 128-line / 256-child break table per pass — bump if a consumer overflows.

## Enix adoption — the first real second consumer
- **prism as the display-server DM4 foundation** — a window becomes a cap-gated semantic tree; the VGA
  text-mode present core (`render/vga_text.zig`) is the in-kernel render path. Fires the semantic-UI
  red-team (`../../../docs/design/semantic-ui.md`). See `../../../docs/design/display-server.md`.
