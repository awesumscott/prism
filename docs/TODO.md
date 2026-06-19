# prism — TODO

Forward-looking only — **what's not yet built.** Built, verified work is in `../../../docs/CHANGELOG.md`;
design rationale lives beside this file (`rendering-projections.md`, `views.md`). One line per item:
title + state/trigger + pointer. prism = the capability-shaped UI toolkit at `annex/prism`.

## Native-widget projection — win32 enrich (still pending)
- **Native mappings for the composite controls** — TreeView→SysTreeView32, TableView→SysListView32
  (report mode), NumericUpDown→msctls_updown32, ToolBar→a rebar/toolbar, ScrollBar→native scrollbar.
  These render compositely today (`widget` null or reusing `.slider`); native mapping needs new
  `WidgetKind` variants + richer descriptors (the node forest / column schema). Trigger: a native-fidelity pass.
- **List selection model** — give `List` a `selected` index + bindable `Signal(usize)` (like ComboBox),
  then wire the win32 `LBN_SELCHANGE` notify (decoded but unrouted today — no target).
- **Terminal modal input loop for MessageBox** — the draw half + result mapping shipped; the arrow/Tab/
  Enter/Esc input loop over the buttons is the remaining half.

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

## Enix adoption — the first real second consumer (M0 DONE)
- **M0 done (2026-06-19)** — prism compiles into an Enix ring-3 ELF and renders a Control tree to a cell
  Surface (`user/prismdemo.zig`, wired in `build.zig`, QEMU-TAP asserted; CHANGELOG (16)).
- **M1 — present to the screen** — route the rendered `Surface` through `render/vga_text.zig`
  (`presentVgaText` → 0xB8000) or the framebuffer present, instead of dumping to stdout; add keyboard
  input via the FocusRing so the demo is interactive.
- **M2 — the cap-gated semantic tree over the window protocol** — expose `semanticView(cap_set)` over the
  display-server's DM24a channel so an agent can read/invoke the window by verb. Fires the semantic-UI
  red-team (`../../../docs/design/semantic-ui.md`). See `../../../docs/design/display-server.md`.
