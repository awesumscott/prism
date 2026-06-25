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
- **M1.5 — pointer hit-testing + the click→invoke wiring.** **LIBRARY HALF DONE (wave 6):**
  `prism.hitTest(root, x, y) → ?*Control` + `pointerDown(root, x, y, caps)` (cap-checked invoke) +
  `pointerMove` (hover) in `input/hit_test.zig`. **Remaining = the ENIX-WIRING half:** feed the compositor's
  window-relative `WIN_EV_CLICK` into `pointerDown`, set `hovered` from `pointerMove`. Completes the
  `hovered` affordance AND unblocks any click-driven prism app; retires `user/progman_hit.zig`. Also
  underpins the overlay-layer controls (ContextMenu/Popup/Tooltip).
- **M2 slice-1 — cap-gated semantic READ over the wire — DONE (QEMU `ok 31/32/33`, 2026-06-19).** The
  `SemanticWire` structured encoder + the Enix `WIN_SEM_READ` op project a window's tree over DM24a,
  enforcement keyed on `m.source` (red-team RULED before the bind — `../../../docs/design/semantic-ui.md`).
  **Slice-2 — cross-process `WIN_SEM_INVOKE` — DONE (QEMU `ok 39/40/41`).** Drive a verb, re-check the cap
  off the unforgeable `m.source`, Denied-on-guess (confused-deputy refusal revert-proof, `ok 41`). What
  genuinely **remains is the per-app tree relocation** — moving the tree out of the compositor into each app
  is a NEW trust boundary (the compositor accepting attacker-controlled tree bytes), not plumbing; it needs
  its own ruling + red-team FIRST (audit `docs/audits/2026-06-21-semantic-ui-dm4-redteam.md`, finding A6) plus
  the A3/A4/A5 hardening it sequences (one projection-stable node-id; `MAX_VERBS ≥ Verb` assert; address by
  `(handle, node-id)` not focus). The three standalone tails (full UAX-29, per-subtree incremental measure, a
  pixel `Surface` backend) are INDEPENDENT — none gates the bind. See `../../../docs/design/display-server.md`.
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

## Multi-projection entry point — `runApp(buildTree, mode)` — BUILT (wave 7)
ONE prism source is now presentable **four ways** — terminal / framebuffer-GUI / native-widgets /
cap-gated-agent — from one tree. `runApp(buildTree, .{ .mode })` (`backends/run_app.zig`, the `prism_app`
backend-layer module — core stays backend-free) comptime-gates backends per target + picks at runtime;
`examples/app_tree.zig` lifts one shared tree (`dashboard` + `runapp_demo` drive it); the cell↔framebuffer
toggle + the native owner-draw fallback (wave 7 win32) + `hitTest` (wave 6) all landed. **Remaining:**
- **The Enix present seam** — `window` mode on Enix routes to the M1 windowed-pixel present (Enix-adoption
  ladder above); the `run_app.zig` Enix arm is a stub today. Rides Enix M1.
- **Native-mode pointer wiring** — window/native modes are pointer-driven; the `hitTest`/`pointerDown`
  primitives exist (wave 6) but the win32/native loop isn't yet routing them into the tree (the M1.5 shape,
  on the native side). Owner-draw composites are display-only until then (their clicks aren't forwarded).

## The prism shell — "a shell in / for prism" (new arc)
- *(BUILT wave 7: the `Console`/scrollback control (`controls/console.zig`) + a `Repl` pane
  (`controls/repl.zig`, history + completion seam) — the reusable core. BUILT 2026-06-25: `Repl.out_sig`
  reactive output carrier (`bindOutput`, mirrors TextArea/TextInput — the last submitted command as a
  `Signal([]const u8)`) + Console Unicode caret-width correction (`unicode.displayWidth`, so wide CJK/emoji
  advance the input caret 2 columns). CHANGELOG.)*
- **A prism-based Enix shell front-end** — a TUI shell built on prism (the `Console` control + a command
  input + optionally a `TreeView` file browser over the VFS + a status bar), augmenting/replacing `user/
  sh.zig`'s bare line UI. Rides M1 (it needs a present path). The dogfood consumer that exercises the whole
  toolkit on Enix.
- **A REPL widget** — a generic command/eval pane (history, completion hooks) the value-language REPL
  (`uvrepl`, `one-value.md`) or a shell could host.

## New controls — the remaining breadth (neutral concept first, then per-backend mapping)
*(Wave 6 built the bulk as cell-composites — SplitView, Accordion, DatePicker/Calendar/TimePicker,
ColorPicker, TextArea, Card, Badge, Tag, Avatar, Breadcrumb, Pagination, Stepper, PropertyGrid, Spinner;
see CHANGELOG. Remaining below need the overlay layer or are deepening follow-ons.)*
- *(BUILT wave 7: the overlay/z-layer (`render/overlay.zig` → `prism.OverlayLayer`) + ContextMenu + Popup/
  Flyout + Tooltip; the completion-candidates popup (`controls/completion_popup.zig`, Popup+List unified).
  BUILT 2026-06-25: ContextMenu submenu cascade (`openSubmenu`/`closeSubmenu`/`onKeyInOverlay`, `▶`/`>`
  branch indicator, caller-owned child storage — no self-referential alloc); CompletionPopup scroll window
  (`scroll_offset` + `scrollToCursor`, mirrors `TableView`). CHANGELOG. Remaining overlay follow-ons:
  native popup mappings — ContextMenu→`TrackPopupMenu`, Tooltip→`TTM_*`, Popup→a layered window; **ContextMenu
  per-child cap attenuation** — submenu children currently inherit PUBLIC behind the branch's cap gate (the
  branch cap IS the enforcement point); per-child caps need `MenuItem.children: []const Item`, a breaking
  change to the neutral model — revisit when an embeddee needs sub-item redaction.)*
- *(BUILT: SplitView pointer-drag (`onPointerDown`/`onPointerMove`/`onPointerUp` divider drag → `setRatio`);
  PropertyGrid inline editing (Enter → inlay a `TextInput` on the selected row, Esc cancels, `on_commit`);
  TextArea `out_sig` (multi-line value carrier, `bindOutput`). BUILT 2026-06-25: RichText / styled-run
  variant (`controls/rich_text.zig` — per-run fg/bg inline text, `putCluster` so bg threads through;
  semantic role=label). CHANGELOG.)*

## Native-widget projection — win32 enrich
*(BUILT wave 7: TreeView→SysTreeView32 + TableView→SysListView32 (`.tree`/`.table` + node-forest/column
descriptors); the cell→DIB owner-draw fallback for composites; the exhaustiveness guard (else-less switches
→ a new variant is a compile error); InitCommonControlsEx/comctl32. Remaining below.)*
- *(BUILT: NumericUpDown→msctls_updown32 (buddy-EDIT + UDM_SETBUDDY multi-HWND realize, UDN_DELTAPOS→value);
  ToolBar→toolbar class (multi-WidgetEntry realize path); ScrollBar→native `SCROLLBAR` (own
  `WidgetKind.scrollbar`, SetScrollInfo proportional thumb, WM_HSCROLL/VSCROLL routed by kind). Guess-lists
  of UDM_*/SBS_*/SB_*/SIF_* constants recorded for the next real-Windows pass; CHANGELOG.)* Remaining native:
  a **rebar** container for ToolBar; the List `LBN_SELCHANGE` notify pump (below).
- **Owner-draw composites → interactive** — owner-draw children are display-only today; hit-test the DIB
  child → `invokeAction` to forward clicks; a fuller owner-draw font than the built-in 8×8; flag `owner_draw`
  on the remaining composites (one line each); incremental tree/table content diff in `sync()` (re-population
  isn't incremental today; selection is OS-driven) + drive the prism cursor from `WM_NOTIFY` (`TVN_*`/`LVN_*`).
- **List native selection wiring** — the cell-side `List.selected`/`Signal(usize)`/`on_confirm` is DONE
  (CHANGELOG); the win32 `LBN_SELCHANGE`→`list.setSelected` notify is still unrouted (the native backend
  notification pump). Follow-on.
- **TabControl native polish** — `rebuildBody` re-realizes the whole subtree on each switch (a per-page
  show/hide HWND cache avoids the churn); `title_cache` is capped at 32 + uses `@constCast` (the documented
  single-window assumption).

## Theming — deepen the contract (`../../../docs/design/theming.md`)
- **Owner-draw themed path** — standard win32 controls draw their own colors from the OS visual style; to
  honor a *prism* theme natively needs owner-draw (WM_DRAWITEM / NM_CUSTOMDRAW). The `GetSysColor`→prism-
  `Color` bridge is in place; the draw path is not. Trigger: a theme that must override OS colors.
- **Fonts / atlas** — *(BUILT 2026-06-25: `GlyphAtlas.fromTtf(alloc, font, px, codepoints)` rasterizes a
  single-row atlas (default set = ASCII + Latin-1 Supplement + Latin Extended-A, 319 cps) via the
  `render/ttf.zig` rasterizer; `entries` now sorted with a binary-search `lookup`. CHANGELOG.)* Remaining:
  wire `fromTtf` into the `pixel_surface.zig`/`FontMetrics` consumers (a pixel `LayoutContext` built from the
  theme font) + a multi-row atlas pack (needs a per-entry `v_start` field + a `drawGlyph` change —
  consumer-visible). Trigger: a pixel `Surface` backend (or M1-A).
- *(BUILT wave 8: `density`-seeds-default-spacing (StackPanel/Grid `spacing: ?u16`) + `fillBackground`
  from a region root (panels paint `theme.bg` before children).)*
- **Hover state** — compositor-rendered for the cell backend (it owns the pointer); the token + `Theme.hover`
  exist, the render path is the compositor's.
- **Host-side theme delivery** — the netboot config path (theming.md §Ladder), so the 1000HA boots a chosen
  theme; pairs with the Enix adoption.

## Control follow-ons (per-control deepening)
*(BUILT wave 8: ProgressBar indeterminate/marquee + vertical; Checkbox bevel. BUILT tails: TableView column
sort (permutation + ▲/▼); ScrollViewer `show_scrollbar` gutter; MessageBox `ModalState` cell-backend modal.)*
- *(BUILT fan-out wave 9: TextInput mid-text caret + shift-selection + clipboard + multi-line; TreeView/
  TableView virtualization + per-cell `.field` semantic face; ScrollViewer row-band scratch; WrapPanel
  cap-graceful break-table. CHANGELOG.)*
- **MessageBox** — wire `ModalState` into the `OverlayLayer` host loop (the step/render hook exists; the
  overlay-host integration is the short remaining piece).

## Reactivity / text / core — standalone tails
*(BUILT wave 8: computed/derived signals + two-way binding (`reactivity/computed.zig`, `two_way.zig`) +
the `Control.on_invalidate` bridge.)*
- *(BUILT: Multi-window measure-font threading (`LayoutContext` carries `(textWidthFn, text_ctx)`, the win32
  `measure_font` global retired); Full UAX-#29 grapheme segmentation (`text/unicode.zig`, Unicode 15.1);
  pixel `Surface` backend (`render/pixel_surface.zig`). CHANGELOG.)*
- **per-subtree incremental
  measure**; a **pixel `Surface` backend** (full-fidelity framebuffer present, not cell→pixel via a font).
- **Accessibility consumer** — prove the a11y thesis by driving an actual AT-style consumer off
  `semanticView` (a screen-reader-like reader, or the agent substrate), not just the projection tests.
