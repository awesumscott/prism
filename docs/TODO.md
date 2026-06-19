# prism — TODO

Forward-looking only — **what's not yet built.** Built, verified work is in **`../CHANGELOG.md`** (prism's
own changelog; the Enix-side adoption is in `../../../docs/CHANGELOG.md`); design rationale lives beside this
file (`rendering-projections.md`, `views.md`). One line per item:
title + state/trigger + pointer. prism = the capability-shaped UI toolkit at `annex/prism`.

## Enix adoption — display-server DM4 (M0 DONE, metal-confirmed)
- **M0 DONE (2026-06-19)** — prism compiles into an Enix ring-3 ELF and renders a Control tree to a cell
  Surface; `user/prismdemo.zig` (one-shot, QEMU-TAP asserted) + `user/prismtui.zig` (interactive key
  loop → FocusRing + reactivity), **both confirmed on the real 1000HA over the wire**. CHANGELOG (16) + the
  `prismtui` commit.
- **M1 — present to the screen (two paths; the windowed one is primary).**
  - **(A, primary) windowed pixel path** — a `prismdemo -w` that registers a compositor window (`user/
    window.zig` `wantsWindowed`, like `demo`/`life`), gets its pixel backbuffer, and presents via
    `prism.framebuffer.present` (cell Surface → linear pixels via a console bitmap font + a palette). A real
    graphical prism window, touchpad-drivable alongside the other windowed apps. Reuses the host-tested
    `render/framebuffer.zig` core. Trigger: now (the natural M1).
  - **(B) text-console path** — needs an Enix **console blit/clear/cursor syscall** (or ANSI support): the
    console handles only `\n \r \t \b` + printable bytes today, so the in-place `prism_terminal` diff-present
    loop can't drive it (prismtui scrolls a frame per key as the stop-gap). With a `SYS_CONSOLE_*`
    (clear + position + cell blit) an **Enix terminal backend for prism** (`backends/enix_term.zig`) gives an
    in-place TUI on the bare console. Pairs with raw key reads from fd 0 + **arrow-key escape decoding**.
- **M1.5 — pointer hit-testing + the click→invoke wiring** — add `hitTest(root, x, y) → ?*Control` walking
  the arranged rects (prism has keyboard/FocusRing but no pointer path yet). The compositor already forwards
  a window-relative `WIN_EV_CLICK`; feed it to `hitTest` → set `hovered`/invoke the control under it. This
  completes the `hovered`-state affordance (Button hover already lands the color) AND is the prereq for any
  click-driven prism app. It also retires bespoke per-app hit-test math (e.g. `user/progman_hit.zig`). Also
  underpins the overlay-layer controls (ContextMenu/Popup/Tooltip).
- **M2 — the cap-gated semantic tree over the window protocol** — expose `semanticView(cap_set)` over the
  display-server's DM24a channel so an agent reads/invokes the window by verb (no scraping). **Fires the
  parked semantic-UI red-team** (`../../../docs/design/semantic-ui.md`) — run it before the cap-projection
  BINDS. See `../../../docs/design/display-server.md`.
- **M2-FLAGSHIP — rewrite `progman` with prism** (the real first consumer; `display-server.md` §DM24c). progman
  IS two lists (LAUNCH set + RUNNING pane) + a selection cursor + click hit-testing + launch/focus actions —
  prism's exact primitives, hand-rolled today (pixel rows, glyph loop, `progman_hit.zig`, render-every-frame).
  Port it to a prism `Control` tree (two `List`/`TableView`s in a DockPanel + a status bar), themed, with the
  RUNNING set bound to a `Signal` (refreshed off `WIN_LIST_REQ`) so it re-renders only on change. **The
  payoffs that make it more than a refactor:** (1) it renders through the user's `Theme` (the chrome
  convergence, made real in an app); (2) its LAUNCH/RUNNING rows + verbs (launch/focus/close) become the M2
  cap-gated `semanticView` — **an agent drives the launcher by verb** (the agent-substrate / `loadable-
  programs.md` vision in a real app, not a demo). **Prereqs (in order):** M1 (windowed pixel present) →
  M1.5 (hit-testing + click→invoke) → M2 (semantic-over-wire). **Constraint:** behavior-preserving — keep the
  DM24a channel protocol (`WIN_LIST_REQ`/`WIN_FOCUS_REQ`/`WIN_CLOSE`) bit-identical; swap only rendering +
  input internals; gate against the existing DM24c suite cases (launch / WIN_LIST / focus / click-forward /
  force-close). Do it AFTER the throwaway `prismdemo -w` M1 proof — don't make the load-bearing launcher the
  windowed-present guinea pig.
- **prism as the compositor's chrome renderer** — converge `user/theme.zig` (`renderBar`) with prism's
  `Theme` + controls so the SSD title bar / tabs are prism-drawn: one theme contract, two consumers (the
  `earn-binding-status` recurrence). The pane-offset bar renderer DM24b wants could be a prism layout.

## Multi-projection entry point — one program, pick the projection (`runApp(buildTree, mode)`)
The founding thesis ("one retained tree, many projections per node") made a *runtime option*: the SAME
prism program runs in a terminal, as a graphical window, or as native OS widgets, chosen by a flag — not a
build-time fork. The bones already exist: `LayoutContext` is threaded through `measure` (not a global)
*precisely* so multiple projections can coexist in one process (see its doc-comment), and the tree is
unit-polymorphic (only text-shaped numbers are unit-specific).
- **What's already shared vs. what differs.** The `Control` tree + the VM/`Signal`s/handlers + the semantic
  face ARE the whole program — platform-free, byte-identical across every backend. Only the ~10-line *driver*
  differs (which runtime you hand the tree to + its loop). Today the examples just don't share a file
  (`dashboard.zig` imports `prism_terminal`; `win32_window.zig` imports `prism_win32`) — lift the
  tree-building into one `buildTree` fn both call and the duplication is gone.
- **The entry point: `runApp(buildTree, .{ .mode = … })`** — a small dispatcher that **comptime-gates the
  backends the target supports** (win32 compiles only on Windows; the host TTY needs std.os; Enix uses its own
  present path) and **picks among the available ones at runtime** (a `--mode {terminal,window,native}` flag).
  The program author writes the tree once and never names a backend.
- **The clean, free toggle is cell ↔ framebuffer.** These are the SAME render path rasterized two ways — the
  cell `Surface` either becomes ANSI text (`prism_terminal`) or pixels-via-bitmap-font
  (`prism.framebuffer.present`). So **every** control works in both with ZERO per-control effort and the UI is
  genuinely the same. This pair is the "run in a terminal OR as a graphical window, same binary, one flag" —
  basically free once `runApp` exists. (On Enix this is the cell console vs. the M1 windowed-pixel present.)
- **Native-widget (HWND) mode is the special projection — best-effort-native, not pixel-identical.** It does
  NOT rasterize the cell render; it DELEGATES to the OS (the OS draws the button). Consequences: (a) it's
  "looks native," not "looks identical" — usually what you want (native on Windows, themed-cell in a
  terminal), so *semantic* parity is the goal, not pixel parity; (b) it only covers controls with a native
  mapping — the composite controls (`widget = null`: TreeView/TableView/Expander/ScrollViewer/…) currently
  create no HWND and would render **blank** in native mode. To make native mode complete needs a **cell→
  owner-draw pixel fallback** for unmapped controls (a child window the framebuffer path fills) — otherwise
  accept partial native. So native mode = "native where mapped, drawn where not."
- **What a clean `--mode` needs, in order:** (1) the `runApp(buildTree, mode)` dispatcher above; (2) **mouse
  hit-testing** — terminal mode is keys-only, but window/native modes are pointer-driven and the shared
  handlers need `hitTest(root, x, y) → ?*Control` (the M1.5 item in the Enix-adoption ladder above — shared
  prereq); (3) the **cell→owner-draw fallback** in the native backend for composite controls (or ship native
  mode as best-effort).
- **The payoff.** Combined with the semantic projection, ONE prism source is already presentable **four
  ways** — terminal, framebuffer/GUI, native widgets, and a cap-gated agent tree — from one tree. `runApp`'s
  `--mode` just turns choosing among the *render* ones into a runtime decision instead of a build-time one;
  the agent projection rides alongside any of them. A `runApp` is also the natural home for the prism-shell
  and a multi-projection demo (the same gallery shown three ways). Trigger: after M1 (so `window` mode has a
  present path) + the hit-test piece; `native` completeness rides the cell-fallback.

## The prism shell — "a shell in / for prism" (new arc)
- **A `Console` / scrollback control** — a prism widget owning a ring of text lines + an input line, with
  wrapping, a scroll offset (reuse `ScrollViewer`/`ScrollBar`), and a bound input `Signal`. The reusable
  piece both a terminal-emulator window and a REPL pane need.
- **A prism-based Enix shell front-end** — a TUI shell built on prism (the `Console` control + a command
  input + optionally a `TreeView` file browser over the VFS + a status bar), augmenting/replacing `user/
  sh.zig`'s bare line UI. Rides M1 (it needs a present path). The dogfood consumer that exercises the whole
  toolkit on Enix.
- **A REPL widget** — a generic command/eval pane (history, completion hooks) the value-language REPL
  (`uvrepl`, `one-value.md`) or a shell could host.

## New controls — the remaining breadth (neutral concept first, then per-backend mapping)
- **SplitView / GridSplitter** — resizable panes (a draggable divider between two children; the Dock/Grid
  companion). High value for a shell/IDE layout.
- **ContextMenu** (right-click popup) + **Popup / Flyout** — reuse the neutral `Menu` model; needs a
  z-ordered overlay layer (the first prism concept that paints ABOVE the main tree).
- **Tooltip** — hover-triggered transient label (rides the overlay layer + the theme `hover` token).
- **Accordion** — a stack of mutually-or-independently expandable `Expander`s (group semantics).
- **DatePicker / Calendar** + **TimePicker** — a month grid + selection (uses CMOS RTC date on Enix).
- **ColorPicker / palette swatch** — pairs with the theme work.
- **TextArea / multi-line editor** — the multi-line TextInput (see follow-on) promoted to a control; a
  `RichText`/styled-run variant later.
- **Card**, **Badge**, **Tag / Chip**, **Avatar**, **Breadcrumb**, **Pagination**, **Stepper / Wizard**,
  **PropertyGrid**, **Busy / Spinner indicator** — the long-tail application controls, as demand surfaces.

## Native-widget projection — win32 enrich
- **Native mappings for the composite controls** — TreeView→SysTreeView32, TableView→SysListView32
  (report mode), NumericUpDown→msctls_updown32, ToolBar→a rebar/toolbar, ScrollBar→native scrollbar.
  Render compositely today (`widget` null or reusing `.slider`); native mapping needs new `WidgetKind`
  variants + richer descriptors (the node forest / column schema). Trigger: a native-fidelity pass.
- **List selection model** — give `List` a `selected` index + bindable `Signal(usize)` (like ComboBox),
  then wire the win32 `LBN_SELCHANGE` notify (decoded but unrouted today — no target).
- **TabControl native polish** — `rebuildBody` re-realizes the whole subtree on each switch (a per-page
  show/hide HWND cache avoids the churn); `title_cache` is capped at 32 + uses `@constCast` (the documented
  single-window assumption).
- **Win32 exhaustive-switch fragility** — every new `WidgetKind` breaks `win32.zig`'s three exhaustive
  switches at compile time (caught every wave by the integration gate). Add a coverage test or a default arm
  so a new neutral control can't silently break the native build.

## Theming — deepen the contract (`../../../docs/design/theming.md`)
- **Owner-draw themed path** — standard win32 controls draw their own colors from the OS visual style; to
  honor a *prism* theme natively needs owner-draw (WM_DRAWITEM / NM_CUSTOMDRAW). The `GetSysColor`→prism-
  `Color` bridge is in place; the draw path is not. Trigger: a theme that must override OS colors.
- **Fonts / atlas** — build-time TTF→atlas per the theming doc's ruled rung; the pixel-backend convergence
  point (a pixel `LayoutContext` built from the theme font). Trigger: a pixel `Surface` backend (or M1-A).
- **Wire `density` into default spacing** — a panel reads `theme.density.gap`/`.pad` to seed its default
  `spacing` when left unset (the `classic` preset's pad/gap=1 is the first consumer-in-waiting).
- **`fillBackground` from a region/window root** — call the helper before children render so `theme.bg`
  actually paints (today it's a helper nothing invokes by default).
- **Hover state** — compositor-rendered for the cell backend (it owns the pointer); the token + `Theme.hover`
  exist, the render path is the compositor's.
- **Host-side theme delivery** — the netboot config path (theming.md §Ladder), so the 1000HA boots a chosen
  theme; pairs with the Enix adoption.

## Control follow-ons (per-control deepening)
- **TextInput** — multi-line, selection (shift+arrow), clipboard, mid-text caret rendering.
- **ProgressBar** — indeterminate / marquee mode, vertical orientation.
- **TreeView / TableView** — column sort (clickable headers), virtualization (windowed visible-range render
  for large data; the flat row index already isolates the seam), richer per-cell `.field` semantic face.
- **ScrollViewer** — visible scrollbar gutter (pair with the `ScrollBar` control → a `ScrolledPanel`
  composite that owns both); row-band scratch for very huge children (avoid a full-extent scratch alloc).
- **Checkbox** — recessed mark-box bevel (the elevation follow-on; left flat in wave 5).
- **MessageBox** — a cell-backend (non-terminal) modal input loop (the terminal one shipped); the overlay
  layer the ContextMenu/Popup work introduces would host it.
- **WrapPanel** — the arrange break-table is a fixed 128 lines / 256 children per pass; bump if overflowed.

## Reactivity / text / core — standalone tails
- **Computed / derived signals** — a `Signal` that derives its value from other signals (memoized), and
  two-way binding helpers — the ergonomic layer above the explicit-deps primitive.
- **Multi-window support** — thread the measure font / theme through `measure` (a layout-protocol change) so
  the win32 backend's module-level `measure_font` global isn't a single-window assumption.
- **Full UAX-#29 / drop-in Unicode lib** behind the `text/unicode.zig` seam; **per-subtree incremental
  measure**; a **pixel `Surface` backend** (full-fidelity framebuffer present, not cell→pixel via a font).
- **Accessibility consumer** — prove the a11y thesis by driving an actual AT-style consumer off
  `semanticView` (a screen-reader-like reader, or the agent substrate), not just the projection tests.
