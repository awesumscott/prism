# prism rendering projections — cell, self-pixel, native-widget

`[built]` — how prism's one retained tree reaches a screen: cell/terminal, cell-on-framebuffer, and the
native-widget dual-mode arc (Projection 2) are shipped; native OS-hosted widgets (Projection 3) are built
for win32 (`src/backends/win32.zig` — USER32/comctl32; AppKit/GTK unexplored), with the remaining
control-mapping gaps tracked under Enix arc 01KW18; the native projection's overlay contract (§3a) is
`[candidate]`, as is the context request ("Context requests", 01M8XBS4N: designed; the core, router, keyboard and TableView are built, the hosts are not). The pixel hosts section (the stepped session and the browser host) is `[candidate]`; its
continuations are `pointer-model.md` (wheel, capture, pointer events to a control), `desktop-host.md` (a
desktop window host) and `accessibility-web.md` (the semantic face's browser binding). Companion to the toolkit thesis in
Enix's `semantic-ui.md`. Red-teamed 2026-06-19 (record at the end); the body below is the
post-red-team version.

## Thesis recap

prism is **one retained, declarative `Control` tree** with projections per node: a *render* projection
and a capability-shaped *semantic* projection. Layout, reactivity (`Signal`), and the semantic/cap face
are platform-free. This doc scopes the *render* projection — there is more than one, and they diverge
more than first appears.

## What actually generalizes across projections (and what doesn't)

It's tempting to say "the layout algebra is unit-agnostic; only text measurement is unit-specific." That
is **false as stated**, and the correction drives the rest of this doc. What's true:

- **The layout *combinators* are unit-polymorphic** — `StackPanel` summing heights / taking max width,
  `Grid` resolving fixed/auto/star, all work in any consistent integer unit (`stack_panel.zig`,
  `grid.zig`). This part genuinely ports.
- **Everything that produces a number for them is cell-shaped today:** leaf text width
  (`displayWidth` → columns), the implicit per-line `height = 1` (`text_block.zig`), decorator insets
  (`Border` `+2` / inset `1`), control chrome (`Button` `"[ ]"`+4, `checkbox.zig`'s `max(on,off)` column
  count), the whole **glyph tier** (`ascii7/cp437/unicode` → characters), and — crucially — **app-authored
  `Track.fixed` cell counts** (e.g. `.{ .fixed = 16 }` in app source). Plus two policies: measure-time
  clamping (`@min(w, avail.w)`) and saturating u16 math, both cell habits. And `Cell`/`Color` are a
  character grid + 9-value palette by construction.
- **Per-edge bevel *shading* is a pixel affordance, not a cell one** [ruled 2026-06-21] — `Theme.bevel(elevation)`
  returns distinct lit/shadow colors for a raised/recessed edge, but on the cell/ASCII projection a two-tone
  frame (a `[`/`]` in different colors, or a top/left-lit vs bottom/right-shadowed box) only ever reads as a
  bug — and a `bevel_dark == bg` theme makes the shadow edge *vanish* (the invisible trailing `]` on a black
  background). So the cell projection ignores elevation and inks bevel chrome in **one** color: frame controls
  (`Border`/`GroupBox`/`Card`) in the `border` token, bracket controls (`Button`/`Checkbox`) in `bevel_light`
  — both via `Theme.bevelCell`. The two-tone lit/shadow form is the §2 self-rendered pixel projection's (real
  beveled edges, via the calculated-offset bevel below; VB-for-DOS drop-shadows a later nicety) — cell-unused.

So "make layout unit-polymorphic" is not one injected function — it's re-sourcing **every baked spacing
constant and the per-line height from a metric**, deciding what `Track.fixed`'s *unit* is (it lives in app
code, out of any seam's reach), and accepting the glyph tier is **cell-only and does not port**.

## The render projections

### 1. Cell → terminal (BUILT)
Controls paint grapheme-cluster cells into a `Surface`; the ANSI-diff compositor presents to a terminal.
prism owns rendering. Unit = character cells. The library today.

### 1b. Cell → framebuffer / VGA (BUILT — the cheap Enix path)
Same cell `Surface`, presented to memory instead of a terminal: the CP437 VGA-text encoder
(`render/vga_text.zig`) does this for text-mode, and the **bitmap-font framebuffer presenter**
(`render/framebuffer.zig`: `present` draws each cell's glyph from a `BitmapFont` into a `Framebuffer`) does it for linear
pixels; both are host-tested, and `examples/fb_gallery.zig` renders through the latter. Both read the one ANSI
`Color` order (`framebuffer.paletteIndex`). This reuses the *entire* existing render path — no proportional metrics, no shaping, no font stack — and
**serves Enix's console now**. It is the cheapest way to put prism on a framebuffer and the reason
proportional self-pixel (below) is not on the Enix critical path.

### 2. Self-rendered pixel — native widgets (BUILT — see "The native-widget arc" below)
prism rasterizes text and draws frames as strokes (beveled/etched, gradients, focus rings)
into a pixel target — buttons/textboxes/frames that look like native USER32/AppKit widgets, **drawn by
prism** (Enix has no OS widgets to host; that is Projection 3, irrelevant here). prism owns the look,
identical across OSes. Cost is threefold: (a) a font stack — two coexisting paths: a **fixed bitmap font**
(the 8×16 `BitmapFont`, legible in beveled rows) and, opt-in per surface, a **proportional TTF path** — a
runtime TrueType rasterizer + glyph-atlas seam (`render/ttf.zig` + `render/glyph_atlas.zig`,
`atlasLayoutContext`/`drawTextAtlas`) fed by an embedded `prism.ttf` (`render/font.zig`) and threaded into
the present path through `FontMetrics.face` (`.bitmap` → fixed cell; `.atlas` → proportional, kerned, variable
advance). Antialiased-blend niceties + shaping (eventually bidi) are the remaining convergence tail (see the
font note below); (b) `Surface`/`Cell` is a
character grid, so the pixel target is its own type, `PixelSurface` (`render/pixel_surface.zig`), and the vtable
carries a second method, `paint(*Painter)`, beside `render(*const Control, *Surface)` (a `Border` cannot be
rasterized from its cluster output, so a control that draws as pixels has a second render body); (c) a frame clock for animation (the scheduler is pull-once-on-dirty with no time
source) — needed only for *animated* affordances (hover/press transitions), not static widgets.

This projection was gated on "a consumer that actually needs a graphical native-widget look" — the Enix
WM — and on the costly pivot prereq, the `LayoutContext` measure-pivot (§"The pivot"). With those in place
it is built as the native-widget arc (below), under a hard constraint from the requestor: **the cell
projection stays a first-class option** — a control renders as *either* a native widget *or* the cell
representation, chosen per program and/or per theme. (Text renders through either the bitmap font or, opt-in
per surface, the proportional TTF path — see the font note below.)

### 3. Native widgets — USER32 / AppKit / GTK (BUILT for win32; a separate framework)
Project the tree onto native OS widgets; the **OS paints**. prism's `Control` is the logical/view-model
element, the native HWND is the view. The win32 host exists: `src/backends/win32.zig` + `win32_theme.zig`,
the per-control `widget` vtable slot (`control.zig` — distinct from Projection 2's `paint`), the leaf
controls mapped onto real HWND classes (button/edit/tree/table/tab/toolbar/rebar/…), the
`win32_window`/`win32_gallery` examples, gated by the `x86_64-windows-gnu` cross-build. A control that
is composite, transparent, or layout-only maps to no native widget **by design** — the unmapped set is a
property of the control's role, not a backlog; read the per-control `VTable.native` for the current truth.
`VTable.native` is one tagged field, `none` (layout-only), `widget` (a fn returning the `NativeWidget` descriptor) or `owner_draw`, so a control cannot be both a widget and owner-draw. `NativeWidget` is `text` + a `payload` union keyed by `WidgetKind`, so a field exists only on the kind that reads it:

| payload | fields |
|---|---|
| `label` | `wrap` |
| `checkbox`, `radio` | `checked` |
| `edit` | `password_text` (`?[]const u8`: the real secret of a masked field; `text` stays the stars) |
| `progress` | `value` |
| `slider`, `numericupdown` | `value`, `range_min`, `range_max`, `range_step`, `range_value` |
| `scrollbar` | `value`, `thumb_ratio`, `horizontal` |
| `combo`, `listbox`, `tab`, `statusbar`, `completion_list` | `items`, `items_gen`, `selected: ?usize` (null = no selection) |
| `tree` | `nodes`, `selected: ?usize` (null for an empty forest) |
| `table` | `columns`, `rows`, `selected: ?usize` (null for an empty table) |
| `toolbar`, `rebar` | `items` |
| `scrollviewer` | `content_w`, `content_h`, `scroll_x`, `scroll_y` |
| `textarea` | `follow_tail`, `read_only`, `text_room` |
| `calendar`, `datepicker` | `year`, `month` (1..12), `day` (0 = no selection) |
| `timepicker` | `hour`, `minute` |
| `separator` | `horizontal` |
| `button`, `group`, `context_menu`, `flyout_popup`, `tooltip` | none |

`Control.nativeWidget()` is the descriptor or null; `hasNativeWidget()` / `isOwnerDraw()` test the arm.

**The per-target split.** A control that can be native somewhere supplies both faces: its `NativeWidget` descriptor and its own `render` / `paint`. A native backend declares the kinds it realizes (`pub fn realizes(kind) bool`, an exhaustive `switch`: Win32's is `win32_realize.zig`); a `.widget` control whose kind it does not realize takes the island path, exactly as an `.owner_draw` composite does (`win32_realize.isIsland`), painted from the control's own `render` / `paint`. `.owner_draw` stays for a control with no native kind on any target. A kind is "available" on a target when the native control can carry the prism control's model (its values, events and bindings) inside the control's layout slot; a target whose native control cannot is not given the kind, and the control is drawn there. A native target uses native controls only where one is available, and what it draws itself is reachable by UI Automation (3b).

| kind | control | Win32 | web, wgz desktop, terminal |
|---|---|---|---|
| `calendar` | Calendar | native `SysMonthCal32` (N2): `MCM_SETCURSEL` from the model, `MCN_SELCHANGE` / `MCN_SELECT` back through `showMonth` + `setDay`; the control has no "no day" state, so a model day of 0 shows the month's 1st selected and writes nothing until the user picks; one month at `MCM_GETMINREQRECT` size at the slot's origin (a larger rect would show more months); its keyboard, mouse and UI Automation tree are the OS's, named by the control's `name` through `IAccPropServices` (Windows alone says "Calendar Control") | drawn |
| `datepicker` | DatePicker | native `SysDateTimePick32` (N3), the locale's short date with a four-digit year; `DatePicker.allow_none` (default off) adds `DTS_SHOWNONE`, the box that clears it (the model's day 0 is the box cleared, and the drawn picker clears on Delete / Backspace), and without it a day-0 model shows the month's 1st and writes nothing back until the user picks, as for Calendar; `DTM_SETSYSTEMTIME` from the model, `DTN_DATETIMECHANGE` back through `Calendar.showMonth` + `setDay` (or `setDay(0)`); one field at `DTM_GETIDEALSIZE` size, no calendar grid below it (the drop-down is the control's); a year before 1601 cannot be shown (`SYSTEMTIME`), so the control keeps its last value; the date text follows the locale, not `YYYY-MM-DD`, and prism's `[` / `]` month keys do not apply; keyboard, mouse and UI Automation tree are the OS's | drawn |
| `timepicker` | TimePicker | native `SysDateTimePick32` (N3), `DTS_TIMEFORMAT \| DTS_UPDOWN` with `DTM_SETFORMATW` set to the user's `LOCALE_SSHORTTIME` (minute resolution, 12 or 24-hour as the locale has it; read at realize and re-probe, not followed live); the control holds a date-time, so the model's time rides on a fixed date (2000-01-01); `DTN_DATETIMECHANGE` back through `setHour` + `setMinute` (`on_change` can fire once per field); one field at `DTM_GETIDEALSIZE` size; keyboard, mouse and UI Automation tree are the OS's; Windows names it from the nearest preceding STATIC, so a control with a prism `name` is named through `IAccPropServices` (`PROPID_ACC_NAME`), re-set on every push | drawn |
| `separator` | Separator | native STATIC (N4), `SS_ETCHEDHORZ` / `SS_ETCHEDVERT` by the payload's `horizontal`; the window is the rule: the layout gives it `SM_CYEDGE` / `SM_CXEDGE` (`PixelMetrics.separator_thick_h` / `_v`, `GetSystemMetricsForDpi`, re-read when the DPI changes; 2 px at every DPI measured) across its axis and the arranged length along it (a taller or wider slot is not filled: the control draws an edge on each side of whatever rect it has); the OS draws it in the non-client area in the system 3D colours, so no theme or style reaches it (see the two tables in the theme section); UI Automation is the OS's: an etched STATIC is a Graphic (`ControlType` Image 50006) until annotated with `PROPID_ACC_ROLE` = `ROLE_SYSTEM_SEPARATOR` through `IAccPropServices` (as for names; no prism provider), after which Windows reports Separator (50038); it is also given an explicit empty name, because Windows otherwise names it after the nearest preceding label | drawn |
| every other kind | | native (`mappedClass`) | drawn |

Spinner, ColorPicker, Expander, PropertyGrid, Breadcrumb, Pagination, Tag, Badge, Avatar, Card, Image, Console and Repl have no native control that carries their model, so they stay `.owner_draw` islands on Win32.

**Z-order and radio runs (win32).** Every widget is a child of the one top-level HWND, and a later-created child sits BELOW the earlier ones, so a container realized before its members is above them. A group box (`BS_GROUPBOX`) stays there: created `WS_EX_TRANSPARENT` (the siblings beneath are not clipped out of its paint, and it answers `HTTRANSPARENT`, so clicks reach its members), never `WS_CLIPSIBLINGS`, never sunk. The reason is the screen reader's lookup: Win32 gives a radio no group name through MSAA or UIA, and NVDA finds the caption by walking `GW_HWNDPREV` from the control for a visible group box whose rect contains it, so the box must precede its members. A group name on this target is therefore a GroupBox; a named plain container realizes as nothing and names nothing here. A `SysTabControl32` is the opposite: it fills its whole client on every hot-track repaint, so it keeps `WS_CLIPSIBLINGS` and is sunk below its pages (`realize_plan.clipsSiblings`, 01M8X8EN2). `WS_GROUP` follows the group key, not adjacency: it goes on a radio whose `radioGroup` key differs from the previous HWND-creating widget's and on the first non-radio after a run, so two groups realized as neighbours are two exclusion runs.

A **split container** is neither: `SplitView` has `native = .none` (no widget, not owner-draw), but carries `VTable.sash`. `realize` creates one
`PrismSash` child window at the divider strip (`core.Sash`: its rect and axis) and then realizes BOTH panes as themselves (a LISTBOX, a
ListView, an EDIT, a nested split, a scroll host), so a native pane is never rasterized into a bitmap. The strip is a window rather than a
parent hit-test because it owns its cursor (`IDC_SIZEWE`/`IDC_SIZENS`), capture and focus, and nests under a scroll host. It holds no drag
arithmetic: its pointer and arrow keys go to the control's own `on_pointer_event` / `on_keystroke` (the clamp to `min_ratio` and the layout-unit
`min_pane` is the one the cell projection runs), and a moved ratio relays out through the same `relayout` a resize does. The divider is
`divider * LayoutContext.sash_px` pixels there. Decisions: `win32_sash.zig`. A composite with `native = .owner_draw` appears as its cell render DIB-blitted into a pixel child window,
with sub-cell click hit-testing — and, since the commlink win face (2026-08-13), with **keyboard**: the
top-level window routes WM_CHAR (+ arrow VKs; each code unit becomes a `Keystroke`, a control code its chord, anything else text) through an app-installed
`FocusRing` (`Window.setFocusRing`) — the terminal loop's exact dispatch, so a Repl/Console composite is
typeable natively. Native child widgets hold their own OS keyboard focus and never bubble WM_CHAR to the
top level, so the two focus authorities partition rather than fight. `Window.on_tick` (fired from the sync
timer before the dirty-control push) is the native analog of `prism_terminal`'s `RunOptions.on_tick` — the
periodic app pump a networked program needs; `runApp` forwards both focus and tick into the `native` arm.
The cross-build proves ABI/link correctness only, never that a widget renders or behaves; that is proved
on a real Windows host — `build-win32-verify`'s headless probe runs there (it drives the OS menu, sash, status
bar, edits, lists, scroll host and shells by sent and posted messages, never input or the foreground), and the
backend runs in real Windows sessions. A constant no run exercises is marked CHECKED (header cross-reference), never VERIFIED.
AppKit/GTK remain unexplored. The analysis below is the timeless why-it's-a-separate-framework record. This reuses prism's **layout arithmetic** and **semantic/cap
model** — and almost nothing else. It is honest to call it *a separate per-toolkit host*, not a backend.

What it reuses + supplies (the genuine value — these are what raw USER32 *lacks*):
- **Layout** — Win32 has no layout manager; you `SetWindowPos` children in absolute pixels. prism's
  Measure/Arrange is exactly that missing piece.
- **Reactivity** — `Signal` → push to the HWND (`SetWindowText`, `BM_SETCHECK`).
- **Semantic/cap face** — `invokeAction(verb)` maps cleanly to UIA `InvokePattern`/`TogglePattern` (the
  strongest native binding). Caveat: UIA wants a *retained provider object per element* answering
  navigation/property queries, and a richer `ControlType` vocabulary than prism's 8 `Role`s — so it's a
  real bridge to write, not a free derive. For a prism-drawn island the bridge is `win32_uia.zig`: no retained
  provider per element, one object holding `(island, key)` that resolves against the island's current
  `SemanticNodeTable` on every call (a key no longer present answers `UIA_E_ELEMENTNOTAVAILABLE`), over the
  `win32_uia_map.zig` mapping; native controls keep their own UIA. The island thread is made a COM STA once per thread
  (`win32_com.threadApartment`: S_OK holds one reference for the thread's life, S_FALSE means the host's own STA and ours is dropped at once, no per-window call) and the providers
  declare `UseComThreading`, so calls arrive on it; on a host thread that is an MTA (`RPC_E_CHANGED_MODE`; a .NET `Main` without `[STAThread]`) the option is left off and UI Automation marshals each call to the window's thread itself. The patterns (U3) are small objects over the same `(island, key)`: Invoke, Toggle,
  ExpandCollapse, SelectionItem and Selection, Value, RangeValue, Grid, GridItem, Table and TableItem. Each acts through `win32_uia_act.zig`:
  a verb the control offers runs through `invokeAction` with `activationCaps` (what the keyboard presents), a value (a number, text, a row)
  through the control's typed setter after the same cap and disabled gate, so a cap not held answers `E_ACCESSDENIED` and a disabled
  control `UIA_E_ELEMENTNOTENABLED`; the table is built with the public caps (visibility), and the host then adds the verbs the control offers under its own `activationCaps`, so a verb the user holds is offered and one not held is hidden and refuses. A `TableView`
  is a DataGrid: the table node carries a header band and one HeaderItem per column (synthesized nodes, `Node.synth`), a row is a DataItem and
  each cell a GridItem and TableItem. A Console or Repl is a Document whose read-only Value is its scrollback (`VTable.semanticText`). Fragment
  `SetFocus` moves the ring and the island's window. Events are in 3b below.

  **Text pattern** (`win32_uia_text.zig` is the pure model, the COM objects are in `win32_uia.zig`). A node is a text node (`Node.text`) when its
  control is an unmasked TextInput or TextArea or has `semanticText` (a Console, a Repl); a masked field offers no Text pattern (its Value is the
  stars). The text is the node's own `value`, with the caret, selection anchor and where it is drawn (`VTable.semanticCaret`, byte offsets: `view`, the first drawn
  row; `view_rows`, how many lines are drawn from it, one screen row each from the top; `tail_row`, the screen row the LAST line is drawn on besides;
  `hview`, the byte a one-row field (a prism-drawn TextInput) is drawn from sideways, null for text that is not scrolled that way: the text model counts columns from it, so a range left of it has no box, `hcaret`, the byte the drawn `|` glyph sits before (a lit field with no selection or composition; the glyph's cell pushes the text from there one column right, which the model counts), `GetVisibleRanges` is the span the width shows from it, `RangeFromPoint` and `isShown` follow it, and `ScrollIntoView` asks the TextInput (`VTable.semanticScroll`: the offset at its left edge, or the right with `top` false, as far as the text allows);
  `live`, a caret that moves though a client cannot select; a `semanticText` control without the hook has its caret at the end of its text). A Repl's text is its scrollback and then its input
  row (prompt and typed input, on a row of its own after an open partial line), with the caret and anchor at the input cursor, so a typed key is a
  `TextChanged` and a caret move a `TextSelectionChanged` (`SupportedTextSelection` is Single, `Select` still `UIA_E_NOTSUPPORTED`); a Console's text stays
  its output (its input row is not in it). Both draw the committed scrollback lines from the top and never the partial line; a Repl draws its input row on the
  control's bottom row whatever the scrollback shows, so its node has `view_rows` = the committed lines drawn (fewer than the rect holds for a short or
  scrolled-up scrollback) and `tail_row` = the bottom row: a line outside those (the partial line) has no box, `GetVisibleRanges` answers the scrollback drawn and
  the input row as two ranges (one when they meet), and `RangeFromPoint` on the input row finds it. A range is a byte span held with its provider and resolved against the
  island's current table on every call, clamped to the text as it then is (a range keeps its bytes, so it does not grow with the text; ask for
  `DocumentRange` again). Units: a character is a scalar; a line is a hard line (`\n` ends it and belongs to it, and a text ending in `\n` has
  the empty line the caret sits on); a word is a run of letters/digits or of other marks with the blanks after it and one line break (`\r\n` is one break, one character, and not part of the line's text); an empty range is an insertion point: `Move` moves it by units and keeps it empty (a count of 0 changes nothing), and expanding it at the end of the text by Character or Word leaves it empty; Format and
  Paragraph take Word and Line, Page the Document. A control that wraps its text publishes its screen rows (`VTable.semanticRows`: the byte offset
  of each row's first byte for the wrap width it last laid out in, taken from the control's own wrap code; the TextArea's `rowsOfLine`), and the
  node carries them (`Node.rows`): the Line unit is then a screen row (a soft wrap ends a row, a hard break ends it and belongs to it), and
  `view` is a row start. Boxes (`GetBoundingRectangles`, `RangeFromPoint`, `GetVisibleRanges`) are on the island's cell grid from the node's
  rect, one per row (per hard line for a control with no rows hook, a Console), for the lines the control reports drawn (`view_rows`, `tail_row`); a point
  past the end of a soft-wrapped row is on that row's last scalar. The node table accepts a rows answer only when it is ascending from 0, inside the text, on no
  scalar or CRLF interior, and starts a row after every `\n`. `Select` goes through `VTable.semanticSelect`
  (TextInput, TextArea; a Console's scrollback has none and answers `UIA_E_NOTSUPPORTED`, and `SupportedTextSelection` is None for it).
  `ScrollIntoView` goes through `VTable.semanticScroll` (TextArea, Console, Repl): the control scrolls so the range start's row is at the top
  (`alignToTop`) or the bottom of its view, as far as the text allows, gated by the `scroll` verb and the disabled flag like the other
  pattern verbs; a control with no such hook answers `S_OK` when the start is drawn (on a
  drawn line and in a column the width holds) and `UIA_E_NOTSUPPORTED` otherwise.
  `FindAttribute` and the attribute values other than IsReadOnly are not supported. A change of text raises `TextChanged`, a
  change of caret or selection (a node that can select) `TextSelectionChanged`, both from the snapshot diff (3b).

What it **discards** (why it's a third framework, not cheap reuse):
- **The event loop inverts.** `runLive` owns a poll loop; Win32 owns the message pump (`GetMessage`/
  `DispatchMessage`) and paints on `WM_PAINT` asynchronously. The scheduler, the front/back `Surface`
  swap + ANSI diff, and `runLive` itself are all **dead** here — Windows' own `InvalidateRect` replaces
  the dirty-flag model.
- **Focus conflicts.** prism's `FocusRing` owns tab order + `focused` state; Win32 has its own
  `WM_SETFOCUS`/`IsDialogMessage` traversal. Two focus authorities must be reconciled — the current
  reconciliation is a partition: native children keep OS focus/traversal; the top-level window's
  keyboard routes through the app's `FocusRing` to cell-composites (see §3's owner-draw note).
- **Measure must sometimes *defer*, not compute.** A native button sizes itself (`BCM_GETIDEALSIZE`),
  which needs the live HWND — platform state a control must not hold. So native sizing is a
  **backend-owned preferred-size pass keyed by control identity**, *not* the pure text-metric below.
- **No z-order / clipping / scrolling / hit-testing / DPI** in prism today; native brings all of them
  with its own rules. Coverage gaps: `Border`-as-frame, panels (pure layout), custom widgets → owner-draw
  or container HWNDs. Per-toolkit (USER32/AppKit/GTK share little). **Irrelevant to Enix.**

### 3a. The overlay layer under the native projection

`[candidate]` — promotes to the doc's `[built]` when the reconcile lands (01M28MT3F) and runs on a real
Windows session.

**Problem.** `OverlayLayer` (`render/overlay.zig`) is the tree's model of what floats above it. The cell
projections composite it (the headless cell seam and both terminal loops — `c-abi.md` §9a/§9b — and the
host-embed PIXEL seam, through `OverlayLayer.paintPixels`, §9c). The native
projection cannot: its floating surfaces are OS objects (a menu, an owned popup window), not pixels in the
main surface. So what a pushed entry means there — and how its keys, dismissal, focus and semantic face
behave — needs its own answer. Without one, a pushed entry is invisible under a native run, and a Repl
with the popup seam wired routes every key to a completion popup nobody can see.

**Forces.**
- One tree, many projections: every projection shows the same open-state. Pushing into the overlay
  (directly, via `prism_contextmenu_open`, or a Repl's Tab) is the only way a C ABI program opens anything.
- The native premise (§3): the OS paints, and owns behavior where it has a primitive. A menu is
  `TrackPopupMenuEx` — the OS's modal loop, keyboard navigation and accessibility. A floating transient
  surface is an owned top-level `WS_POPUP`, z-ordered above its owner and free to extend past its client
  area. `MessageBox` → `MessageBoxW` is the standing precedent.
- The OS closes a native surface on its own (a click elsewhere, a menu cancel). In the cell projections only
  a model call closes an entry, so the native projection is the first where the VIEW originates a close.
- Open-state recorded beside the layer (a bool on the control) drifts from it on any close its owner did
  not initiate; `c-abi.md` §9b rules, for ContextMenu, that open-state is read from the overlay so a
  generic pop cannot desync it.
- Native mode has more than one coordinate space: the main tree arranges in window pixels (`layoutPx`), but
  an owner-draw composite's subtree lays out in island-local cells at (0,0), while the composite's own rect
  stays its slot in window pixels. `win32_coords.zig` names each space in the types, so a point in one
  cannot reach a hit test in another. A control inside a composite that anchors an entry to its own rect —
  the Repl — yields a rect in island cells, so `routeKey` runs the focused island's key handler inside
  `win32_coords.inIslandScope` (outside it the composite's rect is its pixel slot).
- Native has no host-testable gate beyond the cross-build, so logic that can live in model code should.

**Chosen shape: the native host reconciles the overlay into owned native surfaces, one per entry, each
realized by the richest native primitive for its kind — and the overlay stays the one source of open-state
in both directions.**

1. **The layer drives; the view follows.** `runNative` takes `Options.overlay` as the terminal arms do. The
   window reconciles its surfaces against the layer where it already folds model → view (`sync`, after a
   routed key and on the tick), gated on the layer's change generation read through its own last-seen
   value (`OverlayLayer.changedSince`), as each cell projection reads it. Push opens a surface;
   `pop`/`remove`/`clear` closes it. There is no second opening API: the controls keep no open flag
   (open-state is membership, the Invariants), the window's `show*`/`hide*` become the reconcile's private
   realization steps, and a Zig native host opens a
   popup the way every projection does — by pushing it.
2. **Realization by kind** (the entry's `widget` tag), the main tree's own rule — a mapped control gets its
   OS primitive, anything else its cell render in an owner-draw surface:
   - `.context_menu` → `TrackPopupMenuEx`, the whole `sub_items` cascade as one OS object (the existing
     eager-attenuation build). Highlight and submenu expansion become OS-owned view state, as a native
     EDIT's caret already is. A cascade child the model opens above a natively projected root
     (`open_submenu` from a tick, an agent's verb) is subsumed into the root's OS object, never a second
     surface; the projection recognizes it by lineage recorded at open, never by stack position.
   - `.completion_list` → the shell hosting a native LISTBOX, **non-activating**; it mirrors `selected` on
     sync, and a pointer choice runs the control's own accept.
   - `.tooltip` → the shared tracking tooltip, non-activating.
   - `.flyout_popup` and every other control → the shell, the entry realized into it by the main tree's
     realize rule (native HWNDs for mapped leaves, an owner-draw DIB for composites).
3. **Keys: activation follows the model's key authority.** Every projection's rule: the topmost entry that
   `takesKeys()` owns the keyboard (`OverlayLayer.keyOwner`); an entry without one is key-transparent —
   keys pass through it to that owner, or, when no entry owns them, reach the main tree's `FocusRing`,
   whose owner may drive the popup through its own API (Repl → CompletionPopup). The
   native projection realizes that rule rather than replacing it: the top-level key path (`routeKey`)
   offers the key owner's `on_keystroke` first, as `prism_tree_key` and `terminal.zig` do; a key-transparent
   entry's surface never takes activation; a surface holding native focus targets (a realized EDIT, a
   button) activates, the OS's focus being the key authority inside it (§3's partition), and routes its own
   WM_CHAR for owner-draw content to the entry's `on_keystroke`; an OS menu owns the keyboard for its modal
   lifetime, topmost by construction.
4. **Dismissal runs through the model, both ways.** A model close ends the surface (`EndMenu` for an open OS
   menu; the shell hides and keeps its HWND for reuse, but its realized content is released and realized again on reopen, so no
   native entry outlives the controls its entry named; a reused shell is re-measured and re-arranged at its new size). A view-originated close — a menu cancel or choice, a shell losing
   activation, Escape in an activating shell — is a `layer.remove(entry)`; the view never hides a surface
   whose entry stays in the layer. A menu choice first runs the chosen row's action through the existing
   fail-closed recheck of its attenuated cap. A backend never re-implements a control's model step: a
   backend-side accept that fires `on_accept` itself, or a dismiss that hides the control without leaving
   the layer, is exactly how model and view drift. A bare `remove` is a whole close only because open-state
   is overlay membership for every consumer (Invariants; 01M28TBWV). A non-activating surface's light dismiss is a primary press anywhere in the owner window: its bare client, an island, a native child
   (`WM_PARENTNOTIFY`, which a scroll host hands up). A native control inside a Popup reaches the model through the same WndProc
   as the main tree's (`WM_COMMAND`/`WM_NOTIFY`/scroll/`WM_DRAWITEM` forwarded); only the completion shell's LISTBOX double-click is the
   shell's own. A close made while the reconcile is running (a synchronous `WA_INACTIVE`) makes it run another pass.
5. **Modal entry is posted, never nested.** `TrackPopupMenuEx` runs its own message loop. The reconcile marks
   the entry projected and posts itself a message, so the menu opens from the top of the loop — never inside
   the handler or C callback whose mutation asked for it — and a timer `sync` re-entered during the menu's
   loop finds the entry already projected.
6. **Placement.** An entry's rect is in the native layout's unit (client pixels), mapped to screen; a native
   surface may extend past the owner's client area, a top-level popup's affordance the cell projections
   lack. An entry anchored inside an owner-draw composite is in that island's cell space, so an `Entry` names
   the control whose layout space its rect is in — its `anchor` (null = the root's), the same field the
   semantic face gates on (Enix's `semantic-ui.md` "What floats above the tree"): every push derives its rect from
   its anchor's rect, or from a root-space point with no anchor, so one field answers both — and the native projection alone
   composes island → owner-draw HWND → screen from the island's HWND, the one place that knows where the
   island sits on screen (the composite's rect is relative to whatever HWND hosts it: the window, a
   scroll host, a popup shell). The cell projections have one space and
   ignore the reference. The OS menu places itself from the anchor point. The menu grays rows against the
   same human-input `CapSet` every other native input path uses, so no row is enabled that a button holding
   the same cap would refuse.
7. **The semantic face is model-derived, so projection-invariant.** The semantic walk reads the model, never a
   render: an open entry projects the same under every projection (Enix's `semantic-ui.md` "What floats above the
   tree"), and the native one adds or removes nothing. OS accessibility of the native surfaces — the menu
   and the LISTBOX are readable by the platform's AT; an owner-draw surface is opaque, as owner-draw
   composites already are — is the platform's parallel face, not a substitute. The face reads a menu's
   highlight and its open cascade from the model, so where the OS owns them (item 2) the reconcile folds
   them back: the OS menu's highlighted row into the model's highlight, a submenu the OS opens into a model
   child — or the face shows a stale cursor and misses a cascade the human sees.

**Rejected.**
- **Composite the stack into one layered window over the client area** (`WS_EX_LAYERED`, the overlay's
  cell/pixel render blitted in). Steelman: one mechanism for every entry, pixels identical to the cell
  projections, the overlay's z-order/hit/key rulings carried over untranslated, keys never leaving the main
  window, and the logic in host-tested code rather than verified only on a Windows host. It loses on the
  projection's premise: an entry holding a Button renders as a cell imitation beside real buttons; the
  ContextMenu either gives up its OS menu (native look, OS keyboard behavior, the one popup the platform's
  AT can read) or keeps it and the design is not uniform; and a surface that must extend past the owner is
  an owned popup anyway. Its real merit — composite what has no native primitive — survives per entry:
  an unmapped entry is its owner-draw render in a shell.
- **Child (`WS_CHILD`) windows in the main client area.** No activation to manage, clipped like the cell
  area; but floating siblings over native children need clip-sibling discipline everywhere, cannot host an
  OS menu, and cannot leave the client area. The owned popup is Win32's own idiom for a transient surface.
- **Keep native popups host-imperative (`Window.show*`) and ignore the layer under `.native`.** The shape
  the win32 host was first built with, and the way Win32 programs are written — the host has the pointer
  events that open a menu. But a C ABI caller has no `Window`, an agent opening a menu by verb shows the
  human nothing, the Repl swallows keys for an unseen popup, and open-state lives in two places a
  view-side dismiss lets drift.
- **Refuse overlay pushes under `.native`** (`PRISM_ERR_UNSUPPORTED`). Honest, but the program then branches
  on its projection — the opposite of one tree, many projections.
- **An owner-drawn cell ContextMenu in a shell.** Every submenu an overlay entry and the highlight
  model-owned — parity bought with the native look, OS keyboard behavior and OS accessibility, for state the
  semantic face already reads from the model.
- **An activating CompletionPopup shell** (the shell as first built). It makes the LISTBOX a second key
  authority beside `Repl.onKeystroke`, so Escape and Enter bypass the model — the message-pump Escape/Enter
  intercepts it needed are patches for exactly that.

**Invariants.**
- The overlay is the native projection's only source of open-state: each surface is exactly one entry (a
  subsumed cascade child its root's), and no surface outlives its entry.
- Every close, model- or view-originated, is a `remove`/`pop`/`clear`; open-state is overlay membership for
  every consumer, never a bool beside it.
- A native-originated action runs the control's own model step (accept, activate, the attenuated-cap
  recheck), never a backend copy of it.
- Key routing is one rule in every projection — the topmost entry with an `on_keystroke`, else the `FocusRing`;
  native activation realizes it, never replaces it.
- A modal native primitive is entered from the top of the message loop, never nested in the mutation that
  requested it.
- Each entry's rect is in one named layout space; only the native projection composes island transforms.

### 3b. UI Automation for prism-drawn islands (Win32)

An island is one HWND whose subtree prism rasterizes, so a screen reader reads it through `win32_uia.zig`, which answers `WM_GETOBJECT` for the island class. Everything it says comes from the island's `SemanticNodeTable` (the web mirror's source, `src/semantic/node_table.zig`) through `win32_uia_map.zig`; the table is rebuilt lazily by a read after a `sync` marked it stale. Native controls keep their own UIA, and so do popups and the top-level window: each is a plain HWND whose children are the realized widgets and the island windows, so UI Automation's HWND tree reaches an island inside a popup shell or the main window with no provider of its own on either (a screen reader asks the island window). The island thread is a COM STA, and every provider declares `UseComThreading`, so calls arrive on it.

**Events.** While `UiaClientsAreListening()` (`Host.listening`, a seam a test can hold false), each `sync` that finds the island already read by a client rebuilds its table into a spare, `diff`s it against the snapshot, swaps, and raises what changed: `UiaRaiseAutomationEvent` for focus (the node that took it) and for a selection that took (ElementSelected), `UiaRaiseAutomationPropertyChangedEvent` with old and new values for the properties a client follows (Name; ToggleState on a checkbox; IsSelected on a radio, row or tab; ExpandCollapseState; Value as text and RangeValue as a number; IsEnabled; PositionInSet and SizeOfSet), and `UiaRaiseStructureChangedEvent` for a node added, removed or moved (a move is a removal at the old parent and an addition at the new) and for a reordered parent. More than 16 structural changes in one sync are one `ChildrenInvalidated` on the root. A bounds change is not raised. The decision is `win32_uia_map.raises` (platform-free, host-tested); the island only translates it to the `UiaRaise*` calls. A sync with no client listening marks the table stale and nothing more; the first listening sync takes a fresh baseline and raises nothing, so a client hears changes from when it began listening. A pattern's own call (a Toggle, an Expand) acts, syncs, and so raises its change as the keyboard's would.

**Checked with NVDA** (`tools/nvda/win32-nvda-check.sh`, orchestrator-run, not in the gate; needs the portable NVDA `bindings/csharp/win-nvda-check.sh` makes, and an unlocked desktop: NVDA hides the objects below the lock screen while Windows is locked, which the script refuses). The window is the `win32-verify` "nvda target" test, an island holding a button and a checkbox beside a native radio group in a GroupBox. Measured on a locked desktop, where only the first object read is meaningful: NVDA reads the island by UI Automation (`Account grouping`, `Save button`), and entering a native radio inside a `BS_GROUPBOX` speaks the caption as a grouping (`Size grouping`, `Small radio button checked`: NVDA's `GW_HWNDPREV` group box lookup, which is why a group box stays above its members). The checkbox's spoken state and NVDA's reaction to a Toggle's property-changed event are in the script and not yet seen.

## Pixel hosts: the stepped session, and the browser as one

`[candidate]` — promotion trigger: promotes to the doc's `[built]` when the web host presents a tree in a
real browser.

**Problem.** Projection 2 has a rasterizer (`paintSurface`) and no host of its own. Each presenter
re-derives the same stateful wrapper around it: the C ABI's host-embed seam (`c-abi.md` §9c) keeps a
surface, a scheduler on the pixel `LayoutContext`, an overlay generation and a hover target; Enix's
`prism_windowed.zig` keeps a second set. A browser is a third presenter, the first one `runApp` itself
drives, and the first place a prism program is wanted that is not a document UI: an emulator front end,
which needs a frame-rate picture inside the tree, held-key state and frame time.

**Forces.**
- A browser never lets the program block. The page calls in, once per display frame
  (`requestAnimationFrame`) and once per input event. `terminal.zig`'s `runOpts` and `runEnixTerminal`
  own their thread; the native arm (§3) already gave its loop to the OS.
- The frame half of every loop is the same steps, and each copy has had the same defects fixed
  separately: an overlay change that does not dirty the root, a forced present over a stale buffer, the
  tick-before-quit order.
- wasm32-freestanding has no OS: no clock, no stderr, no files. wasm32-wasi has them when the page
  supplies a WASI object. `std.Io.Threaded` compiles for neither wasm32-freestanding nor
  wasm32-emscripten, and `std.Io` file IO works on wasm32-wasi (measured 2026-11-29).
- The purity rule: frame time, keys and pixels reach a program without it naming a backend.
- The key transport is one translated `Keystroke` per press (`src/input/key.zig`): `.text` (one scalar,
  never a command) or `.chord` (a `Key` with `Mods`), with no release and no repeat mark. A terminal can supply nothing more.
  A browser, Win32 and Enix (`lossless-input.md` §S5) can.
- A canvas takes RGBA bytes with opaque alpha; a `PixelSurface` is `0x00RRGGBB` words.
- Nothing on the annex gate has a display.

**Chosen shape: one platform-free stepped session that every pixel host drives; a host is whatever
calls it. The browser host is that session behind a dozen wasm exports.**

1. **`FrameGate`, the frame half every loop shares.** One struct holds the `Scheduler`, the optional
   `OverlayLayer` and this consumer's own overlay generation. One call publishes the surface size as the
   layer's bounds, folds an overlay change or a forced repaint into `invalidateAll`, runs the dirty
   passes and says whether the host must rasterize. The two terminal loops, both C ABI seams and the
   session compose it with their own rasterizer and present; `routeLoopKey` is its input-side twin. A
   blocking host is `loop { tick; quit?; gate; raster; present; wait for input; route }`. A called host
   runs the first five from its frame callback and the last from its event callbacks. Nothing forks.

2. **`PixelSession`, the stepped pixel host core.** It owns what a pixel presenter must remember between
   calls: the pixel buffer and cell grid, the `FrameGate` on the matching `LayoutContext`, theme, font
   and box metrics, the pointer router (hover, press, capture; item 6), the key-edge table (item 4), and whether the
   host holds focus (`PixelSurface.host_focused`). Its verbs are `resize`, `frame`, `pixels`, `damage`,
   `pointer`, `click`, `keyEdge`, `key`, `hostFocus` and `releaseInput` (`text` lives on `WebApp`); every coordinate it takes is a surface pixel.
   `frame(now)` runs the app's tick, checks the quit flag, runs the gate, paints and composites the
   overlay, and returns `idle`, `painted` or `quit`. It takes an allocator for its two buffers, so an
   allocator-free program hands it a fixed buffer.
   The text face is a `FontMetrics` whose `face` is `.bitmap` or `.atlas`; `setMetrics` only names a pending face,
   and `resize` commits it after its allocations (buffer and grid) have succeeded, so a resize that runs out of
   memory leaves the face, the grid and the pointer as they were. A committed resize (or look switch) bumps
   `LayoutContext.generation`, so cached measures re-measure against the new face. An atlas session keeps its
   configured bitmap face for the cell grid (`cellSize`, the cell look, paint-less controls).
   A painted frame rewrites only its *damage* (item 2a), and `damage()` says which rect.
   The session carries both looks of the dual-mode arc: native paint arranged in pixels with the cell
   grid blank, or the cell render arranged in cells and flushed whole through the `CellAdapter`,
   selected by theme and `BackendPolicy` and switchable while running. In the cell look it divides a
   pointer coordinate into cells itself, so a host passes pixels in both.
   The C ABI seam is this session crossed (`c-abi.md` §9c); `runApp` reaches it through `Mode.window`.

   **2a. Damage-clipped repaint.** A frame-rate `Image` invalidates one control per tick, and repainting the
   whole surface for it was the cost (measured, 1920x1080 under Node: `frame()` median 8-10 ms, p99 15-26 ms,
   paint 6-9 ms of it). So the paint is clipped to the region that changed.
   - *Where it is read.* `Control.invalidate(.visual)` marks the invalidated control itself (`damaged`, which
     does not bubble; `needs_render` does). `Scheduler.frameLayout` reads those marks before its passes clear
     the flags and keeps `Scheduler.damage`: the union of the marked controls' rects (one rect; a list only if
     measured worth it), or the whole surface. A rect that moved leaves stale pixels at its old place, so any
     measure or arrange pass, a resize, a look or policy switch, a tree replacement and any overlay change
     (the gate folds them into `invalidateAll`) make the damage the whole surface, as does the cell look.
     A control that draws its own subtree (`paints_subtree`: a scroll viewer, a list) is damaged whole when
     anything under it is, because its descendants' arranged rects are not where it puts their pixels; a
     dirty control with no marked descendant (it was dirtied through a child `children()` hides) is damaged
     whole too. A program that changed what a control shows without invalidating it calls
     `PixelSession.repaintAll`.
   - *How it is painted.* The session snaps the damage outward to the cell grid, clears just that rect to the
     background and paints with `paintSurfaceClipped`: the clip is the recursion's starting clip, so a node
     outside it is skipped and every draw is cut to it; the overlay entries paint through the same clip. Inside
     the clip the pixels equal a whole repaint's, outside it none is touched. A fixed-cell text run that
     starts before the clip's left or top edge is drawn glyph by glyph through a scratch and copied in
     (`PixelSurface.drawTextPixelLead`); a proportional atlas run cannot start mid-glyph, so it sets
     `PixelSurface.clip_unsafe` and the session repaints the whole surface for that frame.
   - *What it does not do.* It does not find a stale pixel a control left by changing without invalidating,
     and a tree edit (a child added, removed or hidden) must invalidate `.measure` as layout already requires:
     that is the whole-surface case.

3. **The tick carries the frame's time.** `on_tick` takes a `Tick` whose `now` is an opaque monotonic
   `Instant`; a program subtracts two to get a duration. Each host supplies its own clock: the browser's
   frame timestamp, the OS clock under the hosted terminal and Win32, a caller-supplied `now` beside
   `readByte`/`write` on the freestanding terminal arm. The tick fires once per frame opportunity, before
   the quit check and the dirty gate, and the opportunity is the host's: about 100 ms or the next key in
   a terminal, the sync timer under Win32, the display's refresh in a browser, and never while a browser
   tab is hidden. A program that must run at a fixed rate divides elapsed time; it never counts ticks.

4. **Key edges are a second channel beside the translated stream.** `Key` names a physical key by the
   US-layout legend at its position (the W3C `code` set, which is the USB HID keyboard page respelled).
   A `KeyEdge` is `{ key, action: down | repeat | up, mods, synthetic }`. A control takes edges through
   `on_key_edge`; a host hook may take them first. Routing mirrors `routeLoopKey`: while an overlay
   entry owns the keyboard no edge is delivered; otherwise the host hook, then the focused control. Tab
   reaches the focused control only when it `wants_tab`, and Shift-Tab never (the gate `FocusRing.handleKey`
   applies to the translated Tab: Shift-Tab is always the ring's), so an edge consumer that takes every key
   cannot trap keyboard focus.
   - *Pairing.* The session records which recipient consumed each `down`. That recipient receives
     exactly one `up` for it: on release, or synthesized (`synthetic`) when the host loses focus, the
     page hides, the root or ring is replaced, or the same key goes down again unreleased. Focus moving
     mid-hold does not redirect the `up`. An `up` with no recorded `down` is dropped. A held-key consumer
     therefore keeps a correct set from edges alone and needs no query.
   - *One event, one channel.* A consumed `down` or `repeat` produces no translated key. An unconsumed
     one is translated by the host into a `Keystroke` (text, or a chord for every command) and routed by
     `routeLoopKey`. An `up` never translates.
   - *Text is never a command.* A `.text` scalar of any value (Private Use included) is never read as a
     command: `routeLoopKey` offers it to the overlay key owner (a ContextMenu takes Space) and the host hook
     first, then to the focused control; routing itself reads chords only (Tab, arrows, Escape, the context request).
   - A terminal has no key release. `Decoder` yields a `Keystroke`: UTF-8 scalars as text; every other key as a chord
     (`Key`, `Mods`): a C0 byte (`Keystroke.fromC0`: `0x03` is Ctrl+C, `0x19` Ctrl+Y, `0x09` Tab), `ESC` + a byte
     (Alt + that key, an upper-case letter or shifted symbol adding Shift), and every CSI/SS3 key with the xterm
     `1;2`..`1;9` parameter when present (`ESC [ 1 ; 5 C` Ctrl+Right): arrows, Home, End, Insert, Delete, PgUp, PgDn
     and F1..F12, modified or not; `ESC [ Z` is `{tab, shift}`, `CSI 29 ~` `{context_menu}`, `CSI 21 ; 2 ~`
     `{f10, shift}`. A chord with a modifier is offered as a `down` and an immediate `synthetic` `up`
     (`KeyEdges.tap`) to the app's `on_key_edge` hook, then the focused control's, under the overlay rule above; one
     nobody takes is routed as the same chord (`on_keystroke`, then the focused control, which reads the modifiers it
     gives meaning to). Unmodified keys are never edges, and a lone ESC still waits for idle to resolve to Escape. The
     Windows console feeds the same decoder (`winKeySeq` turns each key record into the xterm bytes, the plain
     sequence for an unmodified Home, End, Insert, Delete or F-key too). Alt+`[` and Alt+Shift+`O` cannot be `ESC [` / `ESC O` (the openers), so the console sends them as CSI-u
     (`ESC [ 91 ; 3 u`, `ESC [ 111 ; 4 u`), which the decoder reads on any terminal; Ctrl+Alt with a printable
     character is typed text (AltGr layouts). Limit: a POSIX terminal that sends those two as `ESC [` / `ESC O`, or a
     terminal that sends no modifier parameter (or that eats a chord itself) sends nothing to decode.
   - The Win32 native projection delivers them for keys aimed at the top-level window (cell composites and
     owner-draw islands): `pumpUntilClosed` decodes WM_KEYDOWN/WM_KEYUP (scancode + extended bit to `Key`,
     bit 30 for repeat; `win32_keys.zig`, host-tested) and routes through the `Window`'s own `KeyEdges`; a
     consumed edge is not passed to `TranslateMessage`, so it posts no WM_CHAR. WM_KILLFOCUS releases all.
     The edge is offered before the PgUp/PgDn log paging, so a focused edge consumer sees those keys and a
     consumed edge wins (`keys.dispatch` fixes the order). A native child keeps its own OS keyboard, so it
     sees no edges. WM_SYSKEYUP (a key released while Alt is held) IS routed, as an up only: an up the pairing
     table never recorded is dropped, so a key consumed before Alt went down still ends and the Alt key's own
     up reaches the system. WM_SYSKEYDOWN is not an edge: an Alt+letter or Alt+digit goes to the access-key
     router first (`keys.dispatchMnemonic`, below), a letter the menu bar owns, Alt-F4 and F10 stay the system's.
     Not yet run on real Windows.

5. **Text is the platform's, committed as scalars.** A control that takes text says so
   (`Control.acceptsText()`, true when the VTable has `text_caret`), and reports where its caret is (`VTable.text_caret`, in the active unit).
   While such a control is focused the host routes platform text input to it as scalars through
   `session.text`; only the committed string enters the tree. The composition in progress (the preedit) is
   handed to the session by `session.preedit(utf8, cursor)` and drawn by the focused control itself, an
   underlined span at its caret (`VTable.text_preedit`; a masked field stars it, a read-only TextArea takes none),
   and is never in the control's text, `on_change` or `out_sig`. The platform's input element still sits at the
   anchor, `session.textAnchor`, which is the preedit cursor's rect while a composition is drawn, so the candidate
   window opens beside it. A commit (`text`), a key or an empty preedit ends the drawing; a focus move inside the
   tree commits the composition into the control that had it and sets a flag the host reads with
   `takeCompositionCancel` to tell the IME to discard its copy; a host focus loss clears the drawing only (the
   platform's commit has already arrived). Outside text focus the host translates key presses itself.

6. **Pointer: a router the session composes; the click is its fallback gesture.** `pointer` takes a
   `PointerInput` (`move`, `down`, `up`, `wheel`, `context`, `leave`, `cancel`) in signed surface pixels, floor-divided
   into cells in the cell look, and returns `{ hit, hover_changed, consumed, captured }`. The session holds
   a `PointerRouter` (`input/pointer.zig`, `pointer-model.md`) the way it holds `KeyEdges`. A move is the
   hover transition (the hit is the overlay stack top-down, then the root, through shown geometry); the
   hover recipient is the hit or its nearest ancestor with `on_pointer_event` and gets `enter`, `move`s and
   one `leave`. A `down` focuses the nearest ring member at or above the hit, then is offered outward to
   each `on_pointer_event`; the first to return true holds capture: it gets every `move` and the `up`
   wherever the pointer goes (local to its shown origin, possibly negative), hover is frozen, and no click
   runs. With no taker the click gesture is unchanged: an `up` over the same primary-`down` target runs
   `click`, the one cap-checked route (`OverlayLayer.pointerDown`, then the root) under the session's
   human-input caps; a release elsewhere runs nothing. A wheel is offered outward to each `on_wheel`, which
   returns false when nothing moved, so an unconsumed wheel is the host's. Every `enter` gets a `leave` and
   every consumed `down` an `up`, synthesized (`synthetic`) on `hostFocus(false)`, `resize`, `setPolicy`,
   `replaceRoot`, `deinit` and `releaseInput()`; a relayout does not end capture, and a frame whose gate
   ran a layout pass re-resolves the hover at the last position. A host whose own toolkit already made the
   gesture calls `click` directly.

7. **`Image` shows pixels.** An `Image` holds an optional borrowed source: `0x00RRGGBB` words, the
   surface's own format, so no conversion is needed. `bindPixels(comptime w, comptime h, *const [w * h]u32)`
   makes a mis-sized buffer a compile error (probes/, `zig build probe-image-bind`); the slice form checks and returns `error.BadGeometry`. Under a pixel measure it asks for the source extent clamped to what is offered. The paint body
   scales by an integer factor (nearest, the largest that fits, centered) through
   `PixelPainter.blitScaled`, inside the painter's clip. The program repaints by `invalidate(.visual)`
   after writing a frame. The cell face keeps the bordered alt-text box, because a cell cannot show a
   pixel, and the semantic face keeps the alt text: what the picture means is the program's to project
   as its own nodes. A frame-rate view is this control invalidated every tick; an emulator screen is one
   in the focus ring with `on_key_edge` set. The Win32 owner-draw island blits the source, not the cell
   render, when one is bound (`Image.renderSourceInto`, the same `fit` as the paint); not yet run on real Windows.

8. **The browser host** (`backends/web.zig`, the `prism_web` module).
   - *Toolchain.* Plain wasm32, freestanding or WASI, with no emscripten. The host's whole need is one
     import namespace of its own (`log`, `quit`, `clipboard`) and its exports, so it is the same for both OS tags. A
     program that wants `std.Io` files or `std.debug` builds for WASI and its page supplies the WASI
     object; one that wants neither builds freestanding and takes `prism_web`'s log and panic handlers
     as its `std_options`. On WASI the reactor exec model is required and checked at compile time: a
     command's `_start` exits the instance when `main` returns. The page loader merges the caller's
     import namespaces with its own, so a program attaches whatever else it needs.
   - *Entry.* The program keeps its ordinary `main` calling `runApp`. On wasm `runApp` builds the tree,
     registers the instance's one session and returns; `main` returning is not exit. The page calls the
     start export std provides (`_initialize` on WASI, `_start` on freestanding), then drives. One wasm
     instance is one window: a second `runApp` in an instance is `error.AlreadyRunning`, and a page with
     two canvases instantiates the module twice. `Options.mode` defaults to the target's interactive
     projection (`.window` on wasm, `.terminal` elsewhere). On wasm `.terminal` and `.native` are
     `error.Unsupported` and `.semantic` writes the projection through `log`.
   - *The ABI is scalars.* `prism_web_abi`, `_resize(w, h, dpr_milli)`, `_frame(now_ms) flags`,
     `_pixels`, `_damage`, `_pointer(kind, x, y, button, buttons, mods) flags`, `_wheel(x, y, dx, dy, unit, mods) flags`, `_key(key, action, mods) flags`, `_translated(wire)`,
     `_text_buf`/`_text(len)`, `_text_anchor`, `_focus_rect`, `_focus(bool)`, `_key_code(i)`, `_semantic`,
     `_mirror`, `_act(key, verb, generation)`, `_a11y(on)` and `_system_colors(bg, fg, accent, danger, hover, border, bevel_light, bevel_dark, flags)` (the system theme's host colours, ABI 10).
     `_key_code` hands the page the DOM `code` string of each `Key` from a table that cannot compile
     with a key missing, so the page builds its map from the module it loaded and no second list exists
     to drift. `_semantic` hands out the `SemanticWire` bytes, so a page-side reader (a test, an agent,
     an accessibility mirror) reads the structured projection; the mirror itself, with its own unbounded
     stream (keys, rects, kinds, verbs), is `accessibility-web.md`: `_mirror` hands that stream out,
     `_act` runs a screen reader's activation or focus move on a node by key and generation, `_a11y`
     switches it, and `_frame` answers a `semantic` bit when the stream's generation moved. No export may be entered while another
     is on the stack. A result wider than a scalar is a descriptor of `u32`s in the module's memory, valid
     until the next export (`_pixels` `{ ptr, w, h }`, `_text_anchor`, `_focus_rect` and `_damage` `{ x, y, w, h }`, `_key_code`,
     `_semantic` and `_mirror` `{ ptr, len }`).
   - *Present.* A painted frame is converted in wasm into a session-owned RGBA8888 buffer with opaque
     alpha, only inside the frame's damage; the rest of the buffer already holds the frame before. `_damage`
     reports that rect and the page hands the buffer's view to `putImageData(img, 0, 0, dx, dy, dw, dh)`,
     so neither the conversion nor the upload is whole-frame. The buffer is always complete, so a page may
     present all of it. A resize clears the canvas, and the first frame after it is a whole-surface damage.
     Whole-frame present was the first cut, on the reasoning that it fits 16.6 ms; the measurement above
     (paint dominates, conversion is 20-28%) overturned it. The page re-derives its view whenever
     `memory.buffer` changes identity, because growing wasm memory detaches every view. The ABI version is 8
     (2 added `_damage`, which a page that presents the damage rect needs; 3 the pointer stream below; 4
     the three mirror exports, which a page that mounts the mirror needs; 5 the clipboard import; 6 the
     `context` pointer kind and the translated Menu-key request, "Context requests" below; 7 `_translated` takes a
     keystroke in wire form, `Keystroke.toWire`: a text scalar, or `0x80000000 | mods << 8 | key ordinal`, so the
     `0xF0xx` and C0 command codes are gone and a page built for 6 is refused; 8 the composition: preedit and
     take_composition_cancel).
   - *Fonts are prism's.* The bitmap face at an integer scale, or an atlas baked from the embedded face
     or the program's own TTF. Never browser text: measure and draw must read the same metrics, and the
     buffer is the one thing presented. A script the surface's face lacks does not render, so a program
     that accepts such text supplies a face that has it.
   - *Size.* The session works in device pixels. The page reports the canvas backing size and the device
     pixel ratio; the ratio scales the box model (`PixelMetrics.scaledFor`) and picks the bitmap face's
     integer scale.
   - *Keys.* With the canvas focused, each `keydown`/`keyup` is an edge by `code`; an unconsumed press
     translates from the event's `key` to a keystroke: a named key (Enter, Tab, Backspace, Escape, an arrow, Home,
     End, a Page key, the Menu key) as a chord with the event's modifiers, built from the module's key map
     (`translateKey(ev, app.keyMap())`), a character as text (Ctrl+Alt with a printable key, which is AltGr on Windows browsers, too; Alt with an ASCII letter is a chord the host declines, so no text, while macOS Option's composed character stays text), Ctrl or Cmd with a letter as that letter's Ctrl chord. With a text control focused, DOM focus sits on the host's input
     element (one transparent `<textarea>`, one line, placed at `_text_anchor`'s caret rect each frame),
     command keys still translate, and printable keys are not translated, so text enters once: it arrives
     through the element's `input` events and, for a composition, as the one string `compositionend`
     commits. The element stays the IME's input element and its anchor; the composition text it holds is
     forwarded on each `compositionupdate` (`prism_web_preedit`: the UTF-8 string and the caret's byte offset) and drawn
     on the canvas by the focused control; `compositionend` clears it, then commits. Keys are not forwarded
     between `compositionstart` and `compositionend`. After each frame the page asks `prism_web_take_composition_cancel`:
     an internal focus move committed the composition, so the page ends the browser's with `blur()` / `focus()`
     and swallows that `compositionend`.
     A consumed or translated key has its default prevented; any other keeps the browser's. The clipboard
     chords map to the in-toolkit slot, as on every host; the OS clipboard is a host service (`prism.clipboard`, below). An arrow key is offered to the focused control
     (a Slider steps, a TextInput moves its caret) and never moves the ring: a decline is not consumed (`FocusRing.handleArrow`, the one rule every host that routes translated keys shares; 01M9VBGEE); a text control that
     declines Left or Right is at its edge, and the arrow stays in the field (Up and Down too for a multi-line one, a TextArea, which alone answers `VTable.text_multiline`; a TextInput declines them). Shift-Tab is the Tab chord with Shift. The canvas holds DOM focus whenever the focused
     control takes no text, so a touch device raises its keyboard only for a text control. With the
     accessibility mirror on, DOM focus sits on the mirror element of the focused control instead and the
     canvas is `aria-hidden`.
   - *Leaving.* A browser window is not quit by a key. An Escape nothing claims releases DOM focus from
     the canvas, which is also what keeps the wrapping ring from trapping a keyboard user. The quit flag
     ends the session: frames stop and the page is told through `quit`.

9. **What each tier can prove.** Host unit tests cover the session, the gate, the edge table, the RGBA
   conversion and the export bodies, which are plain functions over a session (`web_core.zig`). A Node
   harness loads the built `.wasm` of both OS tags with the page library's DOM-free half and a recording
   canvas stub, and asserts on the real ABI: pixels, idle frames, edges, pairing on blur, the view
   surviving memory growth. Real DOM event values, IME, HiDPI and what the canvas shows need a browser
   and are checked there, outside the gate. `scripts/web-shot.sh` (orchestrator-run) is the automated part:
   it serves the page, screenshots it in headless Chromium and asserts the demo picture is on screen at
   the requested size, and absent when the `.wasm` is missing. `scripts/web-check.cjs` (orchestrator-run,
   Playwright on Chromium, Firefox and WebKit) automates what a synthetic browser can reach: real scale
   factors 1, 1.5, 2 and 3 (canvas backing is the device-pixel box; a click at a button's edge activates it),
   touch taps (activation on release; the text element is the active element only while the TextInput has
   focus), a held key released by a blur, Escape then Tab leaving the demo, an IME composition inserting only its
   commit (CDP, Chromium), and exactly one context request per right-click, Menu key and Shift+F10. What a person
   still has to see (a real IME's candidate window, a real panel's crispness, a touch device's soft keyboard,
   Safari itself) is hands-on, on real browsers, each recorded seen / not seen:
   - typing in the TextInput with a CJK IME: the candidate window sits at the caret and only the commit
     inserts;
   - a HiDPI display or 200% zoom: the picture is crisp and hit targets are correctly sized;
   - touch: a tap activates on release, and the soft keyboard rises only for the TextInput;
   - held arrow keys on the Image, then alt-tab away while held: the held count returns to 0;
   - Escape with nothing claiming it moves focus out of the canvas, and Tab continues through the page;
   - Firefox and Safari, not only Chromium.

**Rejected.**
- **Emscripten.** Steelman: libc, a virtual filesystem, audio and a main-loop shim arrive ready-made.
  prism uses none of them, its std log and panic paths do not link there, and it brings an external SDK
  into a tree that has no C. The loop shim is the same inversion this design makes in the library.
- **Keep the loops blocking under Asyncify, JSPI or a worker with `Atomics.wait`.** Steelman: `runApp`
  blocks on every host and no loop is restructured. Asyncify is an external post-link pass with a size
  and speed cost; JSPI is not in every engine; the worker needs shared memory, hence cross-origin
  isolation headers a static host may not send, and text input needs the main thread's DOM regardless.
  The native arm already gave up the blocking shape, and the C ABI hosts need the stepped one.
- **Compile `prism_c` to wasm and make the page a C ABI host.** The seam has the right shape, but the
  library is hosted-only (it needs libc) and builds trees through handles, which a Zig program does not.
  Its session is what is reused.
- **A DOM-widget host.** Real `<button>`s with the platform's accessibility and text are Projection 3
  for the DOM: a separate per-toolkit host, and what `.native` would mean on wasm. It does not present
  Projection 2 and gives a frame-rate picture nothing.
- **Leave `on_tick` without time; let the program find a clock.** Freestanding wasm and platform-free
  Enix code have none, so the program would name its backend, and a clock read is a worse frame time
  than the one the display hands the host.
- **Translated identity for edges** (a break carries the character latched at make, Enix's wire shape).
  It needs the make/break latch to survive a modifier change mid-hold, and it moves a key matrix or a
  joypad with the user's layout. Where a host has only translated identity it maps the character back
  to its US-layout position.
- **One typed key event replacing the `u21`.** Steelman: one transport, honest modifiers. A terminal,
  an agent's `type` verb and the C ABI carry text with no physical key, and IME text has no key at all,
  so every such source would fabricate the edge half. The two channels also owe different guarantees:
  pairing for edges, none for text. The translated channel itself is typed (`Keystroke`), which
  fabricates no edge.
- **A separate live-surface control beside `Image`.** The paint is the same blit; liveness is how often
  the program invalidates; focus and edge handling are per-instance hooks any control may set.
- **In-tree IME preedit.** The composing string, its candidate window and reconversion are platform
  state, as a native EDIT's caret is (§3a item 2); only the commit is model text.
- **Convert pixels in the page, or make `PixelSurface`'s channel order a comptime parameter, or upload
  through WebGL with a swizzle.** The page loop puts the hot pass and its correctness outside host
  tests; a comptime order forks every color constant and golden and still owes opaque alpha; WebGL adds
  a context and its loss handling to save one linear pass.
- **Damage rectangles in the present.** The paint is whole-surface, so a rectangle could only come from
  comparing frames, which costs what the conversion costs. Damage belongs in the paint, not the present
  (01M8NKJ9C measures whether it is owed).

**Invariants.**
- Text is never a command: routing reads chords only.
- Every host's frame is tick, quit check, gate, raster, present, in that order; a present happens only
  for a painted frame.
- A session takes surface pixels and returns surface pixels in both looks.
- Every consumed `down` is followed by exactly one `up` to the same recipient.
- One physical key event enters the tree on one channel: an edge, or a translated key, never both.
- Only committed text enters the tree.
- A click activates on release over the control the press landed on.
- A wasm instance holds one session; exports never nest.
- The page holds no view of wasm memory across a call that may grow it.
- The page's key map and the module's `Key` table are one table.

## The pivot: a layout-context (the backend-parameterized Measure), done right

The decision that gates projections 1b/2/3 is **what produces layout numbers**. The right shape is a
**`LayoutContext` threaded through `measure`** (and through the spacing constants), not a global:

```
// passed into measure; carries the metric + the unit's spacing tokens
const LayoutContext = struct {
    textExtent: *const fn (str: []const u8, style: TextStyle, avail: Size) Size, // wrapping/ellipsis-aware
    lineHeight: *const fn (style: TextStyle) u16,
    inset:      *const fn (kind: InsetKind) Thickness, // border/padding/chrome in THIS unit
};
```

- **Cell** (default, in the library, pure): `textExtent` = `displayWidth`; `lineHeight` = 1; insets = the
  current cell constants. Every terminal **and the cell-on-framebuffer** backend reuses it unchanged —
  *this is the "most targets reuse one measurer" case.*
- **Self-pixel**: a font measurer (glyph advances, line height) — shared across hosted pixel targets.
- **Native (Win32)**: `textExtent` via `GetTextExtentPoint32`, **plus** the backend's separate
  preferred-size pass for self-sizing controls (see above) — *this is the "Windows uses the Win32 API one"
  case*, but note native needs both a metric **and** an identity-keyed deferral the function can't model.

**Built 2026-06-19 (v1).** The protocol change landed: `measure` now takes a `LayoutContext` by value
(`core/layout.zig`), threaded through every control to its children; `core.layout.cell` is the pure
default (`textWidth` = `displayWidth`, `line_height` = 1), so all behaviour is preserved exactly (52
tests unchanged). `TextBlock`/`Button`/`Checkbox` measure their text *and drawn chrome* via
`ctx.textWidth`; `Border` derives its frame inset from `ctx` (one glyph wide × one line tall) and stores
it for arrange. v1 carries just `textWidth` + `line_height`; the richer signature below (style + avail
for wrapping/ellipsis, explicit `inset`/`lineHeight` queries) is the tail, added when a pixel/native
context needs it.

Why threaded, not global (the `glyphs` precedent cuts the other way): a global mutable metric (like
the `glyphs` tier, a process global) precludes **two projections / windows in one process** (multi-window, mixed
DPI), is non-re-entrant if a measure triggers a signal that triggers a measure, and makes layout tests
non-hermetic (the `glyphs` global already forces every test to `defer` the `Restore` token of `glyphs.force`). Threading it means
**changing the `measure` vtable signature** — cheap now at 6 controls, expensive after Enix multiplies
them, so this is the do-it-early call (`known-need-beats-speculation`). The `glyphs` tier is the
*precedent for backend injection*, but is itself a cell-only policy that does **not** carry to pixel/native.

`Track.fixed` is the seam's blind spot: it's an app literal. Lean toward authoring the whole tree in an
**abstract unit** (`.dip(n)`) that the context scales (×1 for cells, ×N for pixels), so one tree serves
all projections without per-projection app rewrites.

## Platform-free purity rule (non-negotiable)

The library core never gains a syscall or an HWND. All platform knowledge — detection, native widgets,
native metrics, the injected `LayoutContext` — lives in `backends/`, which may pattern-match the
(platform-free) control tree. A native backend knowing the control set is fine; a control knowing about
`BUTTON` is not.

## What each projection reuses

| | combinators | reactivity | semantic/cap | prism renders? | needs |
|---|---|---|---|---|---|
| **Cell / terminal** | ✓ | ✓ | ✓ | yes (cells) | — (shipped) |
| **Cell / framebuffer** | ✓ | ✓ | ✓ | yes (cells→bitmap) | a bitmap-font blit |
| **Self-pixel** | ✓ | ✓ | ✓ | yes (rasterized) | font/shaping stack + `RenderTarget` + 2nd render body/control + frame clock |
| **Native** | ✓ (drives `SetWindowPos`) | ✓ (Signal↔HWND) | ✓ (→ UIA, real bridge) | **no — OS paints** | a per-toolkit host: own pump, focus reconcile, preferred-size pass; discards scheduler/diff/FocusRing |

## Recommendation + sequencing

1. **Done:** cell/terminal + cross-platform terminal backends.
2. **Introduce the `LayoutContext` protocol change now**, with the cell context as the pure default —
   cheap at 6 controls, host-testable, and the pivot for everything else. As part of it, re-source the
   baked constants (Border inset, Button chrome, per-line height) from the context and decide
   `Track.fixed`'s unit (lean: abstract `.dip`).
3. **Cell-on-framebuffer** is the Enix console path — reuses the whole render path, no font stack. Do
   this for Enix rather than waiting on proportional pixels.
4. **Self-rendered pixel (native widgets)** — **BUILT** as the native-widget dual-mode arc (below): the
   `LayoutContext` measure-pivot, the per-control `paint` bodies, and the session-wide cell↔native switch
   (Enix's `render-mode.md`). Text renders through the bitmap font by default or the
   proportional TTF path opt-in per surface (the font note below).
5. **Native widgets (OS-hosted, Projection 3)** is a per-toolkit side-arc (native look on Win/mac/Linux),
   off the Enix path — built for win32 as its own framework (§3); AppKit/GTK only if a native app on
   those platforms becomes a goal. NOT what §4 builds: on Enix prism *draws* the widgets
   (Projection 2), it does not host OS widgets.

## The native-widget arc — Projection 2, dual-mode (built)

The requirement: prism controls should render as **graphical native-looking widgets** (beveled buttons,
sunken textboxes, etched frames, proportional text — the USER32/AppKit *look*, drawn by prism), **with the
cell/terminal renderer remaining a first-class option** — a program may render as cell, as native, or have
both available, selected by program and/or theme. There is no good reason to forbid either selection axis,
so both are supported (the purity rule already forbids the global that would block per-window mixing).

**The seam — a second optional `paint` vtable, cell-fallback (the doc's option b).** Controls keep their
existing `render(*Surface)` (cells). A control *may* additionally implement `paint(*PixelPainter, Rect,
*const Theme)` to draw itself as a native widget. The pixel projection: if a control implements `paint`,
call it; otherwise fall back to the existing `CellAdapter` (cell→pixel font blit, the §1b path, already
built in `render/pixel_surface.zig`). This gives **incremental adoption** (port controls one at a time —
an unported control still renders, just cell-rasterized) and **inherent dual-mode** (the cell path is never
removed; it is the fallback *and* a deliberate aesthetic). Chosen over a `RenderTarget` abstraction
threaded through one render body because you cannot rasterize a `Border`/`Button` frame from its cell
output — native needs a *separate* paint body anyway, so a second vtable is the honest shape.

**Mixed-subtree dispatch — the recursion (`paintNode`).** A native container (Border/GroupBox/Card/
TabControl) paints its *frame* natively but must still show its *children* — which may each be native or
cell, independently. So the pixel dispatch is a **recursive tree walk**, not a flat root-only dispatch:
for each node, if it paints native, draw its frame clipped to its arranged pixel rect, then descend into
its children (each resolved native-or-cell afresh); if it's a cell node, rasterize its subtree through the
`CellAdapter`. Three invariants make the interleave correct: **clip nesting** — every node clips to its
ancestor chain's intersected rects (`clip ∩ node.rect`), so a child can never paint outside its parent;
**no double-flush** — a cell region is rasterized by exactly the *topmost* cell node covering it (an
`ancestor_flushed` flag threads "my cells were already flushed", and a cell node so-marked skips its flush
but still recurses, so a *native descendant under a cell parent* can overpaint its pixels — native > cell >
native composites); **dual-mode** — backend selection is per-*surface* (the policy resolves the same for
every node), so a force-cell / cell-theme surface never enters the recursion at all: the root takes the
single whole-surface `CellAdapter.flush()`, byte-identical to the legacy flat path. A cell subtree under a
native parent is rasterized by `CellAdapter.flushRegion(pixelRect)`: the caller renders the whole cell tree
into the adapter's cell surface up front (unchanged contract), and the dispatcher flushes only the cells
covering that node's arranged pixel rect (snapped *outward* to cell boundaries — the adapter is a cell grid,
so a cell child of a native frame must be arranged in the frame's interior, inset off the frame's own
pixels, exactly as the cell `render` already insets it).

**The outward snap chooses which cells to CONSULT; `region` bounds the PIXELS written.** These are two
different rectangles and conflating them breaks the clip-nesting invariant above from underneath. A region
whose height is not a whole multiple of `line_height` covers a partial final cell row: that row must be
consulted (its top rows are genuinely inside the region) but painted only as far as the region reaches.
Painting the cell in full writes up to `cell − 1` pixels outside the node — over whatever the paint order
put there, with no clip to stop it, because the glyph blit writes straight into the pixel buffer and is bounded
by the SURFACE, not by the node. The same applies at the top/left edge, where `floor` can start a cell above
the region; there the glyph belongs to a cell whose origin is outside the region, so only its in-region
background may be painted, never the glyph. Metal-found on the 1000HA 2026-08-25 (01M0WYPJQ): progman's
TabControl fill region (h=548, cell 16) spilled `16 − (548 mod 16) = 12` rows onto the bottom-docked
`StatusBar`, erasing the bar's own frame edges and the top of every glyph — "Tab: switch" read
"lab. switch" for as long as that chrome had existed. Nothing in the layout was wrong: measure, arrange,
the paint rect and `inner` all agreed; the pixels were simply repainted afterwards by a sibling that had
been asked to paint a smaller area than it did.

**The content-owning paint leaf (`VTable.paints_subtree`).** A container whose *content* is its rows —
`List`, `TableView` — paints the whole control itself (frame, header, every data row/cell) inside its one
native `paintFn`. For those, the `paintNode` walk **must NOT recurse into the children**, or every row
renders **twice** (once by the container's paintFn, once by the per-child descent) — the doubled-list
hazard. So a node that `paintsNative()` *and* `paintsSubtree()` is a **paint leaf**: `paintNode` paints it
and returns without descending. This is the structural distinction between a *layout* container (frame +
independently-painted children — recurse) and a *content* container (the rows ARE the control — don't
recurse); the flag, not the control type, draws the line, so the walk stays type-agnostic.

**Backend selection — theme-default + program-override.** A `Theme` carries *both* cell tokens (palette,
the one-color bevel `Theme.bevelCell`) *and* native-widget metrics (the bevel edges — see the
calculated-offset bevel below — plus the `PixelMetrics` border/corner/padding widths + a font style). The active
**render backend** (cell-rasterize vs native-paint) is a per-surface choice: a theme implies a default
("terminal" vs "native" theme), and a program may override it (a graphical app forcing native regardless of
the system theme). No conflict — the theme supplies colors/metrics for *whichever* backend runs; selection
is orthogonal. Per-surface, never global (multi-window mixed-mode must work — the purity rule).

**Foundations in place** (why this is buildable, not a from-scratch engine): the `LayoutContext`
measure-pivot is built (per-projection metrics threaded, not global); `render/pixel_surface.zig` +
`CellAdapter` give the pixel target + the cell fallback; `Theme.bevel(elevation)` returns pixel lit/shadow
edges. Text renders through the fixed bitmap font by default, with the proportional TTF/atlas path
available opt-in per surface (embedded `prism.ttf` + an atlas-faced `FontMetrics` → `drawTextAtlas` — see the font
note). The arc was *wiring + per-control paint bodies + a theme metrics extension*, not a new rendering
stack.

**Costs / deferred:** a **frame clock** (Projection-2 cost c) is needed only for *animated* affordances
(hover/press/focus transitions) — static native widgets work without it, so it is a late slice. **Mouse
input** is a hard prereq for *interactive* native widgets (they are mouse-first) — that is the existing
click→invoke wiring (`hit_test.zig` library-half done; the Enix-wiring half is tracked separately) — a
parallel dependency of the interactive demo, not of the render slices themselves. **Maintenance**: this is
a third live render path (cell-terminal, cell-framebuffer, native-pixel) — the cell-fallback keeps the
test surface bounded (an unported control needs no native test), but each ported control carries a golden
pixel-buffer test. **A BEHAVIOR change to a multi-projection control must land — and be TESTED — on
every face it has** (`renderFn`, `paintFn`, the native widget arm): the 2026-08-14 `follow_tail` fix
went to the cell render with a cell test while the consumer's live face was the windowed-PIXEL
`paintFn`, so the fix "passed" and the shipped face stayed broken. The test the gap needed is cheap
and generic — paint the same content under both behavior stances and assert the outputs DIFFER.

**The arrange-unit contract (the mixed-tree invariant).** The mixed-subtree recursion (`paintNode`) is
correct *only given consistent rects*: a native node interprets `control.rect` as raw pixels; a cell node's
region is rasterized by `CellAdapter.flushRegion`, which maps that pixel rect back to the cell grid the cell
`render` wrote into. For those two to agree, a cell child's pixel rect must land on cell boundaries matching
where its cell `render` placed its glyphs. The settled contract: **arrange the whole tree once on the
matching `LayoutContext` for the active mode** — the pixel context in native mode (a Border inset = one glyph
× one line = `cell_w × line_height`, so a child lands at pixel `(8,8) = cell (1,1)`), the cell context in
cell mode — and render the cell tree into the adapter from that *same* arrange. A **single pixel arrange that
serves both a real cell leaf's `render` AND the native `paintSurface` recursion is impossible** — the same
`rect` cannot be cell coords for one and pixel coords for the other. So the resolution is two-pronged: make
every paint-capable node paint natively with no per-control opt-in (the recursion paints them in pixels; no leaf participates as a cell
node — the only paintless node left, a layout-only `StackPanel`, contributes only harmless `fillBackground`
blanks), and for the dual-mode toggle **re-arrange on the matching context per mode**, lifting the harness
cell-coord click back into the active unit (`×cell_w` in native, identity in cell). Cell mode then stays
byte-identical to the legacy `CellAdapter` flush. Host-pinned by the S10 byte-identity tests in
`src/render/pixel_surface.zig`.

**The sizing rule.** A control measures in the units it is arranged in, so the arranged rect is the painted rect in
every projection. Every literal size comes from a `LayoutContext` helper: `nativeControlH` / `nativeLinesH(n)` (n lines
plus the bevel and padding, under `pixel`), `fieldInset` (the per-side bevel + padding), `scrollbarThick`,
`indicatorW(glyph)` (a drawn glyph's width) and `textWidth`; a bare number in a `measure` is a cell count. A composite
whose header is measured stores the resolved height (`Accordion`, `Expander`, `DatePicker`) and arranges and paints from
it. The measure memo compares the whole context, and `LayoutContext.generation` is the part a host owns: a host that
changes a metric behind the same pointer (a DPI change rewriting `PixelMetrics`, a font swap) bumps `generation`, or the
memo serves the old sizes. `layoutContextNative` sets `sash_px` to `layout.sashGripPx(bevel_width)` so a SplitView's gap,
hit zone and painted grip are one strip.

The slice ladder lives in the tracker (the native-widget render arc); this section is the *why*.

### The native-paint mechanisms — why each has the shape it does

These are the durable shapes the realized native projection settled on; the *why* outlives the build.

- **No per-control native opt-in.** A paint-capable node on a `.native` surface always paints natively
  (`paintEngages` is `theme.pixel != null`). The old per-node `native_paint` flag had no correct false state: a
  node left false painted nothing and flushed nothing (a blank hole), and falling back to its cell render is wrong
  in a tree arranged in pixels. Pixel hosts therefore do no per-control setup; the surface's `BackendPolicy` is the
  only switch.

- **The calculated-offset bevel (`shade` + `bevelPairPx`).** A bevel needs a lit edge and a shadow edge. A
  theme could name *both* — but two independent color tokens drift (a theme author can pick a "shadow" that
  isn't actually darker than the lit edge, and a bevel that doesn't get darker toward the shadow reads as a
  bug). So a theme names **only the lit edge** and the shadow is **derived**: `PixelPainter.bevelPairPx`
  resolves the lit color (e.g. `bevel_light`) and computes the shadow as `shade(light, bevel_shadow_pct)` (a
  fixed proportional darken). One degree of freedom, not two — the shadow is *always* a correct offset of
  the lit edge, so a bevel reads as a bevel against **any** background (the hacker theme can set
  `bevel_light = green` and the derived darker-green shadow still reads correctly). This is the pixel
  counterpart to the cell projection's one-color `Theme.bevelCell` (cell can't show two tones; pixel derives
  the second from the first).
- **The `PixelMetrics`-aware native measure (`layoutContextNative` / `nativeControlH`).** A native control's
  height is not its text's line-height — it is the text **plus** the bevel walls and control padding. So the
  native measure pivot threads `PixelMetrics` (bevel width, control padding, box sizes) into the
  `LayoutContext` (`layoutContextNative`), and a control sizes itself bevel-inclusive via the shared
  `LayoutContext.nativeControlH` formula. *Why this matters:* a measure that returned only the text height
  would arrange controls too short, so the painted beveled box would overflow its arranged rect — overlapping
  neighbours and breaking hit-testing. Measuring the chrome the paint body draws keeps the arranged rect ==
  the painted rect (so a Processes-tab button hit-tests where it looks).
- **The native-paint primitive toolkit (`pixel_surface`).** Every native `paintFn` is built from a small
  shared vocabulary rather than open-coding pixel math per control: `beginPaint` (resolve painter + clip +
  bevel-aware geometry, returning null when paint is disengaged — the single early-out that makes a
  paint-disabled surface a no-op), `sunkenField`/`raisedPanel`/the bevel helpers (the recessed/raised well, returning the content rect),
  `ink`/`fill` (resolve a theme color token to an `Rgba` for stroke vs area), `rowText`/`rowBand` (a list row
  drawn for its `RowCue`), `arrowIn` with the `spinAffordance`/`dropAffordance` built on it, and `centerOffset`
  (center content within a span). DRY by construction: a bevel/color/centering fix lands once
  in the toolkit, not in N hand-rolled paint bodies, and every control's native look stays consistent.
- **Native scroll / virtualization at cell-parity.** A native `List`/`TableView` paintFn honors the same
  `scroll_top` + cursor-follow the cell renderer uses, and **virtualizes** — it paints only the rows in the
  viewport (from `scroll_top`, minus a small overscan, stopping past the visible band), not the whole model.
  Keeping the native scroll math at *parity* with the cell path (same first-visible/cursor-follow rule) is
  what lets cell and native modes stay interchangeable views of one scrolled model — the mode switch never
  changes *which* rows you see, only how they're drawn.
- **The pixel scroll-origin primitive (`PixelSurface.origin_y`).** A `ScrollViewer` renders its child into a
  private scratch surface and blits the viewport window; the cell path bands that scratch to the *viewport*
  height (not the child's) via `core.Surface.origin_y` so a 100 000-row child costs `viewport_h` rows, not
  `child_h`. The pixel path needs the same memory bound (a pixel scratch is `4 × line_height ×` heavier per
  row), so `PixelSurface` carries an `origin_y`: a write to absolute pixel row `y` folds to buffer row
  `y − origin_y`, rows outside `[origin_y, origin_y + height)` clipped — the pixel twin of the cell primitive,
  honored uniformly by `put`/`get`/`fillRect`/`blit`/the text seam AND by `CellAdapter.flushRegion` (so a
  mixed cell/native child bands correctly). **Why the origin is cell-aligned, not the raw scroll offset:** a
  cell is indivisible, so the cell-adapter buffer can only fold on whole-cell boundaries; the origin is
  therefore snapped down to the nearest line (`⌊scroll_y / line_h⌋ · line_h`), the scratch is sized to
  `viewport_h + line_h` (one extra line of overhang), and the *sub-cell remainder* is applied as the blit
  read-offset. That is what makes a native scroll a **sub-cell pixel** translate (smooth, not row-quantized)
  while keeping the scratch viewport-bounded — the cell path can only ever scroll by whole rows; the pixel
  path gets true pixel-granular origin for free from the same banded scratch.

### Proportional text — the TTF convergence (the two coexisting font paths)

The native projection carries **two font paths**, chosen per surface: a **fixed bitmap font** (the 8×16
`BitmapFont`, the default — legible in beveled rows) and a **proportional TTF path**. Why two, not a
replacement: the bitmap path is allocation-free and freestanding-trivial (it stays first-class for a bare
console), while the proportional path is what reaches the true USER32/AppKit *look*. The seam that keeps
them from forking control code: a control's paint body only ever calls the generic `PixelSurface.drawTextPixel`
(via `PixelPainter.drawText`); that one function switches on `FontMetrics.face` — `.bitmap` → the
fixed-cell blit (byte-identical to before), `.atlas` → the proportional `drawTextAtlas` (variable advance +
baked kern + AA coverage). So proportional is a per-surface toggle, not a
control rewrite, and multi-window mixed-mode stays possible (per-surface, never global — the purity rule).

The measure side matches via `atlasLayoutContext(atlas, …)` (the atlas's advances + line-height), so a tree
arranged for a proportional surface and one drawn on it agree. The atlas is **codepoint-keyed and
self-contained** — it retains no `TtfFont` — so kerning is baked at build time into a codepoint-pair table
(`GlyphAtlas.kern_pairs`), not looked up live; a font with no `kern` table bakes zero pairs and the path
collapses to pure proportional advance. The default asset is the embedded `prism.ttf` (`render/font.zig`),
with `AtlasCache` memoizing one baked atlas per pixel size (LRU-bounded; each atlas is its own allocation, so a
returned pointer stays valid until that size is evicted).

An atlas is placed on the **baseline**, not at the line-box top: `GlyphAtlas.ascent`/`descent`/`line_gap` come
from the font's `hhea`, `line_height` is their sum, and a glyph's ink starts `ascent - bearing_y` rows below the
line top (`bearing_y` is signed), so descenders and an underscore hang below the baseline row. A glyph's coverage
is **blended** over the pixel under it (zero coverage writes nothing), and a run's background, when it has one,
is cleared once over the run's advance extent before the first glyph; a transparent run
(`drawTextPixel(..., bg = null)`, what Button's gradient label and Checkbox's hovered mark use) leaves the
pixels around the ink alone. `fromTtf` skips a glyph the rasterizer refuses (`Truncated`/`Malformed`/`OutOfRange`:
it draws as `.notdef`) rather than failing the atlas, and refuses with `error.SizeUnsupported` a glyph or sheet the
`u16` entry/sheet fields cannot hold.

**An atlas face has no cell glyphs.** `CellAdapter` accepts only a bitmap face, so an atlas surface keeps a second,
bitmap face for the cell grid (`PixelSurface.cell_metrics`, the session's configured `metrics`): the cell look and
every paint-less control rasterize through it while native text goes through the atlas.

*Remaining tail:* the Enix-side adoption that *selects* the proportional backend per surface/theme
(prismdemo/compositor) is separate tracker work; richer AA compositing, complex-script shaping, and bidi are
the deeper convergence follow-ons (a codepoint-keyed atlas + baked pair-kern does not shape). The threading,
the embedded asset, and kerned proportional advance are built (CHANGELOG 2026-07-03).

## Host services: the OS clipboard

`prism.clipboard.setText(utf8) -> ok | sent | unsupported | failed` (`core/clipboard.zig`) is how a program puts text on
the system clipboard. It is the one host service with no tree to hang on: a key, click or tick handler has the
control it serves and nothing of its host, so the service is process-wide and the host that owns the loop installs
what it can do while the loop runs (the shape `glyphs.setDetected` has). A host that installs nothing answers
`.unsupported`, never a silent `.ok`; text that is not valid UTF-8 is `.failed` before any host sees it. Reading the
clipboard is a paste, which each host already delivers as keys or text, so there is no `getText`. `.ok` is only
what a native clipboard confirmed; `.sent` is an escape or request that was emitted and cannot be confirmed (OSC 52,
the browser's async write), so an app words its status "sent to the clipboard" for it and "copied" for `.ok`. The
Windows console host (`term_windows`) has no clipboard window to own `CF_UNICODETEXT` and answers `.sent` through
OSC 52 like any terminal.

| host | how | answer |
|---|---|---|
| native (win32) | `CF_UNICODETEXT`: a `GlobalAlloc`'d NUL-terminated UTF-16 block, LF written as CRLF, `OpenClipboard` owned by the window (`win32_clipboard.zig`, installed by `pumpUntilClosed`) | `.ok`: the clipboard took the block |
| hosted terminal | OSC 52, `ESC ] 52 ; c ; <base64> BEL` through the terminal's output (`clipboard.osc52`), at most 74994 bytes of text (xterm's 100000-byte payload cap; longer is `.failed`) | `.sent`: the bytes were written; a terminal that ignores OSC 52 (legacy conhost, tmux without `set-clipboard on`) drops them silently and the sequence cannot say so |
| browser | the page's `prism_web.clipboard` import (ABI 5): `navigator.clipboard.writeText`, or the `onclipboard` hook; `unsupported` where the page has no async clipboard (an insecure context) | `.sent`: the write was issued; a browser grants it only inside a user gesture (a key or pointer handler) and a later refusal cannot come back to prism, so it is not confirmed |
| Enix console, pixel desktop window, semantic, headless seams | none | n/a: `.unsupported` |

Native lists and trees: a focused SysListView32, SysTreeView32 or LISTBOX receives its keys from the OS, not through the focus ring, so the
pump offers an unmodified Ctrl+C or Ctrl+Insert to a focused `.table`'s, `.tree`'s or `.listbox`'s control as the same chord the terminal
delivers, and swallows it when the control takes it (`win32_keys.dispatchChildChord`, `listCopyChord`). The copy itself is built in:
`List`, `TableView` and `TreeView` copy their selection (`Copy`, `on_copied`; `src/controls/copy.zig`), so an app writes no key handler;
the result is `.ok` on this host. A row context menu ("Copy ID") is the same copy reached from a menu row: "Context requests" below.

## Context requests: the secondary press and the Menu key

`[candidate]` (01M8XBS4N) — all seven steps are built (01M8XMBKD, 01M8XMBKDK, 01M8XMBKE, 01M8XMBKEP, 01M8XMBKF, 01M8XMBKFP, 01M8XMBKG) and gated on a host; it promotes when a right-click and the Menu key each open a TableView row's menu in the terminal, the browser and on a real Windows session (the hands-on list, not yet recorded; the Win32 face is cross-built only). Built as designed apart from these recorded deviations: the Menu key makes one request on Win32 through `VK_APPS` as `Key.context_menu` (item 5); the browser sends the keyboard request from `keydown` and de-duplicates the DOM event (item 6); the C ABI's switch for the router's `synth_context` arrived a minor later than the rest of item 7 (`prism_tree_set_context_synthesis`, ABI minor 8, `c-abi.md` §9h). Where each item lives: 1 and 2 `core.ContextRequest`, `pointer.zig`; 3 `overlay.zig` `routeLoopKey` and `keyboardContextRequest`, the terminal decoders; 4 `table_view.zig`; 5 `win32_context.zig`; 6 `web_core.zig`, `prism_web.js`, web ABI 6; 7 `cabi.zig`, C# `TableView.Context` and `PrismTree.SetContextSynthesis`, ABI minors 7 and 8.

**Problem.** No projection tells a control that the user asked for its context menu. `PointerRouter` delivers a
secondary press only to a per-instance `on_pointer_event`, which a TableView leaves to the program; the native
ListView's right-click and the Menu key reach nothing; the translated key stream has no code for the request. A
program can open a `ContextMenu` (it pushes it into the overlay) but has no event to open it from and no row to
open it for.

**Forces.**
- The request is the platform's gesture, not a button edge. Windows sends `WM_CONTEXTMENU` after the right
  button's release and for Shift+F10 and the Menu key, to the window it happened in, bubbling to the parent, with
  the screen point or -1 for the keyboard. The DOM fires `contextmenu` on press on macOS and Linux, on release on
  Windows, after a touch long-press and for the Menu key. A terminal, Enix's samples and an embedding host that
  forwards raw buttons have only the buttons.
  ([WM_CONTEXTMENU](https://learn.microsoft.com/windows/win32/menurc/wm-contextmenu),
  [contextmenu](https://developer.mozilla.org/en-US/docs/Web/API/Element/contextmenu_event))
- A native ListView handles the right button itself: it selects the row, sends `NM_RCLICK` (whose `iItem` is
  valid only over the first column) and lets `WM_CONTEXTMENU` bubble to the parent with its own HWND in `wParam`.
  ([NM_RCLICK](https://learn.microsoft.com/windows/win32/controls/nm-rclick-list-view))
- The native projection already shows a pushed `ContextMenu` as `TrackPopupMenuEx`, entered from a posted message
  (§3a items 2 and 5), and every other projection shows a pushed one too. Opening is solved; asking is not.
- A row has two indices (`DisplayRow`, `DataRow`). A program's records are data rows, and `prism_cell_fn` already
  reports those.
- A point a program can open a menu at is a point in the root's layout space (cells, surface pixels, or window
  client pixels natively: `c-abi.md` §9c). A control inside a ScrollViewer or an owner-draw island is not arranged
  where it is shown (`pointer-model.md` item 1).
- `on_pointer_event` is the program's slot on an instance. A control type that took it for its own menu would
  take it from an emulator `Image` or any program that set it.
- A visible marker carries every affordance and nothing is revealed only by probing (Enix's `theming.md`,
  "Legible affordances"): a context menu is a shortcut to actions that have another route, never the only one.

**Chosen shape: one request, `Control.on_context_request`, that every host delivers from its platform's own
gesture or the router synthesizes from the buttons; a control answers it by resolving what was asked about and
calling the program, which opens a menu by pushing it.**

1. **The request.** `core.ContextRequest = { x: u16, y: u16, source: pointer | keyboard, hit: ?*Control }`: a point
   in the root's layout space, shown geometry applied, that an overlay push takes unchanged, and for a pointer the
   deepest control under it. `Control.on_context_request: ?*const fn (*Control, ContextRequest) bool` is set by a
   control type, as `on_keystroke` and `on_wheel` are, or per instance by a program on a control that has none. It
   takes no `CapSet`: it opens a view, and each menu row is cap-checked when it runs.

2. **Pointer.** `PointerInput` and `pointer.Kind` gain `context` (appended; the kind crosses the web and C ABIs).
   `PointerRouter` routes it like a wheel: the hit at the point, focus to the nearest ring member at or above it
   (what a `down` does, so the keyboard then acts on what was right-clicked), then outward through `parent` to the
   first `on_context_request` that returns true, which sets `consumed`. A capture held by the primary
   button drops it (that is the primary's gesture), with two exceptions that consume it without making a request: a
   capture held by the SECONDARY button (the control took the press, so the platform's menu for it goes with it), and
   a capture held by an overlay entry (an open menu: a macOS Ctrl+click is a primary press, and no platform menu may
   open over it; the entry is offered the request alone and a ContextMenu answers true). When a secondary `up` is
   delivered to a capture, `swallow_next_context` consumes the next `context` without a request (a browser on
   Windows fires `contextmenu` after the release, when the capture is already gone; on Linux and macOS it arrives
   between press and release); the next `down` clears it.
   Where the platform has no such event the router makes it: a secondary `down` that nothing consumed, released
   (not `missed`, not synthetic) over the control it hit, is one `context` at the release point
   (`PointerRouter.synth_context`, default true: the click gesture's pairing on the other button). A host whose
   platform reports the request turns synthesis off, so each gesture is one request: the browser and Win32. A
   secondary `down` that an `on_pointer_event` took is that control's gesture and makes no request.

3. **Keyboard.** The Menu-key chord (`Keystroke.isContextRequest`: `.context_menu`, or Shift+F10) is
   the translated key for "the context menu of what has focus". `routeLoopKey` offers it as any key (the overlay's
   key owner, the host hook, the focused control's `on_keystroke`); declined, it becomes a request with
   `source = .keyboard`, `hit = null` and the bottom-left of the focused control's shown rect, offered from the
   focused control outward. Sources: the terminal decoders (`CSI 29 ~` and `CSI 21 ; 2 ~`, xterm's Menu and
   Shift+F10; `VK_APPS` and Shift+`VK_F10` on the Windows console), the browser page, the desktop shell
   (`desktop-host.md`), `WM_CONTEXTMENU` with -1 aimed at the window or an island, `prism_tree_key`, an agent.

4. **TableView.** It sets `on_context_request` and exposes the program's hook,
   `on_context: ?*const fn (*Control, row: ?DataRow, x: u16, y: u16, ctx: ?*anyopaque) void`. One model step,
   `requestContext(row: ?DisplayRow, x, y) bool`, serves every projection: it moves the row cursor to the row (a
   right-clicked row is selected, as the OS ListView selects it), maps it through `sortedRow`, calls the hook and
   answers whether one is set, so with none the request continues outward and the platform keeps its default. The
   cell and pixel faces resolve the arguments from the request: for a pointer the `RowItem` at or above `hit`
   (the header or the blank area below the rows is a null row, cursor unmoved) and the request point; for the
   keyboard the cursor row, scrolled into view, and the bottom-left of its shown rect.

   **TreeView** (01M93RDVZ) is the same step over its visible rows: `on_context: ?*const fn (*Control, node: ?*TreeNode,
   x: u16, y: u16, ctx: ?*anyopaque) void` and `requestContext(row: ?usize, x, y) bool`. The cursor moves to the row
   (nothing expands) and the hook gets its node; the blank area, or an empty tree, is a null node. A pointer request
   resolves the row from the point by the tree's own row arithmetic (cell rows, or native pixel pitch and frame
   inset); the keyboard asks about the cursor row, scrolled into view, at the bottom-left of its shown rect.

5. **The native face.** `wndProc` handles `WM_CONTEXTMENU`, which reaches it from any child or island through
   `DefWindowProc`, and from a ListView inside a ScrollViewer because `PrismScrollHost` forwards it (measured: sent to
   that class, `DefWindowProc` does not hand it up); no router on Win32 synthesizes. By `wParam`:
   - a `.tree` child (01M93RDVZ): the item is `TVM_HITTEST` at the point (null off every item), or for -1 the selected item
     (`TVGN_CARET`) with the bottom-left of its `TVM_GETITEMRECT`; the item's row is the `lParam` `populateTree` stored on
     it, handed to `TreeView.requestContext` with the point mapped as a table's is;
   - a `.table` child: the row is `LVM_SUBITEMHITTEST` at the point (any column), or for -1 the focused item
     (`LVM_GETNEXTITEM`) with the bottom-left of its `LVM_GETITEMRECT`; the point is mapped to the top-level's
     client pixels and handed to `TableView.requestContext`. The backend runs no copy of the model step;
   - the window itself or an owner-draw island: a pointer origin is a `context` input to that surface's router in
     its own space (`win32_coords.zig`); -1 is `routeLoopKey(.., Keystroke.key(.context_menu), ..)`. The Menu key makes ONE
     request there: `VK_APPS` is `Key.context_menu` in the key-edge table, no control takes that edge, so the pump
     dispatches it and the OS's `WM_CONTEXTMENU(-1)` is the request (the edge path makes none; a verify test counts);
   - anything else, or a request nothing took: `DefWindowProcW`, so an EDIT keeps the OS's own menu.

   The decisions (origin from `lParam`, row from the hit item and the focused item, anchor from an item rect) are
   `win32_context.zig`, host-tested with no extern, as `win32_keys.zig` is. The menu needs nothing new: the
   program's push is realized by the overlay reconcile as `TrackPopupMenuEx` from its posted message, which is
   also what makes pushing from inside the `WM_CONTEXTMENU` handler safe.

6. **Browser.** `[built]` (01M8XMBKF) The page listens for `contextmenu` on the canvas, the text element and the
   mirror container. One from a pointer is `prism_web_pointer` with kind `context`; one from the keyboard is
   `prism_web_translated` with the Menu-key chord, sent from the key's own `keydown` (`translateKey` maps `ContextMenu` and
   Shift+F10 to it, plain F10 stays the browser's), not from the DOM event, because a browser's keyboard
   `contextmenu` is not reliably told from a pointer's (it fires on keydown on macOS and Linux and after the
   keyup on Windows). The page therefore remembers the press: a `contextmenu` within a second of a context key's
   `keydown`, until a task after its `keyup` or any pointer press, makes no request and only has its default
   prevented, and a held key's repeats ask for nothing, so one press is one request. A pointer one has its
   default prevented only when the answer says a control took it, so the browser's own menu stays wherever no
   control wants one (the translated key is prevented as every translated key is: the page cannot tell whether a
   control took it). The session's router does not synthesize (`WebApp.init` turns `synth_context` off). A
   `contextmenu` on a mirror element with no key before it (an assistive technology) is left to the browser; an
   `act` of `focus` first is not built. Web ABI 6 (translated as the Menu-key chord since 7). Measured in `scripts/web-check.cjs` (Chromium 153, Firefox 155,
   WebKit 26.6 on Linux): Playwright's Menu key and Shift+F10 raise no `contextmenu` at all, so the keydown-versus-keyup
   order of a real keyboard's event is still unobserved; the de-duplication is proved by replaying the event in the
   keydown's and the keyup's own task.

7. **C ABI and C#.** `prism_tableview_on_context(c, fn)` (and, at minor 11, `prism_treeview_on_context(c, fn)` with the same callback, `row` the
   visible row) with
   `prism_row_context_fn(control, row, x, y, user)`: `row` is the data row or `PRISM_ROW_NONE` (`UINT32_MAX`), and
   `x`, `y` go to `prism_contextmenu_open` as they are. `PRISM_POINTER_KIND_CONTEXT` is generated for a host that
   forwards its toolkit's context event; a host that forwards the button sends nothing more, and one that
   forwards both turns synthesis off with `prism_tree_set_context_synthesis(t, 0)` (minor 8). `prism_tree_key`
   carries the Menu-key chord (`PRISM_CHORD(PRISM_KEYCODE_CONTEXT_MENU, 0)` since major 5, c-abi.md §9j; it was `0xF00E`). Minor 7, additive. C#: `TableView.Context`
   (`row` an `int?`), beside `ContextMenu.Open(x, y)`.

8. **With the clipboard.** "Copy ID" is a menu row whose action calls `prism.clipboard.setText` with the row the
   hook stored. It runs on the loop's thread while the host's clipboard is installed (natively inside the pump,
   on the menu's return), and in a browser inside the click or key that chose the row, the user gesture
   `navigator.clipboard` requires. Under the embed seam the answer is `.unsupported` and the host uses its own.

9. **The semantic face.** The request is human input and adds no verb. The opened menu projects as a layer, as
   any pushed entry does; the program passes the table as the entry's anchor, which gates who sees it. An agent
   reaches a row action through whatever other route the program gives it.

**Rejected.**
- **The TableView takes `on_pointer_event` for the secondary button.** No new hook; but it spends the program's
  per-instance slot, covers no keyboard, and the native ListView never calls it, so the two projections would
  still differ.
- **Open on the secondary press.** macOS's and GTK's timing, and simpler (no pairing). Windows opens on release.
  Where the platform reports the request its timing is used; the synthesized one follows the click's rule, on
  release over what was pressed, so dragging off cancels it.
- **Handle `NM_RCLICK`.** It names the item, but only over the first column, never fires for the keyboard, and
  suppressing its default processing takes away the `WM_CONTEXTMENU` every other child relies on.
- **A native-only popup (`TrackPopupMenu` called by the backend on an HMENU the program supplies).** The
  host-imperative shape §3a rejected: a second opening API, open-state outside the overlay, and nothing for the
  other projections.
- **`on_context(display_row)`.** The cursor is a display row, but a program holds records; it would map through
  `sortedRow` itself and get it wrong under a sort, the fault the two row types exist to prevent.
- **A `menu` verb on the semantic face** (UIA's `ShowContextMenu`). No consumer acts on it, and a menu is not the
  only route to its actions; it comes when a consumer does, with the anchor relation (01M8QEP4HG).

**Invariants.**
- One gesture is one request: the platform's where it reports one, the router's otherwise, never both.
- A consumed secondary press makes no request; a request during a capture is dropped.
- The program's hook gets the data row and a root-space point in every projection, from the pointer and the
  keyboard alike.
- A projection never opens a menu; the program pushes it and the projection shows the push.
- The native backend calls the control's model step and holds no copy of it.

**Paired proofs a build needs.**
- Router: secondary down and up over a control with the hook is one request carrying the release point and the
  hit; a release elsewhere, a `missed` up, a consumed down and a held capture make none; with synthesis off the
  buttons make none and a `context` input makes one; the first hook to answer true stops the walk, and the ring's
  focus is on the nearest member. Sabotage: synthesize on the down (the release-elsewhere case fails).
- Keys: the Menu-key chord (`Keystroke.key(.context_menu)`; `0xF00E` before keystrokes 6/11) to a focused control with the hook is a keyboard request at the bottom-left of its shown rect,
  inside a scrolled ScrollViewer too; with an overlay key owner none is made; a focused TextInput declines it and
  an ancestor's hook gets it. `CSI 29 ~` and `CSI 21 ; 2 ~` decode to it and `CSI 21 ~` (plain F10) does not.
- TableView, cell and pixel looks: a right-click on display row 2 under a descending sort moves the cursor to 2
  and reports `sortedRow(2)`; the header reports a null row and leaves the cursor; the Menu key reports the
  cursor's record at that row's shown bottom-left; with no `on_context` the request is not consumed. Sabotage:
  report the display index; skip the cursor move.
- `win32_context.zig`: -1 is the keyboard and (-1, 5) is a point; a point on a monitor left of the primary
  decodes negative; a hit item of -1 is a null row; no focused item anchors at the control's origin.
- `build-win32-verify`, run on Windows: `WM_CONTEXTMENU` sent to the top-level with the ListView as `wParam` and
  the screen point of row 1's second column reports row 1 and a client point inside it; with -1 after selecting
  row 2 it reports row 2 at its bottom-left; a real ListView answers `LVM_GETITEMRECT` and
  `LVM_SUBITEMHITTEST` with the constants the backend declares.
- Harness (both wasm tags; `web_demo` gains a TableView with the hook) `[built]`: a `contextmenu` over the table calls
  `prism_web_pointer` with kind 5 and its default is prevented; over the Image it is not prevented; a keyboard
  one arrives as the Menu-key chord, once, with the browser's `contextmenu` that follows it (before or after the keyup)
  making no second request; the secondary button alone makes none. Sabotage: synthesis left on, the dedupe
  dropped, the default always prevented, Shift+F10 unmapped.
- C ABI and C#: the callback gets the data row, `PRISM_ROW_NONE` on the header, and a point
  `prism_contextmenu_open` accepts; an unknown kind is still `PRISM_ERR_ARG`; the C# event fires once per
  request, and a menu row's handler that calls `SetClipboardText` answers `Unsupported` under the headless seam.
- Hands-on, each recorded seen or not seen: a right-click and the Menu key on a row of the gallery's "W32" table
  and of `trk-gui` open the OS menu at the row, and "Copy ID" puts the id on the clipboard; Shift+F10 does the
  same; the same in a terminal with `RunOptions.mouse` and in a browser; a right-click on the browser's Image
  still shows the browser's menu.

## Arrow keys: the focused control first, then the ring

**Superseded in part (01M9VBGEE, owner decision 2026-12-14): arrows never move focus between controls.** Wherever this section says the ring moves on a declined arrow, read: the arrow is not consumed (`handleArrow` false, `LoopKey.declined`, `prism_tree_key` 0) and focus stays. The offer-first order, the text-caret rule and the edge rule below stand; a radio group is one Tab stop whose arrows select within it. `raw_arrows` now differs only in skipping the caret and radio rules.

`[built]` (01M8Y11V0), in eight steps: `FocusRing.handleArrow` (`01M8Y1HBY`, be2f2a5); `routeLoopKey`'s arrow arm
(`01M8Y1HC0`, 8c8afc7); `PixelSession.Config.arrows_to_control` deleted (`01M8Y1HC3`, f9ddd8e); the scripted terminal
test (`01M8Y1HC4`, 43398cc); `prism_tree_key` and `rawArrowsOnKey`, `PRISM_ABI_MINOR` 9 (`01M8Y1HC6`, 709070a);
ScrollViewer (`01M8Y1HC7`, a6ded86); Calendar and DatePicker (`01M8Y1HC9`, 6c83a3e); docs (`01M8Y1HCB`).

Deviations from the plan below. `terminal.RunOptions.raw_arrows` and its pass-through to `routeLoopKey` landed with
step 5 (709070a), not step 4: `prism_tree_run` needed it, and step 4 added only the scripted `ESC [ B` test (the
`pumpInput` raw_arrows test is step 5's). No test starts `prism_tree_run`'s loop (it needs a terminal); each link of
its wiring is a function a test reads instead: `cabi.runOptionsOf` (`tree.raw_arrows` into `run_app.Options`),
`run_app.terminalOptions` (into `terminal.RunOptions`) and `terminal.inputHost` (into `enix_term.pumpInput`), each red when it
passes `false` (review of 709070a). The `grep` proof reads: `arrows_to_control` survives in `CHANGELOG.md` history and in the
Problem paragraph below, which describes the code before this change.

**Problem** (as designed, before the change). Four hosts answer "who gets an arrow" four ways. The terminal loops never offer it to the focused
control (`routeLoopKey` turns it into `ring.move`), so a focused List, TableView, TreeView or Slider is inert under
the arrows and a TextInput's caret cannot move; `raw_arrows` is the only way out and it is per program, all or
nothing. The browser and desktop hosts offer it to the control first and move the ring on a decline
(`PixelSession.Config.arrows_to_control`). `prism_tree_key` offers it to the control and never moves the ring. The C
ABI's `raw_arrows` rides a host hook that returns the control's answer, so a declined arrow moves the ring there,
which the Zig `raw_arrows` forbids. The terminal default was not ruled: the first terminal loop had only Buttons
and mapped the arrows to focus so the escape sequence did something (1e3f455), and `raw_arrows` was added when a
Repl's history turned out unreachable (91706bb).

**Decision.** One rule, in the core, for every host that routes translated keys: an arrow is offered to the focused
control's `on_keystroke`; what the handler returns is the claim; an arrow nobody keeps moves the ring (Up and Left back,
Down and Right forward). The pixel hosts' option becomes the rule and is deleted. No `wants_arrows` field.

1. **The claim is `on_keystroke`'s return, per key and per state.** A control keeps exactly the arrows it has a use for
   right now, and the rule reads nothing else. A static flag cannot say what the table below says (an empty
   TableView, a vertical ScrollBar's Left, a single-line field's Up), and beside the handler it is a second
   statement of the same fact: every one of the twenty controls that already handle arrows would be inert in the
   terminal until someone remembered the flag, which is this defect again. `wants_tab` exists for a reason arrows
   do not share: Tab is a scalar a text handler would insert, and a control that swallowed it would close the only
   way out. The arrows are chords, which a text control cannot mistake for text, and Tab and
   Shift-Tab stay the ring's, so no arrow claim can trap focus.

2. **The rule** is `FocusRing.handleArrow(key) bool`, beside `handleKey`:
   - the focused control's `on_keystroke` took it: consumed;
   - else the control `acceptsText()` and the arrow is Left or Right, or it is Up or Down and
     `VTable.text_multiline` answers true: consumed, nothing moves (a caret at its edge stays in its field);
   - else `ring.move`, consumed unless the ring is empty (Tab's answer).

   `routeLoopKey`'s arrow arm calls it, or `handleKey` under `raw_arrows`, whose meaning is now exactly "an
   arrow never moves focus". `PixelSession.key` loses its arrow block.

3. **An edge keeps the arrow; a control with nothing to walk declines it.** A List at its last row, a TreeView at
   its first, a TableView at its last column consume the arrow and do not move. Focus leaving a list because the
   cursor reached its end makes a held Down run on into the next control and start changing it (the next Slider's
   value, the next ComboBox's choice). The APG grid, listbox and tree patterns agree (at the last cell focus does
   not move; Tab leaves the widget), as does a USER32 LISTBOX. A control with no rows has no cursor, declines
   every key, and the arrow moves focus, so an empty table is never a dead stop.

   | control | keeps | declines |
   |---|---|---|
   | List | Up, Down while it has rows | Left, Right; everything when empty |
   | TableView, TreeView | all four while it has rows | everything when empty |
   | TabControl, Pagination, Stepper | Left, Right (TabControl: with two or more pages) | Up, Down |
   | Slider, NumericUpDown, TimePicker, ColorPicker | all four | |
   | Calendar, DatePicker | all four (changed, below) | |
   | ComboBox | Up, Down while it has items | Left, Right |
   | ScrollBar, SplitView | its own axis | the other axis |
   | ScrollViewer | an axis its content overflows (changed, below) | an axis with nothing to scroll |
   | TextInput (Left, Right only) | Left, Right, at the caret's edges too | Up, Down |
   | TextArea, Repl, Console | all four | |
   | Button, Checkbox, RadioButton, Expander, Tag, Accordion header | | all four |

   A TextArea wraps to its width on every face (cell, pixel, and the native EDIT, which wraps without `ES_AUTOHSCROLL`); there is no
   horizontal scroll. "Row" in the Up/Down/Home/End rules means a wrapped screen line, not a logical line (01M972P6V).

   Two handlers change; every other row is what the handlers return today.
   - ScrollViewer returns true for every arrow whether or not anything can scroll, so a viewer whose content
     fits would hold the arrows for nothing. It declines an arrow on an axis with no range, and keeps it at the
     limit of an axis that has one, as a list at its edge does. (`on_wheel` passes outward at the limit; a wheel
     has no focus to lose, so that contract does not carry over.)
   - Calendar declines Left on day 1, Right on the last day, and Up or Down that would leave the month, so
     walking the days throws focus out of the grid at the month's edge. It consumes them without moving.

4. **Overlays, menus, the app hook.** `routeLoopKey`'s order is unchanged and the rule sits where the arrow arm
   is: the overlay's key owner first and exclusively (an open ContextMenu takes Up, Down, Left and Right, and an
   arrow it declines reaches nothing behind it), then the app's hook, then the rule. A key-transparent entry (a
   CompletionPopup, a Tooltip) leaves the arrow to the focused control, which is how a Repl drives its popup. The
   `owned` test in `PixelSession.key` goes away with the block: the order already gives it. A key edge is
   untouched: a control that consumed an arrow's `down` on `on_key_edge` gets no translated arrow.

5. **Each host.**
   - *Terminal loops* (`terminal.zig`, `run_app.zig`): the rule, by `routeLoopKey`. `terminal.RunOptions` gains
     `raw_arrows` (the one option `run_app.Options.raw_arrows` forwards on both arms), and passes it through.
   - *Browser and desktop hosts*: unchanged in behavior; they stop setting the option. The mirror's range
     input still sends one translated arrow, and a vertical ScrollBar still declines Left and Right.
   - *C ABI*: `prism_tree_key` calls `handleArrow` for an arrow, so a headless host, an embedding host and a real
     run agree key for key (`c-abi.md` §9 says they do, and for arrows they did not). `*consumed` is 1 for a
     claimed arrow, a kept caret edge and a focus move. `prism_tree_run` passes `PrismRunOptions.raw_arrows` to
     `RunOptions.raw_arrows`, and `rawArrowsOnKey` is deleted: left in place it would offer the arrow to the control
     twice, and it is the drift named in the problem.
   - *Win32 native*: no change, and no ring move on a declined arrow. A native child with OS focus (LISTBOX, tree
     view, EDIT, trackbar, the sash's `DLGC_WANTARROWS`) takes its arrows from USER32 and the top-level window
     never sees them; `Window.routeKey` sees arrows only for an owner-draw composite and offers them by
     `handleKey`. Moving the ring from there would give one window two arrow conventions, split by which of its
     controls happen to be native.

6. **Versions.** No signature, struct or stream changes: `PrismRunOptions.raw_arrows` keeps its offset and its
   header comment stays true; the web ABI stays 6 (the page sends the same keys); the semantic stream carries
   nothing about arrows. `PRISM_ABI_MINOR` takes the next free minor as a behavior change (the 5 → 6 precedent
   in `c-abi.md`): a caller can observe `prism_tree_key` moving focus and answering 1 for an arrow it used to
   answer 0 for, a terminal run offering an arrow to the control, and `raw_arrows = 1` no longer moving focus
   on a decline. `prism_c.h`'s "arrows are NOT remapped here" on `prism_tree_key` is rewritten.

**What changes for a program.** In a terminal, an arrow on a control that takes it no longer moves focus; Tab
does. A program whose per-instance `on_keystroke` returns true for every key now receives the arrows it never saw
and keeps them; it should decline what it does not use. A `raw_arrows` program (a lone Repl) behaves as before.

**Proofs**, each with the sabotage that must redden it:
- `handleArrow` over a ring of Button, List, Button: Down on the List moves its selection and not the ring; Down
  at the last row moves neither; Right moves the ring forward; with `items` empty, Down moves the ring. Paired
  positive: Down on the first Button moves the ring, so the "ring did not move" assertions are over a ring that
  can. Sabotage: `handleArrow` moving without offering (the old arm) reddens the first; List's `onKeystroke` returning
  false at its last row reddens the second.
- The same for a TableView (rows: Up, Down, Left, Right all stay; no rows: each moves the ring) and a TreeView.
  Sabotage: the `rows.len == 0` decline returning true.
- A TextInput between two Buttons: Left at caret 0 and Right at the end stay; Up moves the ring; a
  TextArea keeps Up at its first line. This is today's `pixel_session.zig` and `web_core.zig` pair, moved
  to the rule and also run through `routeLoopKey` with no session. Sabotage: delete the `acceptsText` clause.
- `routeLoopKey` with a ContextMenu owning the keys over a focused List: Down moves the menu's row, the List's
  selection and the ring are unchanged, including for an arrow the menu declines. Sabotage: the arrow arm moved
  above the overlay step.
- `raw_arrows`: a declined arrow moves nothing, in `routeLoopKey`, in `runEnixTerminal` (the existing fake-Io
  pair, rewritten: the default test's Up reaches a consuming handler, and its Up on a declining control moves
  focus) and through `prism_tree_run`'s option. Sabotage: `prism_tree_run` passing `false`.
- The hosted terminal, by script: bytes `ESC [ B` with a List focused leave the second row selected and the focus
  cue on the List. Sabotage: `ring.move` restored in the arm.
- A ScrollViewer whose content fits declines all four and focus moves; one that overflows vertically keeps Down
  at its limit and declines Right. A Calendar on the month's last day keeps Right and focus stays. Sabotage: the
  unconditional `return true`; the `return false` at the month edge.
- `prism_tree_key`: Down on a focused List answers 1 and the selection callback fires once; Down on a Button
  answers 1 and `prism_tree_semantic` shows focus on the next control; on an empty ring it answers 0; the
  header's minor equals the library's. Sabotage: arrows routed by `handleKey` again.
- Browser and desktop: the existing arrow tests (a Slider steps, a Button's declined arrow moves focus, the
  text-edge pair) pass unchanged with the option gone; they are the regression net for the move.
- `grep -rn arrows_to_control src` and `grep -rn rawArrowsOnKey src` find nothing; in `docs` only history remains.

## Mnemonics

A control whose `Control.mnemonics` is true treats its label (`VTable.label`, read live) and its semantic `name` as `&`-marked text, by the menu scanner in `core/mnemonic.zig`: `&x` marks x (the first alphanumeric one wins), `&&` is a literal `&`, a trailing lone `&` is dropped. `Control.mnemonicChar()` is the access key: null when the flag is off, the control has no `label`, the label marks none, or the control is disabled. `VTable.on_mnemonic` says what the key does there: `.activate` (focus the control, or its nearest ancestor that takes focus, then run the function) or `.focus_next` (a caption: focus the first control after it, in tree order, that takes focus).

The router is `input/mnemonic.zig` (`prism.mnemonic_router`): `chordChar` reads Alt with a letter or digit (Shift allowed, no Ctrl or Meta); `route(root, ring, ch, host)` walks `children()` pre-order from `scopeRoot(ring)` (the topmost ancestor of the focused control: the window or overlay tree the keyboard is in). One match acts. Several matches cycle focus to the one after the focused control, wrapping, and act on none (Win32's duplicate rule). A control not reachable through `children()` (an unselected tab page) does not match; a scrolled-out one does. `Host` lets a host replace how focus moves and is read (Win32 uses the control's HWND).

Order in `routeLoopKey` (step 2a, after the overlay owner and the app hook): the focused control first (`ring.handleKey`: a control with its own use for an Alt chord keeps it), then `route`; neither took it: `LoopKey.declined`. While an overlay entry owns the keyboard, step 1 takes the chord as it takes every key, so an open ContextMenu keeps it. `prism_tree_key` runs the same step and answers `*consumed` 0 when nobody took the chord.

The semantic projection adapter (`Adapter.open`, the one place a name reaches a sink) strips the name through `mnemonic.display` when `n.mnemonics`; sinks copy it. An author who replaces `name` on such a control writes `&&` for a literal ampersand.

On by default (`init` sets `mnemonics`): Button, Checkbox, RadioButton, whose label is author chrome; a label containing `&` strips it on the cell and pixel paths ("Save & Exit" is written "Save && Exit"). They measure through `LayoutContext.labelWidth`, draw through `render.drawLabel` / `PixelPainter.drawLabel` (the underline), and answer the chord by Button `.invoke`, Checkbox `.toggle` and RadioButton select, each with the control's `invoke_caps`. `b.control.mnemonics = false` shows the label raw. TextBlock opts in (`tb.control.mnemonics = true`): a caption whose chord focuses the next control; the mnemonic is underlined on one row and when wrapped. Labels of any length are drawn and measured as spans of the raw text (`mnemonic.Spans`), never copied through a capped buffer.

Also on by default: GroupBox title (a caption: its chord focuses the first field inside), Expander title and Accordion section headers (the chord toggles and focuses the header), TabControl page titles (one flag on the TabControl, copied to its tab stubs; the chord selects the tab and focuses the TabControl), ToolBar's Button children (a Button's own chord: it lands focus on the button, so the roving group's stop follows). Card, Breadcrumb, Tag, Badge, StatusBar, TableView column titles and cell text, TableView cell buttons (the table clears the flag: one chord per row would be N duplicates) and List / TreeView / ComboBox items stay literal. Expander and Accordion headers report `sem_state.expanded`, so the web mirror's `aria-expanded` and the node table's `expanded` follow them.

Win32 native (`win32.zig`, `win32_keys.zig`): every caption pushed to a USER32 class that parses prefixes goes through `mnemonic.toNative` with the control's flag. `.label` (STATIC), `.button`, `.checkbox`, `.radio`, `.group` and toolbar buttons get the canonical form (one `&` before the matched character, literal `&` doubled), so USER32 underlines what prism matched; a control with the flag off gets every `&` doubled, so USER32 shows it literally (no `SS_NOPREFIX`, no style change: BUTTON has no off switch, and one rule serves all). Measured on Windows (`M5 record` in `win32.zig`): `ToolbarWindow32` and `SysTabControl32` parse `&` (a tab's width follows the stripped text; the strip gets the canonical form, the underline included); `msctls_statusbar32` draws it literally (a pane is sent as is, never doubled); `WM_QUERYUISTATE` on a button has `UISF_HIDEACCEL` clear (cues show always). The pump offers `WM_SYSKEYDOWN` of a letter or digit with Alt and no Ctrl to `Window.mnemonic(ch)` before `TranslateAcceleratorW`: the menu bar's letters (a `keys.MenuMnemonics` set filled in `setMenu` from the bar's top-level labels ONLY) are declined, so the bar wins a letter a control also marks; a menu item's own letter claims nothing window-wide and acts only while its popup is open, which the system's menu loop handles (as on native Windows: a button "&Cancel" is reachable beside an Edit menu holding "&Copy"; `setMenu` builds no accelerator table); otherwise `route` runs over the popup shell holding the keyboard or the main root, with a `Host` whose `focus` is `SetFocus` on the control's own HWND (a native stop) and whose `focused` reads `GetFocus`, falling back to the ring for a control inside an owner-draw island. The router needs no app focus ring (an internal empty one stands in; the native controls' own HWNDs are the stops), and it reaches controls inside a ScrollViewer or Rebar (`holdsOwnHwnd`: an entry a host reaps counts). A taken chord is swallowed with the Alt key's release, so the system does not take the release as a lone Alt; the flag clears on the next fresh Alt press (`lParam` bit 30 clear) and on `WM_KILLFOCUS` / `WM_ACTIVATE(WA_INACTIVE)`, so a release that never came here (a modal loop, a menu-letter chord, an eaten up edge) cannot swallow a later lone Alt. Before `route`, a keyboard on the window or an owner-draw island offers the chord to the ring's focused control (router step 2a: its `handleKey` first). Every `sync` ends in `followTabSelection`: a model-side tab change (a tab stub's chord, a bound `Signal`) moves the strip with `TCM_SETCURSEL` and swaps the page as a click would. `sync` also re-pushes a checkbox's and a radio's caption when it changed. A marked label longer than `mnemonic.display_cap` reaches the control whole (`nativeLabel`: canonical form on the heap past the cap), and a native control's accessible name is the stripped name whole, as the projection emits it.

## Style overrides

`Control.style` (`core.Style`: `fg`, `bg`, `elevation`, each null for "the theme's") overrides one control's appearance. The dispatch wrappers resolve it, not each control: `Control.render` installs `style.themed(base)` as `s.theme` for the call (`base` is `s.styled_over orelse s.theme`, so a child starts from the base again) and then `Surface.fillDefaultBg`s the rect when `bg` is set; `Control.paint` hands the paint body `style.themed(theme)`, and `paintNode` fills a native node's `style.bg` first (unless its vtable says `paints_own_bg`: a body whose face is a shape that fills less than the rect, today Avatar's disc, takes `style.bg` itself so the corners keep the surrounding background). A control reads `theme.fg` / `theme.bg` as always and the override arrives through it; content ink goes through `Theme.ink(cue)` (accent when lit, `hover` when hovered, else `fg`), pixel `PixelPainter.contentInk`. Elevation cannot ride the theme (each bevel site has its own default): sites read `style.elevationOr(default)`, and an elevation-only style builds no themed copy (`Style.hasColors` gates the wrappers). Which controls honour what. One rule: `style.fg` is the control's primary mark ink (label, value text, marks; the bar fill, the thumb and filled part, the rule, the divider, the chip's text; for Card, GroupBox, Border and Tag also the frame or chip colour; for Avatar the initials) and `style.bg` is its face or track (a Badge's chip, a ProgressBar / Slider / ScrollBar track). State cues stay above the style, as a selected row does: a Stepper's done and current steps keep the accent, its pending markers and connectors take `fg`. Every control in `controls.zig` honours both, except `fg` on the three containers in the census's `known_gaps` (ToolBar, Rebar, Popup): their content is the app's and keeps its own ink, and they still fill their own face with `bg` (a ToolBar's pixel face is flat `style.bg` instead of the sheen gradient). Badge has no `fill` field: `style.bg` is the chip. SplitView's `fg` is its divider (pixel: the sash face and a flat edge in that ink). `elevation`, default in brackets: Button (raised; a pressed button stays recessed), Checkbox (cell bracket bevel flat; pixel box recessed), RadioButton (pixel ring, recessed), GroupBox (flat is the etched groove, raised / recessed a bevel; pixel only), Card (raised), Border (flat groove; pixel only), Tag (raised), Accordion (raised: header strips and body frames; pixel only); every `sunkenField` caller (recessed): TextInput, TextArea, ComboBox, NumericUpDown, Console, List, TableView, TreeView, StatusBar, CompletionPopup, DatePicker and TimePicker; every `raisedPanel` caller (raised): Tooltip, Popup and ContextMenu. `PixelPainter.sunkenField` / `raisedPanel` take the elevation; the cell frames of Card, GroupBox and Border stay one colour whatever it says. The per-control `fg` and `elevation` fields are all gone (Button, Checkbox, RadioButton, GroupBox, Card, Expander, Tag, Border; TextBlock, TextInput, TextArea, Console, NumericUpDown, ComboBox, Slider; Breadcrumb, Calendar, ColorPicker, DatePicker, TimePicker, Image, Pagination, Spinner, Stepper): `style.fg` is their ink. `Theme.contentInk` is gone: `Theme.ink(cue)` and `PixelPainter.contentInk` are the one resolver. Tag's pixel chip face is `style.bg`, else `style.fg`, else accent; with `style.bg` set the label inks `fg`. A Button's pixel face is flat `style.bg` when set. A Repl and an Accordion hand their style to the console / header strips they own (`renderAs` / `paintAs`, and the header's read of its seated owner in the pixel paint). A RichText run without `fg` inks `theme.ink` in both projections.

No cascade: a style applies to the control it is set on and to the parts it builds itself, never to children the app supplied (a GroupBox's child, a StackPanel's children). A `bg` still shows behind content because the container painted its surface; the content's ink does not change. A composite hands its style to its own parts with `renderAs` / `paintAs`. `style_census_test.zig` checks that fg and bg are visible per control and that a styled container leaves its content alone; its `known_gaps` list is the controls that cannot show a channel, each with its reason.

Part targets: where an app needs one part styled, the composite has a typed target. `List.row_style`, `TreeView.row_style` (per node) and `TableView.row_style` (per `DataRow`) are callbacks asked only for rows being drawn (`ctx` is `control.ctx`); `TableView.header_style` and `Column.style` (the column's data cells, not its header) are plain fields; `TabControl.selected_tab_style` styles the selected tab's cell (`fg` replaces the accent ink, `bg` fills the tab; `elevation` does nothing there). Each is laid over the control's own `style`. A table cell resolves row over column over table; the selection rule (`rowCue`: accent ink, or the cell's `bg` as ink over the accent band) stays above all of them. Cell renders hand the resolved style to the parts they build (`renderAs` for a List's row TextBlocks and a table's button cells, `Style.themed` for the cells and rows they draw themselves; pixel button cells take `paintAs`). On Win32 a native LISTVIEW, TREEVIEW or tab strip draws itself: a part style reaches it only through the colour hooks the control offers (`NM_CUSTOMDRAW` colour fields for the row and column styles; none for `header_style`, `selected_tab_style` or a List's `row_style`), and S1c adds no owner-draw path (see "Native projection: style is a request").

A whole subtree in another look is a scope, `Themed { control, child, palette }` (`controls/decorators/themed.zig`), where `palette` is a `core.Palette`: the eight colour tokens only. The scope is the outer theme with those colours (`Palette.over`); `pixel` and `density` and any other non-colour field stay the outer theme's, so a scope changes colours, never the drawing mode or metrics (themes are universal). `Themed.render` installs that value as `s.theme` (clearing `s.styled_over`) for its child, restores both, then `fillDefaultBg`s its rect with the scope's `bg`; for the pixel walk `VTable.scope_theme(node, outer) Theme` returns the same value and `paintNode` hands it to the node's children instead of the theme it was given. A control's own `style` still wins inside, and a nested scope replaces the outer one's colours. A `style` on the `Themed` itself has no effect.

## Native projection: style is a request

Where the target has a native control, only that control is used, styled or not; prism draws a control only where the target has none. This covers the native-widget projection; the cell and pixel projections draw everything. The line: prism may hand a native control VALUES it then paints itself with; prism never paints in a native control's place.

| allowed (the control still draws itself) | not allowed (prism draws), none of it remains in `win32.zig` |
|---|---|
| `WM_CTLCOLORSTATIC/EDIT/LISTBOX` (text colour, background colour, brush) | `BS_OWNERDRAW`, `LBS_OWNERDRAW*`, `TCS_OWNERDRAWFIXED`, `SS_OWNERDRAW` |
| `LVM_SETTEXTCOLOR/SETTEXTBKCOLOR/SETBKCOLOR`, `TVM_SETTEXTCOLOR/SETBKCOLOR`, `PBM_SETBARCOLOR/SETBKCOLOR` | `NM_CUSTOMDRAW` that draws into the HDC or returns `CDRF_SKIPDEFAULT` |
| `NM_CUSTOMDRAW` that only writes `clrText` / `clrTextBk` and returns `CDRF_NEWFONT` | subclassing `WM_PAINT` / `WM_ERASEBKGND` of a control |
| `SetWindowTheme` (`DarkMode_Explorer`, `DarkMode_CFD`, and `"", ""` for a control's classic rendering) | |

`Button.theme`, `TableView.theme`, `TreeView.theme` and `NativeWidget.theme` are gone (the owner-draw button, the trackbar's and header's filled custom draw and the toolbar's colour fields went with them); `Control.style` and the window's theme are the only mechanisms. While Windows is in high contrast (`SPI_GETHIGHCONTRAST`) no hook answers: every control draws the system palette. Under `theme.system` on a light OS no hook answers either, except for the fields a control's own `style` sets; under the dark system set (OS apps mode dark) the dark colours are answered, since the OS does not paint in them. `PRISM_WIN32_DEBUG_STYLE=1` logs, once per (kind, field), a style a native control cannot take. Colour never carries meaning alone, so a dropped style loses decoration, not information. The decisions are `win32_theme` (`inkFor`, `ctlAnswer`, `wantsClassic`, `rangeClassic`, `itemDraw`, `dropped`), host-tested; the calls are `Window.onCtlColor`, `lookEntry` and `handleCustomDraw`.

What a native control takes of `Control.style` (measured on Windows 11 build 26300 with visual styles on; "classic" is the control realized with `SetWindowTheme(hwnd, "", "")`, which it draws itself in its unthemed look):

| native control | `fg` | `bg` | parts |
|---|---|---|---|
| STATIC (TextBlock), EDIT (TextInput, TextArea, NumericUpDown's buddy) | yes (`WM_CTLCOLOR*`) | yes | |
| LISTBOX (List) | yes | yes | `row_style`: no (needs owner-draw) |
| SysListView32 (TableView) | yes (`LVM_SETTEXTCOLOR`) | yes (`LVM_SETBKCOLOR`) | `row_style`, `Column.style`: yes (colour-only custom draw, never on the selected row); `header_style`: no |
| SysTreeView32 (TreeView) | yes | yes | `row_style`: yes |
| checkbox, radio, group box | yes, classic: the visual style inks the text whatever the hook says, so a hook whose ink or face differs from the system's realizes the control unthemed | yes, classic | |
| trackbar (Slider) | no | yes, classic (`WM_CTLCOLORSTATIC`; the themed bar ignores it) | |
| progress bar | yes, classic: the bar (`PBM_SETBARCOLOR`) | yes, classic: the track (`PBM_SETBKCOLOR`) | |
| date picker (DatePicker), time picker (TimePicker) | no: the field has no lever (measured: no `WM_CTLCOLOR*`, no custom draw, no `DarkMode_*` class darkens it); its drop-down calendar takes the month calendar's row | no | the field keeps the system look on a dark window; the time picker has no drop-down |
| month calendar (Calendar) | yes, classic (`MCM_SETCOLOR`: day text; the title bar is the ink and its text the face, since the weekday names are drawn in the title's colour) | yes, classic (`MCM_SETCOLOR`: month and background) | the selected day's highlight and the previous / next buttons have no colour: system |
| etched STATIC (Separator) | no | no | the rule is the OS's `EDGE_ETCHED` border in the non-client area, always `COLOR_3DSHADOW` then `COLOR_3DHILIGHT` (measured: a0a0a0 and ffffff, under a dark theme, a light one, the system theme, a style colour and the classic lever alike); `WM_CTLCOLORSTATIC` is never asked, since the control's client is 0 px thick |
| push button, combo face, tab strip, status bar, toolbar, rebar, scrollbar, menus, tooltip | no | no | `selected_tab_style`: no |
| `elevation` | no, on every native control | | |
| a layout-only panel (no window of its own) | n/a | no | |
| a control Win32 has no counterpart for (an island) | yes | yes | yes |

A trackbar, a progress bar and a month calendar go classic only on a dark window or under a style colour (the visual style ignores `MCM_SETCOLOR`: measured, the themed calendar kept a white grid under a black look); a check box, radio and group box only when the answer differs from the system's. A light window with no style keeps every visual style.

What Windows does with a set theme, per piece (`dark` = the theme's `scheme()` is dark; the OS apps mode does not matter for a set theme). Each row is from a capture of the control's own paint on a real desktop (`PRISM_W2_SHOT` pictures and the `W2 (real Windows)` tests in `win32.zig`); a row marked not seen was not captured:

| piece | what takes effect | seen |
|---|---|---|
| prism-drawn islands, popups, cell composites | the window's theme, every token | W1 tests |
| window background, panels | `bg` | yes |
| title bar and frame | `DWMWA_USE_IMMERSIVE_DARK_MODE` by `scheme()`; clear with `PRISM_WIN32_NO_DARKMODE=1` | yes |
| STATIC, EDIT, NumericUpDown's field, LISTBOX | `fg`, `bg`; EDIT and single-line fields also `DarkMode_CFD` when dark | yes |
| push button, updown spinner | `DarkMode_Explorer` when dark: dark face, no colours | yes |
| combo face | `DarkMode_CFD` when dark: dark, no colours | yes |
| scroll bars of a TextArea or List | `DarkMode_Explorer` when dark | yes (TextArea) |
| ListView, TreeView | `fg`, `bg` read back (`LVM_GETTEXTCOLOR`, `TVM_GETBKCOLOR`); the ListView header stays light | yes |
| ListView / TreeView selection colours and lines | `DarkMode_Explorer` | not seen |
| checkbox, radio, group box | classic: `fg`, `bg` | yes |
| trackbar, progress bar | classic when dark: trackbar `bg`; progress bar bar = `fg`, track = `bg` | yes |
| date picker field, time picker | stays in the system look (white on a dark window): no hook, no custom draw, no dark class | yes (`n3-dark` / `n3-light` captures) |
| date picker drop-down calendar | as the month calendar: `DTM_SETMCCOLOR` at look change, and unthemed with `MCM_SETCOLOR` at each `DTN_DROPDOWN` (`DTM_GETMONTHCAL`) when dark or under a style colour; light unstyled: visual style and system colours | yes (`n3-drop-dark` / `n3-drop-light` captures) |
| month calendar | classic when dark: `MCM_SETCOLOR` day text `fg`, grid and background `bg`, title bar `fg` with `bg` text, trailing days halfway; light unstyled: visual style and system colours | yes (`n2-calendar-*` captures) |
| separator (etched STATIC) | stays in the system 3D colours (a bright rule on a dark window): the OS paints the non-client edge from `GetSysColor`; no hook, `SetWindowTheme` or style reaches it | yes (`N4 (real Windows)` captures: `PRISM_W2_SHOT` `dark`, `light`, `system`, `style`, `dark-style-classic`) |
| tab strip, status bar | stay in the system look: no class darkens them, and `SB_SETBKCOLOR` would leave black text on a dark face | yes |
| toolbar, rebar | no lever; stay in the system look | not seen |
| standalone scrollbar, tooltip | `DarkMode_Explorer` when dark | not seen |
| popup menus | `SetPreferredAppMode` + `FlushMenuThemes` by `scheme()` | not seen |
| menu bar, MessageBox | system-drawn; stay light | not seen |
| `accent`, `border`, bevel pair, `hover`, `danger` on native controls | none | n/a |

A custom draw reads the window's theme and the control's style at draw time, and `lookEntry` re-applies on `systemColorsChanged`, so a change needs no re-realize. A list view reports every row `CDIS_SELECTED` in `uItemState` (measured), so the table asks `LVM_GETITEMSTATE` instead.

## The system theme

A program with no theme gets `theme.system` (a `Theme` value, not a null carried through the toolkit): the host's own colours, as a VB form takes the desktop's. `theme.default` (black on green) is Enix's identity and stays available by name; it is not the no-theme default. Its roles are `Color` members that mean "the host's colour for this role": eight appended members, `sys_accent`, `sys_danger`, `sys_hover`, `sys_border`, `sys_bevel_light`, `sys_bevel_dark`, and `sys_bg` / `sys_fg` for `bg` and `fg`. `bg` and `fg` are explicit roles, not `.default`, because `.default` means the enclosing surface's own default: a `Themed(system)` scope inside a fixed theme must paint the HOST's background and ink, which `.default` there would resolve to the outer theme's. A cell keeps the role, so a cell-rendered island resolves it exactly when rasterized. `theme.system_native` is the same colours with the native pixel metrics and the classic density (`system` is to `system_native` as `classic` is to `native`); `runApp`'s pixel hosts use it for a null theme.

Resolution by target:

- Pixel surfaces: `PixelTheme.system: *const SystemColors` (`theme.SystemColors`: `bg`, `fg`, `accent`, `danger`, `hover`, `border`, `bevel_light`, `bevel_dark` as `0x00RRGGBB`, `scheme`, `high_contrast`) answers a `sys_*` colour in `resolveCell`. `pixelThemeFromSys(theme, sys)` also fills the role fields from it when the theme holds a `sys_*` role, so `.default` follows it under the system theme and keeps its palette meaning under every other theme. The default is `theme.classic_system_colors`.
- Terminal (`framebuffer.terminalRole`, so the compositor, the cell tilemap and VGA agree): `sys_accent` yellow, `sys_danger` red, `sys_hover` cyan, `sys_border` the default foreground (SGR 39 / 49), `sys_bevel_light` white, `sys_bevel_dark` black, `sys_bg` / `sys_fg` the default colours (SGR 49 / 39); `.default` stays SGR 39 / 49. `terminal.RunOptions.theme` and `run_app.Options.theme` take null to mean `theme.system` on the hosted terminal arm. The render-to-buffer `.window` sinks (`renderToFramebuffer` / `renderToPixelSurface`) take `opts.theme` or `theme.system` and rasterize through `pixelThemeFromSys`, the derivation a `PixelSession` makes. The Enix arm, which owns its surfaces, keeps `theme.default` as Enix's identity: no hosted prism surface outside Enix defaults to it, and no code supplies black / green as `SystemColors`.
- A named colour (`style.fg = .red`) is untouched by the system theme: it is the palette's red.

Live change: the host owns a `SystemColors`, rewrites it in place and calls `PixelSession.systemColorsChanged()`, which re-derives the role colours, invalidates the root `.visual` and repaints the whole surface, with no measure pass. A tree on a fixed theme holds no `sys_*` colour and repaints byte-identical.

What the per-target hosts plug in: Win32 (W1, `win32.Window`, `win32_theme.systemColorsFrom`) fills a `SystemColors` from `GetSysColor` (`bg` `COLOR_BTNFACE`, `fg` `COLOR_BTNTEXT`, `accent` `COLOR_HIGHLIGHT`, `hover` `COLOR_HOTLIGHT`, `border` `COLOR_WINDOWFRAME`, `bevel_light` `COLOR_3DHIGHLIGHT`, `bevel_dark` `COLOR_3DSHADOW`, `danger` a fixed red, `COLOR_WINDOWTEXT` in high contrast) at `open` and again on `WM_SYSCOLORCHANGE`, `WM_THEMECHANGED` and a `WM_SETTINGCHANGE` that is `ImmersiveColorSet` or `SPI_SETHIGHCONTRAST` (a host with its own loop calls `Window.systemColorsChanged()`). Windows' dark apps mode is not in `GetSysColor`: when `win32_darkmode.shouldAppsUseDark()` says dark and high contrast is off, the colours are a fixed dark set (`win32_theme.dark_system_colors`: prism's values, chosen to sit with `DarkMode_Explorer`) and `scheme` is `.dark`; under high contrast `scheme` is the face against the ink. The Win32 islands are cell renders rasterized by `win32_theme.rasterizeIsland` (`framebuffer.presentThemed` over a `pixelThemeFromSys` of the window's theme and these colours), not a `PixelSession`, so the host table is the `PixelTheme.system` they resolve against. `Window.setTheme(*const Theme)` (copied; `runApp`'s `opts.theme` reaches it, null being `theme.system`) gives islands, popups and the window background (`Window.openThemed` applies it before the window is first shown; `runNative` uses it) (`WM_ERASEBKGND`, also the scroll-host and sash panels) that theme; a set theme holds no `sys_*` colour, so a colour change repaints it byte-identical, except that high contrast wins over it (`win32_theme.paintTheme`: the system theme paints instead). Light or dark is `windowScheme`: the host's for a system theme, `Theme.scheme()` (`native_hints.scheme`, else `bg` against `fg`) for any other. The scheme drives the levers, all in `win32_darkmode.zig` and no-ops unless it is `available()`: `DwmSetWindowAttribute` 20 (19 on builds 18362 to 18984) for the title bar, the one documented lever, gated by the build number alone (`titleBarAttr`; only `PRISM_WIN32_NO_DARKMODE=1` also turns it off), `SetPreferredAppMode` (`.force_dark` / `.force_light`, `.default` under high contrast) and `FlushMenuThemes` for popup menus, and `SetWindowTheme` `DarkMode_Explorer` / `DarkMode_CFD` (`controlClass`) on the native children that take one, applied as each is realized and re-applied on every change. The process app mode is shared by every window, and `ShouldAppsUseDarkMode` answers the mode in force, so `applyLook` returns the mode to `.allow_dark` before reading the OS's preference. `AllowDarkModeForWindow` is applied per control, never to the top-level window. Until a host reports, the built-in classic light set answers.

Web (Y2, `prism_web.js` `readSystemColors` / `watchSystemColors`, `mount` option `systemColors`, on): the page reads the CSS system colours off a hidden probe element declaring `color-scheme: light dark` (so they follow `prefers-color-scheme`; under forced colours they are the user's palette): `bg` `Canvas`, `fg` `CanvasText`, `accent` `Highlight`, `hover` `LinkText`, `border` `ButtonBorder`; `bevel_light` the lighter and `bevel_dark` `GrayText` (or the darker of `Canvas` and `ButtonFace` when the browser lacks it); `danger` a fixed red (lighter in a dark scheme); under `forced-colors: active` the bevels and `danger` are `ButtonText` (flat) and `high_contrast` is set. `scheme` is `prefers-color-scheme`, or the surface's luminance under forced colours. A keyword the browser lacks leaves the classic value of that role. It is pushed through `prism_web_system_colors` at mount and again from `matchMedia` `change` listeners on `(prefers-color-scheme: dark)` and `(forced-colors: active)`; the module's `WebApp.systemColors` rewrites its `SystemColors` and calls `PixelSession.systemColorsChanged()`: colours only, no measure pass, the semantic tree unchanged. The web host runs `theme.system_native` for a null theme; a program whose author set a theme holds no `sys_*` colour and repaints the same pixels.

C ABI (Y2, c-abi.md §9l): `prism_tree_set_system_colors(t, colors[8], flags)` fills the tree's `SystemColors` (valid before the first `prism_tree_layout_px`, as the session created later takes it, and at any time after, when it calls `systemColorsChanged()`); `PRISM_THEME_SYSTEM` (tag 5, appended: the theme tags otherwise follow `presetByName`, which does not list the system theme) selects `theme.system_native` for the seam, whose `PixelTheme` is derived from those colours (`pixelThemeFromSys`) and re-derived on a report. Every `sys_*` cell colour on any seam theme resolves from them.

## Known omissions (called out so they're not surprises)

- **Pointer input: the router and the built-in controls' wheel and drag exist; most hosts do not cross it yet.**
  `input/hit_test.zig` has last-painted-wins hit-testing through shown geometry, cap-checked click routing
  (`pointerDown` → `invokeAction`) and hover; `render/overlay.zig` extends both over the z-stack;
  `PointerRouter` and `PixelSession.pointer` deliver enter/move/down/up/leave to a control's
  `on_pointer_event` with capture and the key edges' pairing rule, and a wheel with its unit to
  `on_wheel` ("Pixel hosts" item 6); ScrollViewer, List, TableView, TreeView, TextArea, Console, Slider,
  ScrollBar and SplitView take them (`pointer-model.md` item 7). Designed and not built (`pointer-model.md`):
  Win32 and desktop-window crossings. The browser (ABI 3), the C ABI (`prism_tree_pointer_event`, ABI 4.4) and the hosted terminal (opt-in `RunOptions.mouse`) cross it ("Pixel hosts" item 8).
- **Time reaches a program only on the tick** ("Pixel hosts" item 3). `FrameClock` counts ticks, so a
  transition's wall duration follows its host's tick cadence.
- **Multi-window / multi-surface** — the stack assumes one root/`Surface`; Enix display-server + "agents
  own windows" is inherently multi-window, which a global metric/policy would block (→ thread, don't
  globalize).
- **RTL/bidi** — `drawText` is strictly L-to-R; cell can punt, proportional "real GUI" cannot.
- **Color/theme model** — `Color` is a 9-value palette; pixel/native want truecolor / OS theme colors.
- **Three+ divergent render paths cost maintenance + test surface** — weigh before committing each.

## Red-team record (2026-06-19)

Adversarial review (full findings folded above). Verdict: the original draft was **directionally right on
timing and purity but overstated reuse**. The three biggest corrections, now applied:

1. **"Only leaf text measurement is unit-specific" was false** — unit assumptions live in decorators,
   control chrome, the implicit per-line height, the glyph tier, *and app-authored `Track.fixed`*; the
   work is re-sourcing all of them, not injecting one `textExtent`.
2. **Native is a separate per-toolkit framework**, not "WPF made literal with cheap reuse" — it discards
   the scheduler, render/`Surface`/diff path, `FocusRing`, and loop ownership; native controls self-size
   (a pure metric can't model it). Re-rated from "comparable/less code."
3. **Cell-on-framebuffer was missing and is the cheaper Enix path**; proportional self-pixel is
   speculative until a consumer needs it (it alone forces the font stack + a second render body/control).

Preserved as correct: the platform-free purity rule; the honest native cost list; the *narrow*
combinator unit-polymorphism; invoke-by-verb → UIA as the strongest native binding; and designing the
metric seam early — corrected from "one pure function" to "a `LayoutContext` protocol change," which is
the form of the backend-parameterized Measure worth committing to.
