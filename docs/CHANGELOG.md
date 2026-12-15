# prism — Changelog

The record of completed, verified work in the prism UI toolkit. prism is a
standalone host-tested library, so its gate is **`zig build test` (host unit tests) + the
`-Dtarget=x86_64-windows-gnu` cross-build**, not the Enix QEMU boot suite. Forward-looking work is
in `TODO.md` (beside this file); design rationale in `rendering-projections.md` + `views.md` +
Enix's `semantic-ui.md`. The Enix-side *adoption* of prism (DM4 M0: the `prismdemo`/
`prismtui` user programs, the build wiring, the QEMU-TAP case) is Enix-repo work — recorded in
the Enix repository's `CHANGELOG.md` — and cross-noted here as entry (16).

## 2026-12-14
- **TextInput horizontal scroll: review fixes (01M9XJFQ0)** (`src/controls/{text_input,text_row}.zig`, `src/input/pointer.zig`, `src/render/{pixel_session,pixel_surface}.zig`, `src/backends/{desktop_core,win32,win32_coords,win32_uia,win32_uia_text,win32_uia_act,win32_uia_map}.zig`, `src/cabi/cabi.zig`, `src/core/control.zig`, `src/semantic/node_table.zig`, `pointer-model.md`, `rendering-projections.md`). (1) Drag auto-scroll: controls hold no timers, so `PointerRouter.held(scene, now)` re-delivers a `move` at the last position with the new `PointerEvent.repeat` set, at most once per `repeat_ms` (50) while a capture holds the primary button; `PixelSession.frame` calls it before the gate (so the desktop host, the web page and the C ABI, whose `prism_tree_frame_px` now reads the OS clock instead of a constant 0, get it), the Win32 island's `WM_TIMER` tick calls it through `coords.heldIsland` inside the island's cell scope, and `DesktopApp.pacing` is `.poll` while a press is held so the shell's loop keeps calling `frame` (the web page's `requestAnimationFrame` loop always does; a C ABI host must keep calling `prism_tree_frame_px` while it holds a button). TextInput steps one cluster past an edge only on a repeat; a real move outside the field clamps to the nearest boundary in the room. (2) Kerning: `fitView`, `firstEndingAt` and `offsetAtX` measure each candidate as a whole run (binary searches over monotone predicates), as measure and paint do, so a face that kerns no longer drops a glyph of a content-sized field or lands a click a boundary off. (3) A press maps against what the last paint drew (`caret_drawn`, written by the paint through `@constCast` like `List`'s selection mirror): an unfocused field has no caret cell shifting its text. (4) A press maps with the composition counted (the gap the composition and its cursor take is the caret) and leaves it standing when it is inside it; `PixelSession.pointer` commits a composition into its owner on a primary press (`DropWhen.pointer`) and sets `composition_cancel_pending`, so the host tells the IME to drop its own and the platform's commit of the same text is swallowed. (5) A press keeps the caret inside the room with no margin, giving up a boundary whose caret would shift the row, so a click in the last columns never moves the text; the margin returns on the next key. (6) A composition longer than the room reserves its clause (or the cursor's cell) and is drawn from `pre_first` inside it, the text before the caret off the left edge, so the cursor or clause start stays in view. (7) `SemanticCaret.hcaret` / `Node.hcaret` / `Frame.caret_glyph` publish the byte the drawn caret glyph sits before; the text model counts its cell in `visibleSpans`, `isShown`, `boxes` and `offsetAtPoint` (the glyph's cell is the caret), and `semanticScroll`'s right alignment counts it. (8) `text_caret` is clamped into the field, so a caret a client scrolled away leaves the IME window and the web input element at the edge it left by instead of off the control. (9) A view a client scrolled (`client_view`) is held by every relayout, which a Win32 island runs in cell and pixel units alternately; the next key or caret move clears it. (10) A disabled TextInput takes no press. (11) `pixel_surface.intersectRect` is public and TextInput's copy is gone. TextInput has no placeholder text, so there is none to scroll. Proofs, each red with its fix removed: no interval check and a dropped `repeat` flag in `held` (the router test); `frame` not calling `held` (the session test); stepping on every move (the click and session tests); the per-cluster sum in place of whole runs (the kerning test); mapping the unfocused field with a caret cell (the press test); the composition's width left out of `offsetAtX` and the session's primary-press commit removed (the composition tests); `fitView` with margins in a press (the last-columns test); the sub-composition view off (the long-composition test); the model's glyph column dropped (the text-model and `uia text:` host tests) and the right alignment not counting it; the caret rect unclamped; the arrange hook re-fitting a client's view; the disabled guard removed; on the real desktop, `repeatIslandPresses` not called (`island pointer (real Windows)`).
- **TextInput scrolls horizontally to keep the caret visible (01M9XJFQ0)** (`src/controls/{text_input,text_row}.zig`, `src/core/control.zig`, `src/semantic/node_table.zig`, `src/backends/{win32_uia_text,win32_uia,win32_uia_act,win32_uia_map,win32}.zig`, `rendering-projections.md`). A prism-drawn TextInput (the cell look, the pixel/framebuffer and desktop paint, a win32 island; a native EDIT and the web input scroll themselves) draws from `first`, a cluster start, instead of column 0. `text_row.fitFirst` moves it only as far as needed after every key, composition change, caret placement, resize and `setText`: the caret keeps its own cell free at the right and a margin of text (two cells, less in a narrow field, and at the right only while text follows), and a view never starts later than the point from which the rest fits, so a delete pulls the text back from the left. Cells count columns, the native look pixels through the same measure inside the frame's inset (the paint is now clipped to the content rect, so scrolled text no longer runs over the bevel); a masked field scrolls over its stars. The native look's measured width now includes the frame's inset and the caret's width (it was the text width plus one pixel, so a field sized to its text clipped its tail). The same measure sizes a content-sized native Win32 EDIT, which therefore comes out wider by the frame's inset on both sides and the caret cell instead of one pixel. `Control.on_pointer_event` is new on a TextInput: a primary press puts the caret at the nearest cluster boundary through the view (Shift extends), holds the pointer, and a drag past either edge steps the caret one cluster per event, which scrolls (no timer: the pointer must keep moving). The IME candidate position (`textAnchor`: the desktop host's `setTextInput`, the web page's input element, the C ABI) comes from `text_caret`, which now subtracts the view; the UI Automation text model has no use of it and reads `hview` instead. `SemanticCaret.hview` and `Node.hview` publish the view; the UIA text model's `Frame.hview` makes `boxes`, `offsetAtPoint`, `isShown` and `GetVisibleRanges` count columns from it, and `VTable.semanticScroll` makes `ScrollIntoView` scroll a TextInput (a scrolled view stays until the width changes or a key or caret move needs the caret). Tests: cell and native paint after typing past the width, the pull-back on delete, click, shift-click and edge drag, Home and End, wide and combining clusters, masked input, the caret rect with a composition, `semanticScroll`, the text model, the node (`uia text:` host tests) and a real UI Automation client on a Win32 island (`uia text: a client reads a TextInput drawn narrower than its text`).
- **UIA Text pattern review fixes: Repl and Console geometry follow what is drawn, caret events for a Repl, CRLF-safe rows, soft-wrap point, scroll plan (01M9VVWG4)** (`src/backends/{win32_uia_text,win32_uia,win32_uia_act,win32_uia_map,win32}.zig`, `src/semantic/node_table.zig`, `src/core/control.zig`, `src/controls/{text_area,console,repl}.zig`, `rendering-projections.md`). `SemanticCaret.view_rows` is now the committed scrollback lines actually drawn from the top (null: as many as the rect holds), so a short or scrolled-up scrollback no longer overcounts, and the new `tail_row` says where the last line is drawn apart from them (a Repl's input row, always its bottom row); the partial line, which no face draws, has no box. The text model's `Frame` carries both: `boxes`, `offsetAtPoint` and `isShown` map lines to screen rows through them, and `GetVisibleRanges` answers the scrollback drawn and the input row as two ranges (one when they meet). `SemanticCaret.live` (a Repl's input) makes the node report caret changes (`Node.text_caret`: live or selectable), so a Repl raises `TextSelectionChanged` and reports `SupportedTextSelection` Single while `Select` stays unsupported; a Console still reports neither. `TextArea.semanticRows` skips a row start between the CR and LF of a CRLF, and the node table's `validRows` also refuses a start inside a CRLF or a scalar and requires a row after every `\n`. A point past the end of a soft-wrapped row is on its last scalar, not the next row's start. ScrollIntoView's choice is `act.scrollPlan` (scroll, done when the start is drawn including its column, else unsupported). A TextInput has no horizontal scroll to drive (its text is drawn from column 0 and cut by the width), so no `semanticScroll` was added for it: a start the width cuts off answers `UIA_E_NOTSUPPORTED`. Host tests for the Repl geometry (partial line open, short scrollback, scrolled up, empty), the Console overcount, CRLF and composition rows, `validRows`, the Repl caret event and the plan with a text control that cannot scroll; win32-verify's real client reads a Repl's visible ranges, the caret's box, a point on the input row and ScrollIntoView on a Repl and a Console.
- **UIA Text pattern: wrapped rows as lines, a Repl's input row in its document, ScrollIntoView (01M9VVWG4)** (`src/backends/{win32_uia_text,win32_uia,win32_uia_act,win32_uia_map,win32}.zig`, `src/semantic/node_table.zig`, `src/core/control.zig`, `src/controls/{text_area,console,repl}.zig`, `tools/nvda/win32-nvda-check.sh`, `rendering-projections.md`). New `VTable.semanticRows` (a control's screen-row starts as byte offsets for its current wrap width, from its own wrap code; the TextArea's `rowsOfLine`, with a composition folded back to buffer offsets) and `VTable.semanticScroll`; `SemanticCaret` gains `view_rows`; the node carries `rows`, `view_rows` and `text_scroll` (a hook answering nonsense, not ascending from 0 or past the text, leaves hard lines). The text model takes a `Doc` (text and rows): with rows the Line unit moves and expands by screen row, boxes are one per row, `RangeFromPoint` and `GetVisibleRanges` count rows; with none (a Console, a TextInput) it is the hard-line model unchanged, and a CRLF is still one break and no part of a row's box. A Repl's document is its scrollback then the prompt and typed input with the caret and anchor at the input cursor (so typing raises `TextChanged`); a Console stays output-only and shows one row less than its rect. `ScrollIntoView` scrolls a TextArea, Console or Repl through the new `act.scrollText` (the `scroll` verb's cap and the disabled flag gate it) so the range start's row is at the top or bottom of the view; a control that cannot scroll answers `S_OK` if the start is shown and `UIA_E_NOTSUPPORTED` otherwise. FindAttribute and text attributes stay unsupported. Host tests for the row model, the TextArea rows and scroll, the Console and Repl documents and scrolling, `scrollText` and the node; win32-verify has a real UI Automation client read a wrapped TextArea by row (GetText of a row, one box per row, a point on a wrapped row), ScrollIntoView it top and bottom and watch GetVisibleRanges change, and follow a Repl's typing; `win32-nvda-check.sh` gains a wrapped-TextArea line read (needs an unlocked desktop with the portable NVDA; not run).
- **Batch 3 final-review fixes, Win32 native (batch 3 fix3-native)** (`src/backends/{win32,win32_keys,win32_darkmode,win32_consts}.zig`, `src/core/mnemonic.zig`, `src/controls/time_picker.zig`, `rendering-projections.md`, `README.md`). (1) `mnemonicFocus` and `followTabSelection` skipped every entry that was not `.owns_hwnd`, so under a ScrollViewer or Rebar (`tagHosted` makes entries `.parent_reaps`) a caption chord never focused and a TabControl's strip ignored model changes; they now skip only `.sash` and `.shares_hwnd_with` (`holdsOwnHwnd`). (2) `Window.mnemonic` returned false without an app `FocusRing`, and the gallery sets none: an internal empty ring stands in, the native controls' HWNDs being the stops. (3) `alt_taken` could outlive its Alt (the chord opened a modal loop, `keys.dispatch` ate the up edge) and swallow a later lone Alt, so the menu bar never activated: `altDown` clears it on a fresh Alt press (`lParam` bit 30 clear, first in the pump) and `WM_KILLFOCUS` / `WM_ACTIVATE(WA_INACTIVE)` clear it; `altUp` swallows the release. (4) Decided: match native Windows. A menu item's letter acts only while its popup is open (the menu loop's); only the bar's top-level letters claim Alt+letter. `recordAccel` turned every action leaf's mnemonic into a window-wide Alt+letter accelerator and into `keys.MenuMnemonics`, so a button "&Cancel" lost to Edit > "&Copy"; both are gone, and with them the accelerator table, which held nothing else (`ACCEL`, `MAX_ACCELS`, `buildAccelTable`, `TranslateAcceleratorW`, `FVIRTKEY` / `FALT`). (6) One calendar click sends `MCN_SELCHANGE` then `MCN_SELECT`: `onCalendarChange` writes the model only when the date differs. (7) `popupShellProc` answers `WM_ERASEBKGND` with the window's `eraseBackground`: a shell's gaps follow a dark theme. Low: a NumericUpDown's field is themed as an edit (`DarkMode_CFD`, `Window.themeKind`) and its spinner as Explorer; the shared tooltip is themed when created into a dark window; a native time picker's change is one `TimePicker.setTime(hour, minute)` (new public method: one `on_change` with the final time, never a mixed one); `reportDroppedStyle` skips sash entries; the W1 darkmode test reads `dm.ordinalPresent` instead of calling `GetProcAddress` by ordinal outside `win32_darkmode.zig`; `TBCD_THUMB` / `TBCD_CHANNEL` deleted. Long labels: a marked label past `mnemonic.display_cap` was cut at 256 bytes for a button / tab / toolbar caption and a native control's accessible name while the projection keeps it whole; `mnemonic.toNativeAlloc` (the canonical form of any length), `nativeLabel` (tabs, toolbar, captions) and a `strippedLen`-sized scratch in `setAccessibleName` deliver the whole label, and `pushCaptionIfChanged` compares a long caption whole. Not changed, premise not reproduced on Windows 11 build 26300: (5) an unstyled ListView cell does not inherit the previous column's colours (comctl32 hands each cell the control's own; measured, kept as a record test), and (6, first half) `MCM_SETCURSEL` with the day the control already selects does not reset the year view, so `pushCalendar` has no guard. Proofs, each red with its fix removed (Windows tests, win32-verify on the real desktop): hosted entries skipped (`fix3 native 1`, `2`); no ring (`2`, `4`); `alt_taken` clears off (`3`); leaf letters added back to the menu set (`4`); the notify guard off (`6`); `setHour` + `setMinute` (`expected 1, found 2`); the shell's erase removed (`expected 0, found 16777215`); `themeKind` ignoring the buddy; labels cut at the cap (`expected 614, found 256`, and the accessible name alone). The real-keyboard legs of the M5 tests could not run (the desktop refused foreground); the router, the pump's helpers and the text legs ran on Windows.
- **Batch 3 final-review fixes, input / mnemonics / web** (`src/input/mnemonic.zig`, `src/core/mnemonic.zig`, `src/controls/expander.zig`, `src/backends/{desktop_core.zig,key_cases.json,web/prism_web.js}`, `accessibility-web.md`, `desktop-host.md`). The several-matches access-key cycle treats a `.focus_next` caption as the control it would focus (Alt+N over a "&Name" caption, a field and a "&New" button cycles New, the field, New) and lands each match as the single-match path does, so a match whose own focus fails (a tab stub) lands on its nearest focusable ancestor instead of being skipped silently. `stripInto` cuts a too-long label at the buffer's capacity (dropping a straddling scalar whole) instead of three bytes short. `Expander` writes `sem_state.expanded` from `expanded` on every measure, so an app that sets the field directly projects it. Alt plus a numpad digit is neither an access key nor text on the web (`translateKey`, `isAccessChord`: a digit chord needs `code` `Digit*`) and the desktop host (`translate`), so Windows Alt-codes (Alt+0233) are no longer stolen; `key_cases.json` pins it. `accessibility-web.md` names module ABI 10 (9: access keys; 10: `prism_web_system_colors`). Each with a failing-first test: `mnemonic: a caption joins the cycle`, `a cycle match that cannot take focus`, `stripInto: a label over the buffer`, `Expander: sem_state.expanded follows`, the `Alt+Numpad1` key-table row.
- **A styled Avatar stays a round disc: `VTable.paints_own_bg` (follow-up to F8)** (`src/core/control.zig`, `src/render/pixel_surface.zig`, `src/controls/avatar.zig`, `rendering-projections.md`). `paintNode` prefilled a native node's rect with `style.bg`, which made a styled Avatar a square. A vtable that sets `paints_own_bg` skips the prefill; Avatar sets it and no longer floods its corners when `style.bg` is set, so the corners keep the parent's background and the disc is `style.bg`. Audited the other native paint bodies: Badge, Tag, ProgressBar, Slider, ScrollBar and the rest fill their whole rect with `style.bg` as their face or track (RadioButton's circle is the indicator, its bg the label's), so none needs the flag. Test, red with the skip removed: Avatar through `paintControl`, corner = parent bg, centre = `style.bg`.
- **Final-review fixes, style / theme / C ABI (F1-F9; ABI stays 5.3)** (`src/core/{cell,theme,control}.zig`, `src/render/{pixel_surface,framebuffer,compositor}.zig`, `src/controls/{avatar,color_picker,style_census_test,decorators/themed}.zig`, `src/backends/run_app.zig`, `src/cabi/{cabi,cabi_test}.zig`, `tools/frozen/header_*.txt`, `include/prism_c.h`, `bindings/csharp/Prism/{PrismTree,Native/Trampolines}.cs`, `c-abi.md`, `rendering-projections.md`). F1: `prism_tree_set_system_colors` reaches every fixed pixel-seam theme (the pixel theme's `system` pointed at the classic table; it now points at the tree's colours), so a `sys_*` role under NATIVE / DEFAULT paints the pushed value. F2: `Color` appends `sys_bg` and `sys_fg` (ordinals 15, 16) and `theme.system` uses them for `bg` / `fg`, so a `Themed(system)` scope inside a fixed theme paints the HOST's field and ink (`.default` there is the enclosing surface's own); terminal: both are SGR 49 / 39 (`terminalRole`, `compositor.sgrCode`), pixel: `PixelTheme.resolveCell` / `pixelThemeFromSys` answer them from `SystemColors`; the C ABI colour range is 0..16 and C# gains `Color.SysBg` / `Color.SysFg`; fixed themes are byte-identical. Exhaustive switches updated: `color_picker.abbrevOf`, `framebuffer.terminalRole` and its order assertion, `compositor.sgrCode`, `PixelTheme.resolveCell`, `pixelThemeFromSys`; no `win32*.zig` switch needed an arm. F3: a row-style callback runs from a paint, so `Tree.in_draw` brackets it and `prism_tree_layout`, `_layout_px`, `_layout_px_opts`, `_frame`, `_frame_px`, `_set_focus`, `_destroy` and `_set_system_colors` answer `PRISM_ERR_STATE` while it is on the stack (a re-entrant layout freed the surface mid-render); C# `CheckThreadNotDrawing` throws `PrismException(State)` from inside `RowStyle` before touching native or managed state; the two stale "no callback in a render" comments are rewritten. F4: the list / table / tree context trampolines restore the previous `pending_context_source`, not null, so a request made inside a request's callback leaves the outer one's source. F5: `c-abi.md` and the header record `prism_tree_run`'s null-theme defaults (terminal `theme.system`, window `theme.system_native`, native `theme.system`). F6: `renderToFramebuffer` / `renderToPixelSurface` take the theme and rasterize through `pixelThemeFromSys` (`presentThemed`, the `PixelSession` path); the `.window` sinks use `opts.theme orelse theme.system`; the pins compare against the session's own derivation. F7: `rendering-projections.md` no longer claims Enix's host supplies black / green as `SystemColors` (no code does; `theme.default` is Enix's identity). F8: `Avatar.fill` is deleted: `style.bg` is the chip (cell brackets and fill, pixel disc), `style.fg` the initials, the theme `bg` ink when neither is set; no caller used the field. F9: `Control.renderAs` skips the style fill for a node with `scope_theme`, so a style on `Themed` has no effect over a scope whose `bg` is `.default`. The census asserts every `known_gaps` name was probed. Tests, each red with its fix removed: the pushed accent under NATIVE (F1); `Themed(system)` on the DEFAULT and NATIVE pixel seam, on the cell adapter, and the terminal roles (F2); a row-style callback re-entering the C ABI, and C# `RowStyle` re-entering `Layout` / `Frame` / `LayoutPixels` / `FramePixels` / `SetFocus` / `SetSystemColors` / `Dispose` (F3); a nested keyboard / pointer context request (F4); the sink against the session for the system and the default theme (F6); Avatar `style.bg` / `style.fg` in both projections (F8); a style on `Themed` over a `.default` scope (F9); a ghost `known_gaps` entry (census).
- **Final-review fixes, Windows UI Automation: one COM apartment decision per thread, MTA hosts get no `UseComThreading`, a stale pattern refuses, insertion-point `Move`, CRLF in the text model (batch 3 fix3-uia)** (`src/backends/{win32_com,win32_uia,win32_uia_map,win32_uia_text,win32}.zig`, `bindings/csharp/{Prism.Sample/Program.cs,README.md}`, `rendering-projections.md`) -- F1/F2: `Window.open` no longer calls `CoInitializeEx` per window; `threadApartment` decides once per thread (S_OK is ours and held, S_FALSE is the host's STA and ours is released at once, `RPC_E_CHANGED_MODE` is an MTA) and an MTA thread's providers drop `ProviderOptions_UseComThreading` (verified on the desktop: a window opened on an MTA thread has every client call arrive on the window's thread); the C# sample's `Main` is `[STAThread]`. F3: `Move` on an empty range moves the insertion point and keeps it empty, count 0 is a no-op. F4: the pattern and range objects hand out `&o.iface` and recover with `@fieldParentPtr`. F5: a pattern call re-checks the node (gone or tomb: not available; pattern no longer offered: access denied). F6: only `ChildRemoved` carries a runtime id. F7: a Text-pattern node raises `TextChanged`, not a Value property event with the whole text. F8: `\r\n` is one break and one character in the text model; an insertion point at the end of the text stays empty when expanded by Character or Word.
- **Separator is a native etched STATIC on Win32 (01M9V871Z, N4)** (`src/backends/{win32,win32_realize,win32_consts,win32_uia_map,win32_overlay}.zig`, `src/core/theme.zig`, `src/controls/separator.zig`, `rendering-projections.md`). `realizes(.separator)` is true: a STATIC with `SS_ETCHEDHORZ` / `SS_ETCHEDVERT` from the payload's orientation. Windows draws that rule as an `EDGE_ETCHED` border of the window itself, so the layout gives the control exactly the OS's edge thickness (`SM_CYEDGE` / `SM_CXEDGE`, read with `GetSystemMetricsForDpi` into `PixelMetrics.separator_thick_h` / `_v`, re-read when the DPI changes; 2 px at every DPI measured) across its axis, and `extentOf` keeps the window that thick in a larger slot (a taller rect would draw two rules). Measured on the desktop: the rule is always `COLOR_3DSHADOW` then `COLOR_3DHILIGHT`, whatever the window theme (dark, light, system), the control's style or the classic lever; no colour hook is asked (the client is 0 px thick), so it is a bright rule on a dark window and is recorded as such in both Win32 tables. Windows' UI Automation reports an etched STATIC as a Graphic (Image 50006); annotating it with `PROPID_ACC_ROLE` = `ROLE_SYSTEM_SEPARATOR` through `IAccPropServices` (the OS's own provider, no prism one) makes it report Separator 50038. It also names a nameless STATIC after the nearest preceding label, so the rule is given an explicit empty name (or the control's `name`) through `IAccPropServices`. `win32_uia_map` answers Separator for a host that draws it. The island Separator paint (`paintEtchedRule`) and the W1 island test that compared the rule to `sys.bg` are removed with the island; every `WidgetKind` is now native on Win32, so `realizes` and `isIsland` tests assert that rather than one false kind.
- **N3 follow-ups: `DatePicker.allow_none`, the locale's short time, accessible names for native pickers and the Calendar (01M9V871YZ, N3)** (`src/backends/{win32,win32_realize,win32_consts}.zig`, `src/core/control.zig`, `src/controls/date_picker.zig`, `rendering-projections.md`). `DatePicker.allow_none` (default off, carried as `NativeWidget.Date.allow_none`): the native picker gets `DTS_SHOWNONE` only when it is set (the probes for the slot size cover both), the drawn picker clears the day on Delete / Backspace only when it is set (its semantic value is then `.none`), and without it a day-0 model shows the month's 1st with nothing written back until the user picks, as for Calendar (`realize_plan.pickerDate`). It is not exported through the C ABI (the DatePicker's constructor is, unchanged). The TimePicker's format is the user's `LOCALE_SSHORTTIME` (`GetLocaleInfoEx`; minute resolution, 12 or 24-hour as the locale has it, `HH:mm` when none) instead of a fixed `HH:mm`; the model keeps minutes. Names: Windows' UI Automation provider names a `SysDateTimePick32` / `SysMonthCal32` from the nearest preceding STATIC in z-order only (measured: `SetWindowTextW` changes nothing, and a Calendar is "Calendar Control" otherwise), so a control with a prism name (`semanticName` else `name`, access-key marker stripped) is named through `IAccPropServices::SetHwndPropStr(PROPID_ACC_NAME)` on realize and on every push, and an emptied name clears it (the OS's own comes back). A prism-side labelled-by relation does not exist; a TextBlock before the control still names it as before. Proofs (real Windows): the none-box style both ways and the Space-less click on the box reaching the model, a day-0 model both ways, the picker text equal to `GetTimeFormatEx` of the format read afresh from the OS, UIA Name for the three controls and after a rename and a clear; each red with its fix removed; host tests `pickerDate` and `allow_none`.
- **DatePicker and TimePicker are native `SysDateTimePick32` on Win32 (01M9V871YZ, N3)** (`src/backends/{win32,win32_realize,win32_consts,win32_overlay}.zig`, `src/core/{theme,core}.zig`, `src/prism.zig`, `src/controls/{date_picker,time_picker}.zig`, `rendering-projections.md`). `realizes(.datepicker)` and `realizes(.timepicker)` are true: a DatePicker is the locale's short date with a four-digit year and `DTS_SHOWNONE` (the model's day 0 is the box cleared), a TimePicker `DTS_TIMEFORMAT | DTS_UPDOWN` with `DTM_SETFORMATW` `HH:mm`; `DTM_SETSYSTEMTIME` pushes the model on realize and on every sync (skipped when the control already shows it, so a half-typed field is not disturbed; it sends no notification, so no echo guard), and `DTN_DATETIMECHANGE` (observed `0xFFFFFD09`; `DTN_DROPDOWN` `0xFFFFFD0E`) drives the model through `Calendar.showMonth` + `setDay` / `setDay(0)` and `setHour` + `setMinute`; keyboard, mouse and UI Automation are the control's own. `PixelMetrics.date_picker_min` / `time_picker_min` (new, `prism.DateTimeMin`) are the larger of `DTM_GETIDEALSIZE` on a themed and an unthemed hidden probe, re-probed with the font and DPI; both controls measure to them, the DatePicker drops its calendar grid, and the HWND takes the live control's ideal size at the slot's origin. A DatePicker's embedded Calendar is not realized. Theme: nothing reaches the field (measured: no `WM_CTLCOLOR*`, no custom draw, no `DarkMode_*` class), so it stays white on a dark window; its drop-down calendar takes the look through `DTM_SETMCCOLOR` and, at each `DTN_DROPDOWN`, the N2 classic lever on `DTM_GETMONTHCAL`'s window (the colour roles are now one helper, `monthCalColors`, shared with the Calendar). Differences recorded in both Win32 tables: locale date text, a year before 1601 unrepresentable, the fixed date under a time, a none box that is always present. UI Automation (Windows' own, measured on 26300): each is a Pane holding the OS's parts (date picker: check box + drop-down button; time picker: a spinner with More / Less buttons), with no Name from the OS itself (the follow-up entry above names them from the control's `name`). `isNativeFocusTarget` (the overlay's focus partition) now lists the calendar and both pickers. Also fixed: two host tests in `win32_realize` still counted the calendar as an island after N2. Proof (real Windows): six `N3 (real Windows)` tests (class and styles, `DTM_GETSYSTEMTIME` equal to the model both ways, the `HH:mm` text, the control's own Up key reaching the model, none, dark and light drop-down captures, the UIA tree); failing first (`realizes` false for the two: all six red) and by deliberate break (the notification handler off: the two binding tests red); host tests `pickerDate`, `realizes`, `isIsland`.
- **Calendar is a native `SysMonthCal32` on Win32 (01M9V871Y, N2)** (`src/backends/{win32,win32_realize,win32_theme,win32_consts,win32_uia_map}.zig`, `src/core/{theme,core}.zig`, `src/controls/calendar.zig`, `rendering-projections.md`). `realizes(.calendar)` is true: the Calendar realizes as the OS month calendar (`MCS_NOTODAY`, `ICC_DATE_CLASSES`), `MCM_SETCURSEL` pushes the model's date on realize and on every sync (it sends no notification, so no echo guard), and `MCN_SELCHANGE` / `MCN_SELECT` (observed `0xFFFFFD13` / `0xFFFFFD16`: `MCN_FIRST` is `0U - 750`) drive the model through `Calendar.showMonth` + `setDay` (bound signal and clamping included); the keyboard and mouse are the control's own. The control always has a selection, so a model day of 0 shows the month's 1st and writes nothing until the user picks (recorded in the per-target table). Size: `PixelMetrics.calendar_min` (new, `prism.CalendarMin`) is the larger of `MCM_GETMINREQRECT` on a themed and an unthemed hidden probe, re-probed with the font and DPI; `Calendar` measures to it under it, and the HWND takes the live control's own minimum at the slot's origin (a larger rect would show more months). Theme: the visual style ignores `MCM_SETCOLOR` (measured: a white grid under a black look), so a dark window or a style colour realizes it unthemed (`rangeClassic`) and hands it the look's colours (grid and background `bg`, day text `fg`, title bar `fg` with `bg` text because the weekday names are drawn in the title's colour, trailing days halfway); both tables in `rendering-projections.md` gained the row. UI Automation: a realized calendar is no island, so prism's provider does not cover it; Windows' own provider answers (measured on Windows 11 build 26300: root a Pane named "Calendar Control", Previous / Next buttons, a Table of day DataItems; not ControlType Calendar), and `win32_uia_map.byKind(.calendar)` is `Calendar` (50001) for a host that draws it. Proof (real Windows): `N2 (real Windows)` tests: class `SysMonthCal32`, `MCM_GETCURSEL` equals the model, a set plus notification updates the bound signal, the control's own arrow key reaches the model, a model change moves the control, no-day, dark and light captures, the UIA tree.
- **Per-target native split: `realizes(kind)`, the island fallback and four new widget kinds (01M9V871X, N1)** (`src/core/control.zig`, `src/controls/{calendar,date_picker,time_picker,separator}.zig`, `src/backends/{win32,win32_realize,win32_coords,win32_overlay,win32_uia_map}.zig`, `src/semantic/mirror_sink.zig`, `src/backends/web/prism_web.js`, `tools/web-harness.mjs`, `rendering-projections.md`, `accessibility-web.md`). `WidgetKind` appends `calendar`, `datepicker`, `timepicker` and `separator` (payloads: the date, the time, the axis); those four controls become `.widget` and keep their `render` / `paint`. `win32_realize.realizes(kind)` is an exhaustive `switch` answering false for exactly those four, and `isIsland` / `realizedWidget` make `realize`, `childrenToRealize`, `toolbarButton` and the coordinate code treat a `.widget` control of an unrealized kind as an island, so Win32 draws all four as before (N2-N4 map them to `SysMonthCal32`, `SysDateTimePick32` and an etched STATIC). The UIA map keeps their previous ControlTypes. Mirror stream version 8: kind codes 23-26 (a v7 reader reads nothing, as the version rule says). Also fixed in passing: the win32-verify test build did not compile on main (a ScrollViewer test still set the `theme` fields W2 deleted). Proofs: host tests `realizes` (exactly four false), `isIsland` (no children, no widget entry, no toolbar button), per-control descriptor tests, the mirror code round trip; the win32-verify test on real Windows that each of the four is one island entry that paints; deliberate break: `realizes` answering true for the four turned both host tests red.
- **UI Automation Text pattern for Console, Repl, TextArea and TextInput: ITextProvider / ITextRangeProvider over the snapshot, TextChanged and TextSelectionChanged (01M9VPQDG)** (`src/backends/{win32_uia_text,win32_uia,win32_uia_map,win32_uia_act,win32_com,win32}.zig`, `src/semantic/node_table.zig`, `src/core/{control,core}.zig`, `src/controls/{text_input,text_area,console,repl}.zig`, `tools/nvda/*`, `rendering-projections.md`, `build.zig`). A node is a text node when its control is an unmasked field or area or has `semanticText`; it carries `caret`, `anchor` and `view` from the new `VTable.semanticCaret` (a Console's caret is the end of its scrollback), and `VTable.semanticSelect` lets a client set a TextInput's or TextArea's selection. The pure model (`win32_uia_text.zig`: ranges as byte spans, character / word / line / document units, endpoint moves, cell-grid boxes, find) is host-tested; the COM objects (`ITextProvider`, `ITextRangeProvider`: DocumentRange, GetSelection, GetVisibleRanges, RangeFromPoint, SupportedTextSelection, Clone, Compare, CompareEndpoints, ExpandToEnclosingUnit, Move, MoveEndpointByUnit and ByRange, GetText, GetBoundingRectangles, GetEnclosingElement, FindText, Select) resolve the node against the current table on every call. A password field offers no Text pattern. `diff` gains `Prop.caret`; `raises` turns a text change into `TextChanged` and a caret or selection change of a selectable node into `TextSelectionChanged`. win32-verify reads a Console by line and word, sets a TextArea's selection and caret and a field's text through a real UI Automation client and hears both events; `tools/nvda/win32-nvda-check.sh` gains a line-by-line and word-by-word read of a Console (needs an unlocked desktop; not run). Not in this change: soft-wrapped rows as lines, text attributes, FindAttribute, ScrollIntoView.
- **Win32 UI Automation events: an island raises focus, property and structure changes from its snapshot diff while a client listens; the NVDA drive for Win32 (01M9V871W, U4)** (`src/backends/{win32_uia,win32_uia_map,win32_com,win32}.zig`, `tools/nvda/*`, `rendering-projections.md` 3b). While `UiaClientsAreListening()`, each `sync` of an island a client has read rebuilds its table into a spare, diffs it against the snapshot (`node_table.diff`), swaps, and raises through `UiaRaise*` what `win32_uia_map.raises` decides (platform-free, host-tested): focus changed, property changes with old and new values (Name, ToggleState, IsSelected, ExpandCollapseState, Value as text, RangeValue as a number, IsEnabled, PositionInSet and SizeOfSet), ElementSelected for a selection that took, and structure changes (added, removed, moved as both, reordered; over 16 in one sync is one `ChildrenInvalidated`). With no client listening a sync only marks the table stale; the first listening sync takes a baseline and raises nothing. Popup shells and the top-level window need no provider of their own: their islands are child HWNDs UI Automation's tree reaches (a test reads a Popup's controls from the shell's handle). The NVDA drive (`tools/nvda/win32-nvda-check.sh`, with `prismdrive.py` commands `findwin`, `tree`, `gain`, `toggle`, `invoke`, `expand`, `listen`, and the `nvda target` test holding the window) reads an island by name and checks a native radio inside a `BS_GROUPBOX` speaks the caption as a grouping (seen: `Size grouping`, `Small radio button checked`; the island checkbox and the toggle's spoken change need an unlocked desktop, which NVDA requires to show names below the lock screen). Tests: four `uia events` tests on `win32-verify` (a real `CUIAutomation` client with focus, property, structure and automation handlers: a ring move, a toggle, an expand, a page and an expander's content raise; none raised while the seam says nobody listens, failing first and by deliberate break) and two host tests of the mapping.
- **Win32 native controls take the window's theme and a control's style through colour hooks and the dark levers; the owner-draw theme paths are removed (01M9V871R, W2; fulfils the native half of 01M9V1JDV)** (`src/backends/{win32,win32_theme,win32_darkmode,win32_consts}.zig`, `src/core/control.zig`, `src/controls/{button,table_view,tree_view,tab_control}.zig`, `examples/win32_checks_view.zig`, `rendering-projections.md`). Policy: a native target uses native controls only; prism hands a control values it paints itself with and never paints in its place. **Removed, no fallback**: `Button.theme` (`BS_OWNERDRAW`, `paintThemedButton`, the `WM_DRAWITEM` arm), `TableView.theme`, `TreeView.theme`, `NativeWidget.theme`, the trackbar and header custom draws (they `FillRect`ed) and the toolbar's (it was keyed on the removed field), `themedButtonColors` / `themedItemColors` / `themedToolbarColors` / `themedTrackbarColors` / `colorToGdiRgb` / `disabledInk`; an out-of-repo Zig user of those fields gets a compile error; nothing in `bindings/csharp` used them. The gallery's `sv13_btn` is a plain push button. **Added**: `WM_CTLCOLORSTATIC/EDIT/LISTBOX` answer a label, check box, radio, group box, trackbar, `EDIT`, `TextArea`, NumericUpDown's field and a list box with `style.themed(window theme)` (a cached brush per colour, also for a Popup shell's children); `LVM_` / `TVM_` colours for a table and a tree, re-applied on every look change; `PBM_SETBARCOLOR` / `PBM_SETBKCOLOR` for a progress bar; the row and column styles through a custom draw that only writes `clrText` / `clrTextBk` (never `CDRF_SKIPDEFAULT`, never on a selected row; a list view flags every row `CDIS_SELECTED` in `uItemState`, so the table asks `LVM_GETITEMSTATE`). A check box, radio and group box (whose text the visual style inks whatever the hook says) and, on a dark window or under a style colour, a trackbar and progress bar are realized without a visual style (`SetWindowTheme(hwnd, "", "")`), so the control honours the hook. `win32_darkmode.controlClass` gains `listbox`, `textarea` (`DarkMode_Explorer`), `edit` (`DarkMode_CFD`) and `tooltip` (the tooltip had no class). Under `theme.system` on a light OS no hook answers except for a style's own fields, under the dark system set the dark colours do, and under high contrast none does. `PRISM_WIN32_DEBUG_STYLE=1` logs each (kind, field) a native control cannot take, once. New pub: `TableView.nativeCellStyle` / `hasPartStyles`, `TreeView.nativeRowStyle`, `TabControl.fromControl` (its `vtable` is `pub`). Measured on Windows 11 build 26300: no class, hook or message darkens a tab strip or a status bar (`SB_SETBKCOLOR` leaves black text on dark), so they stay in the system look; the two Win32 tables in `rendering-projections.md` record what took effect and what was not seen. Proofs, each red with its fix removed: host (`win32_theme`): the `WM_CTLCOLOR` answer per kind for a theme, a theme plus a style, the system theme (light and dark set) and high contrast, the classic rules, the custom-draw item answer, the row-over-column cell style, the per-kind refusal table; real Windows (`win32-verify`): no child is `BS_OWNERDRAW` (a push button forced to it), the hooks reach the pixels (hook silent), `LVM_GETTEXTCOLOR` / `TVM_GETBKCOLOR` read back (colours not applied), the classic lever (no-op), a styled table row and column and a tree row (custom draw off), the title-bar flag clear under `PRISM_WIN32_NO_DARKMODE=1`, a light theme on a dark OS, and every row of the section 4 table recorded as seen or not seen.
- **Win32 takes a window theme; the system colours are live; the dark-mode levers sit behind one gate (01M9V871Q, W1; fulfils the native half of 01M9V1JDV)** (`src/core/theme.zig`, `src/render/framebuffer.zig`, `src/backends/{win32,win32_theme,win32_darkmode,win32_consts,run_app}.zig`, `examples/win32_gallery.zig`, `build.zig`, `rendering-projections.md`). `Theme.native_hints` (`NativeHints.scheme` auto / light / dark), `Theme.scheme()` (dark when `bg` is darker than `fg` through the default palette; a theme holding a `sys_*` role is `.light`, the host reports its own) and `Theme.isSystem()`. `win32.Window.setTheme(*const Theme)` (copied) and `runApp`'s `opts.theme` (null: `theme.system`): islands paint with the window's theme through `framebuffer.presentThemed` / `win32_theme.rasterizeIsland` (an island used to rasterize `theme.default`'s black and green through the eight-colour palette whatever the window was), and the window, scroll-host and sash backgrounds are filled from the theme's `bg` on `WM_ERASEBKGND`. With no theme the window's `SystemColors` come from `GetSysColor` (the design's mapping), a fixed dark set when Windows' apps mode is dark, and the OS palette under high contrast, and follow `WM_SYSCOLORCHANGE` / `WM_THEMECHANGED` / `WM_SETTINGCHANGE` (`ImmersiveColorSet`, `SPI_SETHIGHCONTRAST`) / `Window.systemColorsChanged()` with colours only, no measure pass; a set theme does not react, except that high contrast paints the system theme over it. `win32_darkmode.zig` is the only file that names an uxtheme ordinal (104, 132, 133, 135, 136) or a dark theme class: gated by `RtlGetVersion` (minimum 18362, no upper bound), `GetProcAddress` on every ordinal (a partial set is none) and `PRISM_WIN32_NO_DARKMODE=1`, so a missing ordinal degrades to light; the title bar (`DWMWA_USE_IMMERSIVE_DARK_MODE`), popup menus (`SetPreferredAppMode` + `FlushMenuThemes`) and the dark visual style of push buttons, combos, updowns, scrollbars, trees and list views follow the scheme. Native controls' colour hooks stay W2's. `Window.openThemed` applies the theme before the first `ShowWindow` (`runNative` and `win32_gallery` use it), and the title bar's dark flag is gated by the build number alone (`titleBarAttr`: 20 from 18985, 19 from 18362), the kill switch aside. `win32_gallery` takes `--theme NAME` and `--scheme light|dark`. Tests: `Theme.scheme` per preset and both overrides, the gate / missing ordinal / kill switch and the call dispatch over a fake ordinal set, `systemColorsFrom` over a fake `GetSysColor` (light, dark, high contrast), island pixels under a set theme, the system theme and after `systemColorsChanged`, and on Windows 11 build 26300 the ordinals, the registry against `ShouldAppsUseDarkMode`, the title-bar flag read back and a push button's face dark / light.
- **Web and C ABI system colours (01M9V871S, Y2; ABI 5.3, additive; `prism_web` ABI 9 -> 10)** (`src/backends/{web_core,web}.zig`, `src/backends/web/prism_web.js`, `src/cabi/{abi,cabi,cabi_test,generated}.zig`, `tools/frozen/{header_preamble,header_tail,themed.zig}.txt`, `include/prism_c.h`, `bindings/csharp/**`, `examples/web/index.html`, `tools/web-harness.mjs`, `scripts/web-check.cjs`, `rendering-projections.md`, `c-abi.md` §9l). The web page reads the CSS system colours (`Canvas`, `CanvasText`, `Highlight`, `LinkText`, `ButtonBorder`, `ButtonFace`, `GrayText`, `ButtonText`) off a probe element and `prefers-color-scheme` / `forced-colors`, pushes them through the new `prism_web_system_colors`, and re-pushes on `matchMedia` changes: `WebApp.systemColors` calls `PixelSession.systemColorsChanged()` (colours only, no layout; a themed program does not react). C ABI: `prism_tree_set_system_colors(t, colors[8], flags)` (C# `PrismTree.SetSystemColors`) and the theme tag `PRISM_THEME_SYSTEM` = 5 (C# `PrismTheme.System`; appended, `presetByName` order untouched; also valid for `prism_themed_new`). Tests: web_core unit tests, `web-harness` (10 per OS tag), `web-check` group `syscolors` (Chromium and Firefox, emulated light, dark and forced colours, live change), cabi_test, `SystemColorsTests.cs`.
- **The C ABI and C# for style, mnemonics and copy (01M9V871NZ, A1; ABI 5.3, additive)** (`src/cabi/{cabi,spec,generated,cabi_test,generated_test}.zig`, `tools/{gen-cabi.zig,frozen/*}`, `include/prism_c.h`, `bindings/csharp/**`, `c-abi.md`, `src/prism.zig`): `prism_control_set_fg` / `_set_bg` / `_set_elevation` (the style override on every kind; `enum prism_elevation`; the four per-kind `set_fg`s unchanged), the part targets `prism_tableview_set_column_style` / `_set_header_style`, `prism_tabcontrol_set_selected_tab_style` and `prism_control_on_row_style` (`prism_row_style_fn`, `PrismStyle`), `prism_themed_new` (a preset palette) and `prism_themed_new_colors` (eight colours), `prism_control_set_mnemonics`, and `prism_control_set_copy` / `_on_copy` / `prism_copy_put` / `_on_copied`. `Themed` is a new kind (spec index 56). C#: `Control.Foreground` / `Background` / `Elevation` / `Mnemonics` on the base (the four per-kind `Foreground` properties are the base's now), `Style`, `RowControl` (`RowStyle`, `Copy`, `CopyText`, `Copied`) under List, TableView and TreeView, `TableView.SetColumnStyle` / `SetHeaderStyle`, `TabControl.SetSelectedTabStyle`, `Themed`, `Palette`; `Layout` and `LayoutPixels` now rethrow an exception a row-style hook parked. `c-abi.md` §9k states the `&` label rule, `&&`, the opt-out and the behaviour change for labels that already held an `&`.
- **The system theme: `sys_*` role colours, `theme.system`, `SystemColors`, and "no theme" is the host's colours (01M9V871P, Y1)** (`src/core/{cell,theme,core}.zig`, `src/render/{pixel_surface,pixel_session,framebuffer,compositor}.zig`, `src/controls/color_picker.zig`, `src/backends/{terminal,run_app}.zig`, `src/prism.zig`, `include/prism_c.h`, `tools/frozen/header_preamble.h.txt`, `bindings/csharp`, `rendering-projections.md` "The system theme", `c-abi.md`). `Color` appends `sys_accent`, `sys_danger`, `sys_hover`, `sys_border`, `sys_bevel_light`, `sys_bevel_dark` (existing ordinals unchanged). `theme.system` (every role a host colour), `theme.system_native` (the same with native pixel metrics and classic density), `theme.Scheme`, `theme.SystemColors`, `theme.classic_system_colors`. `PixelTheme.system: *const SystemColors` answers `sys_*` in `resolveCell`; `pixelThemeFromSys` fills the roles from it under the system theme only (`.default` keeps its palette meaning elsewhere); `PixelSession.Config.system` and `PixelSession.systemColorsChanged()` (invalidate `.visual`, repaint all, no measure). Terminal: `framebuffer.terminalRole` (accent yellow, danger red, hover cyan, border default fg, bevels white / black) feeds `paletteIndex`, so the SGR code, the cell tilemap and VGA agree. A null theme is `theme.system` on the hosted terminal arm (`terminal.RunOptions.theme`, `run_app.Options.theme`): the terminal now writes its default foreground and background instead of `theme.default`'s green on black; the pixel hosts' null is `theme.system_native` (was `native`). `terminal.messageBoxModal` takes the run's theme (signature change: a third `*const Theme` parameter; `LoopControl.theme` carries it), so a null-theme run's modal uses the terminal's own colours. The Enix arm and the window render-to-buffer sinks keep `theme.default`. ColorPicker's swatches stay the eight named colours. C ABI: the colour range gains 9 to 14, no bump (5.3 batch). Exhaustive switches on `Color` updated: `color_picker.abbrevOf`, `framebuffer`'s order assertion, `PixelTheme.resolveCell`, `compositor.sgrCode`; `paletteIndex` is now total.
- **U3 follow-ups: a verb the user's own caps hold is offered as a pattern; a sorted TableView is addressed in display order; a window's COM apartment lives as long as its thread (01M9V871V)** (`src/backends/{win32,win32_uia,win32_uia_map}.zig`, `src/semantic/node_table.zig`, `src/controls/table_view.zig`). After each build the host adds to a node's verbs those its control offers under `activationCaps` (what the keyboard presents), so a close gated behind a held `invoke_caps` is offered and runs, and one not held stays hidden and refuses (`E_ACCESSDENIED`); node visibility still follows the public caps. `Node.display_row` (set by the host from `TableView.displayRow`, now public) makes `GridItem.Row`, `Grid.GetItem` and row `Select` use the order shown. `Window.deinit` no longer `CoUninitialize`s: reproduced, a thread whose last window left its apartment got `E_INVALIDARG` from `UiaReturnRawElementProvider` for every later window (the verify tests' apartment keep-alive is gone).
- **UI Automation patterns and focus: Invoke, Toggle, ExpandCollapse, SelectionItem, Selection, Value, RangeValue, Grid, GridItem, Table, TableItem; TableView is a DataGrid; Console and Repl are Documents; fragment `SetFocus` (01M9V871V, U3)** (`src/backends/{win32_uia,win32_uia_act,win32_uia_map,win32_com,win32_activation,win32}.zig`, `src/semantic/node_table.zig`, `src/core/control.zig`, `src/controls/{pagination,stepper,expander,list,combo_box,tag,console,repl}.zig`, `build.zig`, `rendering-projections.md`). A provider's `GetPatternProvider` answers a small refcounted object per pattern over `(island, key)`, each call resolving the node against the current table; the action goes to the host (`Host.act`), which resolves the live control by key and runs `win32_uia_act`: a verb through `invokeAction` with `activationCaps` (now also the Tag's), a value through the control's typed setter (`Slider` / `NumericUpDown` / `Stepper` / `Pagination` index, a field's `native_edit` hook, a combo's item) after `verbHeld` and the disabled flag, then the window syncs. Refused with `E_ACCESSDENIED` (cap), `UIA_E_ELEMENTNOTENABLED`, `UIA_E_NOTSUPPORTED`. A `.table` node gets synthesized header nodes (`Node.synth`, `col_count`); the map gives it DataGrid, its rows DataItem, its cells GridItem and TableItem with row and column, and `columnHeader` / `gridItem` / `cellOf` queries; a tab stub is a TabItem that selects; a radio's SelectionContainer is its group host; a combo's value is its selected text; a Pagination now declares its page as a typed index (a RangeValue, like Stepper). New `VTable.semanticText` (a Console's and Repl's scrollback) fills the node's read-only Value. `fromControl` on Pagination, Stepper, Expander, List, ComboBox and Tag. An island holding the keyboard (after `SetFocus`) now reads as focused. Verified on the Windows desktop through a UI Automation client on a worker thread (`uia patterns:` tests), failing first against the U2 provider (no pattern offered, SetFocus unsupported).
- **One style rule: `fg` is the primary mark ink, `bg` the face or track; ProgressBar, Slider, ScrollBar, Separator, Stepper, Badge and SplitView take it; `Badge.fill` is removed (01M9V871K, S4 follow-up)** (`src/controls/{progress_bar,slider,scroll_bar,separator,stepper,badge,split_view,tool_bar}.zig`, `rendering-projections.md`). `badge.fill = .red` becomes `badge.control.style.bg = .red` (the chip; `fg` its text). The census's `known_gaps` is now ToolBar, Rebar and Popup, `fg` only (containers whose content keeps its ink); they still fill `bg`, and a ToolBar's styled face is flat.
- **Breadcrumb, Calendar, ColorPicker, DatePicker, TimePicker, Image, Pagination, Spinner and Stepper lose their `fg` field; `Theme.contentInk` is deleted; `style.elevation` reaches every remaining `sunkenField` / `raisedPanel` caller (01M9V871K, S4; fulfils 01M9V1JDV)** (`src/controls/*`, `src/core/theme.zig`, `rendering-projections.md`). `b.fg = .red` becomes `b.control.style.fg = .red`; the one content-ink resolver is `Theme.ink(cue)` (pixel: `PixelPainter.contentInk`). List, TableView, TreeView, StatusBar, CompletionPopup, DatePicker, TimePicker (recessed) and Tooltip, Popup, ContextMenu (raised) read `style.elevationOr(default)` with today's defaults; Accordion's header strips and body frames likewise (raised). Repl and Accordion pass their style to the console and header strips they own, Avatar's initials take `fg`, and Image's pixel face fills the theme `bg` (was `.default`). The census's `known_gaps` shrinks from 18 to 10, each with its reason (shape-only chrome, Badge's own chip, containers whose content keeps its own ink).
- **Win32 native mnemonics: canonical text to USER32, Alt+letter from the pump through prism's router (01M9V871M, M5)** (`src/backends/{win32,win32_keys,win32_consts}.zig`, `rendering-projections.md`). Native STATIC, BUTTON, checkbox, radio, group box, tab and toolbar captions go through `mnemonic.toNative`, so a marked label underlines the character prism matched and an unmarked one (or a TextBlock, literal by default) shows its `&` instead of USER32 stripping it. `WM_SYSKEYDOWN` of Alt+letter/digit reaches `Window.mnemonic` before `TranslateAcceleratorW`; the menu bar's letters stay the system's; focus moves by `SetFocus` on the control's HWND and a tab chord moves the strip. Measured: toolbar and tab strip parse `&`, the status bar does not. `sync` re-pushes checkbox and radio captions and follows a model-side tab change; the pump offers the chord to the focused control first. The real-keyboard leg could not run (the desktop refused foreground); the router and the text legs ran on Windows.
- **win32: the group box stays above its members; `WS_GROUP` follows the group key (01M9VJ860, G4)** (`src/backends/{win32,win32_realize,win32_consts}.zig`, `rendering-projections.md`). 01M8X8EN2 had put `.group` in `clipsSiblings` and sunk it to `HWND_BOTTOM`, which defeated NVDA's group box lookup (a `GW_HWNDPREV` walk from the radio for a visible `BS_GROUPBOX` containing it), so a native GroupBox named no radio. `clipsSiblings(.group)` is now false (the tab stays true and sunk), the group box is created `WS_EX_TRANSPARENT`, and nothing sinks it. `Window.prev_radio` is the previous HWND-creating widget's radio group key (null for a non-radio), so two radio groups realized back to back each open a `WS_GROUP` run; the adjacency comment is gone. Measured on real Windows through WSL (desktop locked: no screen-level hit test): a `WS_EX_TRANSPARENT` group box does not clip out a `WS_CLIPSIBLINGS` TabControl inside it (the tab strip's ink is there; without the ex style it is gone), a themed group box leaves its members' pixels alone after a repaint, and `BS_GROUPBOX` answers `HTTRANSPARENT` with or without the ex style. Tests: four `build-win32-verify` tests (`G4`), failing first.
- **TextBlock, TextInput, TextArea, Console, NumericUpDown, ComboBox and Slider lose their `fg` field; `Control.style` carries it, and `sunkenField` / `raisedPanel` take an elevation (01M9V871J, S3; fulfils part of 01M9V1JDV)** (`src/controls/{text_block,rich_text,text_input,text_area,console,numeric_up_down,combo_box,slider}.zig`, `src/render/pixel_surface.zig`, `src/controls/{list,table_view,tree_view,tooltip,popup,context_menu,status_bar,completion_popup,date_picker,time_picker}.zig`, `src/controls/{elevation_test,style_census_test}.zig`, `tools/frozen/{textblock,textinput}.zig.txt`, `src/cabi/{generated,cabi_test}.zig`, `examples/{app_tree,gallery_view}.zig`, `rendering-projections.md` "Style overrides"). Removed: `TextBlock.fg`, `TextInput.fg`, `TextArea.fg`, `Console.fg`, `NumericUpDown.fg`, `ComboBox.fg`, `Slider.fg` (Slider never read it); write `control.style.fg`. `Console.prompt_fg` and `Run.fg` / `Run.bg` stay; RichText never had a control-level fg, and a run without `fg` now inks `theme.ink(.{})` in the cell render too (it was the terminal default), so `style.fg` reaches it. `PixelPainter.sunkenField` and `raisedPanel` gain an `elevation` parameter (the bevel the frame draws; `.recessed` and `.raised` are the old looks); TextInput, TextArea, ComboBox, NumericUpDown and Console pass `c.style.elevationOr(.recessed)`, and List, TableView, TreeView, Tooltip, Popup, ContextMenu, StatusBar, CompletionPopup, DatePicker and TimePicker pass their old default (S4 wires their style). C ABI: `prism_textblock_set_fg` and `prism_textinput_set_fg` now write `style.fg` (colour 0 unset); same wire behaviour, no bump (5.3 batch). Census: RichText leaves `known_gaps`. `elevation_test.zig` pins the five fields' frames (red with TextInput's `elevationOr` replaced by `.recessed`).
- **Desktop and web access keys: Alt+letter reaches the mnemonic router; the mirror advertises `aria-keyshortcuts` (01M9V871N, M6)** (`src/backends/{desktop_core,web_core,web}.zig`, `src/backends/key_cases.json`, `src/backends/web/prism_web.js`, `src/semantic/mirror_sink.zig`, `examples/web_demo.zig`, `tools/web-harness.mjs`, `scripts/web-check.cjs`, `accessibility-web.md`, `desktop-host.md`). `desktop_core.translate` and the page's `translateKey` return the chord for Alt (+Shift) with an ASCII letter or digit, keyed by the layout's character (AZERTY, Dvorak), in a text field too; both used to decline it (`key_cases.json` now pins the chord, plus a digit and an AZERTY case). The page sends an Alt chord to `translated` BEFORE `preventDefault` and prevents only on `handled`: a `declined` chord (`LoopKey.declined`, no `passed` variant) stays the browser's, so only letters a visible control claims are taken from it. Web `abi_version` 9. Mirror stream v7: a `mnemonic` byte after `group_size` for controls whose access key activates them, written as `aria-keyshortcuts="Alt+S"` (not `accesskey`); `prism_web_mnemonic_cues(on)` / `WebApp.mnemonicCues` switch the underline and the attribute together, and `mount({ mnemonicCues })` defaults off on Apple platforms. The web demo's Pause button is `&Pause`. web-check's new `mnemonic` group: Alt+P toggles the pause with the keydown prevented and Alt+Z is left to the browser, in Chromium 153 and Firefox 155 (headless Linux: no browser menu opened). wgz swallows `WM_SYSCHAR`, so no beep is expected on Windows; not heard on a real desktop. A non-ASCII Alt character (a Cyrillic or Greek layout) is the physical key's chord off Apple platforms, in `translate` (`translateFor(apple, ...)`, apple = a macOS build) and in `translateKey(ev, keyMap, apple)`; on Apple Option stays text; `key_cases.json` pins both. Failing-first: the translate test and the shared key table red with the Alt block removed, the harness chord test red with the page preventing every Alt chord.
- **Mirror stream v6: a radio group's host is the `radiogroup`; radios carry position and size; the synthesized element is removed (01M9VJ85X, G2)** (`src/semantic/mirror_sink.zig`, `src/backends/web/prism_web.js`, `examples/web_demo.zig`, `accessibility-web.md`, `c-abi.md`, `tools/frozen/radiobutton.h.txt`, `include/prism_c.h`): `version = 6`; flag bit 4 marks the node `FocusRing.groupHost` names (resolved once per build; `group` is then the group's key) and `group_pos`, `group_size` (`u16` each) follow `group`. The page makes a host `role=radiogroup` with its `aria-label` and sets `aria-posinset` / `aria-setsize` on every radio; `groupEntry`, the per-(parent, key) wrapper and its box union are deleted, with no fallback: an unhosted group emits no group element. The web demo names its radio row `Size`. A v5 stream reads as nothing. Tests: sink round-trip, three harness tests (host through intermediates, split columns, unnamed group, v5 refusal), `web-check` `[role=radiogroup][aria-label=Size]`.
- **The UIA snapshot and map carry the radio group host and the set position; the synthesized Group is gone (01M9VJ85Y, G3)** (`src/semantic/node_table.zig`, `src/backends/{win32_uia_map,win32_uia,win32_com,win32}.zig`): `Node` gains `group_host`, `group_pos`, `group_size` from `FocusRing.groupHost` / `radioPosition` (hosts resolved once in `begin`); `diff` raises a new `Prop.group` change when they change. The map's `SynthGroup`, `groupName` and the group branches of navigation are deleted, so `Element` is a node index and a host is an ordinary Group node with its name; the provider answers `PositionInSet` (30152) / `SizeOfSet` (30153) for a radio (unsupported elsewhere). An unhosted group has no Group, its radios sit under their real parents. `win32_com` gains the client `GetCurrentPropertyValue`; the real-desktop radio test walks Group "Size" > two radios with 1 of 2 and 2 of 2.
- **`FocusRing` answers a radio group's host, a member's position and a member's stop; a caption's access key lands on the group's stop (01M9VJ85T, G1)** (`src/input/{focus,mnemonic}.zig`, `focus-model.md`): new `FocusRing.groupHost(key)`, `radioPosition(i)` (`RadioPos`), `stopOf(c)`; `isTabStop` shares the stop resolver. Behaviour change: a `.focus_next` caption before a radio group focuses its checked radio, not the first.
- **Part styles: `List.row_style`, `TreeView.row_style`, `TableView.header_style` / `row_style` / `Column.style`, `TabControl.selected_tab_style` (01M9V871G, S1c; fulfils part of 01M9V1JDV)** (`src/controls/{list,tree_view,table_view,tab_control,style_census_test}.zig`, `rendering-projections.md`). A style on a List, TreeView or TableView now inks every row in cells and pixels (the rows are parts: List rows render through `renderAs`, the others resolve `Style.themed` per row or cell); the row callbacks, a column style and the header style colour only their rows, cells or header, resolved row over column over table, and the selection cue stays above all of them. `selected_tab_style` inks and fills the selected tab only. List, TreeView and TableView leave the census `known_gaps` (its tree and table fixtures gain a plain row beside the cursor row). Native Win32 controls take these only through their colour hooks (W2).
- **Button, Checkbox, RadioButton, GroupBox, Card, Expander, Tag and Border lose their `fg` and `elevation` fields; `Control.style` carries both, and `elevationOr` gets its first readers (01M9V871H, S2; fulfils part of 01M9V1JDV)** (`src/controls/{button,checkbox,radio_button,group_box,card,expander,tag}.zig`, `src/controls/decorators/{border,themed}.zig`, `src/controls/{elevation_test,style_census_test,focus_cue_test,controls}.zig`, `src/render/vga_text.zig`, `tools/frozen/{border,radiobutton}.zig.txt`, `src/cabi/generated.zig`, `examples/{app_tree,gallery_view}.zig`, `rendering-projections.md` "Style overrides"). Removed: `Button.fg`, `Checkbox.fg` / `.elevation`, `RadioButton.fg`, `GroupBox.fg` / `.elevation`, `Card.fg` / `.elevation`, `Expander.fg`, `Tag.fg`, `Border.fg` / `.elevation`; write `control.style.fg` / `.elevation` instead. Content ink is `theme.ink(.{ .lit, .hovered })` (cell) and `painter.contentInk` (pixel); frame and bracket ink read `c.style.fg orelse <token>`; each bevel site reads `c.style.elevationOr(<its default>)` (a pressed Button stays recessed; GroupBox's pixel groove is the `.flat` default and its `.raised` / `.recessed` are new bevels; Checkbox's pixel box and RadioButton's ring default to recessed and now follow the override). Behaviour: a Tag's pixel chip face is `style.bg`, else `style.fg`, else accent (label inks `fg` when `bg` set); a Button's pixel face is flat `style.bg` when set. C ABI: `prism_radiobutton_set_fg` and `prism_border_set_fg` now write `style.fg` (Border treats colour 0 as unset, as the others do); same wire behaviour, no bump (5.3 batch). Census: Button, Tag and Border leave `known_gaps`. `elevation_test.zig` pins each drawer's override (all seven tests red with `elevationOr` returning its default).
- **GroupBox, Expander, Accordion, TabControl and ToolBar take mnemonics; Expander and Accordion report `expanded`; TableView cell buttons stay literal (01M9V871E, M4)** (`src/controls/{group_box,expander,accordion,tab_control,disclosure,table_view}.zig`, `src/controls/mnemonic_controls_test.zig`, `rendering-projections.md`). GroupBox title, Expander title, Accordion section headers and TabControl page titles are `&`-marked (stripped, underlined, measured and drawn through the label helpers on cell and pixel); the chord focuses the first field inside a GroupBox, toggles an Expander or section and focuses its header, and selects a tab and focuses the TabControl (tab stubs move to a `tab_stub_vtable` with `label` = `name`, copy the TabControl's flag, and now keep `parent` across the per-walk rebuild, which the chord needs to reach the TabControl). ToolBar needs no change: a child Button's chord lands focus through the ring, which already updates the roving stop. TableView clears `mnemonics` on the cell Buttons it builds (`&` shows literally). `Expander` (new `name` = title) and Accordion section headers set `sem_state.expanded` from their open state, so the web mirror's `aria-expanded` and the node table's `expanded` follow (U1 note; Accordion headers no longer set `checked`: an ARIA accordion header is a button with `aria-expanded`, and `checked` made readers announce a toggle). `disclosure.drawHeader` takes `marked`. Tests: each control's stripped/underlined/measured/opt-out cell look, the chords (including the toolbar's roving stop), the table's literal cell button, and the wire and node-table `expanded` per control; each failed before the change.
- **UI Automation providers for prism-drawn islands: COM plumbing, navigation, properties (01M9V871T, U2)** (`src/backends/{win32_com,win32_uia,win32,win32_consts}.zig`, `build.zig`, `rendering-projections.md`). An owner-draw island answers `WM_GETOBJECT` (`UiaRootObjectId`) with a provider over its `SemanticNodeTable` and the `win32_uia_map` mapping, so a screen reader sees the island's controls instead of a blank window. `win32_com.zig` is COM by hand (GUIDs, `VARIANT`, `BSTR`, `SAFEARRAY`, the `IRawElementProviderSimple` / `Fragment` / `FragmentRoot` vtables, the client vtables the tests use), its slot orders pinned to the headers by comptime checks. One refcounted `Provider` holds `(island, key)` and resolves it on every call: the root (key 0) is the island composite's node plus the fragment root, a node is Simple + Fragment (navigation through `childrenOf` / `parentOf`, so radios sit under their synthesized Group), runtime id `{ UiaAppendRuntimeId, key lo, key hi }`, bounding rectangle from the snapshot through the island's cell metrics and `ClientToScreen`; a stale key or a destroyed island answers `UIA_E_ELEMENTNOTAVAILABLE`. Properties: ControlType, Name, AutomationId, IsEnabled, HasKeyboardFocus, IsKeyboardFocusable, IsPassword, IsOffscreen, AccessKey. `Window.open` enters a COM STA (`deinit` leaves it) and the providers declare `ServerSideProvider | UseComThreading`; `WM_DESTROY` and entry teardown return a null provider and `UiaDisconnectProvider`; `sync` marks a built table stale, so the next read rebuilds (the eager rebuild + diff for events, gated on `UiaClientsAreListening`, is U4). `build.zig` links `ole32`, `oleaut32`, `uiautomationcore`. Patterns and `SetFocus` (U3), events (U4) and a name for the synthesized radio Group are not here. Pinned on real Windows through UI Automation itself (`CUIAutomation` `ElementFromHandle`, the control-view tree walker, `ElementFromPoint`) in `win32-verify`, plus host tests for the hit test and runtime ids.
- **`SemanticNodeTable`: a platform-free snapshot of the projection with `diff`, and the UI Automation mapping table (01M9V871F, U1)** (`src/semantic/{node_table,semantic}.zig`, `src/backends/win32_uia_map.zig`, `src/prism.zig`, `build.zig`). A sink on `semanticView` that records one island's subtree as a flat pre-order table: per node the key (the control's address, the mirror's), parent / children, layer, role, `WidgetKind`, copied name, id, value, typed value, state, verbs, shown rect (scaled by `cell_w` / `cell_h`), the access key (`Control.mnemonicChar`; the name arrives `&`-stripped), ring, `tab_stop` (`FocusRing.isTabStop`) and `group` (`FocusRing.groupKey`), password, scroll-bar axis and the numeric value; a sealed node is a tombstone row. `diff(old, new, out)` yields the focus move, property changes (name, value, checked, expanded, selected, enabled, bounds) and structure changes (added, removed, moved, reordered). `win32_uia_map.zig` (host-tested, no COM, listed in `win32_host_roots`) maps role + kind to the UIA ControlType (exhaustive over `Role` and `WidgetKind`; a role that says more beats the `label` kind, a list item under a tree or expanded is a TreeItem, under a tab a TabItem; `toolbar` is ToolBar), the pattern set (Invoke, Toggle, ExpandCollapse, SelectionItem, Selection, Value, RangeValue), the property values (`AccessKey` as `"Alt+S"`, IsKeyboardFocusable true on every ring member including every radio) and the elements: each (parent, group key) of radios becomes one synthesized Group parenting them, with no AutomationId and an empty name read through `groupName` (naming is undesigned). Tests: keys and parents stable across rebuilds, the diff for a focus move, a toggle, an expand and an added row, reorder and removal, group and Tab-stop agreement with the mirror, the map for a button, toggle, list and disclosure, the radio group, the toolbar. Each guard was broken in turn and its test failed. `begin(ring: ?*const FocusRing)` takes the island's ring as a required argument (null only for a ringless static snapshot), so ring membership cannot be forgotten. No shipped control sets `mnemonics` yet (M3), so the node tests use a labelled probe.
- **Mnemonic labels of any length: drawn, measured and projected as spans, not through the 256-byte `display` buffer (01M9V871D, M3 follow-up)** (`src/core/mnemonic.zig`, `layout.zig`, `src/render/{draw,render,pixel_surface}.zig`, `src/text/wrap.zig`, `src/controls/text_block.zig`, `src/semantic/projection.zig`). New `mnemonic.Spans` (the stripped label as slices of the raw one; the mnemonic's one-byte span is `mark`), `mnemonic.labelWidth(measurer, raw, marked)`, `strippedLen`, `stripInto`; `render.drawPiece` / `PixelPainter.drawPiece`. `LayoutContext.labelWidth`, `render.drawLabel` and `PixelPainter.drawLabel` / `labelWidth` walk the spans with no buffer, so an opted-in TextBlock of any length keeps every visible byte on cell and pixel; `text.wrap` accepts a restartable generator (`Spans`) as its segments, so a wrapped TextBlock wraps the stripped text uncopied and now underlines the mnemonic too. The projection strips a long name into a scratch sized to it (256, 1 KiB, 4 KiB, 16 KiB): the sinks take one slice, so a stripped name past 16 KiB is still cut. `display` (buffered, 256) remains for ContextMenu rows and `toNative`. Tests: a 600-byte opted-in TextBlock with one `&` measures, draws (one row and wrapped) and projects all 599 visible bytes; `Spans` agrees with `parseMnemonic`.
- **Behaviour change: Button, Checkbox and RadioButton labels are `&`-marked text; TextBlock can opt in (01M9V871D, M3)** (`src/controls/{button,checkbox,radio_button,text_block}.zig`, `src/controls/mnemonic_controls_test.zig`, `rendering-projections.md`). A label containing `&` now strips it on cell and pixel ("Save & Exit" must be written "Save && Exit", as Win32 already required); the mnemonic character is underlined and Alt+letter acts: Button invokes, Checkbox toggles, RadioButton selects, each with the control's `invoke_caps`. `init` sets `mnemonics`; measure goes through `ctx.labelWidth`, render through `drawLabel`, paint through `painter.drawLabel` / `labelWidth` (`paintIndicatorLabel` gets `c.mnemonics`). `b.control.mnemonics = false` shows the label raw. TextBlock stays off by default; with `mnemonics = true` it strips, underlines (one row) and its chord focuses the next control. Win32 native text (`&` doubling for the opt-out) and web/desktop chord delivery are M5 and M6.
- **The control mnemonic face, the access-key router, and step 2a in `routeLoopKey` / `prism_tree_key` (01M9V871CY, M2)** (`src/core/control.zig`, `src/input/{mnemonic,input}.zig`, `src/render/overlay.zig`, `src/semantic/projection.zig`, `src/cabi/cabi.zig`, `src/prism.zig`, `rendering-projections.md` "Mnemonics", `focus-model.md`, `c-abi.md`). `Control.mnemonics`, `Control.MnemonicAct`, `VTable.label` / `on_mnemonic`, `Control.mnemonicChar()`; `prism.mnemonic_router` (`chordChar`, `Host`, `scopeRoot`, `route`: one match acts, several cycle focus, a caption focuses the next ring member, disabled skipped). An Alt+letter/digit chord now goes to the focused control, then to the router; nobody took it: `LoopKey.declined` (the one "nobody consumed this" variant, shared with the unclaimed arrow; no separate `passed`), `prism_tree_key` `*consumed` 0. The projection adapter emits a `mnemonics` control's name with `&` stripped. No shipped control sets the flag yet (M3), so nothing changes for an app until then; C ABI behaviour noted in the 5.3 batch, no further bump.
- **C ABI 5.3: `prism_list_on_context(c, fn)`, List's context request with the request source (01M9VDHAT)** (`src/cabi/cabi.zig` `listContextTrampoline`, `tools/frozen/list.*`, `include/prism_c.h`, `c-abi.md`, `bindings/csharp`). `List.on_context` had no C export, so a C/C# host could not open a context menu from a List. The new export is the TableView/TreeView twin: the same `prism_row_context_fn`, `row` the row index (a right-clicked row is selected first) or `PRISM_ROW_NONE`; the trampoline sets `pending_context_source` for the callback so `prism_contextmenu_open` opens on the first item for a keyboard request and on none for a pointer one. Additive, `PRISM_ABI_MINOR` 2 to 3. C#: `List.Context`. Pinned by a `cabi_test.zig` test and `ListContextTests`.
- **The mnemonic scanner moves to `core/mnemonic.zig` with the underline position, `display`, `toNative`, and label draw/measure helpers (01M9V871C)** (`src/core/{mnemonic,layout,surface,core}.zig`, `src/controls/{menu,context_menu,checkbox,radio_button}.zig`, `src/render/{draw,render,pixel_surface,pixel_session}.zig`, `src/prism.zig`). `Mnemonic.at` is the byte offset of the mnemonic character in the display text. `mnemonic.display(buf, raw, marked)` returns `raw` uncopied without a marker, else the stripped text (cut at 256 bytes on a scalar boundary), replacing ContextMenu's `displayLabel`/`DISPLAY_BUF`; `toNative` gives USER32 the canonical form (marked) or every `&` doubled (literal). `LayoutContext.labelWidth`, `render.drawLabel` and `PixelPainter.drawLabel`/`labelWidth` draw and measure the stripped label and underline the mnemonic (a cell via `putUnderlined`, a pixel as a 1 px line in the ink on the line box's bottom row); `Surface.mnemonic_cues` / `PixelSurface.mnemonic_cues` (default true) / `PixelSession.setMnemonicCues` switch the underline. `menu.zig` re-exports `Mnemonic`, `parseMnemonic`, `mnemonicOf`; `prism.mnemonic` is new. `paintIndicatorLabel` gains `marked` after `label` (Checkbox and RadioButton pass `false` until M2). Tests for each, each failing first under a deliberate break.
- **`paintNode`: a paint-capable node whose paint will not engage takes the cell branch, so its cells are flushed instead of left blank (01M9VDHZT)** (`src/render/pixel_surface.zig`). `Dispatch.paintsNative` now also requires `paintEngages(theme)`: under the `.pure` seam (`paintControl`) on a pixel-less theme a node took the native branch, its paint body no-oped, and nothing flushed its cells. The `.policy` modes (including `.override = .native`) already resolved pixel-less themes to `.cell` and whole-flushed, so they were not affected; the new test covers all three. `paintControl`'s `.pure` seam therefore now needs a pixel-capable theme to paint natively; the `style.bg` prefill's own engage check is gone (implied). Tests: `paintNode: a paint node whose paint will not engage ...`.
- **Web accessibility mirror: radio groups and toolbars, with a roving tabindex (01M9VC1N0)** (`src/semantic/mirror_sink.zig`, `src/input/focus.zig`, `src/backends/web/prism_web.js`, `examples/web_demo.zig`, `tools/web-harness.mjs`, `scripts/web-check.cjs`, `accessibility-web.md`). Stream version 5: a ring member carries a Tab-stop bit (`FocusRing.isTabStop`) and a group key (new public `FocusRing.groupKey`, the unified resolver behind `VTable.radioGroup` and `VTable.roving`); `ToolBar` has kind code 22. The page writes `tabindex=0` on stops and `-1` on the rest, `role=toolbar` (`aria-orientation=horizontal`) on a ToolBar and a synthesized `role=radiogroup` around the radios of a group; Escape parks the stops at `-1` until the next focus inside so the page stays leavable. `web_demo` gains a three-radio group and a two-button toolbar. The semantic wire (`SemanticWire`) and the C ABI do not change.
- **Web host final-review fixes: a declined arrow on a mirror form element is still prevented; Shift+Insert on the textarea is the browser's paste (01M9VBGEE, 01M9V8719)** (`src/backends/web/prism_web.js` `onKey`, `tools/web-harness.mjs`). A declined arrow was left unprevented everywhere, so on a mirror `<input type=range>` the browser stepped the range and its `input` handler pressed ArrowDown (a ScrollBar scrolled on Left/Right). It now keeps its default only when the target is the canvas or the mirror container. With `Insert` in `NAMED`, Shift+Insert on the hidden textarea was translated and prevented, losing the one native path from the system clipboard (Ctrl+V is prevented); it is now neither translated nor prevented there. Ctrl+Insert and plain Insert are unchanged. Failing first: both new harness cases (defaultPrevented false on the range; true on Shift+Insert).
- **One group resolver in `FocusRing` for radio groups and roving containers; arrows skip disabled radios and select through the toggle action; `FocusRing.isTabStop` is public (final review, 01M9VBGEE / 01M9VBD6K)** (`src/input/focus.zig`, `focus-model.md`). A member answers `{ key, stop policy (checked / last-focused), axes, select_on_move, home_end, eligible }`; `isTabStop`, `move` and `handleArrow` run one path for both group kinds (`VTable.radioGroup` and `VTable.roving` stay the membership sources). A disabled radio is skipped by arrows and is never a group's Tab stop (even when checked); an arrow selects by `invokeAction(.toggle)` with the radio's `invoke_caps` instead of a synthetic Enter, so an app's Enter handler no longer fires. Tests: disabled radios, no Enter keystroke, one table-driven test over both kinds. Failing first: all three red on the previous resolver.
- **`on_context` and `requestContext` carry the request source; a menu opened from a C row-context callback follows it; `ContextMenu.close` forgets a keyboard open; Win32 posts the preselect `VK_DOWN` from the root `WM_INITMENUPOPUP` (01M9VAYHQ final-review fixes)** (`src/controls/{list,table_view,tree_view,context_menu}.zig`, `src/cabi/{cabi,generated}.zig`, `src/backends/win32.zig`, `examples/{win32_checks_view,web_demo}.zig`, `c-abi.md`, `include/prism_c.h`). `on_context` on List, TableView and TreeView gains a `source: ContextRequest.Source` argument before `ctx`, and `requestContext(row, x, y, source)` takes it; `TableView.context_source` / `TreeView.context_source` are removed (a keyboard-opened List menu used to open with nothing highlighted). C ABI, no new symbol: the table and tree row-context trampolines hold `tree.pending_context_source` for the callback, so a `prism_contextmenu_open` called there opens on the first item for a keyboard request and on none for a pointer one; any other call is a pointer open. `ContextMenu.close` resets `opened_by`, so a plain `open` after a keyboard open highlights nothing. Win32: the `VK_DOWN` is posted when the root menu's `WM_INITMENUPOPUP` arrives (a live modal loop), not before `TrackPopupMenuEx`. Tests that relied on a plain open highlighting row 0 (cabi, win32_overlay, remote_pane, C#) now open from the keyboard or move first. `c-abi.md` 5.2 notes the no-highlight `prism_contextmenu_open` and the one-Tab-stop toolbar, and the 4.9 paragraph is back to what 4.9 did.
- **Win32 gallery: the TreeView gets a "Copy label" context menu (01M9VAW9A)** (`examples/win32_checks_view.zig`). A right-click or the Menu key on a node opens a menu whose item copies the node's label to the clipboard; blank space opens none. Pinned by host tests in `win32_checks_view.zig`.
- **Win32 routes the copy chord to a native LISTBOX too; the gallery's Ctrl+C wrappers are gone (01M9V8718, C2; fulfils part of 01M9SXV0M)** (`src/backends/{win32,win32_keys,win32_consts}.zig`, `examples/win32_checks_view.zig`, `rendering-projections.md`). `listCopyChord` answers Ctrl+Insert (`VK_INSERT`) beside Ctrl+C; `ChordPump.listKey` accepts `.listbox` beside `.table` and `.tree`, so the built-in copy of `List`, `TableView` and `TreeView` works on Win32 for all three. The gallery deletes `onTableKey`, `onTreeKey`, `isCopy` and the `on_keystroke` swaps, keeps `copyId` / the Copy ID menu, and sets `on_copied` on the table, tree and list to log the result. Tests: `listCopyChord` Ctrl+Insert, `listKey` on all three native kinds, a real `SendInput` Ctrl+C / Ctrl+Insert copy from each, the gallery's captured TAB-joined row.
- **Final-review fixes, style / Themed area (S1b, S1, S2 prep)** (`src/controls/decorators/themed.zig`, `src/core/{theme,style,control,core}.zig`, `src/render/pixel_surface.zig`, `src/controls/style_census_test.zig`, `rendering-projections.md`). `Themed.init(child, *const Palette)` takes the new colours-only `core.Palette` (new public type, `Palette.over(outer) Theme`): `pixel` and `density` come from the outer theme, so a scope can no longer turn a subtree into cells. `VTable.scope_theme` is now `fn (*const Control, outer: *const Theme) Theme` (by value). `Themed.render` fills its rect's default-bg cells with the scope's `bg`. `Style.hasColors` gates the themed copy in `renderAs` / `paintAs`: an elevation-only style builds none; `rendering-projections.md` says elevation is honoured from S2. `paintNode` fills a node's `style.bg` only when `paintEngages(theme)`. The style census now probes every visual control, with 25 listed gaps (each fails the test once it passes). Tests: Themed colours-only inheritance and bg, `hasColors`, prefill gate.
- **`Themed`: an explicit theme scope for a subtree; `VTable.scope_theme` (01M9V871B, S1b; fulfils part of 01M9V1JDV)** (`src/controls/decorators/{themed,decorators}.zig`, `src/core/control.zig`, `src/render/pixel_surface.zig` `paintNode`, `src/{prism,controls/controls}.zig`, `rendering-projections.md`). `Themed.init(child, theme)` replaces the whole theme (every token and `pixel`) for its child: the cell `render` installs it and clears `styled_over`; `paintNode` passes `scope_theme`'s theme to that node's children. A control's own `style` wins inside, a nested scope wins over an outer one, nothing outside changes. Tests: cell and pixel tokens, own style, nesting.
- **ToolBar keyboard model (WAI-ARIA roving focus: one Tab stop, Left/Right wrap, Home/End); the terminal gallery's toolbar and tree join the Tab order and `live_gallery` turns the mouse on** (01M9VBD6K; `src/controls/tool_bar.zig`, `src/input/focus.zig`, additive `VTable.roving` in `src/core/control.zig`, `examples/{gallery_view,live_gallery}.zig`, `focus-model.md`). The toolbar's children are the ring members; the container answers which child is the stop through `VTable.roving`, the ring finds it through `Control.parent`. The gallery has no table, so only the toolbar and tree were added.
- **Web host: Insert and Delete reach prism; Ctrl+Insert copies, Delete edits (01M9V8719)** (`src/backends/web/prism_web.js` `NAMED`, `tools/web-harness.mjs`, `scripts/web-check.cjs` `copy-cdp`). `translateKey` forwards only the keys in `NAMED`, and neither Insert nor Delete was in it, so Ctrl+Insert never copied and Delete (also Ctrl+ and Shift+Delete) did nothing in a TextInput or TextArea on the web host. Both are now forwarded with their modifiers; a plain Insert or Delete press is now translated and its browser default prevented, where it was left to the browser. Ctrl+C was already reaching the page clipboard. Coverage: harness cases (Ctrl+C and Ctrl+Insert on the focused table copy the cursor row to `onclipboard`, Ctrl+Shift+C does not, with DOM focus on the canvas and on the mirror grid; Delete and Ctrl+Delete change the TextInput's text) and the Chromium `copy-cdp` check, which reads the real clipboard after Ctrl+C and Ctrl+Insert through CDP. Failing first: the Ctrl+Insert assertion, the `copy-cdp` Ctrl+Insert leg (clipboard still the sentinel) and the Delete case (default not prevented).
- **List, TableView and TreeView copy their selection on Ctrl+C / Ctrl+Insert; the `Copy` union, `on_copied`, `clipboard.copyReporting` (01M9V8717)** (`src/controls/{copy,list,table_view,tree_view,controls}.zig`, `src/core/clipboard.zig`, `src/prism.zig`). `copy: Copy = .selection` (or `.off`, which does not consume the chord, or `.custom`, the app's writer) and `on_copied`, told the host's answer; `writeSelection` and `copySelection` for a custom hook or a menu row. Text: the List's selected item, the TableView's cursor row (the displayed row under a sort) TAB-joined with button columns skipped, the TreeView's cursor label. TAB, CR and LF in any of them are written as a space, in all three controls. `custom` and `on_copied` receive `Control.ctx` as their `ctx`. Nothing selected, an empty control or a custom hook that wrote nothing: no write, slot untouched, no `on_copied`, chord still consumed (the test runs before the empty early-out). `clipboard.copyReporting` returns the sink's answer (`.unsupported` with no sink) and fills the slot when the text fits; `copy` wraps it. The Win32 LISTBOX route, the gallery wrappers and `rendering-projections.md` are C2; the C ABI is A1.
- **`Control.style` / `prism.Style`: fg, bg and elevation overrides resolved as an effective theme at `Control.render` / `Control.paint`, with no cascade (01M9V871A, S1; fulfils part of 01M9V1JDV)** (`src/core/{style,control,theme,surface,core}.zig`, `src/render/pixel_surface.zig`, `src/controls/{repl,style_census_test}.zig`, `src/prism.zig`, `rendering-projections.md` "Style overrides"). `Style { fg, bg, elevation }` (`isUnset`, `themed`, `over`, `elevationOr`) lives on every `Control`. The wrappers install `style.themed(base)` for the call, so every site that reads the theme's `fg`/`bg` honours it without knowing it exists. A style reaches the control it is set on and the parts that control builds itself, never app-supplied content: a child rendered inside a styled parent starts from the base theme again (`Surface.styled_over` carries it). `Control.renderAs` / `paintAs` are how a composite passes a style to its own parts; `Surface.fillDefaultBg(rect, bg)` gives a set `bg` to every default-bg cell; `paintNode` fills a native node's `style.bg` before its paint body and gives children the theme it was given. `Theme.InkCue` / `Theme.ink(cue)` and `PixelPainter.contentInk(theme, cue)` are the one ink precedence (lit, hovered, `fg`); `Theme.contentInk` stays until S4, and the per-control `fg` fields until S2. `Repl` paints its console through `Control.paint`. Census test over ten controls (fg and bg visible in the cell render and pixel paint) with `known_gaps` Tag, Stepper (pixel paint inks other tokens) and Badge (fixed chip colour); it fails when a listed control passes. Proofs: a styled GroupBox or StackPanel leaves its content child's cells (and a Checkbox's pixels) identical; `fillDefaultBg` keeps non-default cells; the bg prefill. Each guard was broken in turn and its test failed.
- **Arrows never move focus between controls; a declined arrow is not consumed; a radio group is one Tab stop** (01M9VBGEE; `src/input/focus.zig`, `src/render/overlay.zig`, `src/core/control.zig`, `src/controls/radio_button.zig`, `src/backends/{web_core,enix_term,run_app,terminal}.zig`, `src/backends/web/prism_web.js`, `src/cabi/cabi.zig`, `include/prism_c.h`, docs). Owner decision: Tab and Shift+Tab are the only way between controls. `FocusRing.handleArrow` offers the arrow to the focused control (text-caret rule kept) and never moves the ring: a decline returns false. `LoopKey` gains `.declined` (an arrow nobody kept; `routeLoopKey` and `PixelSession.key` return it), `web_core.Translated` gains `declined = 3` (`prism_web.js` `TRANSLATED.DECLINED`: the page keeps the key's default, so a browser scrolls), and `prism_tree_key` answers `*consumed = 0` for it (`PRISM_ABI_MINOR` 1 -> 2: a behavior change, no new symbol). New `VTable.radioGroup` (RadioButton answers its shared signal): a `FocusRing` skips all members of a group but the checked one (the first when none is checked) on Tab and Shift+Tab, and an arrow on a radio moves to the previous/next radio of the group, wrapping, and selects it. `raw_arrows` now differs only in skipping the caret and radio rules. Old tests that expected a declined arrow to move focus (ring, `enixRouteKey`, fake-Io loop, `pumpInput`, `prism_tree_key`, web_core, PixelSession) now expect it declined and focus unmoved. The live gallery and dashboard headers say Tab only. Not done: the web mirror has no group node, so no `radiogroup` role or roving tabindex.
- **A context menu opened from the keyboard opens on its first item, one opened by the pointer on none, on every target (01M9VAYHQ)** (`src/controls/context_menu.zig`, `src/backends/{win32,win32_overlay}.zig`, `src/controls/{table_view,tree_view}.zig`, `src/backends/web/prism_web.js`, `src/cabi/generated.zig`, `examples/{win32_checks_view,web_demo}.zig`, `scripts/web-check.cjs`, `build.zig`). `ContextMenu.highlight` is `?usize`; new public API `opened_by`, `openFor(layer, anchor, ContextRequest)`, `firstSelectable()`, and `TableView.context_source` / `TreeView.context_source` (the source of the request `on_context` is handling). Down from none goes to the first row, Up to the last, Enter / Space with none closes without firing; a cascade child still opens on its first row. Win32: a keyboard-opened native `TrackPopupMenuEx` gets one posted `VK_DOWN` before the modal call (no owner-draw), verified live by win32-verify. Web mirror: a menu with no highlighted row holds DOM focus on the `menu` container. C ABI: `prism_contextmenu_highlight` reads `UINT32_MAX` for none and `prism_contextmenu_open` is a pointer open (no source in the C callback yet). `build-win32-verify` honours `-Dtest-filter`.
- **One captured row geometry, `scroll_cursor.RowStack`, for List, TableView, TreeView, ContextMenu and CompletionPopup; a ContextMenu painted at the painter's pitch and hit-tested at the layout's (01M9V1JDS)** (`src/controls/{scroll_cursor,list,table_view,tree_view,context_menu,completion_popup}.zig`, `src/render/pixel_surface.zig` `testing.colorBand`, `pointer-model.md`). Reproduced first: with a layout context whose line height (12, an atlas) differs from the painter's (8), a ContextMenu painted its rows 8 apart (`painter.ps.metrics.line_height`) while `rowAt` and the menuitem stub rects counted 12, so the highlight band was 8 tall against a 12-tall stub and every row below the first hit-tested as its neighbour. `RowStack` (`pitch`, `inset`, `header`) is captured at measure (List, TreeView, TableView: `field`/`nativeControlH`; ContextMenu, CompletionPopup: `box`, taken from the unit the menu was measured or opened in) and every control derives paint (`rowRect`), hit-test (`rowAt`/`rowAtOffset`) and arranged or semantic rects (`rowRect`/`bandTop`) from it; `rowsFit` replaces `nativeRowsFit`. A painter's metrics are used only for a control never measured in a pixel look. The per-control cell-look differences stay explicit in each `viewportRows` (List: every row; TreeView: raw cell height; TableView: `rect.h - 1`). Fields `nat_lh`/`nat_row_h`/`nat_pad` became `geo.pitch`/`geo.inset`; a ContextMenu's separators are rows. Behavior change: CompletionPopup's semantic stubs now carry their painted band (visible window only; empty before, as ContextMenu's were) and a menu's partially fitting last band is no longer a row for hit-testing. Failing first: the ContextMenu agreement test (expected 8, found 12). New agreement tests (paint band = click band = arranged or stub rect, atlas layout 12 against painter 8) in all five controls; breaking `rowAtOffset`'s division fails them and the click suites, using the painter's pitch in CompletionPopup's paint fails its test.
- **A right-click on an open ContextMenu is swallowed by default; `ContextMenu.right_button_activates` opts in; a context request on an open menu is always consumed (01M9SY30V)** (`src/controls/context_menu.zig`, `src/backends/{win32,win32_overlay,win32_consts}.zig`, `examples/win32_checks_view.zig`). Behavior change on win32: `TrackPopupMenuEx` always passed `TPM_RIGHTBUTTON`, so a right-click on an item ran it; it now does so only for a menu with `right_button_activates = true` (new public field, default false; a cascade child inherits it; `win32_overlay.trackPopupFlags` is the tested seam). With the flag on, the portable menu treats a secondary release over a leaf like the primary and a secondary press over a branch opens it. The menu now claims `on_context_request`, so the browser's `contextmenu` (and a cell/pixel context request) over the open menu is consumed and no browser or host menu opens over it, whatever the flag. The Win32 gallery's Copy ID menu sets the flag (its prompt says so); the web demo keeps the default. Not exposed in the C ABI (ContextMenu's ctor carries only items). Failing first: the cell and pixel pointer tests, the branch-press test and the context-request test.
- **`ContextMenu.openIn` takes `(layer, anchor, ax, ay, ctx)`, matching `Popup.openIn`; `openIn`, `unit()`, `subRectOf()` and `open_ctx` are documented public API (01M9SY804)** (`src/controls/context_menu.zig`, `src/cabi/generated.zig`, `tools/frozen/contextmenu.zig.txt`). The sizing context moved from third to last, before anything outside the repo depends on it. The C ABI (a separate module) uses all four, so each now has a doc comment stating its contract and unit; its one `openIn` call is regenerated from the frozen template with `zig build cabi-gen`.
- **Keyboard focus cue: one shared helper per projection; TabControl, ScrollBar, SplitView, Pagination, Calendar, PropertyGrid, Stepper and ScrollViewer show focus (01M9V1JDR)** (`src/render/pixel_surface.zig` `PixelPainter.focusCue`/`focusCueInk`, `src/render/draw.zig` `focusCue`, `src/controls/focus_cue_test.zig`). The ring tail seven pixel paints repeated (Button, Checkbox, RadioButton, Slider, ComboBox, TextInput, TextArea) is now `painter.focusCue(c, theme, r, m)`, no visual change (the existing ring and host-focus tests pass untouched; ColorPicker's selected-swatch ring is not a focus cue and stays). Eight controls took focus but drew the same focused or not. Both helpers go through `Control.focusLit`, so a backgrounded window shows no cue. Pixel: the dotted ring on the inner focused element (TabControl's selected tab, Pagination's current page, Calendar's selected day, PropertyGrid's selected row, Stepper's current step), on the sash for SplitView (the control's rect also holds both panes), on the whole gutter for ScrollBar and ScrollViewer; a ring over an accent-filled element inks `.bg` (an accent ring would vanish). Cell: the focused element reverses to bg ink over an accent fill, the band a focused list row wears (reverse, not accent ink, since the selected tab, day, page, row and thumb already ink accent). With nothing selected (Calendar with no day, PropertyGrid with no row) the header row / first row (cell) and the whole control (pixel) carry it. ScrollViewer without a gutter has no cell of its own to cue (cell look unchanged; pixel rings the viewport). Failing-first: all eight new tests red with the control edits stashed; red with `focusLit` swapped for the raw `focused` bit in either helper.
- **A context request after a captured secondary release is swallowed, and one over an overlay-held capture is consumed (01M9SY30V)** (`src/input/pointer.zig`, `src/controls/context_menu.zig`, `rendering-projections.md`). Final review: with `right_button_activates` on, a browser that fires `contextmenu` AFTER the release (Chrome, Edge, Firefox on Windows) saw the secondary up fire the leaf and empty the layer, then the request reach the TableView row beneath, whose handler reopened the menu. `PointerRouter.swallow_next_context` is set when a secondary `up` is delivered to a capture; the next `context` is consumed without a request, and the next `down` clears it. Second: a macOS Ctrl+click is a primary press, so the open menu held a primary capture and the browser's menu opened over it; a context request over a capture held by an overlay entry is now offered to the holder alone (the menu answers true) and consumed. Both proofs red before the fix: router tests (secondary up then context; primary capture held by an overlay entry) and a ContextMenu test with the flag on and the Windows order (fires once, nothing beneath asked). No web-check variant: the web demo keeps the default flag, and its existing context-cdp leg already sends the browser's release-then-contextmenu order with the flag off.
- **ColorPicker and Tag show keyboard focus in the pixel look (01M9V1JDR)** (`src/controls/{color_picker,tag,focus_cue_test}.zig`). Final review of the focus-cue batch: the ColorPicker's ring marks the selected swatch whether focused or not, and a Tag inked accent when focused, which an unstyled Tag already was. ColorPicker adds a bg-inked `focusCueInk` ring just inside the selection ring; Tag drops the focus ink, reverses the whole tag in the cell look (`render.focusCue`) and rings its face in `.bg` in the pixel look. Both join `focus_cue_test.zig` (red before; the Tag also with an fg override), and the old Tag test that pinned accent ink now pins the reverse.
- **`CompletionPopup.openIn` takes `(layer, anchor, ax, ay, ctx)` (01M9SY804)** (`src/controls/completion_popup.zig`, `examples/win32_popup_demo.zig`). The sizing context moved from third to last, matching `Popup.openIn` and `ContextMenu.openIn`. Not in the C ABI, so nothing frozen changes.
- **A partially fitting last ContextMenu band is pinned as no row (01M9V1JDS)** (`src/controls/context_menu.zig`). A test clips a pixel menu with `layer.bounds` so the last band fits by half: `rowAt` answers null there and the paint draws no highlight. Each of the two guards was broken in turn and the test failed.
- **An open ContextMenu paints its rows again: the pixel walk no longer flushes cells over them (01M9STC93)** (`src/controls/context_menu.zig` vtable, `src/render/pixel_surface.zig` `paintNode`, `scripts/web-check.cjs` `context-cdp`). Once the menuitem stubs had real row rects (01M9RY7G1), the walk recursed into them, took the cell branch and flushed the cell surface over the native rows, leaving an empty bordered box. The ContextMenu vtable now sets `paints_subtree` (it paints every row itself), and `paintNode` skips every `semantic_stub_vtable` child in both branches, as the hit-test does. Failing first: the Zig tests (menu pixels differ from its own paint; a stub rect over a native parent flushed) and `context-cdp`, which now reads the menuitem's label band from a screenshot (1 colour, 0.0% off the dominant before; 2 colours, 35.5% after).
- **Web host: DOM focus no longer falls to `<body>` after a ContextMenu choice (01M9SQK0P)** (`src/backends/web/prism_web.js` `me.apply`, `scripts/web-check.cjs` `context-focus`, `tools/web-harness.mjs`). Choosing an item focuses its mirror `role=menuitem`; the next sync drops that element with the menu and the browser parks focus on `<body>`, where the next Shift+F10 reached the browser's own menu. `apply` now hands focus to the node projected focused (else the container) when the focused mirror element was removed. Failing first: the harness case and the Chromium CDP case (DPR 2.25, mouse and Enter) both failed with focus on BODY.
- **A ContextMenu's menuitem stubs carry their painted row's rect, so the web mirror's `role=menuitem` sits on the row (01M9RY7G1)** (`src/controls/context_menu.zig` `deriveSemFace`, `scripts/web-check.cjs` `context-cdp`). The stubs had empty rects, so the mirror put each item as a 1x1 element at the menu's corner. Each stub now gets `x = menu.x + boxInset`, `y = menu.y + boxInset + row * line_height` (separators take a row), `w = menu.w - 2 * boxInset`, `h = line_height`, in the menu's own unit (cells or pixels), and its `parent` is the menu. The hit-tester (`hitInner`, `hitPathInner` in `src/input/hit_test.zig`) skips every child whose vtable is `semantic_stub_vtable`, so the menu stays the hit target everywhere (C ABI hit handles, overlay press routing, hover) as before; the stubs are walked only by the projections. Failing first: the Zig test (stub rect 0) and `context-cdp` (menuitem 1x1 in a 62x27 menu); `context-cdp` now clicks the menuitem's centre.

## 2026-12-13
- **A pixel ContextMenu hit-tests its rows in its own unit; `ContextMenu.openIn`; `prism_contextmenu_open` keeps the null anchor (01M9RXPD3)** (`src/controls/context_menu.zig`, `src/cabi/{cabi,cabi_test,generated}.zig`, `tools/frozen/contextmenu.zig.txt`, `scripts/web-check.cjs`, `c-abi.md` §9b). Final review of 01M9RTFE2/01M9RQX5H: the menu was sized in pixels, but `rowAt` still counted cells, so a release over "Copy ID" at local y 30 named row 29, matched nothing, and the click was swallowed with the menu left open (hover over the top pixels cycled the highlight); on web, the C ABI pixel seam and the wgz desktop. `rowAt` now reads `(ly - boxInset) / line_height` from `unit()` (the cell look's inset 1 / line height 1 is unchanged). Second finding: `prism_contextmenu_open` anchored to the projected root to get the pixel unit, so `prism_tree_semantic` of any root not containing it lost the open menu. New public `ContextMenu.openIn(layer, anchor, ctx, ax, ay)` takes the sizing `LayoutContext`; `open` delegates with the anchor's unit; the C ABI passes the pixel session's context (cells without one) with a null anchor, and `cabi.menuAnchor` is replaced by `cabi.menuUnit`. The `open` and module docs now say the menu is sized in its anchor's/given unit. Proofs, each red before the fix: a pixel-seam C ABI test (hover highlights row N, a press and release over row 1 fires that leaf exactly once and closes the menu), a test that an open menu is in `prism_tree_semantic` of a root that is not the pixel root, and `web-check` `context-cdp` now clicks the menu in the real browser and expects the menu gone and the row's id on the clipboard (failed with the old `rowAt`).
- **A TextArea's realize caption goes through the CRLF conversion `sync` uses (01M9RNJN8)** (`src/backends/win32.zig`). The model speaks LF and the EDIT holds CRLF; the realize-time caption was the unconverted LF text, so a multi-line TextArea showed no line breaks until a `sync` push, and `editNeedsPush` compares LF views so `sync` never repaired it. One conversion helper now serves both the realize caption and the push.
- **TreeView paints its rows under pixels; C ABI cascade submenus size in the parent's unit (01M9RW7GS)** (`src/controls/{tree_view,context_menu}.zig`, `src/cabi/{cabi,generated}.zig`, `tools/frozen/contextmenu.zig.txt`). The pixel walk recursed into the TreeView's row children after `paintFn` and flushed their cell-look (blank) cells over the painted markers and labels; `TreeView` now sets `paints_subtree` like `List`. `openSubmenuOf` placed a cascade child with the cell-unit `subRectFor`, a cell-sized sliver under the pixel seam; `ContextMenu` keeps the unit it was opened in (`open_ctx`) and exposes `unit()` / `subRectOf`. A C ABI pixel-seam test asserts the cascade child's size.
- **The embed sample opens a pixel-sized menu: `prism_contextmenu_open` sizes it in the pixel session's unit (01M9RQX5H)** (`bindings/csharp/Prism.Sample.Embed/Program.cs`, `src/cabi/cabi.zig`, `c-abi.md`). Unanchored, the menu from C was sized in cells, an 8x4-pixel sliver under the pixel seam. The sample also docks its header and scales by DPI through `PixelOptions`, and opens the menu on a right-click. (01M9RXPD3 changed how the unit is passed, see above.)
- **Win32 keeps a freshly opened window inside its monitor's work area (01M9RQX5F)** (`src/backends/{win32,win32_consts,win32_coords}.zig`, `tools/win32_drive.zig`). At 225% the scaled window (1980 px tall, work area 2052, top at 275) ran off the monitor at the OS's cascade position, so the bottom-docked StatusBar was off screen; the opened window is now moved to keep the whole window inside its monitor's `rcWork` (`win32_coords` holds the pure fit), and `win32-drive` asserts it.
- **Web demo: the page no longer outgrows its window; `web-check` gains `layout` (01M9RRSVN)** (`examples/web/index.html`, `scripts/web-check.cjs`). The grid's `1fr` track had an automatic minimum and the canvas's width/height attributes gave it an aspect ratio, so in a short wide window the canvas took its width's worth of height and pushed the footer off the page. `minmax(0, 1fr)` with `min-height: 0` / `aspect-ratio: auto` stops the content sizing the track; the new case asserts no scrollbar and the footer inside the window at devicePixelRatio 1 and 2.25.
- **ContextMenu sizes in the anchor's layout unit, so a pixel host's menu is visible (01M9RTFE2)** (`src/controls/context_menu.zig`, `scripts/web-check.cjs`, `tools/web-harness.mjs`). `open` sized the menu in cells whatever the projection; under the native look on the web the Copy ID menu was 9x3 pixels (it opened and the mirror said `role=menu`, but it could not be seen, and a second right-click landed on it unconsumed so the browser's menu appeared). `open`, `openSubmenu` and `measure` size with the anchor's last measured `LayoutContext` (cells when null or unmeasured). New `web-check` `context-cdp` (Chromium, real devicePixelRatio 2.25, CDP mouse and key dispatch) asserts a menu of visible size.
- **Selecting a TabControl page lays out and moves every HWND first (01M9RQX5E)** (`src/backends/win32.zig`). `TabControl.arrangeFn` lays out only the selected page, so a window resize made while another page showed left this page's controls (an island's slot included) at the rect of their last layout; selecting the page now lays the tree out and moves every HWND before the page is shown.
- **Ctrl+C in the gallery's table and tree copies the cursor row; a real-`SendInput` win32-verify case (01M9RQX5G)** (`examples/win32_checks_view.zig`, `src/backends/win32.zig`). Hands-on: Ctrl+C in a gallery list did nothing. Diagnosed: the win32 path was fine (a real `SendInput` Ctrl+C reaches a focused ListView's `on_keystroke` as the chord through the real pump, `GetKeyState` included); no list in the gallery had a copy handler, since `TableView`/`TreeView`/`List` copy nothing themselves and the verify test used a stub handler. The cursor page's table and tree now wrap their own `on_keystroke` (Ctrl+C copies the id/label and logs the result; other keys go to the control). The `List` (LISTBOX) is not offered the chord by `ChordPump` and is unchanged. New win32-verify case sends Ctrl+C with `SendInput` to a foreground window under `pumpUntilClosed` (skips if foreground is refused; an Alt tap to gain foreground opens the system menu modally, so it taps F24). Proofs: host test red before the handler; `listCopyChord` with the Ctrl test inverted fails the new case.
- **Win32 control text at the window's DPI: a per-window message font (01M9RQX5D)** (`src/backends/{win32,win32_consts}.zig`). Seen at 225% (216 dpi) in `win32_gallery` and `win32-verify`: native control text "really small". Measured on the real desktop through a PMv2 window: `tmHeight` 13, `measure_ctx` font and every child's `WM_GETFONT` LOGFONT `lfHeight` -11, while the OS message font at that DPI is -27. The old comment's premise (a DPI-aware DC realizes the stock font at physical size) was false: DPI awareness scales nothing about a font handle. `primeMeasureFont` now builds the font from `SystemParametersInfoForDpi(SPI_GETNONCLIENTMETRICS).lfMessageFont` at the window's DPI (resolved with `GetProcAddress`; plain `SystemParametersInfoW` on an OS without it; the stock font only if neither works). The window owns it (`WinMeasureCtx.owns_font`, freed on re-present, on `WM_DPICHANGED` after every child was re-sent the new one, and in `deinit`), and measurement and all children share that one handle. After: `tmHeight`/line 37, children -27, the same test window reads at the OS's size in a PrintWindow capture. New verify test "fonts: every native child draws with the system message font…" asserts each child's font within 1 px of the OS message font at the window DPI and the re-prime path; red with the font forced back to the stock one (children -11 against -27).
- **Native TextArea keeps its scroll and selection across a model text push (01M970S55)** (`src/backends/{win32,win32_textscroll,win32_consts}.zig`, `build.zig`). `SetWindowTextW` reset the EDIT to line 0, so a live refresh of an ordinary TextArea, and a `follow_tail` log the reader had paged up, jumped to the top (the terminal backend keeps `scroll`). The push now reads `EM_GETFIRSTVISIBLELINE` and `EM_GETSEL` first; unless a `follow_tail` log was at the bottom (which re-pins as before), it restores the selection (clamped to the new length), then `EM_LINESCROLL`s by the difference to the saved line (clamped to the new line count). The decision is `win32_textscroll.decide`, host-tested. No horizontal position is kept: the EDIT wraps (no ES_AUTOHSCROLL). Proofs, each red with its fix removed: `decide`'s re-pin condition inverted (two host tests), the `EM_LINESCROLL` skipped (the win32-verify case, 275 passed, 1 failed; with the fix 276 passed, 1 skipped).

## 2026-12-07
- **Gate: `--fork` dropped, desktop legs test the pin (01M98YVR9)** (`scripts/gate.sh`, `build.zig`, `scripts/desktop-drive.sh`, `README.md`, `desktop-host.md`). Zig 0.17.1's `--fork` cannot load wgz (`../wgz/build.zig.zon: expected path relative to build root` at its `wgz_input` path dependency), so every gate leg that passed `$FORK` failed. The gate no longer passes it: all legs and the desktop legs run against the pinned wgz and no longer depend on `../wgz` existing (the host-related SKIPs stay); the fmt leg drops the deleted `deps` directory. Testing an unpushed wgz means pointing `build.zig.zon` at it with `.path` temporarily, or pushing and bumping the pin.
- **Final review fixes, part B: code and docs (01M98XMBR items 7-23)** (`src/controls/{date_picker,text_area,context_menu}.zig`, `src/controls/panels/{uniform_grid,dock_panel}.zig`, `src/core/surface.zig`, `src/backends/{desktop_shell_wgz,win32,win32_keys}.zig`, `src/cabi/{spec,cabi}.zig`, `src/render/{render,pixel_session}.zig`, `src/scheduling/scheduling.zig`, `src/text/unicode.zig`, `src/wasm32_check.zig`, `tools/gen-cabi.zig`, `rendering-projections.md`). Fixed: `DatePicker.children()` returned a stale pointer after a measured-and-arranged picker was moved as a value (the clean-node early return skipped the arrange-time pin) and nothing before the first layout; it now derives `&self.calendar.control` on every call, so `pinCalendar`/`_cal_n` are gone and a picker walked before layout has its Calendar (the 01M970B9X line saying otherwise is corrected). `TextArea.appendLine` of a line that starts inside the evicted head rewrote `buf` behind `shiftView`, so a hand-scrolled view landed one line late; `appendRotated` now puts `view_off` where `appendBytes` would. A popup shell's `Utf16Assembler` is reset when the shell loses activation and when it is hidden (a dangling high half no longer pairs with a low half typed after a reopen); the `win32_keys` test of wgz's own assembler is deleted for a win32-verify test of the shell wiring. The saturating-subtraction sweep reaches `UniformGrid` and `DockPanel`'s fill child. `Surface.putCluster` blanks the left neighbour of a stray `cont` cell only when that neighbour is a width-2 head (it used to erase a narrow glyph there); now tested. 01M970B9V's three render changes, which that entry called behaviour-preserving: the coverage blend rounds toward the background (+1 on every falling channel: bg 100, fg 0, coverage 2 was 99, is 100), `hoverFace` mixes over 255 (was 256), and RichText's cell path skips width-0 control clusters (a trailing control byte no longer leaves a `?` cell). Removed: the shell's unread `Window.child` (a test takes wgz's `ChildWindow` from `on_window`), `unicode.isZeroWidth`, gen-cabi's `setterArgTy` and `enumDefNamed`, `cabi.checkChildrenAll`, `PixelSession.pointerSample` (generated output unchanged). `ContextMenu`'s `displayLabel` cuts with `unicode.cutScalar`; `check-wasm32` instantiates `Bound(u32)`; `spec.zig`'s header gives the real reasons for the frozen entries (the five slice-1 templates, TreeView's recursive descriptor); the web ABI history reads "8 the composition: preedit and take_composition_cancel"; the 01M970B9G/E/F and 01M972P72 entries cite their task ids. Proofs, each red with its fix removed: the DatePicker cache restored (the move test); `appendRotated`'s view line removed; `Window.sync`'s `syncReadsPayloadOf` guard off (a union-field panic, win32-verify), the shell's reset on deactivation, and on hide (two separate sabotages of the shell wiring test); the `putCluster` width-2 check dropped.
- **Final review fixes, build/wgz/gate half (01M98XMBR, items 1-6)** (`build.zig`, `scripts/{gate,package-check}.sh`, `desktop-host.md`, `README.md`). A wgz option on a cold cache (`-Ddesktop=wgz -Dgpu-impl=wgpu_native` before wgz is fetched) was rejected as "invalid option" before wgz was ever fetched, because wgz's `options` runs only after the fetch; `build.zig` now declares string placeholders for wgz's option names (`wgz_option_names`) while `lazyImport` is null, and once wgz is fetched fails the build if the list differs from `wgz.Options` (package-check leg 6, red with the placeholders dropped). The gate passes `$FORK` on every `zig build` line but the package leg (prism's root build resolves wgz's input-only package on every host for its host tests), and the stale statements (desktop-host.md, README, package-check leg 3, build.zig) say prism's root build fetches it while a consumer on a non-Windows target without the option fetches none (leg 3b). `build-win32-verify` without a Windows target or the option fails with a message instead of "no module named wgz_input". desktop-host.md says the host tests take an input-only instance next to the full one under `-Ddesktop=wgz` and no compilation mixes them. package-check.sh's header lists the legs in order. The gate's desktop-x11 leg SKIPs, with the reason, when the shell reports "no GPU surface" at runtime; any other failure stays a FAIL.
- **Cleanup follow-up, second half: the fake IME on the window thread, text keys through the pixel session's commit step, the ibus flavour, one key table (01M98VCD2)** (`src/backends/{desktop_shell_wgz,desktop_core,desktop_verify,win32,win32_realize,key_cases.json,web/prism_web.js}`, `src/render/pixel_session.zig`, `src/cabi/{cabi,cabi_test}.zig`, `src/controls/remote_pane.zig`, `tools/{gen-cabi.zig,web-harness.mjs}`, `bindings/csharp`, `c-abi.md`, `desktop-host.md`). The shell has two window-thread hooks, `Options.on_window`/`on_window_end`, and desktop-verify attaches wgz's `FakeIme` in the first and detaches it in the second (it was attached on the session thread and never detached). `DesktopApp.frameFor(now, host)` is `frame` plus the `cancelComposition()` the shell owes after a focus move that committed a composition; the shell calls it, and a test with a host whose IME does not toggle on text-input off asserts the cancel clears what the IME holds (and that no composition means no cancel). `prism_tree_key` on a pixel tree sends a text key through `PixelSession.beginCommit` (the composition ends; the platform's repeat of what a focus move committed is swallowed and answers consumed), and the swallow is prefix-aware, so a piecewise commit is swallowed up to the committed length (`committed_off`). win32 `sync` skips and logs an entry whose descriptor changed kind since realize instead of reading the wrong payload arm (`win32_realize.syncReadsPayloadOf`). C# `PrismStatus` is generated from `abi.Status` into `PrismAbi.cs` (`cs_status_docs` in the generator; a status without a doc line fails the build). `desktop-verify-x11` drives the whole tree once per IME flavour (fcitx5, ibus) and resets the counters it shared between runs. `RemotePane`'s `truncated` docs say a missing tail or a cut string. Key table: the page's `translateKey` falls back to `ev.code` for Ctrl alone on a layout whose key types a non-ASCII character (Ctrl+C on a Cyrillic layout is Ctrl+C, as on the host); Meta+letter stays a difference (the page's Cmd is the Mac's Ctrl, the host's Meta is the system's key) pinned by the new `host_declines` field; the Zig runner rejects a non-null expectation with no text, chord or context and checks each chord's `dom` against the web module's key code, the JS runner checks the code exists. Already in the tree when the item was read: Console/Repl `text_preedit` (b11 M1) and the web swallow items M2, L6 and L7 (ab3154a). Tests, each red with its fix removed: `frameFor` (cancel dropped), the two prefix-swallow tests (whole-string compare restored), the two cabi text-key tests (`beginCommit` skipped), `syncReadsPayloadOf` (always true), the C# surrogate/3-byte cursor test (UTF-16 index passed as bytes), the Cyrillic key-table case (page fallback disabled), the chord/dom and empty-expectation checks.
- **Cleanup follow-up, part b: the forks and the items 19 did not reach (01M98VCD2 items 1, 4, 5, 6, 13-17)** (`split_view.zig`, `stepper.zig`, `text_area.zig`, `scroll_viewer.zig`, `overlay.zig`, `gallery.zig`, `examples/gallery_view.zig`, `tier_glyphs_test.zig`, `wgz_key_map.zig`, `win32_keys.zig`, `desktop_wgz.zig`, `build.zig`). (1) A SplitView drag's `.move` is always consumed, also when the divider fills the extent. (4) The wgz Key to prism Key map is one build module, `wgz_key_map`, made once per configuration and imported by name by `win32_keys` and `desktop_wgz` (the root-build `b.pkg_hash` guard and Enix's no-wgz rule are unchanged). (5) The Stepper's cell render windows to the current step when the strip is wider than the rect (bounded by the rect width, not the step count). (6) `TextArea.appendLine` of text in its own evicted prefix rotates in place (three reversals) instead of staging `cap` bytes on the stack; tests: a brute-force comparison with the plain rule over every slice of six texts, and a 1 MiB log on a 128 KiB thread stack. (13) The `desktop_wgz` gpu-impl test also asserts `wgz.gpu.impl` equals the recorded `gpu_impl`. (14) The NumericUpDown measure test uses a byte-counting width, so measuring `"^v"` instead of the drawn glyphs fails. (15) The gallery Tag is built with its own close action (no `actions` override), and the compact-24-rows test no longer pins the full View's overflow. (16) `ScrollViewer` snaps the band origin with `cellFont().cellH()`, the height `CellAdapter.setOriginY` uses, so the blit remainder is true when it differs from the line height. (17) `OverlayLayer.pointerDown` invokes the entry's control when the point is on the entry but no node lies under it. Proofs, each red then reverted: the `ext <= g.divider` check restored, `cellFirst` replaced by 0, the old `appendStaged` (crash on the small stack), `"^v"` measured, `line_height` for the grid, the fallback invoke removed, `gpu_impl` recorded as another impl, the key map returning null. `package-check.sh`: legs 1 to 4 pass; the last leg (a consumer using wgz itself) could not fetch `translate-c` from codeberg.org from this host.
- **Cleanup: dead code, stale comments and misleading names from the 24 review reports (01M970B9Y)** (all of `src/`, `tools/`, `examples/`, `scripts/`, `bindings/csharp/`; one commit per area). No behaviour change except where listed. **Deleted** (each with its tests): win32 `SysColor`/`sysColor`/`nearestPalette`, six unused constants, `win32_coords.windowClick`/`islandTarget`/`islandCellFromPx` (their assertions moved onto `hostRoute`), `win32_overlay.realizationAt` (test-local now), the two header/`iSubItem` theme tests, the unused `themedButtonColors` `focused` parameter, `ShellEvent.expose` (no shell sent it), `ContextMenu.onKeystroke`/`onKeyInOverlay`/`closeSubmenu` (test-only; the generic handler and `Cascade` are tested instead), `Popup.wantsClose`, `Button.elevation` (no reader, not on the C ABI), `TabControl.title_count`, `Accordion._children_len`, the `Fixture` fillers in the gallery pages. **Moved**: `PixelSurface.bandDiff` to `pixel_surface.testing`, `pointer.Recorder` to `input/pointer_testing.zig`, the `fillBackground` test to `theme.zig`. **API**: `Separator.init(orientation)` replaces `init()` and `initOriented` (Zig has no default argument); `GalleryScene.pageFocusItems` takes `*[MAX_PAGE_FOCUS]*Control`; `enix_term.present`/`presentDiff` return `error.DimensionMismatch` instead of `catch unreachable` (`runEnixTerminal` maps it to `EnixTerminalGeometryMismatch`); `win32.Window.heap` replaces the `entry_heap` global (tests set it after `open`); `gen-cabi`'s `main` owns its allocations in one arena. **Behaviour**: the desktop host's `translate` declines Alt+ASCII-letter outside a text field as the page does (new `key_cases.json` rows); a ContextMenu leaf row's `.invoke` stub now fires the leaf (highlight, action, close the cascade; an agent's invoke used to answer `NoHandler`); `openSubmenu` closes a reopened child's own open grandchild; `DatePicker.advanceMonth` invalidates `.visual`; Accordion header `checked` is set in `init` and `toggle`, not on every layout pass; the Accordion header change is visible only to code that wrote `Section.expanded` directly after `init` (the C ABI and `toggle` are covered). **Unicode**: `tools/gen-unicode.py` leaves U+115F HANGUL CHOSEONG FILLER out of the zero-width set (it is East Asian Wide and starts a syllable, so the syllable measures 2, not 0); U+1160 stays 0, U+3164/U+FFA0 stay 0 (documented in `unicode.zig`). **Docs/CI**: `gate.sh` requires a nonzero test count from the wgpu_native run; `package-check.sh` records that the bsdtar variant was dropped unreproduced; `desktop-host.md` uses decimal MB; `wasm32_check` instantiates `ContextMenu.Cascade` and its `semanticView` helper takes `*Control` again (the `*Control` change of 01M98FX6G had left `check-wasm32` red); c-abi.md and accessibility-web.md state that a NULL-callback action is `PRISM_OK` on the C ABI and `refused` on the web host; the 01M970B91 entry understated two terminal changes: ESC followed by a non-UTF-8 byte now quits instead of being dropped, and a cut-off UTF-8 sequence flushes after about 8 idle reads (about 0.8 s) instead of one. Proofs, each red with its fix removed: the ContextMenu agent-invoke test (handler dropped), the reopened-grandchild test (`closeBelow` dropped), the U+115F test (table entry restored).
- **Win32 key paths: wgz's UTF-16 assembler, one arrow-VK map, `routeKey` reuses `afterKey`, Shift/Ctrl/Alt and Home/End/Delete reach owner-draw composites (01M970B9D)** (`src/backends/win32.zig`, `win32_keys.zig`, `win32_sash.zig`, `win32_consts.zig`, `build.zig`). Both WM_CHAR folds (top level and popup shell) are one `wgz_input.Utf16Assembler` each, reset on WM_KILLFOCUS; `win32_keys.arrowKey` is the one arrow-VK map (the sash and both window procedures use it) and `navKeystroke(vk, mods)` builds the arrow/Home/End/Delete chord with the live modifiers, so Shift+Left selects in an island; `Window.routeKey`'s tail is `afterKey`. The reported shell repaint bug does not reproduce (an in-process test shows the shell's `InvalidateRect` already invalidates its island child), so `routeShellKey` is unchanged.
- **prism builds wgz with wgz's `depArgs`, so a consumer that uses wgz itself shares its instance (01M98QBSE)** (`build.zig`, `scripts/package-check.sh`, `src/backends/desktop_wgz.zig`, `desktop-host.md`, `README.md`). An app with `.desktop = .wgz` and its own wgz dependency at the same pin failed with `file exists in modules 'wgz' and 'wgz0'`: prism hand-built `.{ .target, .optimize, .@"gpu-impl" = "port" }` and Zig shares a dependency only on identical arguments. prism now imports wgz's build script (`b.lazyImport`, only on the paths that already asked for wgz) and passes `depArgs(b, target, optimize)`, the contract wgz documents; prism's own `-Dgpu-impl` option and its "port" default are gone (wgz's `options` declares `-Dgpu-impl` and the other wgz options on prism's builder, the defaults are wgz's: the port on Windows and Linux), and `prism_build_options.gpu_impl` is the resolved value. The `input_only` instance, the `b.pkg_hash` guard and Enix's no-wgz rule are unchanged. `package-check.sh` leg 5 builds an A2-shaped consumer (prism with `.desktop = .wgz`, a wgz dependency at prism's pin passing `depArgs`, `prism_app` and `wgz` in one exe).
- **Win32 backend decodes scancodes through `wgz_input`; prism's scancode table deleted (01M978DQN)** (`src/backends/win32_keys.zig`, `build.zig`, `desktop-host.md`). `win32_keys.decode` takes the scan code, extended flag, repeat and the fake Shift from wgz (`keyFromScan`, `scanFromLParam`, `extendedFromLParam`, `isRepeat`, `isFakeShift`), and maps wgz's `Key` to `prism.Key` by tag name (a key wgz names and prism lacks, such as Pause and the JIS keys, stays unmapped, as before). The `win32_keys` host-test root imports `wgz_input` and exists only in prism's root build (`b.pkg_hash.len == 0`): a root `zig build test` fetches wgz's input-only package; consumers on non-Windows targets fetch none, which `scripts/package-check.sh` leg 3b now checks on an empty cache. Tests: known, extended-arrow, numpad Enter vs Enter, IntlRo (0x73), fake Shift and repeat cases through `decode`. Proof: a stale local `0x73 -> intl_backslash` entry in `keyFromScancode` reds three tests. The wgz decoder already leaves the fake Shift unidentified, so the explicit `isFakeShift` call was redundant and is not made.
- **prism depends on wgz by URL: one lazy instance per build, `wgz_input` for Windows builds (01M97822S)** (`build.zig.zon`, `build.zig`, `scripts/gate.sh`, `scripts/package-check.sh`, `desktop-host.md`, `README.md`). `.wgz` is a lazy `git+https://github.com/awesumscott/wgz.git#8f69020` dependency with its hash; `deps/wgz` (the shim naming `../wgz`) is deleted. `wgzDep` hands one instance per configuration: `-Ddesktop=wgz` takes `wgz` and `wgz_input` from the full dependency, any other Windows target takes `wgz_input` from an `input_only` one (which fetches no GPU package), and Linux, wasm and freestanding builds resolve no wgz. `prism_win32` and the win32-verify binary import `wgz_input` (nothing reads it yet). Only `.input_only = true` is passed to the input-only form: Zig rejects `target`/`optimize` options wgz does not declare in that mode. `zig build --fork=../wgz` builds against a live checkout; `gate.sh` passes it to every build that resolves wgz when `../wgz` exists. `package-check.sh` gains a leg that builds the fetched prism for `x86_64-windows-gnu` in an empty package directory and asserts wgz is there and no package besides prism and wgz. Without the option, `build-win32-verify` imports `wgz_input` only on a Windows target (as the gate runs it).
- **`VTable.children` takes `*Control`; the walk-time derivations stop writing through `@constCast` (01M98FX6G)** (`src/core/control.zig`, every control's `childrenFn`, `src/semantic/projection.zig`, `src/render/pixel_surface.zig`, `src/scheduling/scheduler.zig`). `children` is `*const fn (*Control) []const *Control`: a children() that refreshes a scratch slice or derives stubs says so in its type. `ContextMenu`, `CompletionPopup` and `TabControl` derive their semantic stubs at the walked address without a cast, as do the `Card`, `Expander`, `SplitView`, `Accordion`, `Popup` and `Breadcrumb` slice backings; the tree walks that call `children` (`semanticView`, `paintControl*`/`paintSurface*`, the scheduler's dirty scan) take `*Control`. No behaviour change. Test: a comptime check in `control.zig` that the field's type is `*const fn (*Control) []const *Control`.
- **Value-or-signal pairs are `Bound(T)`, Pagination/Stepper share `ClampedIndex`, one `FieldLeaf`, read-only `childrenFn` for DatePicker and TreeItem (01M970B9X)** (`src/controls/{clamped_index,field_leaf,pagination,stepper,calendar,combo_box,tab_control,text_block,time_picker,date_picker,table_view,tree_view}.zig`, `src/reactivity/signal.zig`, `src/cabi/spec.zig`, `tools/gen-cabi.zig`, `tools/frozen/textblock.zig.txt`). (1) Calendar (`day`, 0 = none), Pagination/Stepper (`idx.b`), ComboBox (`index`), TabControl (`selected`), TextBlock (`text`) and TimePicker (`hour`, `minute`) hold a `reactivity.Bound` instead of a local field plus `?*Signal`; the unbind methods are uniformly `unbind<Field>` (`unbindPage`, `unbindStep`, `unbindIndex`, `unbindText`, `unbindDay`, `unbindSelected`, `unbindHour/Minute`) and the spec's `unbind_method` names each. TimePicker's shared-signal rule is `Bound.unbindShared` (its unbind now also copies the signal's value into the local, like every other control); TextBlock uses the new `Bound.detach` (no copy-back: its text borrows the signal's slice). The spec's bind/guard/`below_field` paths are dotted (`idx.b.sig`, `idx.count`) and the generator now checks `below_field` like the others. (2) Pagination and Stepper were line-for-line twins: `ClampedIndex` (count, a `Bound(usize)`, `set`/`setNotify`/`next`/`prev`/`setCount`/`bind`/`unbind`) is the one model. (3) `CellField` and `LabelField` are `field_leaf.FieldLeaf` (`kind` `.edit` / `.label`). (4) `DatePicker` and `TreeItem` no longer `@constCast` in `childrenFn`: `DatePicker`'s one-element backing is rewritten on every call from the walked address (an arrange-time cache went stale after a value move; fixed in 01M98XMBR), and `TreeItem`'s is set by `pin` in the never-moving pool. `ContextMenu` and `CompletionPopup` keep their derive-per-walk `childrenFn` (their stubs are derived from public fields written directly, e.g. `highlight`). Tests, each red with its piece removed: `Bound.unbindShared` and the two TimePicker BUG-4 tests (the sibling rule), `TextBlock: unbind keeps the text it had before the bind` (`detach` replaced by `unbind`), `ClampedIndex` and the Pagination/Stepper `setPageCount`/`setStepCount` tests (the clamp at read), `DatePicker: children() ... at the address it is walked at` (the per-call derivation).
- **One shared pixel test-fixture module instead of 44 copies (01M970B9W)** (`src/render/pixel_surface.zig`, 45 `src/controls/**` files): `pixel_surface.testing` holds `native_theme`, `cell_only_theme`, `nativeWithBorder`/`cellOnlyWithBorder`, `rgbaOf(c, is_bg)` and `nativeCtx(line_h)`; every control's private `native_test_theme`/`cell_only` themes, `rgbaOf` and the six inline byte-width `LayoutContext` stubs (Button, Checkbox, RadioButton) are gone, along with the palette/paletteIndex consts they left unused. Border-colour-sensitive files keep their old blue border through `nativeWithBorder(.blue)`; `Card` keeps its blue field as a local override. Behaviour-preserving: the suite is 2931/2931 before and after; sabotaging `testing.native_theme.fg` turns 22 pixel tests red. Left local because they differ in more than the border: `core/theme.zig` (core cannot import render), `pixel_surface`'s own S7 themes, `dock_panel` (white fg), `split_view` (magenta border), and the text-width stubs that scale by 8 or by 1 cell.
- **Text and render primitives are deduplicated: one lossy codepoint walk, one blend, one frame stroke, one glyph-dump rule (01M970B9V)** (`src/text/{unicode,cp437}.zig`, `src/render/{framebuffer,glyph_atlas,pixel_surface,pixel_session,draw,render,overlay}.zig`, `src/core/{surface,geometry}.zig`, `src/input/hit_test.zig`, `src/controls/{rich_text,text_block,frame_glyphs,frame_geom,box_chrome,card,group_box}.zig`, `src/controls/decorators/border.zig`, `src/cabi/{cabi,cabi_test}.zig`, `src/backends/{web_core,desktop_shell_wgz,desktop_verify,desktop_core}.zig`): `unicode.LossyCodepoints`/`firstCodepoint`/`decodeSeq` replace `framebuffer.firstCp`/`decodeSeq`, `cp437.encodeCluster`'s decode half and the six hand-rolled walks in `pixel_surface`/`glyph_atlas`, so a run advances by one rule everywhere (an invalid lead byte 1, else the sequence length clamped to the bytes left). `glyph_atlas.mixRgba` is the one per-channel blend behind `blendRgba` (coverage), `lerpRgba` (gradient step) and `hoverFace`; `PixelPainter.clamp` is `intersectRect`. `Surface.rowGlyphs` is the one glyph-dump rule for `dumpPlain`, `prism_tree_row_text` and the cabi Grid row test; one visible change: a C1 control cell now reads back as `?` in `row_text` (it already did in `dumpPlain`). `Rect.containsSigned` replaces `hit_test.covers` and the overlay's inline test, and the overlay's `u16` hit forms forward to the signed ones. `draw.drawTextOn` (with a bg) replaces `RichText.putRun`; `RichText.renderRuns`/`paintRuns` draw `TextBlock` as a one-run slice. `frame_glyphs.drawFrame` strokes the frame for `Border`, `GroupBox` (title notched into its top edge), `Card` and `box_chrome.drawBox` (now on `frame_glyphs.current()`), every coordinate saturating: a frame at `x + w > 65535` clipped instead of panicking, and so did `drawText`'s `x + width` (fixed too); `Card` measures and arranges through `frame_geom` with a new `top_extra` (its title row). `pixel_surface.toRgbaWords` replaces the web and desktop red/blue swizzles; `PixelSession.surfaceRect`/`surfaceScale` replace the cell-size multiplications in `textAnchor`, the web `focusRect`/mirror sync and the desktop verify/test centres. New tests: `drawFrame`, `drawBox`, `Border`, `GroupBox`/`Card` at the u16 ceiling (sabotaged with plain `+`: all red), `rowGlyphs`, `LossyCodepoints`, `top_extra`, `toRgbaWords`; the rest are behaviour-preserving.
- **Pixel chrome is one vocabulary: `sunkenField`/`raisedPanel`, `RowCue`, `arrowIn`, one spin and one drop affordance, `indicatorLayout`, `placeBox`, `disclosure.zig`; every tier glyph through `glyphs.set` (01M970B9T)** (`src/render/{pixel_surface,overlay,draw,render}.zig`, `src/core/{control,core,theme,layout,glyphs}.zig`, `src/controls/{disclosure,text_input,text_area,completion_popup,tree_view,list,table_view,combo_box,popup,tooltip,context_menu,date_picker,time_picker,numeric_up_down,scroll_viewer,scroll_bar,checkbox,radio_button,avatar,accordion,expander,image}.zig` and the ~18 `bevel_width + control_pad` sites, `tier_glyphs_test.zig`, `rendering-projections.md`). `PixelPainter.sunkenField` replaces the open-coded fill+frame+pad of TextInput, TextArea, CompletionPopup, TreeView and ComboBox; `raisedPanel` the same for Popup, Tooltip and ContextMenu; `PixelMetrics.fieldInset()` is `bevel_width + control_pad` (`LayoutContext.fieldInset` reads it). `core.RowCue` (`.plain`/`.selected`/`.selected_focused`, from `Control.rowCue(sel, host_focused)`) is the one row-selection rule: `PixelPainter.rowText`/`rowBand` and the cell twin `RowCue.ink` + `render.tintRow` serve List, TableView, TreeView, CompletionPopup and ContextMenu. `PixelPainter.arrowIn` draws every spin, drop and scrollbar-gutter arrow; `spinAffordance` is NumericUpDown's and `dropAffordance` ComboBox's. The looks converged (ComboBox too: its drop arrow is now `arrowIn`'s, `max(h/3, 2)` tall with half-width `min(n, w/2-1)`, where the old wedge was `max(2, h/5)` tall with half-width equal to its height): TimePicker now has a sunken field with NumericUpDown's raised spin column beside it (it drew the buttons inside one frame), DatePicker has ComboBox's drop button (square, a scrollbar thick at least, beside the field), and the ScrollViewer gutter arrows are the shared, smaller arrow centred in their zones; the two native tests that probed the old whole-rect corner now probe the field's corner. `indicatorLayout`/`paintIndicatorLabel` (Checkbox, RadioButton), `pixel_surface.centerOffset` (Avatar too), `overlay.placeBox` (Popup, ContextMenu, CompletionPopup, Tooltip) and `controls/disclosure.zig` (`arrowGlyph`, `drawHeader`, `paintMarker` for Accordion and Expander) each replace their copies. Tier glyphs (review batch 11 B10): TreeView drew ▾/▸ on `.cp437` (printed `?`); new roles `tree_open`/`tree_closed`, `arrow_left`/`arrow_right`, `branch`, `thumb_v`/`thumb_h`, `image_placeholder` replace the tier switches in TreeView, TableView's sort arrows, ComboBox, ScrollBar, ScrollViewer, ContextMenu's submenu marker and Image's placeholder (ScrollBar now draws its arrows and thumb on `.cp437`; they are encodable). Frames, separators, the stepper's circled digits and the Checkbox mark set stay per-control tier choices (box drawing is CP437). Proofs, each red with its fix removed: `sunkenField`'s inset halved (the TextInput, List, TreeView, TableView and Console native tests plus the helper test); `rowBand` filling a `.selected` row (the List, TreeView and TableView focus-cue tests); `arrowIn`'s ▲ drawn as ▼; the cp437 TreeView arrow back to ▾ (the `tier_glyphs_test` cp437 test, which now renders TreeView, TableView, ComboBox, both ScrollBars, Image and a ContextMenu with a branch).
- **Dedup content colour: `painter.ink`/`fill`, one focus-lit rule, `?Color` overrides** (01M970B9S; `src/core/{control,theme}.zig`, `src/render/pixel_surface.zig`, `src/controls/*`, `src/cabi/spec.zig`, `tools/{gen-cabi.zig,frozen/*}`, `focus-model.md`). The 91 `resolveColor(theme.color(X), b)` sites are `painter.ink(theme, X)` / `painter.fill(theme, X)`. `Control.focusLit(host_focused)` is the `focused and host_focused` conjunction (every paint/render site) and `Theme.contentInk(override, lit)` the one rule: accent when lit, else the override, else `fg`. The per-instance colour overrides (`fg`, Console's `prompt_fg`, `RichText.Run` `fg`/`bg`) are `?Color = null` instead of `.default`-as-sentinel; `Badge` and `Avatar` name theirs `fill`. `Border` (a decorator) keeps its `Color`. C ABI: the colour byte is unchanged and 0 (`default`) maps to `null` (`set_fg` on TextBlock/TextInput/RadioButton, `RichTextRun` fg/bg via `DescField.zero_is_null`); regenerated. Pixel and cell output is unchanged (Image's pixel path now inks the theme `fg`, as its cell path did, instead of the pixel theme's default ink). Tests: `Theme.contentInk` and a cabi test for byte 0 to null; sabotages, each red then reverted: `contentInk` ignoring `lit`, `set_fg` storing the byte 0 colour.
- **Dedup control identity and activation: one `core.downcast`, one `Keystroke.isActivate`** (01M970B9R; `src/core/{control,core}.zig`, `src/input/key.zig`, `src/controls/{slider,separator,image,tree_view,table_view,window_leaf,button,checkbox,radio_button,context_menu,numeric_up_down,tag,accordion,expander}.zig`). `core.downcast(T, c)` recovers the concrete control keyed on `T.vtable` identity (never `WidgetKind`; `*Control` and `*const Control` both work); every `fromControl` is a one-line forward and each control's `vtable` is now `pub`. The Space/Enter test of the seven activator controls is `Keystroke.isActivate`. Behaviour-preserving. Sabotage: keying `downcast` on `WidgetKind` -> the ScrollBar-as-Slider test is red.
- **Dedup the no-op vtable pieces: one semantic stub vtable, `noopMeasure`/`noopRender`, leaf arrange/children through `core.noop*`** (01M970B9Q; `src/core/{control,core}.zig`, `src/reactivity/*`, `src/controls/{tab_control,context_menu,completion_popup,breadcrumb,text_block,rich_text,accordion}.zig`, `src/scheduling/frame_clock.zig`). `core.noopMeasure`, `core.noopRender` and `core.semantic_stub_vtable` join `noopArrange`/`noopChildren`; the tab/context-menu/completion-popup/breadcrumb stubs point at the one vtable, `nop_control.nop_vtable` is that vtable, and the reactivity and frame-clock test stubs use it. TextBlock, RichText, Breadcrumb and the Accordion header lose their hand-written leaf arrange/children. Behaviour-preserving. Sabotage: `noopChildren` returning a non-empty slice -> the stub-projection tests abort (red).
- **Derive the ABI mirrors: the header's constants, enums and capacities, the C# enums, the page's tables and the key ordinals** (01M970B9N; `src/cabi/abi.zig`, `tools/gen-cabi.zig`, `tools/frozen/*.h.txt`, `src/input/{key,pointer}.zig`, `src/backends/{web,web_core}.zig`, `src/semantic/mirror_sink.zig`, `bindings/csharp/Prism/{Enums.cs,Native/NativeMethods.cs,PrismTree.cs}`, `c-abi.md`). The status codes, `enum prism_verb/role/color/orientation/run_mode/theme/font/color_token`, `PRISM_STATE_*`, `PRISM_PIXEL_OPT_*`, `PRISM_SEM_FLAG_*`, `PRISM_MAX_*`, `PRISM_ID_MAX`, `PRISM_ROW_NONE`, `PRISM_PANE_FIT` and the new `PRISM_TEXTINPUT_CAP`/`PRISM_TEXTAREA_CAP`/`PRISM_MAX_ACCORDION_SECTIONS`/`PRISM_PIXEL_COLORS` are formatted by gen-cabi from `abi.zig` (new: `Status`, the now-`pub` `ThemeTag`/`FontTag`/`RunModeTag`, the `PixelOpt` and `StateBit` bit sets, the capacities read off the controls' `buf` field) and `prism`'s own declarations; the frozen templates keep prose and mark each generated line (`@@define`, `@@enum`). `set_invoke_caps`' kind list in the preamble and its generated switch both come from the controls that carry an `invoke_caps` field. The C# `Verb`, `Role`, `Orientation`, `RunMode`, `PrismTheme`, `PrismFont`, `Color`, `ControlState`, `SemanticFlags`, `Cap`, `Limits` and `NativeMethods`' `MaxActions`/`MaxOverlays`/`PixelOpt*`/`MaxFontScale`/`AbiMajor` are generated (`Generated/Controls/PrismAbi.cs`, `NativeMethods.Generated.cs`); the colour count 8 is `PixelColorCount`. `Mods.known_mask` and `Buttons.known_mask` come from one `knownMask` walk over a flag struct's non-`_` fields, replacing the `0x0F`/`0x07` literals in cabi, `web.zig`, `web_core.zig` and `Keystroke.toWire`/`fromWire`; `modsOf` moved into `web_core` and `WebApp.key` takes `prism.Mods`; gen-cabi's four skip-`_` loops are one `flagDefs`/`emitEnumMembers`. `mirror_sink.zig` reads `prism_web.js` and compares `MIRROR_VERSION`, `ROLES`, `KINDS`, `VERB`, and the (new, named) `MIRROR_TAG`/`MIRROR_STATE`/`MIRROR_FLAG` tables with the Zig ones. Every `Key` ordinal, the pointer `Kind`/`Button`/`WheelUnit` ordinals and the `Buttons`/`Flags` bits are pinned member by member. The web harness builds its ABI-refusal patterns from `ABI_VERSION +- 1`. cabi_test uses `@backingInt(cabi.ThemeTag.native)`, `PointerFlags`/`MouseButtons`-derived masks and the TableView body's `nat_pad`/`nat_row_h` instead of literals. The `PRISM_ABI_MAJOR` comment and c-abi.md §9j list every semantic tightening that rides major 5; §7 says exactly which exports read a pair through the `sliceOf` family (`prism_tree_run`, `prism_statusbar_new_widths`, `prism_tree_set_focus` and `prism_tree_preedit` now do). `prism_tree_run` maps `OutOfMemory` to `PRISM_ERR_OOM` (was `PRISM_ERR_IO`). Sabotage: a new `Role` member -> `cabi-check` and the `ROLES` test red; two `Key` members swapped -> the ordinal test red; `runStatusOf` back to IO -> red.
- **Derive control-level duplicates: one semantic-face cap, `RemotePane.MAX_NODES`, `Console` from `ConsoleConfig`, one `Orientation`, `ColorPicker`'s palette table, picker widths from their strings (17c)** (`01M970B9P`; `src/controls/{sem_items,context_menu,completion_popup,remote_pane,console,scroll_bar,progress_bar,color_picker,calendar,time_picker,controls}.zig`, `src/semantic/semantic.zig`). `MAX_SEM_ITEMS`, `SEM_NAMES_CAP` and the never-clamp-silently fit check live once in `controls/sem_items.zig`; ContextMenu and CompletionPopup re-export the constants and a comptime block in controls.zig pins them. `RemotePane.MAX_NODES` is `semantic.MAX_EVENTS` (new re-export of the wire sink's cap). The default `Console` is built from `ConsoleConfig{}`. `ScrollBar.Orientation` and `ProgressBar.Orientation` alias `StackPanel`'s (ProgressBar's tag order flips to vertical-first; it is not on the C ABI). TileBox keeps its own enum: its wire encoding is documented as distinct (Horizontal=0). `ColorPicker`'s `PALETTE` derives from `std.enums.values(Color)` minus `.default` through one swatch table with an exhaustive label switch, and the stale "8-16 colours" and `.listitem` claims are gone. `CAL_MIN_W` is the header string's length and `TIME_PICKER_W` the drawn string's. Proofs, each red with its fix removed: CompletionPopup with its own cap constant (comptime assert fails to build); `semFits` loosened (the `sem_items` test and the C ABI never-drop test fail).
- **Win32 tidy: one constants home, `userData`/`registerClassOnce`/`wordsFromLParam`/`lossyCast` helpers, `Narrow` beside `Wide`, optional selection state (12c)** (`01M970B9K`; `src/backends/{win32,win32_consts,win32_coords,win32_context,win32_list,win32_tree,win32_listscroll,win32_wide,win32_edit,win32_clipboard,win32_tooltip,win32_overlay,win32_combo,win32_pointer,win32_statusbar,terminal,desktop_verify}.zig`, `src/input/pointer.zig`, `src/controls/controls.zig`, `src/prism.zig`, `build.zig`). Every WM_/VK_/LVM_/TV/TCN/UDN/TB constant and `RECT` is declared once, in the platform-free `win32_consts.zig` (win32.zig, every win32_* helper and `desktop_verify.zig` import it; the test-only redeclarations are gone), and `TCN_SELCHANGE`/`UDN_DELTAPOS` and the `*_FIRST` bases derive like the TVN/LVN codes; a test pins the derived values against the header literals. `userData(T, hwnd)` replaces the five GWLP_USERDATA readers, `registerClassOnce` the five registration blocks, `coords.wordsFromLParam` the three i16-pair decodes, and `std.math.lossyCast(u16, v)` every clamp-to-u16 (`layoutCoord` and the statusbar inner helper are deleted). `EchoGuard`, `cursorToPush`, `pushedAfterRows` and `userTableRow` moved from win32_tree.zig to win32_list.zig; the "no selection" -1 sentinels (`sel_pushed`, `pushed`, `revealOnPush`, `pageTarget`, `selectionToPush`) are `?usize`, and -1 appears only at `indexToWParam`/`selectionFromReply`, the LB_/CB_ boundary. `Narrow` lives in win32_wide.zig with its bytes inside (`readEditText(hwnd)` returns one; its callers declare no buffers). `HostRoute` gains `.forward_island`, so a wheel over an island slot is decided in the host-tested `hostRoute`. `win32_clipboard.setText` checks its `api` type against `apiSpec` at comptime. `hostNow` has one home (terminal.zig, imported by `prism_win32`); `WheelSample.event()` is the one wheel-to-event rule (the router and win32 both use it); `prism.MAX_TB_BUTTONS`/`prism.MAX_REBAR_BANDS` are re-exported and win32's toolbar cap derives from the first; `MAX_LINEAGE_DEPTH > prism.MAX_OVERLAYS` is a comptime assert. The win32_context host test now builds with `prism` (it uses `win32_coords`). No behavior change; the win32-verify binary ran 267 passed on Windows.
- **C ABI shape: `Node.kind` derived from the body, a per-kind `Extra` union, a generated `Node.deinit`, one `fire` bracket, table-derived frozen files and unbinds, `SetterKind.u8`, shared test support (01M970B9J)** (`src/cabi/{cabi,spec,test_support,cabi_test}.zig`, `tools/gen-cabi.zig`, `tools/frozen/*.zig.txt`, `src/reactivity/signal.zig`, `src/controls/panels/grid.zig`, `c-abi.md`). `Node` has no `kind` field (`node.kind()` is the active tag of `body`); the Repl and ContextMenu scratch moved into `node.extra`, so the trampolines unwrap nothing; `Node.deinit` and `Tree.deinit` come from the table; `prism_control_set_invoke_caps` resolves its target with one `switch`. Every trampoline goes through `cabi.fire`; a `u8_enum` callback reads its enum off the field type (`Callback.enum_name` deleted); `Bind.unbind_method` and `ControlSpec.cs_class` replace the generator's hardcoded name lists, and the frozen templates embed by the table's name; `MAX_DESCS` is computed. `newSignal`, `routeOwnKey`, `bindOutbound`, `signal.tryBindOptional` and `std.enums.fromInt` (for `checkedEnum`) each replace their copies. `SetterKind.color` is `.u8` and TimePicker's hour/minute are glyph-checked. A refused Grid constructor now builds its arrays in a scratch arena and leaves the tree arena untouched, `parallel_to` needs a fallible ctor, and `Grid.setTracks` holds the track cap after init (a public field is private by convention, as ColorPicker's index). Tests: a generated unbind test per bind (and the unbinds in the wrong-kind lists), ColorPicker `on_change` through `prism_tree_key`, TimePicker set_hour/set_minute read back from the rendered time, Repl `on_eval` line count and text, table/tree/console/scrollviewer/remotepane/`prism_control_rect` assert the state they name, tautologies dropped, the callback `memcpy`s clamped, the Windows skips are `error.SkipZigTest`, an unset `DISPLAY` is restored with `unsetenv`. `core.State` now embeds the stored `TreeState` (`State{ .focused, .tree }`; a reader writes `state.tree.selected`) because the generated test no longer pins the flat layout; `wire_sink` guards the five flags its byte names at compile time. A Zig consumer that reads or builds a `State` by flag name must go through `.tree`. No ABI number moves.
- **`Control.acceptsText()` is derived from `VTable.text_caret`; the `accepts_text` field and `expectTextCaret` are gone** (`01M970B9H`; `src/core/control.zig`, `src/controls/{console,repl,text_input,text_area,property_grid}.zig`, `src/input/focus.zig`, `src/render/pixel_session.zig`, `src/semantic/mirror_sink.zig`, `examples/live_gallery.zig`). A control is a text control exactly when its VTable supplies `text_caret`, so a new text control needs no second opt-in and the "must set both" test discipline (which a control could forget) is unrepresentable. TextInput has no `text_multiline` entry and TextArea's is constant true (already so). Proofs, each red with its fix removed: a test-local control with `text_caret` is text and one without is not (`acceptsText` returning a constant).
- **Review batch 11 on the IME composition: Console and Repl draw it, preedit needs `accepts_text`, a focus-move commit is not typed again, the web swallow holds** (`src/controls/{console,repl}.zig`, `src/render/pixel_session.zig`, `src/backends/{web_core.zig,web/prism_web.js}`, `tools/web-harness.mjs`). M1: Console implements `text_preedit` (drawn on its input row through `text_row`, underlined at the caret, in the cell and pixel looks, never in the input; a key, `setInput`/`appendInput` clear it; the caret rect follows its cursor) and Repl forwards it and clears it on any key, even one the popup or history takes. L3: `PixelSession.preedit` answers false for a control without `accepts_text`. L2 (reproduced: the IME's commit of the same text landed in the new field too): after a focus-move commit, a `text` equal to the committed preedit is swallowed until the host takes the cancel, the next `text` or the next `preedit`. M2: the page's swallowed `compositionend` records its string as `justCommitted`, so Safari's trailing `input` is not typed into the new field. L6: the swallow flag ends at the next `compositionstart` or key press (bounded by a 500 ms fallback instead of a zero-delay timer), so an asynchronously dispatched `compositionend` is still swallowed. L7: the `web_core` abi_version history has its "8:" line. Proofs, each red with its fix removed: no `text_preedit` hook on Console (3 tests), none on Repl, Repl not clearing on a key; no `accepts_text` check; no swallow of the committed text; no `justCommitted` in the swallow branch; a zero-delay swallow clear.
- **Capabilities are a distinct type (01M970B9G)** (`src/core/control.zig`, every cap call site, `src/cabi/cabi.zig`, `tools/gen-cabi.zig`, `tools/frozen/*.zig.txt`). `Cap` is `enum(u16) { public = 0, _ }` and `PUBLIC` is `Cap.public`, so a width, index or role id no longer passes where a cap is expected (the compiler found every site; numeric test caps are `@enumFromInt(n)`). The C ABI still carries `uint16_t`: `cabi.capOf` / `capsOf` / `capsToRaw` are the only conversions, and the generator and frozen templates call them at the boundary (`generated.zig` regenerated; no ABI change). Test: `@TypeOf(PUBLIC) == Cap` and `Cap` is an enum. Sabotage: `Cap = u16` again turns the whole tree red (73 compile errors) and fails the type test.
- **Derive the render/theme tables, fix contract-doc drift (01M970B9E)** (`src/render/{framebuffer,compositor,vga_text,pixel_surface}.zig`, `src/core/{theme,clipboard}.zig`, `rendering-projections.md`, `desktop-host.md`, `README.md`). The `Color` to palette mapping is written once: `framebuffer.paletteIndex` is `@intFromEnum(c) - 1` behind a comptime check that `Color` is `default` then the eight ANSI colours in order; the compositor's `sgrCode` and `vga_text` (an `ansi_to_vga` table of eight entries) derive from it. `CELL_RESERVE` is computed from the emitter's parts (it now also covers an underline switch and its close, which the old `26` did not: with only the old reserve free, a worst-case cell, 5-digit column, 16-byte cluster, both colours and underline changing, left no room for `ESC[24m` and the reset, and `FixedBuf` clamps silently; a new test emits that cell with exactly `CELL_RESERVE` free and asserts no truncation and the closing `ESC[24m` + reset). `pixel_surface`'s eight per-field `default_pixel_theme` checks and `paletteRgba` are gone: the one `pixelThemeFrom(theme.default) == default_pixel_theme` check subsumes them. `Theme.color` reads `@field` by tag name, `native` is `classic` plus `pixel = .{}`, and `PixelMetrics.scaledFor` scales every `u16` field by reflection (an `unscaled` list is the exclusion point). `osc52_max_text` is `(100_000 - 1) / 4 * 3` = 74997, not the hand-written 74994. Docs: `rendering-projections.md` 1b and 2(b) say the framebuffer presenter and `PixelSurface`/`paint` are built; `desktop-host.md` items 12 and 13 describe wgz's Linux IME (X6), RANDR refresh and 0 x 0 metrics for an unmapped window; `README.md` lists every example in `build.zig`'s table. Tests: vga_text (default fg/bg, yellow is brown, a `cont` cell is a space, a short `vram`, the table), compositor (`sgrCode` against `paletteIndex` for every colour), theme (every `u16` scaled, `color` per token, `native` equals `classic` plus pixel), osc52 (`+3` reaches the cap). Sabotages, each red then reverted: the underline term dropped from `CELL_RESERVE`, a wrong `ansi_to_vga` entry, `tab_page_pad` in `unscaled`, `osc52_max_text + 3`, `Color` reordered (comptime error).

- **`NativeWidget` is a union keyed by `WidgetKind`; `VTable.widget` and `owner_draw` become one `native` field (01M970B9F)** (`src/core/control.zig`, every control's `widgetFn`/vtable, `src/semantic/{projection,mirror_sink}.zig`, `src/backends/win32*.zig`, `rendering-projections.md`, `accessibility-web.md`). `NativeWidget` is `text` + `theme` + a `payload` union with one arm per kind, so a field is only reachable on the kind that owns it; `has_selection` is gone (`selected: ?usize`) and a masked edit's secret is `payload.edit.password_text`. `VTable.native` is `none | widget(fn) | owner_draw` (a control cannot be both; TextArea's redundant `owner_draw` is dropped); `Control.nativeWidget()` / `hasNativeWidget()` / `isOwnerDraw()` read it. Bug: an empty TableView/TreeView reported `selected = 0`; it is now null. Proofs: the empty-table and empty-forest tests, each red with the empty guard removed; the one-of-three-arms test is a compile-time check.
- **Inline IME composition 3/4: the web host forwards `compositionupdate` as preedit; the canvas draws it (01M972P72)** (`src/backends/{web_core.zig,web.zig,web/prism_web.js,key_cases.json}`, `tools/web-harness.mjs`, `rendering-projections.md`, `accessibility-web.md`). `prism_web` ABI 7 -> 8: `prism_web_preedit(len, cursor_start, cursor_end)` (staged bytes in `text_buf`; `0xFFFFFFFF` is no cursor) and `prism_web_take_composition_cancel()` (`PixelSession.takeCompositionCancel`). The page forwards `compositionstart` (clear), each `compositionupdate` (string plus the caret as a UTF-8 byte offset) and a `blur` while composing; `compositionend` clears the preedit before it commits. After each frame the page checks the cancel flag; set, it ends the browser's composition with `blur()`/`focus()` and swallows that `compositionend` (prism already inserted the text). Also (from 28): Alt with an ASCII letter is no text on the page (the host declines it; macOS Option's composed character stays text), and Ctrl+Alt with a printable key (AltGr on Windows browsers) is text, as on the host; four `key_cases.json` rows. Proofs, each red with its fix removed: the cursor passed from `len` (`web_core` test); no `compositionupdate` listener; no swallow; no blur clear; no clear before the commit; no Alt-letter rule; no AltGr rule (the last two in the shared key table).
- **Inline IME composition 4/4: the C ABI pixel seam gets `prism_tree_preedit`, `prism_tree_text_anchor` and `prism_tree_take_composition_cancel`, ABI 5.1 (01M972P74)** (`src/cabi/cabi.zig`, `tools/frozen/header_{preamble,tail}.h.txt`, `bindings/csharp/Prism/{PrismTree,Native/NativeMethods}.cs`, `c-abi.md` §9j-i). Additive: a host hands the focused text control its IME composition (drawn, never in a getter), reads the caret rect to place its candidate window, and learns when prism committed a composition on a focus move. C#: `SetPreedit`, `TryGetTextAnchor`, `TakeCompositionCancel`. Tests in `cabi_test.zig` and `PixelSeamTests.cs`.
- **Examples: opaque Instant arithmetic, unwinding init, no assert on a runtime result, shared helpers, copy-paste slips (01M970B9C)** (`examples/{win32_checks_view,gallery_view,win32_window_view,win32_window,win32_gallery,projections,cell_gallery,web_demo,web_bench,example_util,win32_popup_demo,live_gallery,app_tree}.zig`, `src/gallery/gallery.zig`). The Win32 checks' timed close stores the arming tick and tests `now.since(armed_at).us() >= 3_000_000` instead of adding 3 s through `@backingInt` (a host origin near the u64 limit overflowed). `GalleryView` and `WindowView` build their controls (arena first, `errdefer`) before any signal bind, then bind last and unwind through `deinit` when a bind fails. `win32_window` and `win32_gallery` defer `deinit` right after creation. `projections` checks `diffToAnsi` and exits nonzero with a message instead of `assert`ing a runtime result. The popup demo's "&Paste" row fires `cmPaste`, not `cmCut`. `rb2` joins the gallery's focus ring (keyboard-unreachable before). `dump` (projections, cell_gallery) and the plasma `paint` (web_demo, web_bench) live once in `examples/example_util.zig`. Null-handler actions from 01M970B90's `NoHandler` answer get real handlers: the gallery view's toolbar buttons (`GalleryVM.toolbar_clicks`), the scene's toolbar buttons and closable Tag (`tb_clicks`, `tag_closes`), `app_tree`'s Delete (under ADMIN). `GalleryView.Options.compact` drops the "Files:" label, the rule and the `align:` line, so `live_gallery`'s status bar fits a 24-row terminal (the full View overdraws at 24). `web_bench`'s and the popup demo's header comments describe what they now are. The two win32 `Popup.rectFor` literal-inset sites in the review note were already gone (the `openIn` helpers read `boxInset()`). Sabotage, each red with its fix removed: the near-limit clock test (raw arithmetic), the failed-init leak tests (no arena `errdefer`, for both views), the focus-ring test (no `rb2`), the toolbar and Tag handler tests, the compact 24-row test; `projections` exits nonzero when `diffToAnsi` is forced to report a miss.
- **Inline IME composition 2/4: the desktop shell requests preedit and forwards it (01M972P70)** (`src/backends/{desktop_core,desktop_shell_wgz,desktop_wgz,desktop_verify}.zig`, `build.zig`, `desktop-host.md`). The wgz windows are created with `.preedit = true` and `InputEvent.preedit` becomes `ShellEvent.preedit` (`desktop_wgz.preedit`), which `DesktopApp` hands to `PixelSession.preedit`, so the focused TextInput/TextArea draws the composition instead of the platform's own window. A focus move during a composition turns text input off then on at the new caret (`composing`, `text_target`) and the shell calls `ChildWindow.cancelComposition()` when `takeCompositionCancel()` is true. desktop-verify gained `preedit` and `preedit_cancel` steps on both platforms, driven by wgz's fake IME (`wgz.linux.testing.ime` under Xvfb, `wgz.win32.testing.FakeIme` on Windows; Windows posts the `WM_SETFOCUS` an interop process never gets). Proofs, each red with its fix removed: the null call before the new rect; `composing` set; `composing` set without a text control; the cursor adapter.
- **Controls pick glyphs their tier can show (01M970B9A)** (`src/core/glyphs.zig`, `src/controls/{numeric_up_down,time_picker,spinner,progress_bar,radio_button,accordion,expander,tag,pagination,breadcrumb}.zig`, `tier_glyphs_test.zig`). One glyph-set table beside the tier policy: `glyphs.set(role)` (spin up/down, disclosure open/closed, close, page prev/next/gap, crumb separator, bar full/empty, radio on/off) and `glyphs.spinnerFrames()`; the controls read it instead of open-coding tier switches. On `.cp437`: NumericUpDown/TimePicker keep ▲▼ (now encodable), Accordion/Expander use ►/▼ (▸/▾ are not CP437), Tag closes with `x` (× is not), Spinner uses the ASCII frames (braille is not). On `.ascii7`: ProgressBar draws `#`/`-` (was raw UTF-8 █/░), RadioButton `(*)` (was always `(•)`). NumericUpDown measures the glyph strings it draws. Proofs, each red with its fix removed: ▸ back in the cp437 disclosure form; █ back in the ascii7 bar form.
- **Inline IME composition 1/4: the focused text control draws the preedit at its caret; `PixelSession.preedit` carries and clears it** (01M972P6X; `src/text/edit.zig`, `src/core/{control,core,cell,surface}.zig`, `src/controls/{text_row,text_input,text_area}.zig`, `src/render/{pixel_session,pixel_surface,compositor}.zig`, `rendering-projections.md`, `focus-model.md`). `edit.Preedit` (256 bytes, scalar-cut, cursor snapped) and `core.PreeditCursor` (declared in `text/edit.zig`: core already imports `text/`, so no cycle); `VTable.text_preedit` and `Control.setPreedit`. `Cell.underline` (new attribute; the compositor emits SGR 4/24 and the cell-look blit draws a bottom line) marks the composition's cells; `paintRow` draws a 1 px text-colour line under its advance. A caret cursor draws `|`, a clause range is inverted, a masked field stars it. TextInput measures and anchors on it; TextArea wraps the caret's line with the composition in place (rows are keyed by display offset while one is active, so a composition that wraps draws on each row it spans and the rows after shift). `PixelSession.preedit`/`takeCompositionCancel`: `frame` and `text` end the composition of an owner that is no longer focused (an internal focus move commits its text into the old owner and sets the cancel flag; an owner gone from the ring is dropped without a call); `hostFocus(false)` only clears the drawing. Also (review b10): the TextArea caret after trailing spaces on a last row is clamped to the field instead of leaving the view. Proofs, each red with its fix removed: preedit inserted into the buffer; cursor ignored; wrap without the preedit segment; no drop in `frame`; no insert on a focus move; no underline fill; byte cut instead of scalar cut; no caret clamp.
- **Key follow-ups the migration left (01M970B9B; item 5, the Win32 scancodes, is 01M978DQN)** (`src/input/{focus,key_edges}.zig`, `src/backends/{desktop_core.zig,key_cases.json}`, `tools/web-harness.mjs`, `src/controls/scroll_viewer.zig`, `src/cabi/cabi.zig`, `focus-model.md`, `rendering-projections.md`, `desktop-host.md`). The review findings the 00 tasks owned were verified gone at the base. Shift+Tab is no longer offered to a `wants_tab` control on the edge channel (the ring's on both). New `FocusRing.replace(items)` (old target unlit, item 0 lit); `prism_tree_set_focus` uses it and drops its compensation. One case table, `key_cases.json`, runs through the host's `translate` and the page's `translateKey`. A ScrollViewer page is the viewport less `line_h` (was 1 px in the native look) and PgUp/PgDn decline with no vertical range. Desktop Ctrl chords take the letter from the layout's ASCII letter whatever the physical key (Dvorak Ctrl+S/Z/W/V, AZERTY Ctrl+M), and a printable non-letter such as Dvorak's `'` is no letter chord. Review batch 2: typed-signature tests for `OverlayLayer.routeKey` and `PixelSession.key`, the rendering-projections text-routing bullet corrected, a test renamed, the Repl Shift+Tab and Ctrl+I tests made to guard what they claim. Proofs, each red with its fix removed: edge gate restored; `replace` as plain `init`; old page size; physical-key-only Ctrl letter; `anytype` for each signature; a mismatched table case (host test and harness both).
- **Cell surface correctness: CP437 covers the tier glyphs, wide-glyph halves are repaired, clusters cut on scalar boundaries, control cells never reach the terminal, `glyphs.mode` is private** (01M970B98; `src/text/cp437.zig`, `src/core/{surface,cell,glyphs}.zig`, `src/render/{draw,compositor}.zig` + the `glyphs.force` callers). `cp437.encode` now maps ▲▼►◄ ↑↓→←, ░▒▓█▄▌▐▀■ and the single/double tees and crosses (they printed `?`). `Surface.putCluster` blanks the orphaned partner when a cluster overwrites half of a wide glyph (narrow over a head, any cluster over a `cont`, a wide cluster landing on another head), writes a space for a width-2 cluster in the last column, cuts a >16-byte cluster on a scalar boundary and drops a trailing ZWJ (a 25-byte family emoji stays valid UTF-8), and returns on `x >= w` before any `x + 1`. `dumpPlain` no longer overruns its line buffer on a control cell after a full row. `drawText` skips width-0 clusters (`\n`, `\t`, ESC, C1), which had overwritten the clip edge (message_box's right border). `diffChunk` masks control cells (`Cell.isControl`: C0, DEL, C1 incl. U+009B) to `?`. `diffChunk`/`diffToAnsi`/`diffPresent` return `error.DimensionMismatch` for surfaces of different size instead of diffing against blanks (terminal/enix hosts size both together and assert). `glyphs.mode` is private; `glyphs.force(tier)` returns a `Restore` whose `restore()` puts the previous mode back (every test and `run_app`/`vga_text` caller migrated off `defer mode = .auto`). Proofs, each red with its fix removed: 0x1E dropped from the table; the three half-wide overwrite cases; mid-scalar cut and ZWJ drop; `x + 1` at x = 65535; the dumpPlain guard; the width-0 skip; control masking; the dimension check.
- **Review fixes for 01M970B90: `expanded` reaches every sink, a closable Tag's action is derived at its live address, `Breadcrumb.activate` honours `disabled`** (`src/semantic/{wire_sink,text_sink,a11y_reader,projection}.zig`, `src/core/control.zig`, `src/controls/{tag,breadcrumb}.zig`, `tools/frozen/{breadcrumb.zig,header_preamble.h}.txt`, `c-abi.md`). The state byte gains bits 5 (the node is a disclosure) and 6 (expanded), so `SemanticWire`/`Reader` carry `State.expanded`; `PRISM_SEM_WIRE_VERSION` and `SemanticWire.WIRE_VERSION` are 3 (C# `Limits.SemanticWireVersion` too), riding unreleased C ABI major 5; `SemanticText` prints `*expanded`/`*collapsed` and `A11yReader` narrates `expanded`/`collapsed`. New `Control.vtable.derivedActions` + `Control.actionList()` (read by the projection, `invokeAction`, `verbHeld`): Tag derives its close action from `kind` at the live address, so the stored slice, `_wired` and the lazy re-pointing are gone; an app-set `control.actions` replaces it (documented, tested). `Breadcrumb.activate` is `error.Disabled` on a disabled breadcrumb (`PRISM_ERR_STATE` in the C ABI). Proofs, each red with its fix removed: wire byte dropping the known bit; text sink and narration without the state; `actionList` ignoring the hook (5 Tag tests); no disabled check.
- **Pointer router owns coordinate clamping; a held button survives cancel; one focus-up walk and one hit per down** (01M970B97; `src/input/pointer.zig`, `src/render/pixel_session.zig`, `src/backends/{win32_pointer,desktop_wgz}.zig`, `pointer-model.md` item 8). `PointerRouter.at`, `sample` and the wheel route clamp positions and deltas to `+-coord_limit` once; the per-host clamps are gone (hosts only narrow to `i32`), so `PixelSession.pointerSample`/`pointer` with `minInt(i32)` no longer overflow `self.x - o.x`. `cancel`/`release` no longer clear `sampled` (reproduced: sample {primary}, cancel, sample {primary} synthesised a `down` mid-drag); only a mask that goes up then down is a press. `focusUp(ring, hit)` replaces the two ring walks and `resolveHover` returns the hit, so a `down` hit-tests once. Proofs, each red with its fix removed: `clampCoord` as identity (panic on overflow), `sampled` cleared again in `releaseCapture` (a second down).
- **Overlay and menus: `push` is idempotent, `open` reads the layer's bounds, overlay clicks take the main click route, submenus flip, legacy rows get ids, attenuated rows are `?Cap`** (01M970B99; `src/render/overlay.zig`, `src/controls/{context_menu,menu,popup,completion_popup,tooltip}.zig`, `src/cabi/cabi.zig`, `tools/frozen/contextmenu.zig.txt`, `include/prism_c.h`, `src/backends/win32.zig`, the three examples). `OverlayLayer.push` returns `error.AlreadyOpen` for a control already in the layer (open is membership; `prism_tree_overlay_push` answers `PRISM_ERR_STATE`). `ContextMenu.open(layer, anchor, ax, ay)` takes no size: it reads `layer.bounds` (`OpenError = error{ Full, NoBounds, AlreadyOpen }`; the C ABI's `prism_contextmenu_open` maps `NoBounds` to `PRISM_ERR_STATE` as before), and `Popup.openIn`, `CompletionPopup.openIn` and `Tooltip.openIn` do the same for their kinds, so the examples lose their 0xFFFF / 1000x700 / 640x240 fallbacks and `win32_popup_demo`/`web_demo` build their menu once and `close` + `resetForOpen` instead of re-`init`ing it (no `menu_built` sentinel). `OverlayLayer.pointerDown` takes the topmost covering entry through `hit_test.pointerDown` (the `activate_at` fallback), so a TreeView in a flyout selects the clicked row. `subRectFor` tests the unclamped right edge, so a submenu near the right edge opens on the left of its parent. `MenuItem.id` is copied onto a legacy `children` row's `Item`, so those rows are addressable on the wire. `Item.cap` is `?Cap` and `attenuateChildCap` returns null for an over-broad child: the `UNREACHABLE` sentinel and `prism.CTX_CAP_UNREACHABLE` are gone, `deriveSemFace` emits no verb for a null cap. `openSubmenu` removes its child from the layer first (never two entries), `closeCascade` stops at a child whose `parent_menu` is no longer the level it came from (two roots sharing a `Cascade`), `resetForOpen` clears `open_child`, the pixel paint draws a `fillTriangle` arrow on branch rows, and one `displayLabel` (256-byte buffer, mnemonic still stripped on overflow) replaces the five 128-byte `parseMnemonic ... catch` sites. A branch row's semantic `.scroll` stub now has a handler that highlights the row and opens its submenu through the menu's `submenu` hook (the keyboard Right path), so `invokeAction` no longer answers `NoHandler` for it. Sabotage, each red with its fix removed: pointerDown back to invoke-only (TreeView test), push without the membership check (4 tests), the clamped flip test, the legacy id copy, the `parent_menu == null` walk, `resetForOpen` keeping `open_child`, the stub without a handler, the 128-byte fallback, no pixel arrow, `open` falling back to a huge size, no remove in `openSubmenu`, a verb for a null cap.
- **Pixel buffers are constructed through a geometry check; `CellAdapter.setOriginY` owns the scroll origin; `PixelMetrics.font`/`FontRef` deleted; `bevel_depth` is an enum** (01M970B96; `src/render/{framebuffer,pixel_surface,pixel_session}.zig`, `src/backends/run_app.zig`, `src/controls/{image,remote_pane,scroll_viewer}.zig`, `src/core/{theme,core}.zig`, `src/cabi/cabi.zig`, `examples/fb_gallery.zig`). `Framebuffer.init` and `PixelSurface.wrap` return `error.BadPitch` (`pitch < width`) or `error.BufferTooSmall` (`pixels.len < pitch*(height-1) + width`) instead of letting a mismatched literal index out of bounds; every struct-literal construction outside the files now goes through them (Enix's GOP mapping is the motivating caller). `CellAdapter.setOriginY(px)` sets `ps.origin_y` and `surface.origin_y` together, snapping `px` down to a whole cell row (13 at cell height 8 gives 8 / row 1); the ScrollViewer calls it instead of setting both by hand. `core.FontRef` (read by nothing; `faceName()` panicked past 32 bytes) and `PixelMetrics.font` are deleted. `PixelMetrics.bevel_depth` is `BevelDepth = enum(u8) { solid, gradient }`; the C ABI maps the validated byte. The `PixelMetrics` doc block, which had drifted onto `TabDisplayInset`, is reattached. Tests: geometry errors, `present` into a smaller framebuffer clips, `setOriginY` snapping, the `paintNode` recursion (`paintControlPolicy` under a native theme: a cell child must not re-flush over a native sibling), and the zero-area `fillTriangle` pixels.
- **`Control.native_paint` and `setNativePaintAll` deleted** (01M970B95; `src/core/control.zig`, `src/core/core.zig`, `src/prism.zig`, `src/render/{pixel_surface,pixel_session,overlay}.zig`, `src/controls/**`, `rendering-projections.md`). A paint-capable node on a native surface always paints natively: `paintEngages` is `theme.pixel != null`. The flag had no correct false state (a node left false painted a blank hole), and every host had to remember the tree walk, `PixelSession` re-running it each frame for overlay entries. The two opt-out tests (Button, Border) are gone; a new `pixel_surface` test paints a control that was never touched by any setup. Sabotage: restoring a `native_paint` gate in `paintEngages` turns it red.
- **Desktop Ctrl keys follow the layout; desktop_verify hygiene; live_gallery and runapp_demo on the real loops** (01M970B94; `src/backends/{desktop_core,desktop_verify,desktop_shell_wgz}.zig`, `src/input/key.zig`, `examples/{live_gallery,gallery_view,runapp_demo}.zig`, `build.zig`, `desktop-host.md`, `README.md`). Under Ctrl a letter's chord is the ASCII letter the layout reported (Dvorak Ctrl+C is C, AZERTY Ctrl+A is Q's key), the physical key only when no character or a non-Latin one came; Shift+F10 with Meta held is no context request. `desktop_verify`: the snapshot free is registered before `shell.run`, and `end()` restores `VK_ICD_FILENAMES`/`VK_DRIVER_FILES` (empty counts as unset, so the next `begin` forces lavapipe again). The shell's upload clip and rgba/bgra staging are pure functions with host tests. `GalleryView` takes `Options` (a TextInput row and an echo cell in the form, `initWith`, `focus()`) and `live_gallery` embeds it on `terminal.runOpts`: arrows reach the focused control, `q`/`m` type into a text field, Shift-Tab works, a resize reuses the host's own surfaces, the echo is the TextInput's `out_sig` (`GalleryVM.setText` is gone); a host test drives the pump with a byte script. `runapp_demo` passes no sink unless `--ppm`, so `--mode window` opens the window; its header documents `--ppm`. Sabotage: each fix reverted in turn turns its test red.
- **Assorted control fixes: Avatar/Spinner/Checkbox/Tag/Breadcrumb/ComboBox/ToolBar/StatusBar/MessageBox/menu mnemonics/WindowLeaf/TabControl/FrameClock/Accordion/Stepper** (01M970B92; `src/controls/{avatar,spinner,checkbox,tag,breadcrumb,combo_box,tool_bar,status_bar,message_box,menu,window_leaf,tab_control,accordion,stepper}.zig`, `src/scheduling/frame_clock.zig`, `src/render/pixel_surface.zig`, `tools/frozen/accordion.zig.txt`, `src/cabi/spec.zig`). Avatar initials ink the fill (they were bg on bg) and are the first two grapheme clusters, not two bytes. Spinner's pixel mark follows the whole 10-frame cycle (it jumped every 8). Checkbox's bevel path draws a custom mark's own glyph. Tag's native label and StatusBar's pane text clip by width through the new `PixelPainter.drawTextTo`. Breadcrumb's native paint uses `sep()`. ComboBox `setItems` stores the clamped index and fires `on_change` once; its native paint honours `fg`. ToolBar's band is a cell background. StatusBar folds panes past the edge cap into the last span and keeps only `unit_w` and per-pane fit widths from measure, not a layout context. MessageBox draws nothing on a surface under 4 wide (the 0-wide underflow reproduced) and sizes the title by display width. `mnemonicOf` and `parseMnemonic` share one scanner. `WindowLeaf` takes `WinHandle`/`Incarnation` enums (`fromRaw` for the C ABI and raw callers). TabControl's narrow-strip guard is one helper with one cap across render, `tabAt` and paint. `FrameClock.start` returns `error{Full}`, clamps a zero duration to 1, `tFor` is `?f32`; the module doc says nothing uses it yet. `Accordion.init` returns `error.TooManySections` and leaves `_accordion` null until the first `children()` walk, so a header key or verb before it is a no-op. Stepper measures, renders and paints a billion steps in bounded time (the native rail windows around the current step). Sabotage: each fix reverted in turn turns its test red.
- **Wire ids get their own arena; `FLAG_TRUNCATED` documents both meanings** (01M970B8M follow-up, review b9 W1/W3; `src/semantic/wire_sink.zig`, `tools/frozen/header_preamble.h.txt`, `bindings/csharp/Prism/Enums.cs`). The value cut bounded one value, not the shared 1 KB name arena, so a few long fields still starved a later node's id and its verbs were withheld. `SemanticWire` now stores ids in a separate `MAX_EVENTS * ID_MAX` arena that always has room. `A11yReader` stores no ids, so it needed no change. `FLAG_TRUNCATED` now fires for a cut name/value/label as well as dropped events: the wire doc, the C header and the C# `SemanticFlags.Truncated` say both. Sabotage: ids back in the name arena -> the four-long-values test is red.
- **Terminal hosts: one platform-free input pump, Windows console Shift-Tab and non-ASCII, ESC+UTF-8, EOF is quit, resize without a double free, the Enix arm honours Options, an explicit `RunError`** (01M970B91; `src/backends/{enix_term,terminal,term_posix,term_windows,run_app,desktop_shell_wgz}.zig`, `src/scheduling/frame_gate.zig`, `src/cabi/cabi.zig`, `docs/desktop-host.md`). `enix_term.pumpInput` (with `InputState`, `InputHost`, `utf8_idle_flush`) is the one input pump over any `readByte() ReadOutcome` source: the hosted loop and the Enix loop both call it, which fixes the Enix arm's missing idle abandon of a half-open CSI or report, and gives both the Enix UTF-8 idle policy. Both `Terminal.readByte`s return `ReadOutcome`; POSIX polls (`readFd`) so a closed terminal, EOF or a read error is `.quit` instead of a 100% CPU idle loop, and Windows maps `WAIT_FAILED` and a failed `ReadConsoleInputW` the same way. The Enix arm now honours `on_keystroke`, `ring`, `quit_requested` and `quit_keys`; `raw_arrows` is the one option for both arms (`enix_raw_arrows` is gone), `max_idle_reads` left `Options` (a parameter of the private `runEnixTerminalImpl`), and `runEnixTerminal` arms `force_full` on entry. Windows console: Shift+Tab sends `ESC [ Z` (back-tab, was forward), `uChar` is UTF-8 encoded (é, CJK, AltGr €, IME) with surrogate pairs joined across records (`WinCharState`/`winChar`), and `win_key_seq_max`/`win_mouse_report_max` derive from the longest formats. The `Decoder` reads ESC + a UTF-8 lead as that text (no Escape, no U+FFFD) and a control byte or intermediate inside a CSI no longer ends it as its final byte. A terminal resize allocates the new surface pair before freeing the old (a failed init no longer leaves freed slices for the defers). `FrameGate` keeps `last_bounds` and forces itself on a size change. `terminal.RunOptions.on_loop_keystroke` hands a host-first hook a `*LoopControl` (`messageBox`, `quit`); `terminal.zig` on freestanding names `prism_app`'s `enix_terminal` in its compile error. `run_app.RunError` is the explicit set `runApp`/`runRoot` return (`BuildFailed` stands for a non-OOM error out of `buildTree`), `desktop_shell_wgz.run` maps every wgz error at its boundary (adapter, device and surface failures are `GraphicsUnavailable` on both platforms), and `cabi.runStatusOf` switches over `RunError` exhaustively instead of comparing `@errorName`. `renderToFramebuffer`/`renderToPixelSurface` answer `error.Overflow` for a pixel count past `u32` (8192x8192 cells) before allocating, `runNative` frees its window when `present` fails, `posix.T.IOCGWINSZ` replaces the hand-rolled ioctl number, and the run_app docs say the sinks write to stderr.
- **Review batch 9 on Slider/NumericUpDown caps: C can gate the built-in `set_value`, native win32 input honours the gate, a denied key is consumed** (01M970B8X follow-up; `src/cabi/cabi.zig`, `src/controls/range_value.zig`, `src/backends/win32.zig`, `c-abi.md`, `pointer-model.md`). K1: `prism_control_add_action` refused the built-in `set_value` of a Slider/NumericUpDown, so C could not gate it; with a NULL callback it now sets that action's cap (the library handler stays). K2: `onSliderScroll`, `onNudDelta` and `onNudChange` set the value with no cap check; a denied native change now leaves the model and the sync restores the thumb, the spinner's number or the EDIT text. K3: a cap-denied arrow/Home/End/PgUp/PgDn returns consumed, so it no longer moves focus. Proofs, each red with its fix removed: the add_action built-in branch; the `verbHeld` checks in the three win32 handlers (win32-verify); `stepKey` returning false when denied.
- **Review batch 9, TextArea: the caret can sit after trailing spaces, Down/Up across hard-broken rows, byte-exact native limit, bounded staging, `\r` row count, End scroll, stale affinity** (b9 S1-S4, W2, E1, E2; `src/controls/text_area.zig`, `src/backends/win32.zig`, `src/core/control.zig`). S1: `wrap` trims whitespace at the end of its text, so after "abc " the caret drew as "abc|", indentation on an empty line left it at column 0 and End stopped before trailing spaces; only a soft break trims now, the last row of a logical line runs to the real line end. S2: Down/Up onto a hard-broken row at a goal at or past its width landed on the next row's start (one Down skipped a row, Up stuck); the caret now keeps the row's end affinity. S3: `appendLine` of text inside its own buffer stages on the stack only the bytes the eviction would destroy (never inlined into `appendLine`); a line that survives is read from its slid position. S4: `measure` wraps per logical line, as the rows are drawn, so a `\r` no longer counts differently. E1: `resolveTop` uses the row the caret is drawn on (End on the last visible row no longer scrolls). E2: an end-of-row affinity is voided when the wrap width changes. W2: `NativeWidget.max_text` (`cap` units: wrong for newlines, which are two units, and for wide characters) is replaced by `text_room` (bytes the model can still take); the EDIT is limited to its current length plus twice the room, re-stated on every sync, and an edit that overshoots the byte room (a 3-byte character in one unit, a paste) is refused whole: the sync pushes the model's text back and the caret returns to where it was. Proofs, each red with its fix removed: the last row trimmed again, no affinity in `vertical`, nothing staged, `measure` over the whole slice, `resolveTop` on the next row's start, an affinity that outlives the width, the limit fixed at `cap` units (win32-verify: 259 passed, 1 skipped: the clipboard, denied to this process), the refusal removed, the caret not restored.
- **Semantic faces: Breadcrumb and closable Tag actions, names that follow their fields, `State.expanded`, RemotePane paint parity** (01M970B90; `src/controls/{breadcrumb,tag,image,tree_view,remote_pane}.zig`, `src/core/control.zig`, `src/semantic/{mirror_sink,wire_sink}.zig`, `src/backends/web/prism_web.js`, `src/cabi/cabi.zig`, `tools/frozen/breadcrumb.*`, `accessibility-web.md`, `c-abi.md`). Breadcrumb: one zero-size `.button` stub child per segment (first 16) offering `invoke` under the segment's cap, and `Breadcrumb.activate(index, caps) error{OutOfRange, Denied}!void`; navigating runs the segment's `action.handler` (kept, now reachable from Zig) then the new `on_navigate`, so `invokeAction` no longer answers `NoHandler`/`ActionNotFound` for a trail. `prism_breadcrumb_activate` calls `activate` (results unchanged); `prism_breadcrumb_on_invoke` installs `on_navigate`. Tag: `kind: union(enum) { label, closable: Action }` replaces `close_action`; the closable form's `[1]Action` lives in the tag and `control.actions` is pointed at it once the tag has an address (arrange, children, the projection's name read, the first key; a slice the C ABI installed is left alone, so `syncTagCloseAction` is gone and the keyboard and agent paths read one table); Enter/Space go through `invokeAction`, and a denied close is no longer consumed (the C ABI test that expected consumption now expects not). Names that mirrored a pub field at init (breadcrumb `segments`, image `alt`, tag `label`) are read live through `vtable.semanticName`. `State`/`TreeState` are plain structs with `expanded: ?bool` (null = not a disclosure); TreeView sets it on branch rows instead of overloading `checked`; the mirror stream is version 4 (state bits 4, 5) and `prism_web.js` writes `aria-expanded`; `SemanticWire`'s state byte stays the five bool flags (a wire reader sees null). RemotePane: `renderInto` and `paintFn` walk one `rowTokens` producer, so the pixel path draws the accent focus cue, `>`, `= value` and the `^ ` marker; `renderInto`'s bottom is `min(rect bottom, surface.h)` so rows past the surface are not counted; `hitOrdinal(..., row_h = 0)` is null; the name/value byte caps cut at a scalar (`unicode.cutScalar`). Proofs, each red with its fix removed: empty stub actions (3 breadcrumb tests); `onKeystroke` calling the handler directly (3 tests, two in the C ABI); `checked` set instead of `expanded` (2 tree tests); `paintFn` ignoring the accent flag; no `row_h == 0` guard (aborts); no surface clamp on `bottom`; `@min` name cap (splits a scalar); no `semanticName` on Image (aborts). The web proof (`aria-expanded` true/false/absent) is in `tools/web-harness.mjs`.
- **Slider and NumericUpDown keys go through `RangeValue.stepKey` and honour the `set_value` cap; Slider registers its `set_value` action** (01M970B8X; `src/controls/{range_value,slider,numeric_up_down}.zig`, `tools/gen-cabi.zig`, `tools/frozen/header_preamble.h.txt`, `pointer-model.md`, `c-abi.md`). The two identical key arm tables are one `stepKey` (Left/Down and Right/Up by a step, Home/End to the ends, PgUp/PgDn ten steps, the dead Tab/Escape arms gone). Setting the value from the keyboard was ungated while the pointer path checked `verbHeld(.set_value, caps)`; both controls gain `invoke_caps` (Button's shape) and a denied key changes nothing and is not consumed. Slider's doc claimed a `set_value` action it never registered (so `verbHeld` was vacuously true and no agent could set it by verb); `init` now registers it (a coarse step up, as NumericUpDown's). `prism_control_set_invoke_caps` accepts slider and numericupdown (was `PRISM_ERR_KIND`). Proofs, each red with its fix removed: the `verbHeld` check in `stepKey` (Slider and NumericUpDown cap tests); the Slider action registration; the two kinds in the C export.
- **Unicode tables are generated from the UCD and checked against GraphemeBreakTest** (01M970B8Y; `tools/gen-unicode.py`, `src/text/{unicode,unicode_data}.zig`, `src/text/testdata/`). `gen-unicode.py` now emits every table (zero, wide, control, the GCB, InCB and ExtPic tables) into a generated `unicode_data.zig`; nothing is pasted by hand, and a missing UCD file is a hard error. `zero` is Grapheme_Extend plus Default_Ignorable, so the sync path keeps ZWJ/ZWSP/LRM/RLM/BOM at width 0, and `wide` carries every Emoji_Presentation code point (U+2705, U+1F7E0, ...). The GCB tables are checked disjoint at compile time. The vendored GraphemeBreakTest.txt (15.1) runs through `GraphemeIterator`; it reproduced 9 failures against the old tables (skin-tone modifiers, ZWJ inside a GB9c conjunct, an RI pair followed by ZWJ), all fixed. `nextScalar` steps a stray continuation byte or 0xF8+ as one byte. Proofs, each red when undone: dropping the Default_Ignorable ranges from `zero`; Regional Indicators back in `ext_pic`; two GCB tables overlapping (compile error).
- **Console's input row runs on the shared edit core; Repl's popup seam is one optional; LineRing keeps a reserved head; TextArea End stays on a hard-broken row** (01M970B8T; `src/controls/{console,repl,line_ring,text_area,text_row}.zig`, `src/core/control.zig`, `tools/frozen/repl.zig.txt`, `c-abi.md`). Console's `input_len`/`input_caret` are an `edit.State` (`ed`), moved and edited through `edit.insert`/`deleteLeft`/`moveTo`/`load`; `setInput` and `appendInput` are the two whole-row writes Repl's history recall, completion and suffix seam now use instead of writing the fields. Repl's `popup` + `popup_layer` are one `?PopupSeam{ .popup, .layer }` (a half-wired seam is unrepresentable; the re-entrancy re-read is one optional check; the C ABI trampoline, `examples/win32_checks_view.zig` and the c-abi note follow). `LineRing` has `cap + 1` slots, so building a line on a full ring no longer overwrites the oldest live line (`get_line(0)` returned partial text). TextArea gains row affinity at a hard mid-word soft break: End keeps the caret at the end of its row instead of drawing it at the start of the next (`end_affinity`, cleared by any other move or edit; Up/Down/Home act from the row the caret is drawn on). `Control.native_edit`'s doc states a masked field returns true by design. The caret inside a grapheme cluster (drawn before it) gains its pixel-face test. Proofs, each red with its fix removed: `LineRing` with `cap` slots; End not setting the affinity; a stale seam read after the `on_candidates` hook; `inputInsert` ignoring the caret; `caretRel` not snapping to the cluster start.
- **TextArea soft-wraps long lines on the cell and pixel faces; Up/Down/Home/End move by visual row** (01M972P6V; `src/controls/text_area.zig`, `rendering-projections.md`). A row is now a wrapped screen line (`text/wrap.zig` at the inner width less the caret glyph, through `rowAt`/`rowsOfLine`), matching the win32 EDIT, so a long line no longer clips and the caret cannot leave the visible area; there is no horizontal scroll. `rowStart`/`rowEnd`/`rowNext`/`rowsBack`/`rowsFwd`, the viewport (`resolveTop`, `scrollLines`, `appendLine` tailing), `text_caret`, `caretX` and `offsetAtX` count rows; a caret at a soft break is drawn once, at the start of the next row, and one in whitespace trimmed at a break at the end of the drawn text; `measure` reports the wrapped height. Before layout (no `last_ctx`, or an empty rect) nothing wraps. `appendLine` is now safe for text that points into the area's own buffer (`appendLine(lastLine())`, or the C `prism_textarea_get_text` pointer passed to `prism_textarea_append_line`): it is staged on the stack before the eviction moves the bytes (review batch 8 T1; it tripped `edit.replace`'s assert in debug and read stale bytes in release). Proofs, each red with its fix removed: `wrapW` returning 0, the caret owned by every row it touches, `wrapW` falling back to the cell measurer before layout, `measure` counting logical lines, `appendLine` not staging an aliased argument (the Zig and C ABI tests).
- **Review batch 8: a textarea's value is cut to the wire's length byte, a realized TextArea EDIT follows `read_only` and states its limit, focus transfers never tell a loss without a gain, W4's island guards return** (b8 L1/T2/T3/L3/W1/W3/F1; `src/semantic/{wire_sink,a11y_reader}.zig`, `src/backends/win32{,_edit}.zig`, `src/core/control.zig`, `src/input/focus.zig`, `src/controls/numeric_up_down.zig`). L1: the textarea value (01M972P6N) went whole into the wire sink's 1 KB name arena, so a log of about 1 KB starved every later node of its name and id and withheld its verbs; the wire and `A11yReader` now cut a value to `VALUE_MAX` (the length field's `maxInt(u8)`) at a scalar boundary and flag the cut (`overflowed`, so FLAG_TRUNCATED). The web mirror carries the whole value by design (its own stream, no arena). T2: `EM_SETREADONLY` ran only at creation; the sync now re-applies it when `ES_READONLY` differs from the model. T3: the descriptor states a limit and the EDIT gets `EM_SETLIMITTEXT` at creation and in sync, so it refuses typing at the model's capacity instead of a key the model cuts (`TextArea.widgetFn` states it; the form was reworked by b9 W2). L3: the CRLF-to-LF rewrite on the first native keystroke is documented in the `win32_edit` header. W1: the `d.window` hoist before island routing and the GWLP_USERDATA clear before an island's `DestroyWindow`, reverted with the W3 change, are back. W3: `onNudChange`/`onNudDelta` use the new vtable-guarded `NumericUpDown.fromControl`. F1: `transfer` no longer tells a control a loss while its own gain is still unannounced (a refocusing loss handler re-enters it). Proofs, each red with its fix removed: the whole value stored (4 KB TextArea before a Button, in the wire and the reader); the sync's read-only re-apply removed and the limit send removed (win32-verify); the vtable guard in `fromControl`; the pending-gain check in `transfer`. No test for W1 (the guards cover a freed `d` and a dead window's last messages, which the dropped W3 probe could not reproduce).
- **The textarea model speaks LF: win32 converts at the EDIT push and readback, and a textarea's text is its semantic value** (01M972P6N; `src/backends/win32{,_edit}.zig`, `src/semantic/projection.zig`, `src/core/control.zig`). `win32_edit` gains `crlfToLf` (in place) and `Crlf` (the `Narrow` shape; LF in, CRLF out, CRLF input passes through uncopied). The `.textarea` push widens `Crlf` output, and `editNeedsPush`/`onEditChange` compare and hand over the EDIT's text as LF, so either form from the descriptor is accepted (`TextArea` still sends CRLF until 08d, which deletes `native_buf` and the temporary LF view in `applyEnChange`). The semantic projection now reports a `.textarea`'s text as its value, like `.edit`. Proofs, each red with its fix removed: `crlfToLf` dropping every `\r`; `Crlf` inserting `\r` unconditionally; `applyEnChange` comparing without the LF view; the projection restored to `== .edit`.
- **Windows tooling: bounded message formatting, MSVCRT argument quoting, one job-contained launch for conpty-run and win32-drive, honest capture paths and timeouts** (01M970B8Z, with review batch 7 C1/C2; `tools/{win32_proc,conpty_run,win32_drive}.zig`, `tools/nvda/{prismdrive.py,win-nvda.ps1}`, `scripts/conpty-check.sh`, `bindings/csharp/{win-uia-check,win-embed-check}.sh`, the C# README.md, `build.zig`). New `tools/win32_proc.zig` (imported by both tools) holds the std.os.windows process types, the kill-on-close job, `launchInJob` (create suspended, assign to the job, resume; the child is terminated when the assignment fails), the `CreateFileW` failure check, `boundedPrint` and `quoteArg`. `print ... catch buf[0..]` wrote the undefined buffer on overflow; it now truncates (`Writer.fixed`, `buffered()`). `quoteArg` did not double backslashes before a quote, so `"C:\some dir\"` swallowed the next argument; it follows the MSVCRT rules, host-tested in `zig build test` (a new root in the tools' section of `build.zig`). win32-drive no longer continues when its job cannot be made (exit 2) and starts every child through `launchInJob`; `outPath` returns null on allocation failure and the capture or save fails its check (it used to write a bare `x.png` in the cwd and report success); a page's layout text now has its own check. `conpty-check.sh` no longer runs `taskkill /F /IM` (it killed every instance machine-wide; the job object reaps this run's children). `prismdrive.py` stops polling on a 60 s command timeout and logs `err <n> timeout`, so a later `sync` goes unanswered instead of vouching for a state never reached. `win-uia-check.sh` and `win-embed-check.sh` report env.sh's exit 77 (no dotnet) as 2, could not run, as their headers say; the C# README lists which scripts source env.sh (not `win-nvda-check.sh`). Header docs: win32-drive's usage names `--web-demo`, win-nvda.ps1 lists the `dialogs` action. Proofs, each red with its fix removed: the old `quoteArg` (host test), a `boundedPrint` that drops the text on overflow (host test); the Windows runs were checked on this host through interop (win32-drive 182 passed; conpty-run quoting and timeout kill).
- **TextArea is the multi-line editor: one contiguous buffer (`TextAreaTyped(cap)`), selection and clipboard, a caret-following viewport, byte-capacity log append; C ABI and C# follow (major 5)** (01M972P6R; `src/controls/text_area.zig`, `src/cabi/cabi.zig`, `tools/frozen/textarea.*`, `bindings/csharp`, `examples/win32_checks_view.zig`, `src/backends/win32_edit.zig`). The fixed `[max_lines][line_cap]` grid, `sig_buf` and `native_buf` are gone: the text is one `\n`-separated slice of `cap` bytes (`TextArea` is `TextAreaTyped(4096)`), edited through `text/edit.zig`, drawn through `text_row.zig`, LF on every face (the temporary LF view in `win32_edit.applyEnChange` and the projection test's `\r` strip are deleted). Selection spans lines; Shift+arrows, Home/End (Ctrl: the document), PageUp/PageDown, Delete, Ctrl+A/C/X/V work; Up/Down keep the goal column. The viewport is `view_off` plus a `.caret`/`.free`/`.tail` mode resolved by one function the cell render, the pixel paint and `text_caret` share; the wheel now scrolls an editor too. `appendLine` evicts whole oldest lines by bytes, keeps a reader's caret and selection, and notifies once. Zig migration: `TextAreaTyped(lines, line_cap)` becomes `TextAreaTyped(bytes)`; `lineSlice(i)`/`num_lines` become `lineAt(i)`/`lineCount()`/`lastLine()`; `on_change` gains the `text` parameter; `read_only` now refuses software-face edits; `setText` returns `error{TooLong}` only. C ABI (inside major 5, no version moves): `prism_textarea_on_change` takes `prism_str_fn`, `set_text` is `PRISM_ERR_ARG` only over `PRISM_TEXTAREA_CAP`, `get_text` borrows until the next mutation, `prism_textarea_append_line` is new, `Node.void_cb` and `onVoidChangeTrampoline` are deleted. C#: `TextArea.Changed` is `Action<TextArea, string>`, `AppendLine(string)` is new. Proofs, each red with its fix removed: `notify` not skipping `.rejected`; `vertical` clearing the anchor; `vertical` dropping the goal column; `resolveTop` ignoring the caret; the `read_only` guards; a notify per eviction; `shiftView` skipped; the signal written only on a pointer/length difference or not reconciled; `nativeEditHook` without its equality test; `setText` without the capacity check; `appendLine` always moving the caret.
- **The textarea model speaks LF: win32 converts at the EDIT push and readback, and a textarea's text is its semantic value** (01M972P6N; `src/backends/win32{,_edit}.zig`, `src/semantic/projection.zig`, `src/core/control.zig`). `win32_edit` gains `crlfToLf` (in place) and `Crlf` (the `Narrow` shape; LF in, CRLF out, CRLF input passes through uncopied). The `.textarea` push widens `Crlf` output, and `editNeedsPush`/`onEditChange` compare and hand over the EDIT's text as LF, so either form from the descriptor is accepted (`TextArea` sent CRLF until 01M972P6R). The semantic projection now reports a `.textarea`'s text as its value, like `.edit`. Proofs, each red with its fix removed: `crlfToLf` dropping every `\r`; `Crlf` inserting `\r` unconditionally; `applyEnChange` comparing without the LF view; the projection restored to `== .edit`.
- **Review batch 7 on the pickers: a Pagination page change re-measures, `PrismTree.SetFocus` rethrows, `FocusRing` notifies after both focus writes, PropertyGrid's dead Tab branch is gone** (01M970B8Q follow-up; `src/controls/{pagination,property_grid}.zig`, `src/input/focus.zig`, `bindings/csharp/Prism/PrismTree.cs`). The windowed strip's width depends on the current page, so `setPage` and a bound signal now invalidate `.measure` (they invalidated `.visual`: a Right press at page 1 of 100 left a 16-column rect for an 18-column strip and the current `[2]` was clipped). `SetFocus` runs a PropertyGrid commit handler inside the native call (the old focus cue is cleared, which commits), so it now calls `RethrowIfParked` before the status, as `SendKey` does. `FocusRing.move`/`focus` wrote the loser's flag, called its `on_focus`, then wrote the winner's; a handler that refocused left two controls lit. Both flags are now written first, then the loss and the gain are notified. The PropertyGrid `.tab` branch in its keystroke handler was unreachable (the ring takes Tab; the commit is the focus loss), so it and its header sentence are removed. Proofs, each red with its fix removed: `.measure` back to `.visual` in `setPage` and in `bindPage`; `RethrowIfParked` dropped from `SetFocus` (xunit, a throwing commit handler); the loss notified between the two writes (a refocusing handler).
- **TextInput is single-line only, on the shared edit core** (01M972P6H, part of the major-5 break; `src/controls/{text_input,text_row,controls}.zig`, `src/text/edit.zig`, `src/render/pixel_session.zig`, `src/controls/property_grid.zig`, `tools/frozen/textinput.*`, `src/cabi/cabi_test.zig`, `c-abi.md` §9j, `rendering-projections.md`). `multiline`, its line helpers, `renderMultiLine`, the `text_multiline` vtable entry, `TextInput.clipboard_buf/len`, `out_prev` and `prism_textinput_set_multiline` / C# `TextInput.Multiline` are removed (migration: create a `TextArea`); the fields `len`, `caret`, `sel_anchor` are `ti.ed.len`, `ti.ed.caret`, `ti.ed.anchor`. Every edit goes through `edit.insert/deleteLeft/deleteRight`: an edit that does not fit is refused whole (no change, no `on_change`), and `out_sig` is published with `Signal.replace` before `on_change` when the core reports a change or the signal no longer reads the buffer. New keys: Delete and Ctrl+A. Cut/copy/paste use `core.clipboard`'s one slot, so text copied in any text control pastes into any other (it was per `TextInputTyped(cap)` type); a masked field copies nothing and cut only deletes. `setText` cuts at a scalar boundary. One row renderer, `text_row.zig` (`renderRow`, `paintRow`, `caretAdvance`), draws the caret before the cluster it is inside (a caret inside a cluster was invisible). `edit.replace` is alias-safe: `bytes` may be any slice of the live text, overlapping the tail or the replaced span (review batch 6 E1; `replace(0,1,buf[2..4])` on "abcd" gave "bcbcd", a shrinking `replace(0,3,buf[1..2])` gave "dd"). Proofs, each red with its fix removed: `notifyChange` ignoring `.rejected`, `sig.set` for `replace`, `on_change` before the signal, no pointer/length reconcile, the masked-copy guard, the caret `==` test, the alias branch of `replace` (plus an exhaustive model test).
- **Win32 realize and widgets: explicit realize errors, table-full before `CreateWindowExW`, one entry-ownership union, scroll math helper, NumericUpDown typing, toolbar caps, themed disabled ink, `fromControl` casts, sash grip in core layout** (01M970B8V, with review batch 5/6 notes; `src/backends/{win32,win32_scroll,win32_theme,win32_activation,win32_overlay,win32_tabpage,win32_edit,win32_realize,win32_wide,win32_sash}.zig`, `src/core/layout.zig`, `src/controls/{button,checkbox,radio_button,context_menu,tool_bar,tab_control,split_view}.zig`, `src/render/pixel_surface.zig`, `build.zig`). `Window.realize(parent, c)` takes its parent (no swapped `self.hwnd`) and returns `error{ OutOfMemory, WidgetTableFull }`; a tab page, rebar, scroll host or sash no longer swallows them, invalid UTF-8 text is an empty caption (`Wide.initOrEmpty`), and the table is checked before the control's first window (a ToolBar needs a slot per button, `realize_plan.slotsNeeded`), so no window is created and then lost. `WidgetEntry.role` (`owns_hwnd`, `parent_reaps`, `shares_hwnd_with`, `sash`) and one `freeHeap` serve `destroyEntry` and `deinit` (a nested ScrollViewer's host data used to leak on a rebuild); `present` tears the previous realization down first (`teardownRealization`); `debug_layout` is private and driven by `PRISM_WIN32_DEBUG_LAYOUT`. New host-tested `win32_scroll`: a thumb drag reads `nTrackPos` (it read the 16-bit HIWORD, negative past 32767 px), `SB_LINE*` moves a line of text (it moved 1 px), `atBottom` is `pos + page > max` (the follow-tail test was off by one). A NumericUpDown's typed buddy text reaches the model on `EN_CHANGE` (in range; otherwise left to the user) and the sync leaves the caret alone; the arrows step the model and veto the OS's own step. A toolbar button click presents its own `invoke_caps`. Rebar bands are captioned by their own child's index. `reprimeForDpi` bumps `LayoutContext.generation` (`reprimeMeasure`, also on `present`), a failed `open` restores the thread's DPI context, `cyMinChild` is DPI-scaled. Themed disabled ink is the first of `bevel_dark`/`bevel_light`/`border` that is neither `fg` nor the fill, else `fg` blended halfway to the fill (the old `border` equalled `fg` in every preset); `colorToGdiRgb(c, role)` resolves `.default` as ink or background. `Button`, `Checkbox`, `RadioButton` and `ContextMenu` get vtable-guarded `fromControl`, replacing the `@fieldParentPtr` keyed on a `WidgetKind` any control can report; `win32_tabpage.pageRect` is gone (`TabControl.pageRect`); the sash grip width is `layout.sashGripPx`, so `pixel_surface` no longer imports `split_view`. Review notes: a press inside one non-activating shell posts (`WM_PRISM_DISMISS_OTHERS`) the close of every other non-activating surface, sparing its own; the flyout-island test presses the Button and asserts it fired; the reconcile close-inside-a-pass test and the legacy-leaf test no longer depend on foreground or an undefined `*Window`; `realize_tab_owner` is gone; `tool_bar.zig`'s cap comment now says what happens (truncation). Not reproduced, dropped: batch 6 W3 (destroying a captured island sent it no WM_CAPTURECHANGED on this Windows, so no nested sync ran; the test's probe saw a cut table either way), item 8 (mixed-DPI measure: the host has one monitor), item 9 (`ReleaseDC` against the wrong HWND frees a screen DC on this Windows, 50 calls leaked no GDI object), review F3 (`WM_PARENTNOTIFY` reaches the top level once through a forwarding host; the OS tells only the immediate parent). Proofs, each sabotaged red and reverted: i16 track position, `>=` bottom, `theme.border` ink, `@fieldParentPtr` activation (host); and, on Windows, the table-full, re-present, nested-heap, NumericUpDown, toolbar-cap, rebar-pairing, generation, open-DPI, dismiss-others, inside-pass-close, line-step, OOM-propagation and invalid-text tests.
- **Pixel-measure rule, part 2: avatar, spinner, separator, vertical progress, combo box, TextArea, popup, completion popup, radio pad, ScrollViewer gutter/wheel/drag** (01M970B8R; `src/controls/{avatar,spinner,separator,progress_bar,combo_box,text_area,popup,completion_popup,radio_button,scroll_viewer,repl}.zig`, `src/core/layout.zig`, `examples/win32_{checks_view,popup_demo}.zig`). Each control measures what it paints under a pixel look, through the ctx helpers: Avatar `textWidth + 2·fieldInset` by `nativeControlH` (its disc radius is `(side-1)/2`, so `fillCircle`'s 2r+1 span no longer spills a row past the rect); Spinner the glyph cell + `control_pad` + label (the span `paintFn` lays out); a vertical Separator 2 px (the groove); a vertical ProgressBar `scrollbarThick()` (1 px left no fill under the bevel inset); ComboBox `+ 2·fieldInset + max(scrollbar_thick, row)`; TextArea `nativeLinesH(lines)` high (and `2·fieldInset` wider); RadioButton's label pad keys on `ctx.pixel != null` (the software pixel context never set `unit_w`). `LayoutContext.boxInset()` is a bordered box's per-side room (`fieldInset()` pixel, 1 cell). `Popup` records it in `measure` (`inset`) and `arrange` places the child by it; `Popup.rectFor` and `CompletionPopup.rectFor` take the inset / `ctx` (the Repl passes its last measure context and a line-height input row). The CompletionPopup item reproduced (a pixel Repl popup was 6 px tall, clipping all but one row). ScrollViewer: one `gutterWidth()` (`scrollbarThick()`; a context with no `PixelMetrics` keeps a `textWidth(" ")` strip) read by the viewport, `contentViewFn`, `gutterGeom` and paint, so the last columns scroll into view and Left/Right are no longer declined; a wheel delta short of a whole unit is taken unless already at that limit (`pointer-model.md`'s at_limit rule); the gutter vanishing mid-drag clears `dragging`. A native ScrollViewer gutter is now `scrollbar_thick` px wide, not one text cell. Tests, each red with its fix removed: one per control measuring under `layoutContextNative` and painting inside the rect (vertical progress fill non-empty, all 3 TextArea lines paint, Repl popup rows paint), and the three ScrollViewer cases.
- **Pickers and indexed controls: the TimePicker minute field is reachable, month/day/hour are checked types, ColorPicker routes every key through `on_change`, Pagination windows, Stepper marks its current step, PropertyGrid navigates and edits safely** (01M970B8Q; `src/controls/{time_picker,date_picker,calendar,color_picker,pagination,stepper,property_grid,image}.zig`, `src/core/control.zig`, `src/input/focus.zig`, `src/semantic/{wire_sink,mirror_sink}.zig`, `src/controls/remote_pane.zig`, `src/cabi/cabi.zig`, `focus-model.md`). New `Control.on_focus(gained)`, called by `FocusRing` on a real change of `focused`. TimePicker: `wants_tab` (Tab hour to minute, declined on minute, Shift+Tab the ring's) and `active` resets to hour on focus arrival, so the minute field was reachable only by accident before; `hour: u5`/`minute: u6`, and `setHour`/`setMinute` clamp as `init` does (they used to wrap by modulo). Calendar `month` and `SemanticValue.date.month` are std's `Month` (the wire decoders reject month 0 and >12), `selected_day` is `?u5` (0 only at the signal / semantic edge), `Calendar.showMonth` clamps and writes the day back, `DatePicker.advanceMonth(.prev | .next)` and `getMonth()` return the enum; the header paints at the stored `_header_h` (review batch 5 F12). ColorPicker stores a palette `index` (`selected()` derives the colour); Home/End skipped `on_change`, and `setSelected(.default)` selected black and fired. Pagination shows `< 1 ... 49 [50] 51 ... 100 >` (first, last, current and its neighbours; measure is O(1) and sized from the numbers actually drawn; the next arrow always draws); `setPageCount`/`setStepCount` normalise, clamp, invalidate. Stepper draws the current step bracketed (`[2]`) and, natively, as a ring (it looked completed); the last marker is no longer clipped; the count saturates to `u32`. PropertyGrid: `state: union(enum) { idle, editing: TextInput }`, `setSelected` (the C ABI's `prism_propertygrid_set_selected` uses it), Up/Down/Home/End row navigation, the native paint draws the edit buffer and caret, the cell caret sits at the field's caret, a value over 256 bytes is not editable (it was truncated mid-character and committed), `commitEdit` re-checks the row, Tab and focus loss commit. Image's source is one `src: ?Source` (set only by `bindPixels`/`bindPixelSlice`; `hasSource()`). Plain `+` on u16 coordinates in Calendar, DatePicker, ColorPicker and Image's frame is `+|`. Proofs, each red with its fix removed: `wants_tab` dropped and `on_focus` dropped (TimePicker through `FocusRing`); `advanceMonth` not rolling the year; ColorPicker Home/End writing the index directly, and `setSelected` falling back to black; the window's ellipsis off, the next-arrow reservation off, `setPageCount` not invalidating; the Stepper cell bracket off, the done-fill on the current step, the span without the marker, the `u32` saturation as `@intCast`; row navigation's start row, the 256-byte guard, Tab's commit, the focus-loss commit, the caret at the end, the `rows.len` re-check, the edit paint; the F12 header height from the font; `setHour` as modulo.
- **Row keys: a cell-look `List` leaves PgUp/PgDn to the enclosing ScrollViewer; Ctrl/Alt chords are not row keys** (review batch 6 R1/R2, 01M970B8P; `src/controls/{scroll_cursor,list}.zig`). A cell List has no window of its own (`viewportRows()` is every row), so `stepRow` made PgDn behave as End and a 200-row List in a ScrollViewer jumped to its last row instead of paging the view; the List now passes viewport 0 in the cell look and `stepRow` returns null for PgUp/PgDn at viewport 0 (Home/End still move the selection). `stepRow` also returns null for a chord with Ctrl or Alt held (Shift still steps), so Ctrl+PgDn and the like reach an ancestor. Tests, red with the fix removed: the List Home/End/PgUp/PgDn test (cell PgUp declines; the old assertion expected the jump) and the `stepRow` modifier and viewport-0 cases.
- **Native calls that fire callbacks rethrow what the callback parked** (review batch 6 C1, with 01M970B8S; `tools/frozen/{breadcrumb,contextmenu,tableview,treeview,repl}.ctrl.cs.txt`, regenerated C#). `Breadcrumb.Activate`, `ContextMenu.Activate` (same defect, not on the list) and `SendKey` on TableView, TreeView and Repl call `Tree.RethrowIfParked()` before the status check, as the 16a setters do. Tests, each red with the line removed: Breadcrumb/ContextMenu `Activate` (Invoked handler throws), `TableView.SendKey` (CellInvoked throws on Enter), `Repl.SendKey` (OnEval throws on Enter). `TreeView.SendKey` has no managed callback to fire (Context arrives through the pointer or the tree's focus routing, not the control's `on_keystroke`), so its rethrow is for consistency and untested. New test of the real `TreeView`/`TableView` `Context` registration (handler added: Menu key taken and delivered once; removed: not taken), red with the hook never installed.
- **C# and script dedup** (01M970B8S; `bindings/csharp/{Prism/Native/Trampolines.cs,Prism/Signals/StringSignal.cs,Prism/Enums.cs,env.sh,Shared/LockApp.cs,*.sh}`, `scripts/{serve-repo,web-check}.cjs`). Trampolines: `Target<T>`, `Guard` (parks, swallowing a failing park), `Utf8(ptr, len)` (the five decode sites and `StringSignal.Value`) and `WriteUtf8Truncated`; `Eval` and `Complete` share one `TextHook` body. `Limits.MaxActions` aliases `NativeMethods.MaxActions`. One `scripts/serve-repo.cjs <host> <port>` replaces three repo servers (web-check requires it). One sourced `bindings/csharp/env.sh` holds the dotnet resolution and per-tree cache block for test.sh, pack.sh and every win-*.sh (win-embed/uia-check previously used a different cache; pack.sh and the win scripts hardcoded `~/.dotnet/dotnet`). One `Shared/LockApp.cs` linked into Prism.UiaCheck and Prism.Sample.Embed. Test: `StringSignal_Value_round_trips_empty_and_multibyte_text` (red with `Utf8` off by one; 7 Repl/Console/TextInput/PropertyGrid tests went red too).
- **Review fixes for pixel text: a scrolled atlas line is drawn cut at the band, a huge `px_size` is `SizeUnsupported`, a superseded pending face is dropped** (01M970B8K review; `src/render/{glyph_atlas,pixel_surface,pixel_session,ttf,font}.zig`, `src/controls/scroll_viewer.zig`). `drawTextAtlas` no longer skips the atlas line that straddles the band's top edge (`drawTextPixelAtlasAt` takes a signed line top), so a ScrollViewer whose band origin aligns to the bitmap grid no longer blanks the first 1-3 rows of atlas text; only the bitmap blit still skips a straddling line. `ttf.Error.TooLarge` (a bitmap over `max_raster_dim`) is split from `OutOfRange` (a gid past numGlyphs), and `fromTtf` maps it to `SizeUnsupported` instead of skipping every glyph into an empty atlas. `resizeScaled` with `scale_bitmap = false` clears a face a failed earlier call left pending. Two assertions that could not fail now discriminate.
- **Row keyboard: one `stepRow` (Home/End/PgUp/PgDn), `List` reads its selection through one source, a shared context anchor** (01M970B8P; `src/controls/{scroll_cursor,list,table_view,tree_view}.zig`, `tools/frozen/list.zig.txt`, `src/cabi/spec.zig`). (1) `List`, `TableView` and `TreeView` each open-coded Up/Down/`j`/`k` and none had Home/End/PgUp/PgDn; `scroll_cursor.stepRow(ks, cursor, len, viewport)` is the one row-key step (a page is `pageRows(viewport)`; no cursor: forward keys land on the first row, backward on the last; an empty list is null). (2) `List.selected` + `selected_sig` are one `sel: union(enum) { local: ?usize, bound: *Signal(usize) }` read only by `selectedIndex()`; a bound value `>= items.len` reads as none. Enter and Down/Up read the raw local, so a bound signal set externally to 2 confirmed row 0 and Down moved the highlight up; `setItems` clamped the local and not the signal, so the two disagreed after a shrink. The C ABI keeps `Signal(usize)`/`prism_list_bind_selected` (no optional signal kind). (3) `scroll_cursor.contextAnchor` is the keyboard context request's anchor (bottom-left of the cursor row's shown rect, else the request's point) for TableView, TreeView and the new `List.on_context` (`fn(*Control, row: ?usize, x, y, ctx)`, Zig only; a pointer request selects the row under it). Tests, each red with its fix removed: `List: a signal-bound selection is the one source` (onKeystroke reads the local), `List: Home/End/PgUp/PgDn` (the End arm dropped), `List context request` (the anchor ignores the row rect); `stepRow`/`contextAnchor` tables and the TableView/TreeView paging tests.
- **C# generated and frozen wrappers: setters rethrow parked exceptions, the minor-version gate, `Repl.OnCandidates = null`, `Clicked`/`Context` registration failures, `TableView` row validation** (01M970B8N; `tools/gen-cabi.zig`, `tools/frozen/{button,list,repl,tableview,textarea,textinput,treeview}.ctrl.cs.txt`, `bindings/csharp/Prism/{Controls/Control,Native/NativeMethods,PrismException}.cs`, `c-abi.md` §4/§10a). (1) A setter whose native call can fire a callback (`Slider.Value = 7` -> `on_change`) left the handler's exception parked for the next unrelated call; the generator now emits `Tree.RethrowIfParked()` before the status check for every setter of a control with a callback, and `TextInput.Text`, `TextArea.Text` and `List.SetSelected` do the same. (2) Only the ABI major was gated: `gen-cabi` emits `NativeMethods.AbiMinor` (the header's `PRISM_ABI_MINOR`) and `CheckAbi` throws `PrismAbiException` (new `ExpectedMinor`) for a lower native minor; the old reported-minor property is `NativeAbiMinor`. (3) `Repl.OnCandidates = null` never unwired the native seam, so Tab stayed consumed and `OnComplete` never fired; it now calls `prism_repl_on_candidates(Handle, null)`, clears the registered flag and keeps `Popup` (a later re-wire reuses it). (4) `Button.Clicked +=` leaked a managed action slot when native registration returned `PRISM_ERR_FULL`; the slot is released (`Control.ReleaseActionSlot`, shared with `AddAction`). (5) `TreeView`/`TableView` `Context +=` combined the handler before registering the hook, so a throwing registration left the first-handler flag false forever; both events share `Control.AddContextHandler`/`RemoveContextHandler`, which register first. (6) `TableView` constructor: a null row is an `ArgumentNullException` and a row with more cells than columns an `ArgumentException`, each naming the row index (a short row is still padded). Tests: `GeneratedWrapperFixTests.cs`, each red with its fix removed: no `RethrowIfParked` in `Slider.Value`, in `List.SetSelected`, in `TextArea.Text`; the minor comparison dropped; the native unwire dropped; `ReleaseActionSlot` dropped; the hook registered after the combine; the null-row check dropped. The vacuous `Assert.NotNull(tree.Text())` in `GeneratedControlsTests` and `DescriptorArrayControlsTests` now assert painted content, and the RadioButton test asserts alpha's `Changed` fired. Not separately provable: `TextInput.Text` rethrow (`set_text` does not fire `Changed` today, so the emitted guard is defensive).
- **Semantic projection: names, refusals, truncation** (01M970B8M; `src/semantic/*`, `src/core/{buf,control}.zig`, `src/controls/{text_block,rich_text,tab_control,completion_popup}.zig`, `src/backends/{web_core,run_app}.zig`, `src/input/hit_test.zig`, `src/cabi/cabi.zig`). A `TextBlock` is a `.label` named by its text (its own `name` wins; a bound signal is read fresh) and a `RichText` by its runs joined (`PLAIN_CAP` 512, the same string its native widget carries): both used to project with an empty name on every sink. The projection attenuates a node's verbs by the viewer's caps ONCE (`core.VerbSet`) and hands every sink `verbs` plus `actable` instead of raw `actions` + `caps`; the four per-sink filter loops are gone. `invokeAction` answers `error.Disabled` for a `sem_state.disabled` node (a click, Enter, an `act` and `prism_control_invoke` no longer run a disabled control's handler) and `error.NoHandler` for an action nothing is wired to; `catch {}` callers are unchanged; `prism_control_invoke` maps `Disabled` to `PRISM_ERR_STATE` and keeps a NULL-callback action a cap-gated `PRISM_OK` (the documented C contract). TabControl's tab stubs advertised `{scroll}` with no handler and now select their tab. `SemanticWire` no longer clips an automation id the name arena has no room for ("deleteall" stored as "del" with verbs still disclosed): the id is dropped, the verbs withheld, `bad_id` + `overflowed` set; `Reader` refuses a state byte with a bit the layout lacks. `FixedBuf` clamps on a scalar boundary and keeps `truncated`; `SemanticText` reports it and `runSemantic` / the web `.semantic` arm print a trailing "... (truncated)" line; `A11yReader` raises `overflowed` for any short copy, narrates a field's live value and `selected`, and `narrate` returns `{ text, truncated }`. `resolveProjected` / `resolveByKey` take distinct `Ordinal` / `MirrorKey` types; `SemanticMirror.begin()` returns a `Building` token that `finish` consumes and `finish` a `Sealed` one for `setGeneration`; a mirror rebuild that ran out of memory retires the generation (an act on it answers stale); the mirror's verbs byte has a compile-time cardinality check. A `CompletionPopup` candidate the name arena cannot hold whole ends the face instead of getting a cut stub. Dedup: one `core.formatTyped` for the two human-facing sinks, `FixedBuf.push` / `SliceBuf` for the clamped appenders, `std.enums.fromInt`, `std.mem.readInt` / `writeInt`, the unreachable `MAX_VERBS` / `MAX_ENTRY_VERBS` guards deleted. `State` stays flat (the generated C ABI test reads `e.state.selected`); `State.of(tree, focused)` copies `TreeState` whole by reflection and a comptime check pins `State` to `focused` + `TreeState`'s fields in order, so a new flag cannot be dropped. Sabotage per test: remove `semanticName`; drop the `Disabled` check; compute `id_ok` from the input length; tab stub `handler = null`; a byte clamp in `FixedBuf`; `truncated` never set; `overflowed` never set in the reader; narrate without value / `selected`; `stateFromByte` truncating; no room check in the popup; no retire on the OOM path; the adapter passing every verb to the sinks.
- **`text/edit.zig`: one editing core and one in-toolkit clipboard slot** (01M972P6F; `src/text/{edit,text}.zig`, `src/core/clipboard.zig`). `edit` holds the buffer-editing functions every text control will share (`State { len, caret, anchor }`, `replace` as the single writer with its refuse / unchanged / changed order, `insert`, `deleteLeft/Right` by scalar, `load` cut with `cutScalar`, `moveTo`, `left/right`, `lineStart/lineEnd`, `encode`). `clipboard.copy`/`pasteText`/`clearSlot` are the one slot (`slot_cap` 4096; a longer text is refused and the slot kept, the host sink still gets it). No control uses them yet (08b, 08d, 08 migrate). Proofs, each red with its fix removed: deleting the selection before the room check, no `eql` test, one-byte steps, a byte clamp in `load`, anchor reset on extend, truncating `copy`.
- **Win32 flyout islands: a press inside a non-activating popup no longer light-dismisses it first** (01M970B8HX fix; `src/backends/win32.zig`). `onIslandPointer` ran `onOutsideClick` for every island, including one inside a popup shell, so a press on `Popup(Card(Button))` released the shell content (the island HWND and its `OwnerDrawData`) before routing into it. Only an island whose root is the main window dismisses now. Proof: the Windows test pressing that island; with the guard removed the win32-verify exe aborts (exit 3).
- **Console/Repl: empty lines after a wrap, anchored scrollback, shared `LineRing`, scalar-safe clamps, history reset** (01M970B8J; `src/controls/{console,repl,line_ring}.zig`, `src/text/unicode.zig`, `tools/frozen/{console,repl}*.txt`, `pointer-model.md`). `LineRing(cap, line_cap)` backs the Console scrollback and the Repl history; `push` clears the slot first, so `appendLine("")` after the ring wrapped is an empty line (it re-showed the evicted one), and `prism_console_flush` (now `Console.flush`, a no-op unless a line is partial) no longer adds a phantom line; Repl's echo commits through `endEchoLine`. A scrolled-up Console keeps its lines as output arrives (`scroll_up` rises per committed line, to the oldest); `scroll_held` is gone. `onWheel` is `wheelRows` (no `minInt` negation overflow; partial-row deltas consumed unless at the limit). `unicode.floorScalar`/`cutScalar` back every byte clamp in Repl (completion, suffix, history entries, the out_sig copy) and Console's wrap. An empty submit ends history browsing; `setPrompt` invalidates. `lineSlice`/`histSlice` return `?[]const u8`.
- **Pixel text: `FontMetrics.face` union, atlas baseline and descenders, glyphs blend instead of erasing, clip fixes, pending metrics, stable `AtlasCache`** (01M970B8K; `src/render/{glyph_atlas,pixel_surface,pixel_session,framebuffer,font,ttf}.zig`, `src/controls/{button,checkbox,scroll_viewer,tag,table_view,remote_pane}.zig`, `src/backends/run_app.zig`). `FontMetrics.face` is `.bitmap` (a `BitmapFont`) or `.atlas`; `glyphDraw`, `atlasGlyphDraw`, `dummyGlyph` and `PixelSurface.atlas` are gone, so an atlas session's cell look and paint-less controls draw (they used to leave stale frames or nothing) through the bitmap face it keeps for the grid (`PixelSurface.cell_metrics`), and `CellAdapter` clamps the cell to at least 1 px. `BitmapFont` stores its source box (`src_w` <= 8, `src_h` <= 16) and `scale`; `cellW()`/`cellH()` are methods and `bitmapMetrics` derives line height and advance from them. `GlyphAtlas` gains `ascent`/`descent`/`line_gap` (hhea) and places ink at `ascent - bearing_y` (signed), so descenders hang below the baseline instead of being drawn at the line top; glyphs blend over the pixel under them (no per-glyph bg fill erasing the previous glyph, ink clipped to `[x, clip_x1)`), and `drawTextPixel`/`drawText` take `bg: ?Rgba` (null = ink only; Button's gradient label and Checkbox's hovered mark use it). Entry fields widen to `u16`/`i16`; `fromTtf` returns `error.SizeUnsupported` instead of panicking or cropping, skips a glyph the rasterizer refuses (09a), keeps no entry for a missing space (advance `px/4`), frees a bitmap when staging fails, and takes `fromTtfOpts(.{ .max_sheet_w })`; atlases are built through `GlyphAtlas.init`, which checks the sorted tables. `PixelSession.setMetrics` stores a pending face that `resize` commits after its allocations succeed (and bumps `LayoutContext.generation`); `AtlasCache` allocates each atlas separately so a returned pointer survives later misses; `drawTextAtlas` no longer draws when its clip ends above the line; `wheelToArea` saturates. Callers of `BitmapFont.cell_w`/`cell_h` use `cellW()`/`cellH()`.
- **One ctx sizing rule + `LayoutContext.generation`; pickers, headers, sash, ScrollBar, Image measure what they paint** (01M970B8H; `src/core/{layout,control}.zig`, `src/render/pixel_surface.zig`, `src/controls/{time_picker,calendar,date_picker,color_picker,accordion,expander,split_view,scroll_bar,image}.zig`, `rendering-projections.md`). `LayoutContext` gains `nativeLinesH`, `fieldInset`, `scrollbarThick`, `indicatorW` and a host-bumped `generation` the measure memo compares, so an in-place metric change is re-measured. TimePicker, Calendar, ColorPicker and DatePicker measured cell constants as pixels (a 1 px TimePicker, the calendar 1 px under its header); they now measure from the context, DatePicker arranges the calendar below its `nativeControlH` header. Accordion and Expander store the measured header height for arrange and paint (the arrow width goes through `textWidth`). SplitView: `layoutContextNative` sets `sash_px` to the new `SplitView.gripPx`, and the paint draws exactly `sashRect()`; `setRatio` stores the ratio when the pool is exactly twice the pane floor; the cell render draws all `divider` columns or rows; `setMinRatio` holds the minimum to [0, 0.5] and a NaN ratio reads as 0.5. ScrollBar measures `scrollbarThick` across and never more than offered along; Image's placeholder rows go through `line_height` and stay within avail.
- **Review fixes for RangeValue and Signal.setOwned** (01M970B8D, 01M970B8CV; `src/controls/{date_picker,calendar,scroll_bar,numeric_up_down}.zig`, `src/reactivity/{signal,computed}.zig`). DatePicker month navigation compares the raw stored day (new `Calendar.rawDay()`), not the read-clamped `currentDay()`, so Jan 31 -> Feb -> Mar settles on 28 instead of returning to 31 and a bound day signal is written back to 28 (the read-clamp had made the old `> max` test unreachable). `ScrollBar.setValue(NaN)` goes to the low end like `clampedValue()`/`RangeValue`, not 1.0. `Signal.setOwned` is declared only for a `[]const u8` signal (`void` otherwise, so a call on `Signal(u32)` is a compile error while the wasm32 `refAll` reference still compiles), and a write whose content already equals the value no longer notifies even when `buf` differs (buf and len follow silently). Two asserts that could not fail were removed or made exact (the Computed `needs_render` check; NumericUpDown `1e20` now expects `"100000000000000000000"`). Proofs, each red with its fix removed: `currentDay()` in the month compare; `setValue` without the NaN arm; `setOwned` always replacing.
- **Win32 overlay shells and menus: closed shells release their widgets, reused shells re-layout, a failed OS menu closes through the model, light dismiss everywhere, shell children reach the model** (01M970B8HX; `src/backends/win32{,_overlay,_realize,_tooltip,_notify}.zig`, `rendering-projections.md` §3a, `popup.zig`). (1) A shell's realized widgets are recorded as a `[first, last)` range of `widgets[]`; closing the surface (and evicting a full registry's hidden shell) destroys those entries and compacts the list, keeping only the HWND, and a reopen realizes afresh, so a host that frees a closed Popup no longer leaves `sync` reading it. Control ids and `tab_owner` are widget indices, so releasing a lower range re-realizes the shells above it; `rebuildBody` forgets every range and re-realizes the open shells' content. (2) `repositionShell` now runs `fitShell`: measure and arrange against the new client size, then move the content windows (`relayout`'s move half is `placeEntries`, shared); a completion LISTBOX is resized. (3) `runPendingOsMenu` ends in `closeOsMenuView` on every exit (no context menu, no entry, `CreatePopupMenu` failure, `MenuFull`), so no invisible `.os_menu` surface keeps the keyboard. (4) A primary press on an island (`onIslandPointer`) or a native child (`WM_PARENTNOTIFY`, forwarded by `scrollHostProc` through `win32_notify.forwardsToParent`) light-dismisses like one on the bare client. (5) `popupShellProc` forwards `WM_COMMAND`/`WM_NOTIFY`/`WM_HSCROLL`/`WM_VSCROLL`/`WM_DRAWITEM` to the window's own WndProc; only a completion shell keeps its `LBN_DBLCLK` accept, so a Button in a flyout acts and a flyout List's double-click no longer closes it. (6) Reproduced first on Windows (an activating shell shown over another): a close made inside `reconcileOverlay` removed an entry mid-pass and consumed `overlay_seen`, so the closed entry's surface stayed visible; the reconcile now loops while a close asks for another pass and `closeEntryFromView` does not consume the generation then. (7) `realize_plan.childrenToRealize` is empty for an owner-draw island and the focus walk (`hostsNativeFocusTarget`) uses it, so `Popup(Card(Button))` no longer activates its shell for a Button nothing realizes. (8) A tooltip over 511 UTF-16 units shows (`wide_mod.Wide`). (9) Reproduced first on Windows (`TTM_GETBUBBLESIZE`: sixteen `&` measured as eight): the tooltip is created `TTS_NOPREFIX`. (10) `setMenu` builds the bar and its command, accelerator and on-open tables aside and commits on success (a failed rebuild keeps the previous menu and leaks nothing, an un-appended popup is destroyed on error), destroys the previous bar after `SetMenu`, and owns `hmenu` (no caller `DestroyMenu`); `deinit` detaches the bar before destroying it and skips a bar its destroyed window already took. Proofs, each red with its fix removed: `childrenToRealize` ignoring islands (2 host tests); `endSurface` without the release, `placeEntries`/the LISTBOX resize dropped, the `closeOsMenuView` defer replaced by a call after the track, the `WM_PARENTNOTIFY` arm and the island arm each off, the forwarding arm reverted to `LBN_DBLCLK` only, a single reconcile pass that consumes the generation, `toWide` back in the tooltip, no `TTS_NOPREFIX`, the old bar left undestroyed (Windows tests; the win32-verify exe ran on real Windows via WSL interop, 232 tests).
- **Win32 highs: toolbar text, status-bar underflow, per-TabControl page cache, popup-shell double free, context-menu stack dangle, invalid-UTF-8 index drift, NumericUpDown casts** (01M970B8G; `src/backends/win32{,_statusbar,_wide,_tabpage,_coords}.zig`, `controls.zig`, `prism.zig`). `TB_ADDBUTTONSW` is `WM_USER + 68` (it was the ANSI `+20` with a UTF-16 `iString`). `win32_statusbar.clientBelowBar` saturates, so a minimized client no longer underflows the `u16` height. Every widget entry now records its owning TabControl (`tab_owner`) beside `tab_page`; `win32_tabpage.applySelection` decides a switch per entry, so two TabControls no longer hide each other's pages, `realizeTabPages` saves/restores its tagging context (a nested tab no longer tags later outer widgets -1) and a nested tab's pages hide with an ancestor page and return only on their own selected page. `IdEntry` stores a context-menu leaf's `action`/`ctx` by value (the legacy-children fallback fired from freed stack). `recordShell` frees nothing it does not own (callers destroy the HWND, `errdefer` the data) and a full registry evicts a hidden shell first; the `MAX_POPUP_SHELLS` comment now says cumulative. Invalid UTF-8 labels become empty captions (`win32_wide.toWideOrEmpty`) at every row-indexed site (combo/list items, tabs, tree items, table cells and columns, toolbar buttons) instead of being skipped and shifting later rows. `populateTree` starts every parent at `TVI_ROOT` and clamps a node to one level below the previous (`syncTree` applies the same clamp). NumericUpDown min, max and value go through `prism.toI32Saturating` (`win32_coords.updownPos`), so a range wider than `i32` or a NaN no longer traps. Proofs, each red with its fix removed: `clientBelowBar` as plain `-` (host); `toWideOrEmpty` as `catch unreachable` (host); `applySelection` ignoring the owner (2 host + 2 Windows tests); `updownPos` as `@intFromFloat(@round(v))` (host); the Windows tests for `TB_GETBUTTONTEXTW` read-back (`+20` fails), eviction (no eviction fails the 17th shell) and the fallback leaf (an `Item` pointer into the dead frame aborts). The 218 win32-verify tests passed on real Windows (via WSL interop).
- **Panels: overflow children are zero-arranged, Rebar/Grid arrange fixes, UniformGrid desired size, Grid.init validation, ToolBar on the StackPanel algorithm** (01M970B8F; `src/controls/{rebar,tool_bar}.zig`, `src/controls/panels/*.zig`, `src/core/{geometry,control}.zig`, `src/scheduling/scheduler.zig`, `src/cabi/{cabi,spec}.zig`, `tools/gen-cabi.zig`, `views.md`). Fixed: Rebar arranged every band `child.rect.h` tall (never set by measure, so 0): it now uses `desired.h` cut to the room left; `Grid.resolveStars` counted stale star sizes as used, so an arrange-only pass zeroed star tracks; StackPanel (both axes), UniformGrid, Grid (out-of-range placement) and WrapPanel left children past the room at last frame's rect (now an empty rect at the panel's edge; WrapPanel also cuts a wider child and a line past `final.h` to the panel and measures a child inside its margin); `TileBox.insert`/`insertEqual`/`append`/`move` invalidated arrange so a new peer was never measured (now measure), and `resizeBoundary` overflowed `u16` on weights summing past 65535 (clamped to `[max(1, pair-65535), min(pair-1, 65535)]`); UniformGrid measured to about the offered space (now the largest child's outer size per cell times the count plus gaps, so a ScrollViewer sees the real extent); DockPanel measure added a later left dock to an earlier wide top dock (WPF accumulation now); ToolBar's gap was never scaled by `unit_w`. `Grid.init` returns `error{ TooManyTracks, PlacementMismatch }!Grid`, so every Zig caller takes a `try`. New `Thickness.scaled`, `panels.distributeWeighted` (Grid stars and TileBox), `StackPanel.measureLine`/`arrangeLine` (ToolBar calls them with its 1-unit gap). `Control.measure` now marks the node and its ancestors arrange-dirty when a real (cache-miss) measure changes its size, so a clean child re-measured at a new avail but arranged into the same rect is no longer left stale (reproduced first: the dock/Grid test in `scheduler.zig`). `Scheduler.collectDamage` asserts a `content_view` control also sets `paints_subtree`. gen-cabi: a ctor whose `init` is an error union now recovers its children without marking them (`cabi.recoverChildren`), runs `init`, creates the Node, then marks them parented (`cabi.markParented`), so a refusal strands no child and allocates no Node (Grid's own errors replace the emitted `MAX_GRID_TRACKS` and parallel-count checks; the track and placement arrays built for the call still stay in the arena on a refusal). No ABI bump (the refusal is the same `PRISM_ERR_ARG`). Proofs, each red with its fix removed: Rebar reading `rect.h`; stars counted in `used`; the stack `break`; the UniformGrid and Grid overflow `break`/`continue`; TileBox `.arrange`; the unclamped `resizeBoundary`; UniformGrid measuring the cell; DockPanel adding the cross extent; WrapPanel unclamped; ToolBar unscaled; `Control.measure` without the arrange mark; `Grid.init` without the track check; the Node created before a fallible init.
- **`RangeValue` for Slider/NumericUpDown/ProgressBar, clamp-at-read for ScrollBar, validated ranges and dates, and the casts that could not hold** (01M970B8D; `src/controls/{range_value,slider,numeric_up_down,progress_bar,scroll_bar,scroll_viewer,calendar,date_picker}.zig`, `src/cabi/spec.zig`, `tools/gen-cabi.zig`, `c-abi.md`). New `RangeValue` (`min`, `max`, `step`, a `Bound(f32)`): `init` is `error.InvalidRange` unless `min <= max` with finite `min`/`max`/`step`, `get` clamps what is stored or bound (NaN reads as `min`), `set`/`adjust` fire the control's `on_change` once per real change, `setRange` validates; `toI32Saturating` is there for win32's integer updown (task 11 uses it). Slider and NumericUpDown embed it (`init(.{ .min, .max, .step, .value, .name })` returns `error{InvalidRange}!T`; `initNamed` is gone; `min()`/`max()`/`step()`/`setRange`; `value`, `value_sig` and the fields are no longer public), ProgressBar embeds a fixed [0, 1] one (`init(name)` is unchanged and cannot fail). `on_change` stays a public field on each control (the C ABI callback and every example set it), so the model takes it as an argument instead of holding it. Fixed: `prism_slider_new(t, 10, 0, ..)` and a NaN range reached `std.math.clamp`'s `min <= max` assert; ProgressBar's and NumericUpDown's `@intFromFloat` of an unclamped bound value (-0.5, NaN, 1e20) and NumericUpDown's i64 cast (it now formats the f32 with `{d:.[n]}`, so `decimals = 1` shows "3.5", not two places; `decimals` is clamped to 0..6); NumericUpDown measuring the current value's width instead of the range's ends; ScrollBar's `@intFromFloat` of NaN/negative (one `clampedValue()`, and cell render, pixel paint and hit-test all through `trackGeomFor`/`thumbStart`; `thumbLen` and the two render copies are deleted); ScrollViewer's `applyDelta` `@intCast` past `maxInt(u16)` (a pixel wheel at the bottom of a 65535-row child); ProgressBar's cell band at `[pos, pos+band)` against the pixel band at `[pos-band, pos)` (one `bandSpan`, band trails the leading edge, one axis-parameterised renderer in place of the H/V mirrors); Slider drawing outside a rect under three columns and measuring more than offered (one `trackGeometry`; under three columns only the thumb). Calendar and DatePicker `init` are `error.InvalidDate` for a month outside 1..12, a year outside 1..9999 (proleptic Gregorian) or, for DatePicker, a day past the month (day 0, no selection, stays valid); `daysInMonth`/`isLeap` delegate to `std.time.epoch` (no `else => 30`); `currentDay` clamps a bound day (250) to the month's length, so Down cannot overflow `u8` and the semantic value stays a real date; `advanceMonth` computes in `i32`. gen-cabi: a ctor whose `init` returns an error union (derived with `@typeInfo`, no spec flag) is emitted as `catch |e| { tree.last_error = cabi.statusOf(e); return null; }` (a generated ctor of that kind with children panics at generate time until its init is ordered before the parent commit, which task 04 needs for Grid); a spec bind point may be a dotted path (`range.b.sig`), checked at compile time. No ABI bump (the 01M970B8B precedent: input that aborted is now `PRISM_ERR_ARG`); `prism_datepicker_new` also refuses what it used to clamp (a day past the month); day 0 stays "no selection". Proofs, each red with its fix removed: `RangeValue.get` returning the raw value (NaN/-1/1e20 reads in range_value, ProgressBar, NumericUpDown) and without the NaN arm; `clampedValue` returning the raw signal (ScrollBar); a plain `@intCast` in `applyDelta` (aborts); `currentDay` unclamped; NumericUpDown measuring the current value; `decimals` ignored; the marquee band at `[pos, pos+band)` (three tests); Slider's `w < 3` arm off and its measure at `max(avail.w, 4)`; the gen-cabi error arm as `catch unreachable` (the new C ABI test aborts on `InvalidRange`).
- **Row controls: TreeView items in stable storage, TableView re-places rows after a sort, click selection in List/TableView, shared `RowWindow`** (01M970B8E; `src/controls/{tree_view,table_view,list,scroll_cursor}.zig`, `pointer-model.md` §1/§5/§7). (1) TreeView: `flatten` reset the arena that held the `TreeItem`s the `PointerRouter` still pointed at, so a click on a branch (or Right/Left under a resting mouse) wrote and invalidated through freed memory. The items now sit in a pointer-stable chunk pool on `alloc`, re-initialised in place (the hover flag and parent link carried over); `rows`/`kids`/`node_descs` stay on `scratch`; `item(k)` replaces `items[k]`. (2) TableView: a sort cleared the window and invalidated only visually, and arrange is memoized, so cell buttons had empty rects until the next scroll; `rebuildPerm` re-lays-out at once. (3) TreeView native rows were 1 px strips at `final.y + k`; they are now `nat_lh` tall at `final.y + pad + (k - lo) * nat_lh`, indented per depth, where `paintFn` draws them. (4) List cell look broke at the bottom and left later rows at stale rects (and a cell-to-native switch left cell-unit rects); both looks track `[lo, hi)` and empty the rest. (5) New `activate_at` on List and TableView: a click selects the row (a click on the selected List row confirms; a TableView header click is `clickHeader` for the column). (6) A failed TreeView `rebuild` now clamps the cursor and window, and render clamps `start` to the rows. (7) A TableView sort that cannot allocate clears `sort_col`. (8) Reproduced first, in all three: with an atlas layout context paint recomputed the row pitch and the column advance from the painter's font, so a painted cell and its arranged rect disagreed (a 12 px atlas on the 8 px font; `textWidth("M")` 6 against 8); paint reads the captured `nat_*`. (9) The `OVERSCAN` constants (computed, then skipped) are deleted. (10) Selection sync rewrites the old and new row (and control columns), not every row times column. New `scroll_cursor.RowWindow` (`followNow`, `followIfChanged`, `wheel`, `relayout`, `forget`), `nativeRowsFit`, `rowAt`/`rowAtOffset`, `pageRows`; `wheelRows` takes the page size explicitly. Review batch 3/4: `setRows` leaked the old sort scratch under a general-purpose `alloc`, but freeing it after the caller's arena reset (the documented order) reads dead memory, so `setRows` abandons the old scratch to that reset and never frees it; a caller without an arena calls the new `releaseScratch()` first, which now also clears `sort_col`, empties the sorted rects, re-places the rows and invalidates (F6, F7). `TreeView.init` frees its pool and scratch when `flatten` fails (F8); list.zig comments say `win.top` (F9). Proofs, each red with its fix removed: items back on a non-stable block (the router's held item moves), `y = final.y + k` (three native tests), the cell `relayout` skipped, `activate_at` removed (the click tests), the sort re-layout dropped (the cell and native sort-click tests, plus a cabi test), `sort_col` kept after OOM, `setRows` without `releaseScratch` (a `FailingAllocator` sees no free), paint metrics from the painter (three atlas tests), `clearFlattened` without the clamp and render without its clamp, a whole-row selection sweep (three tests).
- **C# runtime: an empty `QuitKeys` is honoured, the held-button mask survives a throwing handler, `PixelBuffer` lifetime is checked, and loader failures surface as themselves** (01M970B8A; `bindings/csharp/Prism/{PrismTree,RunOptions,PixelBuffer}.cs`, `Signals/*.cs`, `Native/{NativeMethods,Trampolines}.cs`, `Prism.PackConsumer/nuget.config`, `pack-test.sh`, `win-{uia,nvda}-check.sh`, `c-abi.md` §9c/§9d). (1) `fixed` on an empty `QuitKeys` gave NULL, which native reads as "default" and re-enables Ctrl-C; `RunOptions.ToNative(Span<byte>, ...)` now points an empty set at a stack byte (non-null, length 0). (2) `PointerEvent`, `HostFocus` and `ReleaseInput` update the tracked mask before rethrowing a parked exception. (3) The four signal constructors call `CheckThread` first (a wrong thread or a disposed tree threw late or as `PrismException(Null)`). (4) A set but unloadable `PRISM_C_LIB` throws `DllNotFoundException` naming it instead of falling through to a stale probe path. (5) The ABI-major check runs from `NativeMethods.EnsureLoaded()` (a `Lazy`, called first by `PrismTree`'s constructor), so a mismatch is a `PrismAbiException`, not a `TypeInitializationException`. (6) A failed `prism_strsink_push` in `Repl.OnCandidates` throws inside the trampoline's try, so it parks and the calling API rethrows. (7) `PixelBuffer` carries the tree and a pixel generation; `LayoutPixels` and `Dispose` bump it, a stale `AsSpan`/`Row`/`Data` throws `InvalidOperationException`. New: `PointerDown`/`PointerMove` while a `PointerEvent` gesture holds a button throw `InvalidOperationException` (c-abi.md §9d already forbade the mix; `PointerDown` has no end event, so a `PointerEvent` after it is allowed). (8) Reproduced first: a second `pack-test.sh` run of the same version consumed the NuGet-cached package (a deliberately broken second build still passed); the consumer's `nuget.config` now sets `globalPackagesFolder` to `.packages`, which `pack-test.sh` empties (the same broken build now fails, the good one passes). (9) Reproduced first: `curl.exe` from Windows reaches a `127.0.0.1` listener in WSL2, so the UIA and NVDA check servers bind loopback, not `0.0.0.0`. Proofs in `RuntimeHardeningTests.cs`, each red with its fix removed: `fixed`-style empty-set pointer, rethrow before the mask update, no `CheckThread` in `ByteSignal` and in `StringSignal`, `LoadFromEnvPath` returning 0, the push returning 0, no generation bump in `LayoutPixels`, the stream-held guard disabled. Not separately provable: (5) (the `Lazy` is structural; `CheckAbi` is tested to throw `PrismAbiException`).
- **Signal owns the in-place slice write; `Bound(T)` owns value-or-signal; checked state is derived; TwoWay/Computed fixes** (01M970B8CV; `src/reactivity/{signal,computed,two_way,reactivity}.zig`, `src/controls/{repl,text_input,text_area,checkbox,radio_button,tab_control,text_block}.zig` and the `unbind` of every bindable control, `src/core/control.zig`, `src/semantic/projection.zig`, `src/cabi/cabi.zig`, `repl.h.txt`, `views.md`). (1) Repl: after the first submit `out_sig` aliased `sig_buf`, so a same-length second command ("ls" then "cd") compared equal and never notified; `consoleSubmit` calls the new `Signal.setOwned(buf, len, bytes)`, which compares against both the buffer and the signal BEFORE it copies. Owner ruling (01M970BM5): `out_sig` stays a value carrier, an identical repeat submit does not notify, `on_eval` is the per-submit event (stated in repl.zig and `prism_repl_bind_output`). (2) New `Signal.replace` (assign + notify, no compare); TextInput, TextArea and `prism_signal_str_set` no longer touch `value`/`list` (TextInput's `out_prev` and TextArea's `sig_buf` stay until 08b/08d). (3) New `reactivity.Bound(T)` (`local` + optional `sig`; `get(clampFn?)`, `set`, `bind`, `unbind`, and `unbindShared` for several Bounds on one control that may share a signal: the TimePicker BUG-4 rule once). (4) `unbindOptional` takes the local field and copies `sig.get()` into it before nulling, so TabControl `unbindSelected`, ScrollBar/Slider/ProgressBar/NumericUpDown `unbind`, List, ComboBox, Stepper, Pagination and Calendar keep the externally written value instead of reverting to a stale mirror; TextBlock passes `null` (its text is a borrowed slice that can live in storage the signal's owner frees). (5) `Control.VTable.semChecked`: the projection reads `checked` through it when set; RadioButton answers `group.get() == index` (no more init seeding, sibling clearing or `@constCast` writes in render/paint), Checkbox answers its own state; `Checkbox.checked` is now `_checked` with `isChecked()`, `set()` its only writer. (6) `TwoWay.wire` sets `b` from `a`. (7) `Computed`: a source that fires during an impure compute fn is recomputed (bounded; an `exhausted` counter, not a log, since `std.log` breaks the wasm32 build) instead of leaving a stale cache; the empty `wire`/`unwire` and `MAX_SOURCES` are deleted and the module doc names the real API (`subscribeComputed`). Proofs, each red with its fix removed: the Repl test with the in-place memcpy + `set` restored; `setOwned` comparing after the copy (signal and Repl tests); projection reading `sem_state.checked` (RadioButton test); `unbindOptional` without the copy-back (TabControl test); `TwoWay.wire` without the initial set; the Computed recompute loop disabled; `unbindShared` unsubscribing unconditionally.
- **C# runtime: an empty `QuitKeys` is honoured, the held-button mask survives a throwing handler, `PixelBuffer` lifetime is checked, and loader failures surface as themselves** (01M970B8A; `bindings/csharp/Prism/{PrismTree,RunOptions,PixelBuffer}.cs`, `Signals/*.cs`, `Native/{NativeMethods,Trampolines}.cs`, `Prism.PackConsumer/nuget.config`, `pack-test.sh`, `win-{uia,nvda}-check.sh`, `c-abi.md` §9c/§9d). (1) `fixed` on an empty `QuitKeys` gave NULL, which native reads as "default" and re-enables Ctrl-C; `RunOptions.ToNative(Span<byte>, ...)` now points an empty set at a stack byte (non-null, length 0). (2) `PointerEvent`, `HostFocus` and `ReleaseInput` update the tracked mask before rethrowing a parked exception. (3) The four signal constructors call `CheckThread` first (a wrong thread or a disposed tree threw late or as `PrismException(Null)`). (4) A set but unloadable `PRISM_C_LIB` throws `DllNotFoundException` naming it instead of falling through to a stale probe path. (5) The ABI-major check runs from `NativeMethods.EnsureLoaded()` (a `Lazy`, called first by `PrismTree`'s constructor), so a mismatch is a `PrismAbiException`, not a `TypeInitializationException`. (6) A failed `prism_strsink_push` in `Repl.OnCandidates` throws inside the trampoline's try, so it parks and the calling API rethrows. (7) `PixelBuffer` carries the tree and a pixel generation; `LayoutPixels` and `Dispose` bump it, a stale `AsSpan`/`Row`/`Data` throws `InvalidOperationException`. New: `PointerEvent` mixed with `PointerDown`/`PointerMove` inside one gesture throws `InvalidOperationException` (c-abi.md §9d already forbade it). (8) Reproduced first: a second `pack-test.sh` run of the same version consumed the NuGet-cached package (a deliberately broken second build still passed); the consumer's `nuget.config` now sets `globalPackagesFolder` to `.packages`, which `pack-test.sh` empties (the same broken build now fails, the good one passes). (9) Reproduced first: `curl.exe` from Windows reaches a `127.0.0.1` listener in WSL2, so the UIA and NVDA check servers bind loopback, not `0.0.0.0`. Proofs in `RuntimeHardeningTests.cs`, each red with its fix removed: `fixed`-style empty-set pointer, rethrow before the mask update, no `CheckThread` in `ByteSignal` and in `StringSignal`, `LoadFromEnvPath` returning 0, the push returning 0, no generation bump in `LayoutPixels`, the mixed-gesture guard disabled. Not separately provable: (5) (the `Lazy` is structural; `CheckAbi` is tested to throw `PrismAbiException`).
- **SubscriberList overflow is an explicit error through every `bindX`** (01M970B8C; `src/reactivity/{subscriber_list,signal,computed,two_way}.zig`, `src/controls/*` binders, `src/cabi` comments, `examples/*`, `src/backends/desktop_verify.zig`, `views.md`, `c-abi.md`). The 17th subscriber was a debug-only `assert`; in ReleaseFast the write ran past the array. `SubscriberList.subscribe`, `Signal.subscribe`, `Computed.subscribe`, `subscribeComputed`, `TwoWay.wire`, `bindOptional` and every control binder (`bindText`/`bindValue`/`bindSelected`/`bindIndex`/`bindDay`/`bindPage`/`bindStep`/`bindHour`/`bindMinute`/`bindGroup`) now return `error{TooManySubscribers}!void`; callers `try` them. `bindOptional` subscribes the new signal first, so a refused bind leaves the control's prior binding intact. `MAX_SUBS` is one `pub` declaration in `subscriber_list.zig` (Signal and Computed no longer carry their own); `trySubscribe` stays the bool form the C ABI maps to `PRISM_ERR_FULL`. Proofs: restoring the assert body panics the new subscriber_list overflow test; swallowing the error in `bindOptional` reds the bindOptional and ProgressBar-x17 tests.
- **The gate reaches what it claims** (01M970B7ZX; `scripts/{gate,package-check,doc-cite-check}.sh`, `scripts/web-check.cjs`, `bindings/csharp/test.sh`, `build.zig`, `src/wasm32_check.zig`, `src/controls/{controls,panels/panels,decorators/decorators}.zig`). Legs added or widened: the package leg compiles Enix's freestanding `runRoot`/`runApp` (a hosted-only call in `runEnixTerminal` now fails it; before, only `@sizeOf(Mode)` was compiled); the cross leg also builds `build-win32-verify` (win32.zig's 41 test blocks), `win32-drive` and `conpty-run`; a `csharp` leg runs `bindings/csharp/test.sh` (SKIP, exit 77, with no dotnet, resolved from `$DOTNET`, PATH, then `~/.dotnet/dotnet`); an `examples` leg runs `zig build run-headless-examples` (projections, a11y_reader, cell_gallery, fb_gallery, `runapp_demo --mode semantic`) by exit code; `check-web` builds one web_bench variant. `sub-barrels` use `refAllDecls`, so mount.zig's 3 tests now run (2355 to 2358). `wasm32_check.zig` instantiates `Signal`/`Computed`/`TwoWay`/`FixedBuf`/`TextInputTyped`/`TextAreaTyped`/`ConsoleTyped`/`ReplTyped` and `semanticView` per sink type, and its doc says what it covers. `web-check.cjs` exits 2 when no check ran (a `WEB_CHECK_GROUP` matching nothing) and prints SKIP, not PASS, for a check a browser cannot run. `doc-cite-check.sh` fails a doc cite that carries a directory, scans `.mjs/.cjs/.js/.py/.ps1`, and keeps its scratch under `.zig-cache`; every tracked `docs/<x>.md` cite is now the bare name (TODO.md, tracker-rendered, is the one file exempt from the directory rule). `build.zig`: one `prismModule` for every prism.zig-rooted module, `webModule`/`webAppModule`, `wgzShim` (`-Dgpu-impl` is a string forwarded for wgz to validate, no copy of its enum), the 20 `win32_*` host test roots as one table, win32-verify's resource attached through `addManifest`, and `prism_c`'s `prism_c_h`/`native_methods_cs` imports moved to the C ABI test module (the fetched-package `prism_c` build did not fail with them; they are moved because an exported module must not name files outside `.paths`).
- **C ABI input hardening: every NULL / OOM / out-of-range path answers with a status** (01M970B8B; `src/cabi/cabi.zig`, `tools/gen-cabi.zig`, `src/cabi/spec.zig`, `tools/frozen/*`, `src/controls/{text_area,table_view}.zig`, `c-abi.md`). `cabi.sliceOf`/`sliceOfU16`/`sliceOfControls`/`capSetOf` return `error{Null}`, so `prism_canvas_new(t, NULL, 3)` and a descriptor string with `ptr == NULL, len > 0` (accordion, breadcrumb, treeview, tableview, contextmenu, the mechanical items_struct rows) are `PRISM_ERR_NULL` instead of an abort; the generator checks every NULL-with-count, enum, track and parity rule in PASS 0 and parents last, so no refusal and no OOM strands a child (`prism_grid_new`, stackpanel, border, scrollviewer, accordion). New `cabi.statusOf` (an OOM in `parentChildren` was `PRISM_ERR_ARG`) and `cabi.commitNode` replace the hand-copied mapping and ctor tail. `prism_tree_layout` builds the new surface before freeing the old (a failed init left a dangling one). `TextArea.setText` is one atomic edit, so `set_text("\nb")` keeps its leading empty line. TableView's sort permutation lives on a resettable `scratch` arena (a header click leaked one per click); `rows_n * cols_n` is overflow-checked. `treeview_set_cursor`, `tableview_set_row_cursor`/`click_header`, `pagination_set_page`, `stepper_set_current` and `timepicker_set_hour`/`_set_minute` (and their ctors) are `PRISM_ERR_ARG` out of range. `prism_tree_pointer_move` is bracketed by `px_route`; `prism_control_set_state` rejects unknown bits and no longer writes `hovered`; `bevel_depth > 1` is `PRISM_ERR_ARG`; `prism_contextmenu_move` reduces its delta modulo the item count (a raw `i32` delta overflowed `isize` on 32-bit; reproduced with `zig test -target x86-linux`). New tests per fix plus the error paths nothing reached (action table full, bad verb/role, long id, propertygrid selection). `PRISM_ABI_MAJOR` stays 5 (owner's call).
- **keystrokes 11/11: the `u21` key path is deleted; routing takes `Keystroke` only** (01M970B88S; `src/input/{key,focus}.zig`, `src/core/{control,core}.zig`, `src/render/{overlay,render,pixel_session}.zig`, `src/backends/{enix_term,terminal,run_app}.zig`, docs). Removed public names and their replacements: `Control.on_key` -> `Control.on_keystroke`; `KeySentinel` / `isKeySentinel` -> a chord on `Keystroke` (`Keystroke.key(.arrow_up)`, `isContextRequest`, `isArrow`) and `isTextScalar`; `LoopKeys` -> `Keystroke.key(.escape / .arrow_*)`; `enix_term.Key` -> `Decoder.Result.keystroke`; `HostKeyHook` with a `u21` -> `HostKeyHook.f` taking a `Keystroke` (the only form); `terminal.RunOptions.on_key` and `run_app.Options.on_key` -> `on_keystroke`; `Keystroke.from` / `fromLegacy` / `toLegacy` have no replacement. `FocusRing.handleKey` / `handleArrow`, `OverlayLayer.routeKey`, `routeLoopKey` and `PixelSession.key` now take a `Keystroke` (a typed signature test pins each). The 3/11 statement that Ctrl+Y/M/I/H/J no longer alias Shift-Tab/Enter/Tab/Backspace/Enter now holds for every control (`toLegacy`, which mapped Ctrl+H/I/J/M back, is gone), pinned by DesktopApp tests that Ctrl+M does not activate a Button and Ctrl+H does not delete in a TextInput. The C# `SendKey_PUA_is_text` test now asserts the exact text `a\uF004b`; the C header and `PrismException` describe the rejected `key` as what `Keystroke.fromWire` refuses.
- **Desktop host: `-Dgpu-impl` defaults to wgz's Zig port; wgpu-native stays an opt-in the gate compiles and tests** (01M976163; `build.zig`, `scripts/gate.sh`, `src/backends/desktop_wgz.zig`, `desktop-host.md` item 11, `README.md`). prism resolves the option (unset is `port`) and always hands it to `wgz_shim`; `desktopOptions` carries `gpu_impl` and `gpu_impl_explicit`. The gate's desktop leg runs on the port and adds `zig build test` plus the Windows cross-build with `-Dgpu-impl=wgpu_native`; its PASS line names both. `web_demo` for Windows at ReleaseSmall: port 961,536 bytes, wgpu_native 11,217,408. Windows (WSL interop, Intel Arc): `desktop-drive.sh` 17/17 on the port; `desktop-verify` on the port FAILS its stress step (41 captures differ from `pixels()` transiently, 0 persistent, 1387 px) where wgpu_native passes: a wgz item, recorded in desktop-host.md. Proof: restoring the `wgpu_native` default reds the new `desktop_wgz.zig` test ("expected .port, found .wgpu_native").
- **keystrokes 9/11: List, TableView, TreeView, TabControl, ComboBox, ContextMenu, ScrollViewer, ScrollBar and SplitView take `Keystroke`s** (01M970B87; `src/controls/{list,table_view,tree_view,tab_control,combo_box,context_menu,scroll_viewer,scroll_bar,split_view}.zig`, `src/semantic/projection.zig`). Each sets `on_keystroke`: arrows, Home/End, paging and Enter are chords matched on the key; `j`/`k`/`h`/`l`/`s` and Space are text. Ctrl+M no longer aliases Enter in List, TableView, TreeView, ComboBox or ContextMenu, and Private Use text moves nothing. TableView forwards Enter to the cell button as the same `Keystroke` (no `fromLegacy`). API: `ContextMenu.onKey(key: u21, caps)` is now `onKeystroke(ks: Keystroke, caps)`; `onKeyInOverlay` takes `ks: Keystroke` in place of `key: u21`. Proofs: moving `j` under List's chord switch reds the letters test; dropping ContextMenu's text Space arm reds the Space test.
- **keystrokes 10/11: Slider, NumericUpDown, Stepper, Pagination, Calendar, DatePicker, TimePicker and ColorPicker take `Keystroke`s; `RemotePane.wantsInvokeOnKey` takes one** (01M970B88; `src/controls/{slider,numeric_up_down,stepper,pagination,calendar,date_picker,time_picker,color_picker,remote_pane}.zig`, `gallery.zig` comments). The eight controls set `on_keystroke`, matching arrows, Home and End on the chord key alone (Ctrl+Right steps as Right); Pagination's digits are text, so the `.digit3` chord is not a page jump; Private Use text is not a key; TimePicker leaves Shift+Tab to the ring. `wantsInvokeOnKey(ks: Keystroke, node)` is true only for the `.enter` chord on a node that offers `invoke` (an embedder holding a wire `u32` converts with `Keystroke.fromWire`; Ctrl+M and `\n` no longer count). Proofs: swapping Slider's `.arrow_left`/`.arrow_right` arms reds its direction test; dropping the `.enter` test in `wantsInvokeOnKey` reds the Ctrl+M and arrow assertions.
- **keystrokes 7/11: Button, Checkbox, RadioButton, Expander, Accordion and Tag take `Keystroke`s** (01M970B85; `src/controls/{button,checkbox,radio_button,expander,accordion,tag}.zig`, display controls' tests, `table_view.zig` one line). The six activators set `on_keystroke`: Enter (a named key, any modifier) and Space (text) activate; Ctrl+M, Private Use text and arrows do not (Ctrl+M used to alias Enter through the adapter). Image, Spinner, ToolBar, Tooltip, Breadcrumb, ProgressBar and Separator assert `!takesKeys()`. TableView's cell-button Enter now calls `cell.keystroke(...)` (it called the Button's `on_key` field directly; keystrokes 9/11 migrates the rest of that file). Proof: pointing Button's activate arm at `.tab` reds the Button tests.
- **keystrokes 8/11: TextInput, TextArea, Console, Repl, CompletionPopup and PropertyGrid take `Keystroke`s; Private Use characters can be typed into every text control; Shift+Left/Right/Home/End select in a terminal too** (01M970B86; `src/controls/{text_input,text_area,console,repl,completion_popup,property_grid}.zig`, `src/render/pixel_session.zig`, `rendering-projections.md`). The six move to `on_keystroke`: text is inserted whatever its value (U+F004, a Nerd Font glyph, is no longer refused), Ctrl+letter is only the clipboard chords with exactly Ctrl (Ctrl+M no longer submits, Ctrl+H no longer deletes), Shift is read on the arrow/Home/End chord (not a separate code), Shift+Tab is not Repl completion, and `CompletionPopup.onKey` is `onKeystroke`. Proofs: restoring a U+F000..F00F refusal in TextInput's text arm reds the PUA tests in text_input, property_grid and pixel_session; dropping the Shift branch on `.arrow_left` reds the Shift tests.
- **keystrokes 5/11: the win32 native backend produces `Keystroke`s** (01M970B83; `src/backends/win32.zig`, `win32_sash.zig`, `win32_keys.zig`, `examples/win32_checks_view.zig`, `rendering-projections.md`). A WM_CHAR code unit goes through `Keystroke.fromTyped` (`win32_keys.charKeystroke`, host-tested: a control code is its chord, anything else text), so a Private Use character typed into an owner-draw composite is text, not an arrow or a context request; the arrow WM_KEYDOWNs (window, popup shell, sash) are `key(.arrow_*)`; a native list's or tree's Ctrl+C is `with(.c, ctrl)` (`listCopyChord`, was ETX); the EDIT's Enter is `key(.enter)`; the Menu-key context request is `key(.context_menu)`. All reach the control through `Control.keystroke`. Proofs: `charKeystroke` returning `Keystroke.from(cp)` reds the U+F003 assertion; `listCopyChord` returning `char('c')` reds the list tests.
- **keystrokes 6/11: C ABI major 5: `uint32_t key` is the keystroke wire form (a text scalar or `PRISM_CHORD`); `PRISM_KEY_*` removed; the C# `Key` constants are chords** (01M970B84; `src/cabi/cabi.zig`, `tools/frozen/*`, `tools/gen-cabi.zig`, `include/prism_c.h`, `bindings/csharp`, `c-abi.md` §9j). ABI BREAK, `PRISM_ABI_MAJOR` 4 → 5, minor 0: `prism_tree_key`, `prism_repl_key`, `prism_treeview_key` and `prism_tableview_key` keep their signatures but `key` is `Keystroke.toWire`; a control scalar, surrogate, value above U+10FFFF, unknown keycode, modifier key or reserved bit is `PRISM_ERR_ARG`, and Private Use values are text. Migration, old value to new expression (C: `PRISM_CHORD(PRISM_KEYCODE_X, mods)`; C#: `Key.X`): Tab `0x09` to `PRISM_CHORD(PRISM_KEYCODE_TAB, 0)`; BackTab `0x19` to `PRISM_CHORD(PRISM_KEYCODE_TAB, PRISM_MOD_SHIFT)`; Enter `0x0D` to `PRISM_CHORD(PRISM_KEYCODE_ENTER, 0)`; Esc `0x1B` to `PRISM_CHORD(PRISM_KEYCODE_ESCAPE, 0)`; Backspace `0x08`/`0x7F` to `..._BACKSPACE`; Up/Down/Left/Right `0xF002..0xF005` to `..._ARROW_UP/DOWN/LEFT/RIGHT`; PgUp/PgDn `0xF00C/0xF00D` to `..._PAGE_UP/PAGE_DOWN`; the context key `0xF00E` to `PRISM_CHORD(PRISM_KEYCODE_CONTEXT_MENU, 0)`. Proofs: making `prism_tree_key` read the integer as the old `u21` reds the text, refused-value and chord tests; leaving `AbiMajor = 4u` reds the binding test.
- **The "flaky `zig build test`" was never a failure: the host test binary wrote to stderr** (01M93YM1Z; `src/backends/run_app.zig`). Zig 0.17's build runner prints any step's stderr followed by `failed command: <cmd>` whether or not the step failed (`Maker.zig` ~2893: "No matter the result, we want to display error/warning messages"). Two `window_sink` tests ran `renderWindowSink`, whose `.summary`/`.pixel` sinks `std.debug.print` a one-line summary, so every run that actually executed the test binary (a cache miss: any added or changed test) ended with a bare `failed command:` line and exit 0; a rerun hit the cache, executed nothing and printed nothing. The prints are skipped under `builtin.is_test`. Proof: `zig build test -Dtest-rerun` stderr was 7 lines (the summaries and `failed command:`) with exit 0; now empty, with and without `-Ddesktop=wgz`.
- **keystrokes 3/11: `desktop_core.translate` returns a `Keystroke`; Private Use characters typed on the desktop host are text; Ctrl+Y/M/I/H/J no longer act as Shift-Tab/Enter/Tab/Backspace/Enter; Insert, Delete and F1..F12 now reach the tree as chords** (01M970B81; `src/backends/desktop_core.zig`, `desktop-host.md`). A key without a legend is a chord with its modifiers (`KeyMap.command`, `shiftedCommand`, `isPrintable` and the `.f10` special case are gone; Shift+F10 is `{f10, shift}`); Ctrl alone with a letter is `{letter, ctrl}`, not its C0 code; a platform character is text when `isTextScalar`, so U+F004 is no longer dropped for the legend. Proofs: restoring the U+F000..F00F exclusion reds the Private Use tests; returning `fromC0(ordinal + 1)` for Ctrl+letter reds the Ctrl test.
- **keystrokes 4/11: the browser host's `translated` takes the keystroke wire form (web ABI 7)** (01M970B82; `src/backends/web_core.zig`, `web.zig`, `prism_web.js`, `tools/web-harness.mjs`, `rendering-projections.md`). `prism_web_translated(wire)` takes `Keystroke.toWire`: bit 31 clear is a text scalar, bit 31 set a chord (`mods << 8 | key ordinal`); a value `fromWire` refuses (a control or surrogate scalar, an unknown key, a modifier key, a reserved bit) is `rejected`. The page's `translateKey(ev, keyMap)` builds chords from the module's key map (`chordWire`, `isContextKey`, `isText`); `NAMED_KEYS`, `SHIFTED_KEYS`, `CONTEXT_KEY` and the `0xF0xx`/C0 codes are gone, so a pasted Nerd Font glyph is text and Shift+Tab is `{tab, shift}`. A page built for web ABI 6 is refused (and a module of 6 by a page of 7).
- **keystrokes 2/11: the terminal decoder yields `Keystroke`s; Home, End, Insert, Delete and F1..F12 now reach terminal apps; modifiers survive** (01M970B80; `src/backends/enix_term.zig`, `terminal.zig`, `run_app.zig`, `src/controls/message_box.zig`, `rendering-projections.md`). `Decoder.Result` is `.keystroke` / `.pending` / `.pointer` (`.key` and `.chord` are gone, `Decoder.Chord` is `prism.Chord`, `flush` returns `?Keystroke`); every CSI/SS3 key is a chord with its modifiers, modified or not, so `Shift`+Left/Right/Home/End carries Shift and a chord nobody takes as an edge is routed as itself instead of reduced to its plain key or dropped. Ctrl+letter and Shift+Tab are offered as edges first, like Alt chords; Ctrl+Y is no longer back-tab (`0x19` is `{y, ctrl}`). A Private Use scalar from a terminal is text, not an arrow. `winKeySeq` writes the plain sequences for unmodified Home/End/Insert/Delete/F-keys. `RunOptions.on_keystroke` / `Options.on_keystroke` are the app key hooks (`on_key` stays as a legacy `u21` hook); `message_box.classifyKey`/`ModalState.step` take a `Keystroke`. `enix_term.Key` is marked LEGACY.
- **desktop_wgz: no prism key lacks a wgz source now that wgz has `intl_ro`** (01M9777KE; `src/backends/desktop_wgz.zig`, `desktop-host.md`). wgz appended `Key.intl_ro`, so the host test that asserted wgz had no such key failed against the live sibling. `no_wgz_source` is empty; the declaration and its comptime check stay, so a future prism key with no wgz counterpart must still be named. `zig build test -Ddesktop=wgz` 2293/2293.
- **keystrokes 1/11: the typed `Keystroke` (text or chord), its `u32` wire form and a legacy adapter; committed Private Use text no longer acts as a command in a pixel session** (01M970B7Y; `src/input/key.zig`, `src/core/control.zig`, `src/input/focus.zig`, `src/render/overlay.zig`, `src/render/pixel_session.zig`). `Keystroke` is `.text: u21` (a scalar for which `isTextScalar`, never a command) or `.chord: Chord` (`Key` + `Mods`), with `fromKey`/`fromC0`/`fromTyped` canonicalizers and `toWire`/`fromWire`. `Control.on_keystroke` is the new handler, with `Control.keystroke` and `takesKeys()`; `FocusRing.handleKey`/`handleArrow`, `OverlayLayer.routeKey`, `routeLoopKey` and `PixelSession.key` take `anytype` and convert through `Keystroke.from`, so every `u21` caller and `Control.on_key` handler still compiles (`fromLegacy`/`toLegacy`, `HostKeyHook.legacy`; deleted by 11/11). Routing reads chords only. `PixelSession.text` delivers each committed scalar as `.text`, so U+F004 no longer moves the caret left (until 8/11 the legacy adapter drops it rather than inserting it). Proofs: sabotaging `toLegacy` (PUA text passes), `isArrow` (accepts PUA text) and `fromWire`'s reserved-bit check each reds its named tests.

- **ttf.zig parses untrusted bytes safely; `cellFont` removed** (01M970B7Z; `src/render/ttf.zig`, new test-only `src/render/ttf_synth.zig`, `src/render/glyph_atlas.zig`, `src/render/font.zig`). A hostile or truncated font could panic or exhaust memory in every stage. `TtfFont.init` now checks each table-directory entry against the file in u64 and keeps every table as its own slice (`loca_table`, `glyf_table`, `hmtx_table`, `kern_table`, `cmap_sub`, replacing the offset fields and `data`), so no later read leaves its table. Fixed: a `loca` range outside `glyf` (`Truncated`, or `Malformed` when backwards); short x/y reads past a truncated glyph (`Truncated`); non-increasing `endPtsOfContours` (`Malformed`); a composite that lists itself K times cost K^8 decodes, now a 4096-component budget per glyph (`Malformed`) plus a flattened-point budget; unitsPerEm below 16 (`Malformed`); bitmaps over 4096 px a side (`OutOfRange`) instead of a tens-of-GB `alloc`; every float to int through `satI32` / `std.math.lossyCast` (NaN and infinite sizes no longer trap); cmap format 12 `startGlyphID + offset` overflowing u32 (now glyph 0 when past numGlyphs); `pickCmap` scores only formats 0/4/6/12 (`UnsupportedCmap` when none, format 12 preferred within platform 0); the scanline fill's 256-crossing and 1024-column limits, now sized per glyph from the edge count and width; the format-0 `kern` search is bounded by `nPairs` and the table, not the u16 `length` that wraps past 10 920 pairs (reproduced first: a lookup in a synthesized 11 000-pair table returned 0 past the wrapped length). `ttf_synth.zig` replaces three copies of the byte writer and sfnt assembler (`Buf`, `SynBuf`, `synthAtlasTtf`/`writeSfnt`), and `clampU8`/`clampI8`/`keyFor`/`advanceGidPx` use `lossyCast`. `cellFont` and its module-global bridge had no caller and are deleted. API: `TtfFont` fields changed, `Error.Malformed` added, `min_units_per_em`, `max_composite_components`, `max_glyph_points`, `max_raster_dim` and `satI32` are public. Proofs: one test per fix in `ttf.zig` plus a byte-corruption sweep over a composite + kern font; each went red (panic, hang or wrong error) with its check removed.

## 2026-12-05
- **SplitView: a key nudge or sash drag is a no-op while the split has no pool or is too short for both `min_pane` floors, so it no longer overwrites the stored ratio** (01M9452AD; `src/controls/split_view.zig`). In that regime `geometry()` ignores `ratio` (even split), `nudge` derived `first ± step` from it and `setRatio` stored the result (0.72 became 0.10), and a drag did the same with no visible movement; pre-layout and collapsed (pool 0) keys wrote `ratio ± step` the same way. The guard (`noRoom`) lives in the split, so the win32 sash, whose `sashProc` calls `on_key` directly, is covered; a host-side guard (trk-gui's) can go. An app's own `setRatio` still stores. Three existing nudge tests relied on nudging a never-laid-out split; that was incidental (no user can press a key on an unlaid split), so they now lay out first. Proofs: step_cells key, plain-step key (too-short, pre-layout, collapsed) and drag each assert the ratio bit-identical; sabotaging each path's guard reds only its test.
- **SplitView: the no-room guard now covers a pool of exactly twice the floor and `min_ratio >= 0.5`** (01M9452AD follow-up; `src/controls/split_view.zig`). The guard tested `2*floor > pool`, but at `pool == 2*floor` `geometry()` also pins the divider (`lo == hi`), so a key or drag still stored 0.5 over a ratio nothing showed; likewise `min_ratio >= 0.5`, where `clampRatio` returns 0.5 and `geometry` ignores `ratio`. One shared `pinned(pool)` (no pool, `2*floor >= pool`, or an empty ratio range) now feeds `geometry`, `clampRatioFor` and `noRoom`, so the three cannot drift apart. Proofs: step key, `step_cells` key and drag at pool 10 / min_pane 5, and a key at `min_ratio` 0.5, each assert the ratio bit-identical; one cell above (pool 11) a nudge still moves the divider. Sabotaging the `>=` reds the first three, dropping the `min_ratio` clause reds the fourth, and over-pinning pool 11 reds the fifth.
- **SplitView: `setRatio` (keys and sash drag) invalidates `.measure`, not `.arrange`; new `step_cells`** (01M9422ZV; `src/controls/split_view.zig`). `measureFn` measures each child against its own share, so a new ratio is a new avail for both; with the measure memo and one persistent `FrameGate` (the terminal loop) the children were arranged from measures taken for the old split, and alternate nudges blanked or mis-wrapped the second pane (a fresh `Scheduler` per render hid it). `.measure` also marks the spine arrange-dirty. `step_cells` (layout units, default 0 = use `step`) moves the divider exactly that many cells per key. Locked by tests that drive alternating key nudges and a sash drag through one persistent `FrameGate` and check both panes' wrapped text each frame (red with `.arrange`), plus a `step_cells` test.

- **Terminal compositor emits the background SGR; a focused selected row no longer presents black on black** (01M9422ZT; `src/render/compositor.zig`, `src/backends/enix_term.zig`). `diffChunk` only ever wrote `ESC[3Nm` for `fg`, so `cell.bg` never reached a terminal: a focused selected List/TableView row (fg = `theme.bg` over bg = accent) showed black ink on the terminal's default black. It now also tracks bg and emits `ESC[4Nm` (`49` = default) on a chunk's first cell and on change (the dirty check already compared whole cells), and every chunk that emitted a cell ends with `ESC[39;49m` so fg AND bg are default afterwards (an unchanged frame still emits zero bytes). The 4-bit `Color` enum maps to 30-37/40-47 (no bright variants); `.default` is 39/49. No golden bytes changed. The Enix kernel console DOES parse these bytes (`enix_term.presentDiff`), and its SGR handler reads only the first parameter, mapping anything but 30-37 to a fg reset. Enix must teach its console background SGR before its prism pin passes this commit; that work is filed in Enix's tracker. `term_windows`, wire_sink and the web projections read cells, not ANSI. `term_windows.Terminal.init` already sets `ENABLE_VIRTUAL_TERMINAL_PROCESSING` on the output handle, so `ESC[4Nm` renders on the Windows console (code-read; a real-console run is not done here). Proofs: compositor tests for the exact byte stream (bg on first cell and on change, 49, reset), per-chunk reset, and no bytes for an unchanged frame; List and TableView projection tests that the focused selected row presents `ESC[3Nm ESC[4Mm` (ink then accent fill).
- **C ABI: a cascade child opened through `openSubmenuOf` is recorded as its parent's `open_child`, so a pointer-fired root leaf closes it** (01M93YAKB; `tools/frozen/contextmenu.zig.txt` -> `src/cabi/generated.zig`). 636f69d made `closeCascade` walk `open_child`, but the C ABI pushes its cascade children itself and never set it, so a C-ABI menu still orphaned an open child. `openSubmenuOf` now sets it and `closeCascadeFrom` clears it. Proof: `cabi_test.zig` opens a root `[Edit >, View]`, opens Edit, and presses View through a `PointerRouter` over the tree's overlay -- the layer ends empty with no key owner; sabotaged by dropping the `open_child` assignment, which reds it.
- **ContextMenu: a leaf fired from a root while a cascade child is open now closes the whole cascade, descendants included** (01M93YAKB; `src/controls/context_menu.zig`). `closeCascade` only walked UP `parent_menu`, so a pointer press on a root leaf under an open child left the child orphaned in the layer, owning the keyboard. A menu now records its `open_child`; `closeCascade` closes the descendants first, then the ancestors, and calls the new optional `Submenu.closed` hook so `Cascade` resets `open_at`. Proof: a root `[Edit >, View]` with `Cascade(2)` -- open Edit, press View -- ends with an empty layer, no key owner and `open_at[0]` false; sabotaged by dropping the descendant walk and by dropping the `closed` reset, each reds it. The keyboard path is unchanged.
- **term_windows `winKeySeq`: Alt+[ and Alt+Shift+O arrive as CSI-u chords; Ctrl+Alt layout characters are typed again** (`01M93YAKD`; `src/backends/enix_term.zig`, `rendering-projections.md`). Alt+[ / Alt+Shift+O were `ESC [` / `ESC O`, so the decoder took them for openers and lost or leaked them; they now go as `ESC [ 91 ; 3 u` / `ESC [ 111 ; 4 u`, which the decoder reads (CSI-u with a modifier) from a POSIX terminal too. LCtrl+LAlt with a printable `uChar` (German `@`, `{`, `[`, `\`) is typed text, not `ESC @`.

- **win32: a native TreeView gets Ctrl+C and the context request, and a typed `TreeView.on_context(node, x, y, ctx)` in every projection** (01M93RDVZ; `src/controls/tree_view.zig`, `src/backends/win32.zig`, `src/backends/win32_context.zig`, `src/cabi/cabi.zig`, `tools/frozen/treeview.*`, `include/prism_c.h`, `rendering-projections.md`, `c-abi.md`). `ChordPump.listKey` served only `.table`, and `WM_CONTEXTMENU` resolved only a ListView row, so a focused SysTreeView32 never got ETX and a right-click, Shift+F10 or the Menu key on a tree item made no request. Now `.tree` joins the chord route, and `onContextMenu` plans a tree like a table: the item is `TVM_HITTEST` at the point (null off every item) or, from the keyboard, the `TVGN_CARET` item at the bottom-left of its `TVM_GETITEMRECT`; its row is the `lParam` the realize stored, handed to the new `TreeView.requestContext(row, x, y)`, which moves the cursor (no expansion) and calls `on_context`. The cell and pixel faces set `on_context_request` and resolve the row by the tree's own row arithmetic (`rowAtOffset`, now shared with the click path). C ABI minor 11: `prism_treeview_on_context(c, fn)` reuses `prism_row_context_fn` (`row` the visible row or `PRISM_ROW_NONE`); C#: `TreeView.Context`. Proofs: host tests in `tree_view.zig` (cell look, pixel look, scroll-into-view), `cabi_test.zig` (kind 5, key 0xF00E, NULL clears) and `TreeViewContextTests.cs`; and a `build-win32-verify` test run on real Windows that sends `WM_CONTEXTMENU` to a real SysTreeView32 (hit item, blank, keyboard anchor, no hook) and offers ETX through `ChordPump`. `win32_context.zig` gains the `TVM_*` constants and `TreeHitTestInfo`, host-tested. TableView's context proof lives in `build-win32-verify`, not the drive harness, so the tree's does too.

- **ContextMenu takes the pointer in the cell projection; OverlayLayer entries can opt into outside-press dismiss** (01M93RT8J; `src/controls/context_menu.zig`, `src/render/overlay.zig`, `src/input/pointer.zig`, `src/controls/popup.zig`, `c-abi.md`). A press on a menu item used to fall to `OverlayLayer.pointerDown`'s `.invoke`, which a menu does not have, so nothing fired. The menu now has an `on_pointer_event` (the mouse twin of its `on_key`): hover and drag move the highlight, a press on a branch opens it through the `submenu` hook, a primary release over a leaf fires it under `invoke_caps` and closes the whole cascade, as Enter does; a cap-denied row, a separator or the border fires nothing and is swallowed. A cascade child is its own overlay entry, so the same handler serves it. `Entry.dismiss_on_outside` (default false; `OverlayLayer.setDismissOnOutside` / `dismissesOnOutside` / `dismissOutside`) lets the `PointerRouter` close flagged entries on a `down` that misses every entry and consume it; a cascade child inherits its parent's flag. Unflagged entries keep the host-owned dismiss contract, so existing hosts are unchanged. Not exposed through the C ABI. Cell units only (a pixel-projection menu is not routed). Tests: 7 in `context_menu.zig`.
- **Clipboard: `Result.sent` says "an unconfirmed escape was emitted"; `.ok` is only what a native clipboard confirmed** (`01M93SW0QV`; `src/core/clipboard.zig`, `src/backends/web_core.zig`, `src/cabi/cabi.zig`, `include/prism_c.h`, `bindings/csharp/Prism`, `rendering-projections.md`, `c-abi.md`). `setText` returned `.ok` once the OSC 52 escape was written, though legacy conhost and tmux without `set-clipboard on` drop it silently. The hosted terminal's sink (`setViaOsc52`) now answers `.sent`. The browser answers `.sent` too: its `.ok` meant "the write was issued", which is the same unconfirmed state (a browser refuses outside a user gesture and the refusal goes only to the page), so `clipboardResult(1)` is `.sent`; win32's `CF_UNICODETEXT` stays `.ok`. C ABI, `PRISM_ABI_MINOR` 10 -> 11, additive: `prism_clipboard_set_text_ex(text, len, out_sent)` reports it (1 sent-only, 0 confirmed or failed); `prism_clipboard_set_text` still answers `PRISM_OK` for both, so an ABI-4.10 caller (and an old C# binding on a new library) is unchanged. C#: `ClipboardResult.Sent` appended; `SetClipboardText` calls the `_ex` form; the sample words it "sent ... to the clipboard". Not done: the Windows console host has no window to own the clipboard (`OpenClipboard(NULL)` makes `SetClipboardData` fail after `EmptyClipboard`, and the existing `ClipboardApi` lives in `win32.zig` owned by a `Window`), so `term_windows` answers `.sent` through OSC 52 like any terminal; a hidden message-only owner window would be new Win32 code unverifiable here. Proofs: `setViaOsc52` answers `.sent` (sabotage: back to `.ok`, reddened, reverted), `clipboardResult(1)` is `.sent`, the cabi tests (`.sent` is `PRISM_OK` to the old call, `_ex` writes 1 for `.sent` and 0 for `.ok`, failures and argument errors), and the C# suite (97 passed) built against the new library.

- **Terminal: the decoder reads modifiers on keys, and delivers them as key edges** (`01M93SW0Q`; `src/backends/enix_term.zig`, `src/backends/terminal.zig`, `src/backends/run_app.zig`, `src/backends/term_windows.zig`, `src/input/key_edges.zig`, `rendering-projections.md`). `ESC [ 1 ; 5 C` (Ctrl+Right) arrived as plain Right, Shift/Alt arrows the same, and `ESC` + a byte (an Alt chord) was dropped, so a terminal app's only distinct shortcuts were raw Ctrl+letter bytes. `Decoder` has a new `.chord` result (`prism.Key`, `prism.Mods`, and the plain key it decoded to before): the xterm modifier parameter 2..9 on CSI and SS3 arrows, Home/End, PgUp/PgDn, Insert/Delete and F1..F12, and `ESC` + byte as Alt + that key. Unmodified keys decode exactly as before, and the lone-ESC and ESC ESC handling is untouched. Both terminal loops (hosted and freestanding Enix) offer a chord as a `down` and an immediate `synthetic` `up` (`KeyEdges.tap`) to the new `RunOptions.on_key_edge` (`run_app.Options.on_key_edge` now applies to `.terminal`) and the focused control's `on_key_edge`; an unclaimed chord routes its plain key (arrows, PgUp, PgDn) or is dropped, so no existing consumer changes. Behaviour change: on the Enix loop Alt+x used to read as Escape and quit unless claimed; it is now a dropped chord. The Windows console path gets `winKeySeq` (key records to the same xterm bytes, AltGr excluded), so both hosts yield the same chords; plain PgUp/PgDn now reach Windows apps as they do on POSIX. Proofs: decode tests for every modifier parameter 2..9 on the four arrows, the `~` keys, F-keys, SS3 and Alt+byte, an unmodified-keys-unchanged test, `winKeySeq` round-tripped through the decoder for every modifier set, and pump and Enix-loop tests that Ctrl+Right reaches `on_key_edge` and plain Right does not. Sabotages, each reverted: dropping the modifier parse reddened the decoder, pump and loop tests (10 failures); decoding ESC+byte as before reddened 8. Enix-side compile not checked (separate repository).

## 2026-12-04

- **Bug: a bound status line that is rewritten in place never repaints; and desktop-verify-x11's Xvfb no longer takes display :0** (01M93N4VB; `examples/web_demo.zig`, `src/reactivity/signal.zig`, `src/backends/desktop_verify.zig`, `src/render/pixel_session.zig`, `desktop-host.md`). Seen on Windows at 225%: the `keys held: N` digit (and the Slider's value) of `web_demo --mode window` showed half a glyph. Not the damage rect, the upload, or the present: `showHeld` printed each update into the one `held_buf` and `set` the bound `Signal([]const u8)` with a slice of it, so the signal's stored slice already held the new bytes, `contentEql` read "unchanged" for any same-length text, and the TextBlock was never invalidated. Its pixels stayed stale in the session; only a repaint that happened to overlap the line (the animating picture's damage, snapped to cells, covers a slice of the status line's lower rows) refreshed part of it, which is the half-drawn digit, and a paused picture left it so for good (the Pause capture pair showed a "0" with a stray mark). `web_demo` now flips two buffers (as `gallery_view` already did); `Signal.set` documents that a slice must not be rewritten in place. Proofs: host tests at 1000 to 3000 thousandths that an alternating-buffer status line equals a whole repaint after every update (in-place, the clipped session was stale from the second update at 1000 and stale at 2250), and that the in-place pattern is stale; `desktop-verify` and `desktop-verify-x11` gain a stress step (50 held-key down/up pairs with 0 to 3 ticks between, then 50 Slider arrows with the picture repainting every tick; after each change the session's pixels are compared with a whole repaint of the tree and the capture with `pixels()`): with the in-place buffer 200 of 200 updates were stale (worst 64 px) and no capture differed, since capture equals `pixels()` and cannot see this; with two buffers 0 of 100. desktop-verify-x11 started its Xvfb with `-displayfd`, which picks 0 under WSLg (`/tmp/.X11-unix/X0`, no `/tmp/.X0-lock`) on the abstract socket that clients try first, capturing the desktop's own X clients while the test ran; it now names the display itself, from 90 up, skipping any number with a lock file or a socket (host test over a temp dir). Windows: `desktop-verify` PASS, `desktop-drive.sh` 17 passed; desktop-verify-x11 PASS.

- **Gate + desktop-verify-x11: lavapipe's ICD is found by `lvp_icd*.json`** (`01M91GBG7`; `scripts/gate.sh`, `src/backends/desktop_verify.zig`, `desktop-host.md`). Both hard-coded Debian's `/usr/share/vulkan/icd.d/lvp_icd.json`, so the desktop-x11 leg SKIPped on Fedora and Arch (`lvp_icd.x86_64.json`). The gate's check and the test's `VK_ICD_FILENAMES` default now search `/usr/share/vulkan/icd.d` then `/etc/vulkan/icd.d` for `lvp_icd*.json`. New test over a temp dir holding only `lvp_icd.x86_64.json` (found; a missing dir finds nothing); sabotage (exact-name match on `lvp_icd.json`) reddened it, reverted.

- **Desktop host on Linux X11, proved headless under Xvfb** (`01M8ZKGWN`; `src/backends/desktop_shell_wgz.zig`, `src/backends/desktop_verify.zig`, `src/backends/run_app.zig`, `src/cabi/cabi_test.zig`, `build.zig`, `scripts/gate.sh`, `desktop-host.md`, `c-abi.md`, `include/prism_c.h`, `README.md`). The shell picks `wgz.win32` or `wgz.linux` at comptime (wgz 99bf246: X11 windows, XInput 2.2 pointer, keys, keymap text); `has_desktop_window`, `runApp` and `prism_tree_run` follow, and the Windows path is the same code. `Options.on_open`'s `Window` carries `host_window`/`child_window` (an `HWND` or an X window id). On X11 the window thread also hooks wgz's damage callback to `FrameLoop.invalidate` (a server with no compositor discards a covered window). No `DISPLAY`, or a server that cannot be reached or refuses the connection, is `error.NoWindowSystem` (`PRISM_ERR_UNSUPPORTED` in the C ABI); no `libxcb.so.1`, Vulkan loader or driver, an adapter with no surface format, or a server without XInput 2.2 or XKEYBOARD is the new `error.GraphicsUnavailable`, one logged warning, no crash. Scale is `Xft.dpi`/96; there is no IME (wgz X6) and no refresh rate (01M8YVCS4, so the 16.67 ms default). `desktop_verify.zig` is now one driver over two platforms: `zig build desktop-verify-x11 -Ddesktop=wgz` starts an Xvfb of its own, points Vulkan at lavapipe, injects keys and a click with XTEST from a second connection (wgz's own `Conn`, reached through `ChildWindow.conn`'s type), closes with a `WM_DELETE_WINDOW` client message and reads the window back with `GetImage`: first upload whole and capture equal to `pixels()`, arrow key to `on_key_edge`, "abc" typed once, last upload the damage rect and under half the surface, Space and click invoke the Button, close ends `run`, every callback on the calling thread, plus no `DISPLAY` and a dead display are `NoWindowSystem`, no Vulkan driver is `GraphicsUnavailable` (4 tests; the same file's Windows run, `zig build desktop-verify -Ddesktop=wgz`, still passes, the two Linux tests skipped). The gate's desktop leg runs it when `Xvfb` and a Vulkan driver exist and prints a SKIP line saying which is missing otherwise. `web_demo --mode window` under Xvfb opened 480x192, 14723 colours, 14720 pixels changing between captures a second apart, and exited 0 on the close message. Sabotages, each reverted: upload nothing after the first frame (capture differs in 934 of 86400 pixels), the session on the window thread (82 of 82 callbacks foreign), and NoDisplay mapped to WindowFailed (expected NoWindowSystem, found WindowFailed). The cabi window test now runs on Linux with `DISPLAY` emptied and asserts `PRISM_ERR_UNSUPPORTED` instead of skipping. Windows rerun: `desktop-verify` PASS, `desktop-drive.sh` 17 passed, 0 failed.

- **Desktop shell: a minimized window ticks without painting, and closes** (`src/backends/desktop_shell_wgz.zig`, `src/backends/desktop_core.zig`, `src/render/pixel_session.zig`, `tools/win32_drive.zig`, `desktop-host.md`). wgz f189c1b runs the tick while the window is zero-sized, so the close request reaches the session and a C caller's hook keeps running. The shell now tells the core `visible` false at zero size and true when a size returns; a hidden `DesktopApp.frame` runs only the app's tick and quit check (new `PixelSession.tickOnly`: no gate, no paint, no present, no upload), and showing again repaints all and owes a whole present. Pacing stays `poll` for a program with an `on_tick`, `idle` otherwise. Host tests: hidden ticks run but paint nothing (damage unchanged, no present), a close quits while hidden. `win32-drive --web-demo` gains a minimized-close scenario (posted `SC_MINIMIZE`, iconic, posted `WM_CLOSE`, exit 0 within 5 s while still minimized): 17 passed, 0 failed. Sabotage (the shell ignores `close_request` while the width is 0) gave the one FAIL (still running 5 s after WM_CLOSE), reverted.

## 2026-12-03

- **Gate: the desktop leg compiles desktop-verify** (`build.zig`, `scripts/gate.sh`). Nothing in the build referenced `desktop_verify.zig` except the step that runs it on a Windows desktop, so a broken desktop-verify passed the gate. `zig build desktop-verify-build -Ddesktop=wgz` builds the exe without running it, and the desktop leg's Windows cross-build runs it. Sabotage (a type error in `desktop_verify.zig`): the leg's old cross-build exits 0, the new step exits 1; reverted.

- **Desktop shell: loop errors are drained each tick** (`src/backends/desktop_shell_wgz.zig`). The shell read the frame loop's events only after `run`'s loop ended, but the queue holds 256 and each reconfigure adds one, so after a few hundred resizes (one drag-resize) a later frame or GPU error was dropped and `run` returned success. The tick now drains them (logged, `FrameFailed` at the end as before). Host tests: an error after 600 reconfigures is seen when drained every 16; drained only at the end it is lost (the old shape).

- **Desktop shell: the window thread and the session hand off without a use-after-free** (`src/backends/desktop_shell_wgz.zig`, `src/backends/desktop_verify.zig`). `run` woke the window thread's host unconditionally at the end, so a window thread that failed before publishing its host (a title that is not UTF-8, as `prism_tree_run` can pass, or a failed `CreateWindowEx`) made `run` call `wake` through an undefined pointer, a crash instead of the error; on the normal path the window thread could see the shutdown flag and destroy the host while `wake` was still reading it; and a window that went unasked (`pump` false) was destroyed while the session still read its queue and owned a surface on it. A `Handoff` now orders it: the session wakes only a published host, and the window thread destroys its windows only after the wake is done, waiting out a window that went unasked (asking the loop to stop until it has) instead of destroying under the session. Host tests (`Handoff`): a failed window thread is not woken; the objects outlive a slow wake. Both red against the old order, green after. `desktop-verify` gains the not-UTF-8 title case, compiled, not run here.

- **Desktop host 6/6: the entry** (`01M8XMCPN`; `src/backends/run_app.zig`, `src/cabi/cabi.zig`, `build.zig`, `tools/win32_drive.zig`, `scripts/desktop-drive.sh`, `include/prism_c.h`, `desktop-host.md`, `c-abi.md`, `README.md`). `Options.window_sink` is optional: null opens the wgz window for `.window` when the build has the desktop host (`-Ddesktop=wgz`; `prism_app` now imports the shell) and is `.summary` otherwise; a named sink is always render-to-buffer. The window's first size is `width` by `height` cells at the face's cell size, times the display scale; the pixel session's config is one function shared with the browser arm. `prism_tree_run` with `PRISM_MODE_WINDOW` opens it in a library built with the option (callbacks on the calling thread) and answers `PRISM_ERR_UNSUPPORTED` otherwise, including on a target with no wgz window (`error.NoWindowSystem`); a zero size is `PRISM_ERR_ARG`. `PRISM_ABI_MINOR` 9 -> 10, a behavior change with no new symbol (c-abi.md 9i); header, c-abi.md and `cabi_test` in step. Proofs: host tests that a named sink never opens a window and a null one is the summary (or `NoWindowSystem` on a target without wgz), and that the C ABI refuses `PRISM_MODE_WINDOW` without the host; sabotages (null sink not the summary; a named sink ignored under the desktop build; the C ABI accepting `.window` without the host; the desktop arm printing a summary) each reddened their test, reverted. On Windows from WSL, `scripts/desktop-drive.sh` runs `prism-web_demo.exe --mode window` (built with `-Ddesktop=wgz`) through `win32-drive --web-demo`: the window opens at 1080x432 client pixels (Per-Monitor-V2 at 225%), the capture renders many colours and the on_tick picture changes between captures, a posted click and two posted `WM_CHAR`s change the TextInput row, a posted click on Pause freezes the picture (two captures 500 ms apart identical), and a posted `WM_CLOSE` exits 0 (14 passed, 0 failed); sabotages (no Pause click, no characters, no `WM_CLOSE`) each gave their one FAIL, reverted. The hands-on list in desktop-host.md is not done.

- **Desktop host 5/6: the wgz shell and `zig build desktop-verify`** (`01M8XMCPMV`; `src/backends/desktop_shell_wgz.zig`, `src/backends/desktop_verify.zig`, `src/backends/desktop_wgz.zig`, `build.zig`, `desktop-host.md`). `desktop_shell_wgz.run` opens a wgz `HostWindow` and `ChildWindow` on a window thread and runs wgz's `FrameLoop.run` on the caller's thread: the tick drains the input queue through the adapters into `DesktopApp`, answers `render`, `poll` (at `Metrics.refresh_ns`) or `idle`, and stops the loop on `quit`; a close request ends `run` and the surface is released before the window goes. The present is one texture in the surface's byte order: a painted frame writes the damage rect into it in place, every presented frame copies it whole into the surface (`copy_dst`, no shader); an `rgba8` surface takes a swizzled copy. The adapters follow wgz 2007b42: `KeyEvent.char` reaches the core, and a wheel notch is the system's lines (or a page, or nothing) per notch. `zig build desktop-verify -Ddesktop=wgz` cross-builds a Windows test exe and runs it through WSL interop: posted arrow, character, Space and click messages reach their controls (a posted key's `WM_CHAR` is the pump's, so the text enters once); the `PrintWindow` capture (`PW_RENDERFULLCONTENT`) equals `pixels()` after the first frame and again after a typed change, which uploaded only its damage rect; a posted `WM_CLOSE` ends `run`; every callback ran on the calling thread. Sabotages: no upload after the first frame reddens the capture check (2394 pixels differ) and the upload check; the session on the window thread reddens the thread check (86 callbacks foreign); both reverted. The Linux gate leg builds and tests the shell's host-side parts (`zig build test -Ddesktop=wgz`).

- **win32-drive: the GroupBox check fails instead of skipping** (`01M8YQX27`; `tools/win32_drive.zig`). A page whose tab-body colour cannot be sampled (no tab control, or its corner outside the capture) now records a FAIL, and so does the Cntnrs page when no group box (a top-level Button of at least 400x60) is found; both used to skip silently, so a gallery layout change would have switched the check off. Run: 156 passed, 0 failed, same count as before; sabotage (width threshold 400 to 4000) gave 2 FAILs (gallery and nomanifest), reverted.

- **Screen-reader automation 3/3: NVDA portable with speech logged to a file, on Edge** (`01M8XMDMMP`; `bindings/csharp/win-nvda-check.sh`, `tools/nvda/prismdrive.py`, `tools/nvda/win-nvda.ps1`; `accessibility-web.md` "Testing"). A portable NVDA 2026.3.2 with the "No speech" synthesizer runs a plugin that drives it from inside (browse-mode quick navigation, activate, `IAccessibleValue` set) and records what NVDA would speak; 11 assertions on `web_demo` in Edge held (`Pause button`, `80 level slider`, `table with 3 rows and 2 columns`, activate toggling the module), and the six sabotages each reddened theirs. Edge runs in the background; NVDA injects into it only after it was foreground once (it is at launch). Firefox is not installed, so skipped.
- **Slider text 8/8: the docs match the built mirror** (`01M8XZMZQ`; `accessibility-web.md` "Slider value text"). The section is `[built]` and in the present tense (the "Expected" table is a plain table; each proof says built, with its measured run counts), the stream is described as version 3 (`num_kind`, `min`/`max`/`step`), and the UIA bullet in the testing list reads the slider as 0..100 where it said 0..1000. Docs only; no code changed.
- **Slider text 1/8 and 7/8: the UIA probe and the main run in own units** (`01M8XZMZH`, `01M8XZMZPY`; `bindings/csharp/Prism.UiaCheck`, `bindings/csharp/win-uia-check.sh`, `examples/web/range-probe.html`; `accessibility-web.md` "Slider value text"). `win-uia-check.sh --probe` serves a fixture of a range with `aria-valuetext="low"`, one without, and a `div role=slider`, and `Prism.UiaCheck --probe` asserts UIA `Value` "low", "3", "low" and `RangeValue` 3 for each: measured in Edge 158.0.4370.45, the text is what `Value` reads (9 ok, 0 failed); sabotage (the attribute dropped from the fixture) reds `Value` for that element (8 ok, 1 failed). The main run's slider block is now in the demo's own units: `RangeValue` 0..100 equal to the status line's number, `Value` that number as text, `SetValue(100)` and `SetValue(0)` read back exactly, another value one step (5). Sabotages: the mapping's `max` of 1000 (4 failed) and `aria-valuetext` "n%" (3 failed) each red it. Final run 20 ok, 0 failed. Firefox is not installed on the Windows side; not run.
- **win32 owner-draw islands set `Surface.host_focused`** (`01M8Y4A1D`; `src/backends/win32.zig`). `paintOwnerDraw` now paints an island with `host_focused = GetFocus() == the top-level window`: an island never holds the OS keyboard itself (its keys arrive at the top level's key path), so a ring-focused island control shows its cue exactly when keys would reach it, and not while another window is active or a native child (an EDIT, the sash) holds the keyboard. The top level's `WM_SETFOCUS`, `WM_KILLFOCUS` and `WM_ACTIVATE` invalidate every island (`Window.invalidateIslands`). Proof: a win32-verify test prints a focused TableView in a Card island with the window, then a native EDIT, holding the keyboard (pixels differ; the EDIT move queues the island's repaint; the return restores the same pixels). Sabotage: `host_focused` always true, and the `WM_KILLFOCUS` invalidation removed, each redden it.
- **`prism_tree_run`'s `raw_arrows` wiring has red tests** (review of `01M8Y1HC6`; `src/cabi/cabi.zig`, `src/backends/run_app.zig`, `src/backends/terminal.zig`). The three pass-throughs from `PrismRunOptions.raw_arrows` to `pumpInput` were inline struct literals inside loops no test can start, so the design's "`prism_tree_run` passing `false`" sabotage had no red test. Each is now a function (`cabi.runOptionsOf`, `run_app.terminalOptions`, `terminal.inputHost`) with a test; each link sabotaged to `false` reds its test. No behavior change.
- **PropertyGrid: Left and Right stay in the inline edit at the caret's edge** (review of the arrow rule `01M8Y11V0`; `src/controls/property_grid.zig`). The rule's text clause reads the focused control's `accepts_text`, which the grid does not set, so Left at the start or Right at the end of an inline edit moved focus out mid-edit (in the browser and desktop hosts before the rule, and in the terminal loops and `prism_tree_key` since it). The grid now keeps both while editing; Up and Down still leave, as from a single-line field. Test: `FocusRing.handleArrow` over an editing grid and a Button (red before: Right at the end moved focus).
- **Calendar: an arrow with no selection selects day 1** (review of `01M8Y1HC9`; `src/controls/calendar.zig`). Since arrows 7/8 a Calendar at day 0 (no selection) kept Left and Up and did nothing, a dead key; Down jumped to day 7. Any arrow from day 0 now selects the month's first day and is kept. Test: each arrow from day 0 gives day 1 (red before: Left and Up left day 0, Down gave 7).
- **Arrows 8/8: docs** (`01M8Y1HCB`, closes arc `01M8Y11V0`; `rendering-projections.md`, `c-abi.md`). The "Arrow keys: the focused control first, then the ring" section is `[built]`, citing steps 1-7 (be2f2a5, 8c8afc7, f9ddd8e, 43398cc, 709070a, a6ded86, 6c83a3e). Deviations recorded: `terminal.RunOptions.raw_arrows` landed with step 5, and `prism_tree_run`'s `raw_arrows` wiring is compile-checked only (no red test). The "Pixel hosts" Keys paragraph and `accessibility-web.md` already described `handleArrow`; `c-abi.md` §9 now says `prism_tree_key` routes an arrow by it. `arrows_to_control` survives only in changelog history and the design's marked problem statement.
- **win32 gallery Cntnrs page showed the Lists page through its GroupBox (`01M8XYSE8`).** Not overlapping rects: a group
  box paints only frame and caption and the parent clips its rect, so the previous page's list rows stayed on screen
  inside it. `onTabSelChange` now hides the old page and repaints the tab body before showing the new one; win32-drive
  asserts each group box's inside corner is the tab body colour (red before, 156 pass after).
- **Arrows 4/8 (`01M8Y1HC4`).** A scripted `pumpInput` test: `ESC [ B` on a focused List selects the next row and
  focus stays; the `raw_arrows` plumbing and its Button case landed with 5/8.
- **Arrows 3/8 (`01M8Y1HC3`).** `PixelSession.Config.arrows_to_control` and its `web_core`/`desktop_core` setters
  are deleted: `PixelSession.key` goes through `routeLoopKey`, whose arrow arm is `FocusRing.handleArrow`, so the
  browser and desktop hosts behave as before (their arrow tests pass with only the field removed).

- **`routeLoopKey`'s arrow arm uses `handleArrow`** (`01M8Y1HC0`, step 2 of 8 of `01M8Y11V0`; `src/render/overlay.zig`, `src/backends/run_app.zig`). A terminal-loop arrow is now offered to the focused control's `on_key` first and moves the ring only on a decline; `raw_arrows` is exactly "an arrow never moves focus" (`handleKey` alone). The overlay key owner still takes every key first, so an arrow a ContextMenu declines reaches nothing behind it. Pinned tests updated: the `enixRouteKey` table (a consuming handler keeps Up; a declining control's Up moves focus; `raw_arrows` on a decline moves nothing), the fake-Io pair (plus a declining twin) and the mouse-script test; new proof of a ContextMenu over a focused List. Sabotages (`ring.move` restored; the arm hoisted above the overlay step) each redden them.
- arrows 5/8 (`01M8Y1HC6`; `src/cabi/cabi.zig`, `tools/frozen/header_{preamble,tail}.h.txt`, `include/prism_c.h`, `bindings/csharp`, `c-abi.md`): `prism_tree_key` routes an arrow through `FocusRing.handleArrow` (the control's `on_key` is the claim, a text caret keeps its edge, else the ring moves; consumed 1 for each, 0 on an empty ring), so a headless host and a real run agree. `rawArrowsOnKey` and its `.on_key`/`.key_ctx` wiring are deleted; `prism_tree_run` passes `tree.raw_arrows` to the new `run_app.Options.raw_arrows` -> `terminal.RunOptions.raw_arrows` -> `routeLoopKey` ("an arrow never moves focus"). `PRISM_ABI_MINOR` 8 -> 9, a behavior change with no new symbol (c-abi.md §9). Pinned by three `cabi_test.zig` tests and a scripted `pumpInput` test in `terminal.zig`.
- **`FocusRing.handleArrow(key)`: the arrow rule, in the core** (`01M8Y1HBY`, step 1 of 8 of `01M8Y11V0`; `src/input/focus.zig`). The focused control's `on_key` is offered the arrow first; a decline is kept by a text control (Left/Right, and Up/Down when `text_multiline` is true); otherwise the ring moves (Up/Left back, Down/Right forward). False only on an empty ring or a non-arrow key. Nothing calls it yet (`routeLoopKey` is step 2). List, TableView and TreeView already decline when empty and consume the arrow at their edges, as the design's table claims. Proofs: Button, List, Button (Down moves the selection not the ring; Down at the last row moves neither; Right moves the ring; an empty List's Down moves the ring; Down on a Button moves it), the offer-before-move order, single and multi-line text fields, the empty ring. Sabotages: moving without offering reds the first and third; deleting the text-field clause reds the text test; both reverted.
- arrows 6/8 + 7/8 (`01M8Y1HC7`, `01M8Y1HC9`; `src/controls/{scroll_viewer,calendar}.zig`, tests in them and `date_picker.zig`): a ScrollViewer declines an arrow on an axis with no scroll range (content that fits declines all four) and keeps it at the limit of an axis that has one; a Calendar consumes Left on day 1, Right on the last day and an Up or Down that would leave the month, without moving the day, and a DatePicker delegates. Old tests that expected `false` at the Calendar edge now expect `true` and an unmoved day. Proofs at the `on_key` level (the ring fall-through is `handleArrow`, another step): sabotage unconditional `true` reds both ScrollViewer tests, `return false` at the month edge reds the Calendar and DatePicker tests; both reverted.
- **TableView, List and TreeView draw a focus cue on the cursor row** (`01M8Y11TZ`; `src/controls/{table_view,list,tree_view}.zig`, `render.tintSpan`, `PixelSurface.bandDiff`). A focused control now fills its cursor row with the `accent` role and inks it in `bg`; an unfocused one keeps its selection as `accent` ink with no fill. Both looks: the cell render (the TableView control-column cells keep the Button's own cue, so only text cells take the band) and the pixel paint. The gate is `control.focused and host_focused`, as the Button's. No new theme role: `accent` is already "the focused/selected cue" and `bg` is the inverse ink the pixel fill used. The TreeView had the same gap and gets the same fix; its indent guides, hidden on the old always-filled row, now hide only on the focused one. The Win32 projection is untouched: it realizes native LISTBOX/ListView/TreeView controls and never runs these render or paint bodies. Proofs, per control and per look (six): a focused and an unfocused render differ on the cursor row and nowhere else; the unfocused one still shows accent ink and no fill. Sabotage (`has_focus = false`) reds all six; `has_focus = true` reds all six.
- **Web mirror: the Viewer's fallback name is a page option, and the demo names its Viewer** (01M8Y11V1): the `Scrollable area` fallback was English and the page's alone to change in the source. `mount`'s `a11y` takes `{ labels: { scrollArea } }` (passed as `createMirror`'s `labels`); the default stays `Scrollable area`, and a ScrollViewer's own accessible name still wins. `examples/web_demo.zig` names its Viewer `demo rows`; `scripts/web-check.cjs` `ax-roles` asserts that name and that the fallback is absent. New web-harness test `mirror labels`. Sabotage: the option ignored (fallback hard-wired) reds it on the custom-label assertion; reverted.
- **Prism.Sample.Embed: a WinForms host over the pixel seam, with a `--self-test`** (`01M8XMDT4` of `01M8QEP4N`; `bindings/csharp/Prism.Sample.Embed`, `bindings/csharp/win-embed-check.sh`, out of the gate and `test.sh`). `net10.0-windows` (not the spec's net8: `Prism.csproj` is net10.0), `EnableWindowsTargeting`. A panel blits `PixelBuffer` with `Bitmap.LockBits` `Format32bppRgb`, forwards mouse and wheel through `PointerEvent`/`PointerWheel`, calls `SetContextSynthesis(false)` and forwards `WM_CONTEXTMENU` as kind 5, relayouts on resize. `--self-test`: PrintWindow of the panel against the tree's demo Image pixel, then a posted `WM_LBUTTONDOWN`/`UP` at `prism_control_rect`'s centre of a button (through the form's coordinates plus the panel's offset) must run its action. Run through interop on the real host (session locked, LockApp foreground): the click check held every run; PrintWindow with `PW_RENDERFULLCONTENT` read black in 5 of 6 runs, with flag 0 it held in 9 of 9 (a `WM_PRINTCLIENT` read of the same pixel always matched). A black PrintWindow in a locked session exits 2 with the reason; any other failure exits 1. Sabotaged red and reverted: R/B swapped in the blit (exit 1, `2A45E0` against `E0452A`), the press forwarded at the panel point plus its offset (exit 1, action did not run). Not asserted: kind 5 and resize (a person, with a non-100% scale).
- slider text 6/8 (`01M8XZMZP`): `web-check` `ax-values` in the control's own units: Chromium's tree gives the slider `valuemin` 0, `valuemax` 100 and a value within the status line's integer rounding; in both engines the element's `value` equals its `aria-valuetext` and the status line. The v/10 scaling and the mismatch note are gone. CDP now reports `valuetext` "80.25" equal to `value` (it builds `valuetext` from `kValue`; the number and the text are the same, so it agrees either way). Sabotage: `max` "1000" reds Chromium; the unrounded text reds both engines.
- slider text 5/8 (`01M8XZMZN`): the mirror's range `input` listener compares against the element's own `min` and `max` (read back from the attributes it wrote) where it had 0 and 1000, so End and Home fire at a slider's own ends and a scroll bar's 0 and 100. Harness: an input at 0.05 is one step (5), at 100 End, at 0 Home; sabotage (compare against 1000) reds both wasm tags.
- slider text 3/8 + 4/8 (`01M8XZMZK`, `01M8XZMZM`, one commit: the page's mapping needs the v3 fields to be tested against the real wasm): mirror stream version 3 (`has_num` is `num_kind` 0 none / 1 fraction / 2 ranged; three `f32` `min`, `max`, `step` follow `num` in every `open`; a Slider and NumericUpDown carry `range_value` in the control's units); `prism_web.js` `MIRROR_VERSION` 3 and the exported pure `rangeAttrs` (seven-digit decimals, grid step = step/100 floored at range/100000 or range/1000, the end rule, a scroll bar 0..100 "n%"), a spin button gains `aria-valuemin`/`aria-valuemax`. Proofs: host stream test (sabotage: emit the normalized value), harness mapping cases (sabotages: no end rule; unrounded text). The `input` listener is unchanged (step 5).
- slider text 2/8 (`01M8XZMZJ`): `NativeWidget`'s `nud_min`/`nud_max`/`nud_step` are now `range_min`/`range_max`/`range_step` (win32 and NumericUpDown follow) with a new `range_value`; `Slider.widgetFn` fills all four in the control's units while `value` stays normalized. Host test: `Slider.init(0,10,1,5)` carries 0, 10, 1, 5 and value 0.5.

- **Web mirror: a TableView's control-column button sits in a `gridcell`** (review of 01M8XV7SP). With the table a `grid`, a button cell was a `button` directly under a `row`, which ARIA forbids (a row owns cells only; axe's `aria-required-children`), so a screen reader's cell navigation skipped it. Any child of a row that is not already a `gridcell` now gets a `gridcell` wrapper element that carries the box; the button keeps its own element, role, name, click and focus, and a click on the wrapper invokes it too. `tools/web-harness.mjs` pins the structure, the element identity across syncs and the removal.

- **Web mirror: a TableView's cursor cell no longer takes DOM focus from the focused control** (review of 01M8XMDMK). The menu-row fix let any node the stream marks `focused` become the page's focus target, the last one in reading order winning. A TableView's control-column cursor cell carries `focused` whether or not the table holds focus, so a table placed after the focused control pulled DOM focus (and the screen reader) onto its cell on every sync. A focused ring member now outranks any other focused node; a node off the ring (a menu row, when the open menu owns the keyboard and the ring's focus is not emitted) takes focus only when no ring member holds it. `tools/web-harness.mjs` pins both halves (the old rule fails the first, the pre-01M8XMDMK ring-only rule the second).

- **conpty-run: the C# sample's terminal mode on a real Windows console** (01M8XMDMP of 01M8QEP4M; `tools/conpty_run.zig`, `zig build conpty-run`, `scripts/conpty-check.sh`; not a gate leg, it needs Windows and the .NET SDK). A cross-built exe that makes the console WSL interop lacks: `CreatePseudoConsole` over two pipes, the child attached with `STARTUPINFOEX` / `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE` (no cmd.exe), the VT stream saved to a file, `--in-hex` chunks written as input, the child's exit code returned (124 on timeout, killed; the child sits in a kill-on-close job). The runner clears its own std handles before `CreateProcessW`: without that a child launched from interop wrote to the runner's redirected stdout instead of the pseudo console. The script publishes `Prism.Sample` for win-x64, builds `prism_c.dll` and the runner, and asserts: `--mode terminal --exit-after-ticks 20 --print-rows` exits 0, `ESC[?1049h` precedes `ESC[?1049l`, the printed rows sit ahead of the alt-screen enter; and, driving `term_windows.zig` input, a lone Esc quits a 100000-tick run inside the timeout. Result on the real host: 6 passed, 0 failed; `PRISM_ERR_IO` does not occur under ConPTY (with the console-less interop launch the sample died with `PrismException: Io`). Sabotaged red and reverted: output timeout 1.5 s (exit 124, no leave), no `--print-rows` (rows missing), no input bytes (exit 124 and no focus repaint), `term_windows.zig` `deinit` without `ESC[?1049l` (enter/leave order fails). Review correction (same day): the Tab assertion could not fail on a miscount (four Tabs from Save end on Toggle popup; Context menu repaints both on gaining and on losing focus), and the Menu key was never delivered: ConPTY reads a bare `ESC[29~` as F16, and the table, which Tab does reach on the fifth press, draws no focus cue, so its focus was invisible in the stream. Run 2 now sends five Tabs, then the Menu key, Enter and Esc as win32-input-mode records, and asserts the `Copy ID` row menu opens, Enter writes `status: copied 01M8XMBKFP` and the OSC 52 of that ID, and Esc quits (8 passed; `winContextKeySeq` ignoring `VK_APPS` turns three red). Left for a person (01M8QEP4M): glyphs and colours in Windows Terminal, legacy cmd and PowerShell.
- **Review fix: win32-drive's item 17 dropdown capture is no longer one flat colour** (review of 01M8XMDMH/01M8XW22X). The `ComboLBox` was captured the moment it became visible, which is the first frame of its drop animation, before a row is painted: the capture FAILed as one flat colour in 9 of 10 runs (both exes; 01M8XW22X recorded it as intermittent), so `win32-drive` exited 1 on a healthy gallery. It now waits 600 ms before the capture: 3 runs of 154 passed, 0 failed. Settled at the same time, not changed: item 17 cannot see a `win32_combo.windowHeight` regression on this Windows build, by any out-of-process reading. A v6 combo sizes its list itself (its `CB_GETDROPPEDCONTROLRECT` stays 155 px whether the HWND is given the bare field or field + 600), and a v5 combo reports the given height plus a fixed 137 px, which covers four rows even when handed the bare field (174 px). The host unit tests of `win32_combo.zig` remain the only guard.
- **Review fix: win32-drive's item 17 dropdown capture is no longer one flat colour** (review of 01M8XMDMH/01M8XW22X). The `ComboLBox` was captured the moment it became visible, which is the first frame of its drop animation, before a row is painted: the capture FAILed as one flat colour in 10 of 12 captures over 6 runs (both exes; 01M8XW22X recorded it as intermittent), so `win32-drive` exited 1 on a healthy gallery. It now waits 600 ms before the capture: 3 runs, 154 passed and 0 failed each. Settled at the same time, not changed: item 17 cannot see a `win32_combo.windowHeight` regression on this Windows build, by any out-of-process reading. A v6 combo sizes its list itself (its `CB_GETDROPPEDCONTROLRECT` stays 155 px whether the HWND is given the bare field or field + 600), and a v5 combo reports the given height plus a fixed 137 px, which covers four rows even when handed the bare field (174 px). The host unit tests of `win32_combo.zig` remain the only guard.
- **Review fix: an interrupted `win-uia-check.sh` no longer leaves Edge running** (review of 01M8XMDMM). `Prism.UiaCheck` ended Edge only in its `finally`, which does not run when the probe is killed from WSL (Ctrl-C, `timeout`, a SIGKILL of the interop proxy): killing it 10 s into a run left 11 `msedge.exe` processes on the throwaway profile. The probe now joins a kill-on-close job object before it starts Edge, so Edge and its helpers are in the job from their first instruction and die with the probe however it ends; the same kill leaves 0. The throwaway profile directory is still left in `%TEMP%` on such a kill.
- **conpty-run: the C# sample's terminal mode on a real Windows console** (01M8XMDMP of 01M8QEP4M; `tools/conpty_run.zig`, `zig build conpty-run`, `scripts/conpty-check.sh`; not a gate leg, it needs Windows and the .NET SDK). A cross-built exe that makes the console WSL interop lacks: `CreatePseudoConsole` over two pipes, the child attached with `STARTUPINFOEX` / `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE` (no cmd.exe), the VT stream saved to a file, `--in-hex` chunks written as input, the child's exit code returned (124 on timeout, killed; the child sits in a kill-on-close job). The runner clears its own std handles before `CreateProcessW`: without that a child launched from interop wrote to the runner's redirected stdout instead of the pseudo console. The script publishes `Prism.Sample` for win-x64, builds `prism_c.dll` and the runner, and asserts: `--mode terminal --exit-after-ticks 20 --print-rows` exits 0, `ESC[?1049h` precedes `ESC[?1049l`, the printed rows sit ahead of the alt-screen enter; and, driving `term_windows.zig` input, four Tab bytes move focus (Context menu is repainted) and a lone Esc quits a 100000-tick run inside the timeout. Result on the real host: 6 passed, 0 failed; `PRISM_ERR_IO` does not occur under ConPTY (with the console-less interop launch the sample died with `PrismException: Io`). Sabotaged red and reverted: output timeout 1.5 s (exit 124, no leave), no `--print-rows` (rows missing), no input bytes (exit 124 and no focus repaint), `term_windows.zig` `deinit` without `ESC[?1049l` (enter/leave order fails). Not proved: Down and the Menu key (`ESC[29~`) are sent, but the Menu key acts only on a focused table row and Tab never lands on the table in the sample, so `winContextKeySeq` through term_windows.zig stays unasserted. Left for a person (01M8QEP4M): glyphs and colours in Windows Terminal, legacy cmd and PowerShell.
- **win32 gallery visual faults from win32-drive's captures** (01M8XW22X, 225% scale). Two real bugs fixed, four judged capture artifacts or native behaviour. (1) A `Separator` island rasterized its cell render onto the cell theme's black, so every rule was a thick black band with a thin green line; `paintOwnerDraw` now draws the OS's etched rule (BTNSHADOW + BTNHIGHLIGHT, `dpi/96` px each) on the window colour (`Separator.fromControl`, like `Image.fromControl`). (2) The stray up/down arrow floating on Basic and W32 Menus was a NumericUpDown's spinner from another tab page: the page show/hide (`realizeTabPages`, `onTabSelChange`) touched only the buddy EDIT, and `relayout`'s `UDM_SETBUDDY` re-link re-showed the spinner; `WidgetEntry.showWindows` hides and shows both, and the re-link follows the buddy's visibility. Not bugs: the Repl's first line abuts the caption (disjoint rects, descenders touch; same row packing everywhere), the table's partial last row is the native ListView clipping at a non-integral height, the blank tab strip does not reproduce (the driver captures after the log's `ready` and `on_tick` lines; a PrintWindow before first paint is the artifact), the band under the log is the DWM frame area PrintWindow includes (the client ends at the log's bottom border; client 1861 px + 65 px caption = the log's last row). Proofs, each sabotaged red and reverted: verify test "tab pages: a NumericUpDown's spinner follows its buddy EDIT's page" (red before the fix, and with the relayout re-show restored) and "Separator island: its slot is the window colour" (`expected 15790320, found 0` with the Separator branch disabled). `win32-drive` now saves a `-layout.txt` (class and rect of every visible child) beside each page's PNG and asserts per page: no owner-draw island overlaps a top-level sibling, no spinner shows without an EDIT under it, no full-width one-row island on Basic or a W32 page is black at its corner. Recorded, not fixed: the item 17 dropdown capture of the no-manifest exe (and sometimes the manifest one) is intermittently one flat colour on HEAD too (PrintWindow of the ComboLBox); and `prism-win32_gallery_nomanifest.exe` segfaulted once inside COMCTL32 from `pumpUntilClosed` while the driver was slowed down (v5 comctl, cause not found).
- **Screen-reader automation 2/3: a Windows UI Automation client drives the mirror in headed Edge** (01M8XMDMM): `bindings/csharp/Prism.UiaCheck` (WPF's `System.Windows.Automation`, `net10.0-windows`, framework-dependent, no prism code) and `bindings/csharp/win-uia-check.sh`, out of the gate and `test.sh` like `win-validate.sh`: `zig build web`, a node server of the repository reached from Windows by localhost forwarding, `dotnet publish -r win-x64`, run through interop. It starts Edge on a throwaway profile (ended and deleted even on failure) and asserts through UIA: `InvokePattern.Invoke` on the Pause button toggles the module's pause, twice; the Slider's `RangeValuePattern` is 0..1000, `SetValue(1000)` and `SetValue(0)` read back exactly, `SetValue(500)` is one step; the table is a `GridPattern` of three rows and `SelectionItemPattern.IsSelected` reads the module's row. Decides 01M8QSBED's first fallback: a `pointer-events: none` mirror element is activatable through the platform accessibility API (Edge's UIA `Invoke` arrives as the element's `click`), so the pointer-taking fallback is not needed for Windows UIA. Finding: `SelectionItemPattern.Select` on an unselected row arrives as a `click` on a row that has no verb, so the selection does not move (printed as a note). Also found: a locked Windows session leaves Edge's web tree empty, and a UIA client launched through interop did not reliably make Chromium build it without `--force-renderer-accessibility`. `accessibility-web.md` records the proof.
- **Web mirror: the Viewer is a named region, not a silent focusable stop** (01M8XV7SR): a `ScrollViewer` projects as an unnamed `region`, which the page left a bare element, yet it is a ring member and so got `tabindex=-1` and DOM focus: a screen reader landed on a node with no role or name. It stays focusable (its arrows scroll, so it is an interactive stop) and now has both: the `scrollviewer` widget kind gets mirror code 21 (additive; unknown codes already read as no kind), the page maps it to `role=region` and, with no name of its own, `aria-label="Scrollable area"`. `scripts/web-check.cjs` `ax-roles` asserts the region and its name in both engines. Sabotage: the `scrollviewer` branch removed reds `ax-roles` (`region "Scrollable area": 0 in the tree`); reverted. `accessibility-web.md` role table updated.
- **Web mirror: the TableView is a `grid` of `row`s and `gridcell`s** (01M8XV7SP): `aria-selected` is allowed on a row only inside a `grid` or `treegrid`, so the mirror's `role=table` lost the selected row in Chromium's accessibility tree (found by 01M8XMDMK). `prism_web.js` maps the `table` kind to `grid`, its `listitem` rows to `row`, and the `edit` fields of a row to `gridcell` (named by the column, the cell's text as content; a table cell is read-only). `scripts/web-check.cjs`: `ax-roles` asserts the `grid` and six named `gridcell`s, `ax-states` now fails Chromium as well as Firefox unless exactly row A-101 is selected, the Chromium note is gone. Sabotage: the `table` kind left a `role=table` reds `ax-roles` (no grid) and `ax-states` ("selected: nothing"); reverted. TreeView stays `tree`/`treeitem`, where `aria-selected` is valid; it would need `treegrid` only if it grew columns. `accessibility-web.md` updated. The Node harness asserts no table role.
- **Screen-reader automation 1/3: the browser accessibility tree** (01M8XMDMK): four more `scripts/web-check.cjs` groups (`ax-roles`, `ax-values`, `ax-states`, `ax-menu`), orchestrator-run. Chromium is read through CDP `Accessibility.getFullAXTree`; Playwright's Firefox has no accessibility domain, so Firefox is read through `ariaSnapshot` (the ARIA name and role rules over the DOM, not Firefox's native tree). They assert the demo's roles and names, the canvas absent, the Slider's range value following the module, focus in the tree following Tab, the selected row, and the opened context menu (`menu`, one `menuitem`, focus inside it, gone on Escape); each group was sabotaged in `prism_web.js` and went red. Product fix found by it: a menu row is not a ring member, so the mirror never gave it `tabindex` or DOM focus and a reader stayed on the container; the node the projection marks `focused` is now focusable and takes focus. Recorded, not fixed: neither engine speaks `aria-valuetext` on the native range (it reads the raw 0..1000 value), and Chromium drops `aria-selected` on a `role=table` row. `accessibility-web.md` updated.
- **win32-drive: the out-of-process half of the real-Windows checklist** (01M8XMDMH of 01M8QEP4K; `tools/win32_drive.zig`, `zig build win32-drive`, `scripts/win32-drive.sh`; not a gate leg, it needs a Windows desktop session). A cross-built exe run through WSL interop: starts `prism-win32_gallery.exe`, its no-manifest twin and `trk-gui --mode native` (all in one kill-on-close job object, terminated on every exit path), finds their windows and drives them by SendMessage/PostMessage only (no SendInput, no foreground, no screen read). It reads the W32 event log back with WM_GETTEXT on the log EDIT, walks all 13 tab pages with the strip's own arrow keys (a WM_NOTIFY sent from outside the process fails with ERROR_ACCESS_DENIED; tab titles are read through the gallery's memory with TCM_GETITEMW), saves a `PrintWindow(PW_RENDERFULLCONTENT)` PNG per page (zlib via `std.compress.flate`; asserted not one flat colour), and asserts: the log's `ready` and `on_tick` lines; each page swaps in its own set of visible HWNDs; item 17 on both exes (4 rows, `CB_SHOWDROPDOWN` then `CB_GETDROPPEDSTATE` 1, a visible `ComboLBox` at least 4 rows tall and as wide as the combo, closed again, none left over); item 16 (a `BM_CLICK` on "Swap items" reads back as the `swap:` log line and the combo holds 3 rows); item 19 (the trk-gui table has rows, 7 key messages move its selection and it stays alive, a tab switch and back, WM_CLOSE and exit 0; SKIP when no trk-gui exe is built). Result on the real host: 94 passed, 0 failed. Sabotaged red and reverted: `CBS_DROPDOWNLIST` made `CBS_SIMPLE` (item 17 fails on both exes), `combo.setItems` dropped from `swapNow` (item 16 fails on both), `onTabSelChange` returning early (every page after the first fails the new-page check), trk-gui pointed at a missing store (item 19 fails, exit 1). Finding: shrinking `win32_combo.windowHeight` to the bare field height does NOT shrink the list on this Windows build, with or without the manifest, so item 17's "list has room" check cannot see that regression here (the host unit tests of `win32_combo.zig` still pin the formula). The item 19 sabotage is driver-side: trk-gui is another repository with its own prism pin, so a product-side break was out of reach.
- **Web validation automation: `scripts/web-check.cjs`** (01M8XMDMJ): a Playwright script beside `web-shot.sh`, orchestrator-run, not a gate leg. Serves the repo on localhost and drives `examples/web/` in a fresh context per check, reading the program back through the accessibility mirror (the demo's status line and each control's CSS rect). Groups: display (real scale factors 1, 1.5, 2, 3: Chromium `--force-device-scale-factor`, Firefox `layout.css.devPixelsPerPx`; WebKit has no such switch and gets the emulated factor; canvas backing is the device-pixel box and a click at a button's last CSS row activates that button only), touch (tap, activation on release via CDP touchStart/touchEnd, the text element active only while the TextInput has focus), keys (held arrow, then `blur()` or focus moved elsewhere: count 0), escape (Escape from the Slider, Tab reaches a tab stop outside the demo), ime (CDP `imeSetComposition` then `insertText`: nothing inserted until the commit, then only the commit; Chromium only), context (right-click on a row and on the header, Menu key, Shift+F10: exactly one request each; the platform `contextmenu` replayed in the keydown's and the keyup's task adds none). playwright-core is resolved from `$PRISM_PLAYWRIGHT`, then `require`, then `../wgz/tools/browser-smoke/node_modules` (wgz pins it; prism gains no `node_modules`), with a clear exit-2 message when absent. Results: Chromium 153, Firefox 155 and WebKit 26.6 all pass (WebKit needs system libraries; see the script's header for the no-root route). Sabotaged red and reverted, one or more per group: canvas size ignoring the scale factor, pointer position unscaled, text hand-off removed, activation on press, `app.focus(false)` removed, `release()` removed from Escape, composition forwarded as input, the keyboard de-duplication removed, the right-click request doubled. Not reachable by the script, recorded: a doubled Menu-key request is absorbed by the menu it opens (the count cannot show it); Playwright's synthetic Menu key and Shift+F10 raise no `contextmenu` event in any of the three browsers, so a real keyboard's ordering is still unobserved. Findings: with focus in the TextInput, Escape then Tab returns focus to the demo in Chromium and Firefox (the page's text element is followed by the mirror's tab stop); WebKit restarts Tab from the document start (reaches a stop before the demo). Chromium and Firefox report a ResizeObserver `device-pixel-content-box` in CSS pixels under Playwright's emulated `deviceScaleFactor`, so emulation hides the real sizing path; the script uses real factors.
- **Review fix: `PrismPixelOptions.hover_mix` is recorded as an ABI minor 7 addition, and the C# side has a test** (review of 01M8QEP4J). The field landed in the first `_pad2` byte with no minor of its own and no note; the size is unchanged, so `struct_size` cannot tell a caller whether the library reads it, and an older library silently ignores it. It shipped before minor 7 was cut, so the minor 7 note (header, `cabi.zig`) and `c-abi.md` now say so, and the field's header comment tells a caller that needs the face to check the minor. C#: `PixelSeamTests.PixelMetrics_HoverMix_reaches_the_paint_...` (64 repaints a hovered Button differently, 0 repaints the same pixels; red with `PrismTree`'s `o.HoverMix = m.HoverMix` dropped, reverted).
- **Review fix, C ABI + C#: `prism_tree_set_context_synthesis(t, on)`** (review of 01M8XMBKG, `PRISM_ABI_MINOR` 7 -> 8, additive). A C host had no way to turn the pixel seam router's `synth_context` off, so one that forwarded its toolkit's context event as kind 5 AND the right button's edges (a WinForms host has both for one right-click) got two requests per gesture; the docs' workaround was to stop forwarding the secondary button, which also takes it from every `on_pointer_event`. The tree now holds the setting and carries it into every session `prism_tree_layout_px` creates (settable before the first); default on, unchanged for a host that forwards only the buttons. C# `PrismTree.SetContextSynthesis(bool)`. `c-abi.md` §9h and "Context requests" item 7 updated. Proofs, each sabotaged red and reverted: `cabi_test.zig` (down, up and kind 5 make one request, across a relayout, then on again on the live session: the setting not carried into a new session, and not applied to the live one) and `TableViewContextTests.SetContextSynthesis_false_...` (the wrapper passing 1 always); the existing "router synthesizes" C ABI test reddens with the default flipped. The test pinning `PRISM_ABI_MINOR == 7` now asserts `>= 7`.
- **Review fix, C ABI header: the pointer stream's declarations are inside the include guard and `extern "C"`** (found reviewing the 01M8XBS4N batch; pre-existing since c2fcd69, ABI minor 4). `prism_tree_pointer_event`, `prism_tree_pointer_wheel` and `prism_tree_release_input` were declared after `#endif /* PRISM_C_H */`, so a C++ host compiled them with C++ linkage and could not link them (and a second include redeclared them). `tools/frozen/header_tail.h.txt` now closes the header after them; no symbol, signature or number changes. `cabi_test.zig` checks the generated header ends with the `extern "C"` and guard close (red against the old header).
- **Review fix: prism fetched as a package builds again** (review of 01M8XMCPKR; HIGH: the next prism pin bump in Enix or trk-gui would have failed). Three breaks, each measured by fetching the tree by URL into a consumer: (1) `build.zig.zon`'s lazy `.wgz = ../wgz` fails every URL fetch with "dependency path outside project", lazy or not (the measurement behind the design covered only the root build); the path now lives in `deps/wgz`, a shim package outside `.paths` that prism depends on lazily (`wgz_shim`) and that hands back wgz's module, so `-Ddesktop=wgz` still uses the sibling checkout and a fetched prism has no escaping path. (2) `run_app.zig` imported `prism_build_options` unconditionally, and Enix roots its own module there with `prism` alone; the import is now read on a hosted OS only (windows, linux, macos). (3) Pre-existing since 0d6d4d0: `build.zig` listed `bindings/csharp/Prism/Generated/Controls` at configure time, a directory outside `.paths`, so configuring the fetched package failed with `FileNotFound`; a missing directory now adds no inputs. New gate leg `package` (`scripts/package-check.sh`): the working tree packed and fetched by `file://` into a throwaway consumer that builds trk-gui's shape (the dependency's `prism` and `prism_app`) and Enix's (its own freestanding module rooted at `run_app.zig`). Each break restored alone reddens it; `zig build test -Ddesktop=wgz` still runs the adapters through the shim.
- **win32 verify: the in-process half of the real-Windows checklist, and three bugs it found** (01M8XMD25 of 01M8QEP4K; tests in `win32.zig`, no `build.zig` change; `build-win32-verify` 175 -> 201 test entries, one skipping on a desktop that denies the clipboard). Sent and posted messages only (no `SendInput`, no foreground, no screen reads; the status bar is read through `PrintWindow`): the OS menu on a helper thread (one `TrackPopupMenuEx` per push with the sync timer ticking inside it; `WM_MENUSELECT`/`WM_INITMENUPOPUP` reach the owner and the model highlight and cascade follow, a branch row's `LOWORD` being its position; a chosen row fires once; a grayed row is not chosen; `EndMenu` from a model close), a non-activating completion shell (`WS_EX_NOACTIVATE`, active window and focus unchanged), an island-anchored popup's screen origin, the SplitView sash (cursor for both axes, drag, `WM_CAPTURECHANGED`, arrows), the StatusBar's ink against the measured text extent, a typed and a masked EDIT (`on_change` per key, caret kept across the sync, `EM_SETPASSWORDCHAR` and the `ES_PASSWORD` bit), a tree, list view, slider, spinner and themed button inside a ScrollViewer, LISTBOX paging in both scroll shapes, app-driven table/list/tree selection and native expand, `setItems` refill and a double-click on the refilled row, panel gaps at the window's font unit, full-row select, and the clipboard's CRLF round trip (saves and restores the user's clipboard; skips when `OpenClipboard` is denied, as it is in this WSL session). Each test that runs was reddened by a sabotage of the code it checks; the clipboard test skipped while the session was locked; on 2026-12-03, unlocked, it ran (205/205) and went red with `ClipboardApi.setData` writing format 1 instead of `CF_UNICODETEXT` (204 passed, 1 failed), then green again on revert. Fixed: a cancel (Escape, Enter on a grayed row) with an OS-opened cascade left the child level in the layer, which the next reconcile projected as a second menu of its own (`runPendingOsMenu` now closes every level it tracked); a Tab in a Repl placed its completion popup at the pixel slot read as cells (~13000 px down; `routeKey` now runs the focused island's key handler in `win32_coords.inIslandScope`); a vertical SplitView's `IDC_SIZENS` (32645, odd) panics "incorrect alignment" in Debug when cast to a `LPCWSTR` (`LoadCursorById`). Not in-process: item 7 (a real outside click), the real-pointer halves of 6, 10, 11, a CJK IME, dragging across scales, the Ctrl+C chord (reads `GetKeyState`), the sash hiding with its tab page, the no-manifest build.
- **Context requests 7/7: docs** (01M8XMBKG of arc 01M8XBS4N, docs only): `c-abi.md` §9h written out (the hook, `PRISM_ROW_NONE`, the trampoline's fire-time slot read, kind 5 and which hosts synthesize or turn synthesis off, `prism_tree_key`'s keyboard request for `0xF00E`, minor 7); `pointer-model.md` item 3 lists `context` in `PointerInput`; the web ABI note in `rendering-projections.md` said 4 and now lists 5 and 6; the "Context requests" status line is final (`[candidate]` until the hands-on list is recorded). No code changes.
- **Desktop host 4/6: the wgz adapters** (01M8XMCPM of arc 01M8QSBE9): `backends/desktop_wgz.zig`, pure functions from wgz's input types to `desktop_core.ShellEvent`, built only under `-Ddesktop=wgz` (a module and test target in `build.zig`, run by `zig build test -Ddesktop=wgz`). `key` maps wgz's `Key` to prism's by tag name at comptime (a table indexed by wgz's ordinal; `unidentified`, the lock, pause and print keys map to null); a comptime check fails the build for a prism key wgz lacks except the named `intl_ro` (wgz has no such key, found building this; the doc's "every prism key has a source" now names the exception). `mods` (`super` is `meta`, Caps Lock dropped), `keyEvent` (down/repeat/up, `char` 0 until wgz reports one), `PrimaryPointer` + `pointer` (first-contact filter: the first contact seen is primary until it leaves or cancels; a `move` naming a button becomes that button's edge, down when the mask holds it; x1/x2 are not edges; positions rounded and clamped), the wheel (`dy = -wheel_y * 360`, `dx = wheel_x * 360`, `unit = line`, zero travel dropped), `metrics` (size clamped to u16, scale times 1000 rounded, 0 when unknown). Eight tests, each sabotaged red and reverted: ordinal-cast key map, `super` read from `caps`, repeat ignored, filter admits every contact, truncated position, no move-edge branch, un-negated wheel, scale times 100. `scripts/gate.sh` gains a `desktop` leg running `zig build test -Ddesktop=wgz` when `../wgz` exists beside the checkout, SKIP (not FAIL) otherwise. No shell, window thread or present yet.
- **Desktop host 3/6: build wiring** (01M8XMCPKR of arc 01M8QSBE9): `-Ddesktop=wgz` (default `none`) and `-Dgpu-impl=wgpu_native|port` (passed to wgz only when given); `build.zig.zon` gains the lazy path dependency `.wgz = ../wgz`, fetched through `b.lazyDependency` only under the option; module `prism_desktop` (`desktop_core.zig`, plus the `wgz` import under the option); `run_app.zig` imports it behind a comptime gate on `prism_build_options.desktop_wgz`, which every module rooted at `run_app.zig` now carries. Default build and `zig build test` pass from a copy with no sibling `wgz`; `zig build test -Ddesktop=wgz` (and with `-Dgpu-impl=port`) configures and passes with `../wgz` present. In a linked worktree `../wgz` is `.claude/worktrees/wgz`, so run the option proof from the main checkout or symlink it there.
- **Context requests 6/7: C ABI and C#** (01M8XMBKFP of arc 01M8XBS4N): `prism_tableview_on_context(c, fn)` with `prism_row_context_fn(control, row, x, y, user)` and `PRISM_ROW_NONE` (a `cabi.tableContextTrampoline` onto `TableView.on_context`, the `row_context_cb` Node slot, NULL clears), `PRISM_ABI_MINOR` 7 (the note also records kind 5 and 0xF00E becoming valid inputs), `prism_tree_key` now makes the keyboard request for `0xF00E` when the ring declines it (`keyboardContextRequest` exported from overlay.zig), C# `TableView.Context` (`int?` row), `Prism.Sample`'s row menu ("Copy ID" through `SetClipboardText`); `cabi_test.zig` (pixel kind 5 under a sort, header/blank `PRISM_ROW_NONE`, secondary press+release synthesis, `0xF00E`, clear, constants) and `TableViewContextTests` (bindings/csharp/test.sh: 95 passed).
- **Context requests 4/7: Win32** (01M8XMBKEP of arc 01M8XBS4N): `win32_context.zig` (no extern: origin from `lParam` with (-1,-1) the keyboard and signed screen halves, the `Source`/`Plan` decision, ListView hit item to a null-or-display row, the keyboard anchor at the focused item's bottom-left or the control's origin, the `LVM_SUBITEMHITTEST`/`LVM_GETNEXTITEM`/`LVM_GETITEMRECT` constants and `LVHITTESTINFO`; host test root in `build.zig`); `Window.onContextMenu` for `WM_CONTEXTMENU` in the top-level `wndProc` (a native table asks `TableView.requestContext` with a top-level client point, the window and an island route a `context` input through their router, -1 goes through `routeLoopKey`); `synth_context = false` on the window's router (and its `present` reset) and each island's; `PrismScrollHost` forwards `WM_CONTEXTMENU` to its parent (verified: `DefWindowProc` alone does not bubble it from that class); `prism.ContextRequest` exported; a "Copy ID" table menu (`prism.clipboard.setText`) with its log lines on the W32 Cursor page of `win32_checks_view`. `build-win32-verify` gains tests for the real-ListView row and point, the keyboard anchor, a null row, the scroll host and exactly one request for the Menu key.
- **Context requests 5/7: browser** (01M8XMBKF of arc 01M8XBS4N, `prism_web` ABI 5 -> 6): `WebApp.init` turns the session router's `synth_context` off, so the page's `contextmenu` is the one request; `prism_web_pointer` accepts kind 5 (`context`; already check-converted, `WebApp.pointer` now retires the generation for it as for a press). `prism_web.js`: `POINTER_KIND.CONTEXT`, `ABI_VERSION` 6, `CONTEXT_KEY` (0xF00E); `translateKey` maps `ContextMenu` and Shift+F10 to it (plain F10 and Ctrl/Alt/Meta+Shift+F10 stay the browser's); a `contextmenu` on the canvas is a kind-5 input at the event point whose default is prevented only when a control took it (an Image's right-click keeps the browser's menu). A browser's keyboard `contextmenu` is not reliably told from a pointer's, so the request is sent from the key's `keydown` and the page remembers the press: a `contextmenu` within a second of it, until a task after the keyup or any pointer press, asks for nothing and is only prevented; a held key's repeats ask for nothing (one press, one request). `prism.ContextRequest` exported. `web_demo` gains a three-row TableView with `on_context` (counts requests and the named data row into the status line, opens a ContextMenu with "Copy ID" -> `prism.clipboard.setText`) and an overlay; its table is below the fold of 320x240 (the harness uses 320x520 for it). Proofs, each sabotaged red and reverted: synthesis left on (Node harness and `web_core`'s `pointer: the browser's session makes no request...`), the dedupe dropped, the default always prevented, Shift+F10 unmapped (Node harness, both wasm tags). Not confirmable here: that a real browser fires `contextmenu` after a keydown-prevented Menu key and its order against the keyup per platform, that touch long-press arrives as `contextmenu` (hands-on list).
- **Context requests 3/7: TableView** (01M8XMBKE of arc 01M8XBS4N): `TableView.on_context(*Control, row: ?DataRow, x, y, ctx)` (`ctx` is the table's `control.ctx`), the one model step `requestContext(?DisplayRow, x, y)` (moves the cursor to the row, maps it through `sortedRow`, calls the hook, false with none set) and `onContextRequest` (the table's `on_context_request`). A pointer request resolves the `RowItem` at or above `hit` (header, blank area below the rows: null row, cursor unmoved); the keyboard asks about the cursor row, scrolled into view, anchored at the bottom-left of its shown rect (step 2's convention; an empty table reports a null row at the request's point). Proofs in `table_view.zig`, cell look and pixel look: a right-click on display row 2 under a descending sort reports data row 1 and selects display row 2; header and below-rows report null with the cursor unmoved; the Menu key (through `routeLoopKey`) reports the cursor's record at the row's bottom-left; no hook is not consumed; plus a wheeled-away cursor scrolled back for the Menu key. Sabotaged (report the display index; skip the cursor move): both reddened both looks; reverted. Enix-side compile not checked (separate repo).
- **Desktop host 2/6: the core** (01M8XMCPK of arc 01M8QSBE9): `backends/desktop_core.zig`, no dependency but `prism`, tested by `zig build test` everywhere (`desktop_core_unit`; no `-Ddesktop` option, no shell, no adapter yet). `ShellEvent` (resize with scale, key with repeat/mods/the character it types, committed text, pointer, wheel, focus, visible, expose, close), `Shell { presentFn(pixels, w, h, rect), setTextInputFn(?caret) }`, and `DesktopApp` stepped as `WebApp` is: `event(ev)`, `frame(now) -> idle | painted | quit`, `pacing() -> poll | idle`. A painted frame presents the session's damage rect, an expose or a window shown again owes one whole-surface present with no repaint, an idle frame presents nothing, a hidden window runs no frame, a close request makes the next frame `quit`; `setTextInput` is told the caret rect while a text control is focused and null after, only on a change. A move that names a button is that button's edge (down when the mask holds it); pointer events take the last key event's modifiers. `translate` is the command-key table (`EnumArray(Key, ...)`, every key named): Enter, Tab and Shift+Tab, Escape, Backspace, the arrows and Shift+Left/Right/Home/End sentinels, PgUp/PgDn, Ctrl+letter as its C0 code; a printable key is the shell's reported character, else the key's US legend, and is not translated while a text control is focused (text enters once, as committed text) nor under Ctrl/Alt/Meta (AltGr keeps the reported character). **Key.context_menu** is appended (ordinal 102; the web key table names it `ContextMenu`, `win32_keys` maps `E0 5D` (`VK_APPS`) to it, the C header and C# `PrismKey` gain it), and it translates to `KeySentinel.context` (0xF00E, the keyboard context request `routeLoopKey` already makes of it), as does Shift+F10. **Hoisted** from `WebApp` into `PixelSession`: `text(utf8)` (with `textFocused()`) and `resizeScaled(w, h, scale_milli, scale_bitmap)`; `WebApp.text` and `.resize` call them. Proofs (sabotaged, each red, reverted): present unconditionally (idle-frame and expose tests), translate while text is focused (the text and `translate` tests), skip the release on focus loss (the focus test). The hoist is proved by the web_core tests unchanged. The web page's `translateKey` does not yet send the Menu key or Shift+F10 (page half, later).
- **Context requests 2/7: keyboard** (01M8XMBKDK of arc 01M8XBS4N): `KeySentinel.context = 0xF00E` (mirrored in `enix_term.Key`, pinned equal in run_app's test; `isKeySentinel` already declines it for text). `routeLoopKey` offers it as any key (overlay owner, host hook, focused `on_key`); declined, it becomes a `ContextRequest` with `source = .keyboard`, `hit = null` at the focused control's shown bottom-left (`x`, `y + h`, so a menu opened there does not cover it, scrolled viewers included), offered from the focused control outward through `parent`. Decoders: `enix_term.Decoder` reads `CSI 29 ~` (Menu) and `CSI 21 ; 2 ~` (Shift+F10) via a new `csi_first` (any other `a ; b ~`, plain F10 `CSI 21 ~` included, is still swallowed); the Windows console maps `VK_APPS` and Shift+`VK_F10` through `enix_term.winContextKeySeq` (host-tested) into those sequences. Proofs: the decoder table (sabotage: decode `21` bare, red), the `routeLoopKey` hook/rect/overlay-owner/TextInput-decline/scrolled-viewer test (sabotage: arranged rect for shown, red). Enix-side compile not checked (separate repo).
- **Context requests 1/7: core and router** (01M8XMBKD of arc 01M8XBS4N): `core.ContextRequest { x, y, source, hit }`, `Control.on_context_request` (offered from the hit outward through `parent`, first `true` wins, no `CapSet`), `pointer.Kind.context` (appended; the generated C header gains `PRISM_POINTER_KIND_CONTEXT = 5`, C# `PrismPointerKind.Context`) and `PointerInput.context`. `PointerRouter` routes it like a wheel (focus to the nearest ring member at or above the hit, dropped while a capture is held) and, with `synth_context` (default true), makes one from an unconsumed secondary `down` released over the control it hit (not `missed`), at the release point. No host sets `synth_context` false yet, no control has the hook, and no host reports `context` (steps 2-7). Proofs in `pointer.zig`: release-point request with the hit; release elsewhere, a `missed` up, a consumed down and a held capture make none; synthesis off and a `context` input; the first hook to answer stops the walk and the ring focus lands on the nearest member. Sabotaged (synthesize on the down): the first two red; reverted.
- **Pixel hover face: Button, Checkbox and RadioButton** (01M8QEP4J, default on): a hovered control's face (Button: the lit gradient stop, so TableView cell buttons inherit it; Checkbox/RadioButton: the indicator fill) mixes toward the theme's existing `hover` role by the new `PixelMetrics.hover_mix: u8` (over 255; default 64 so every preset has it, 0 = off, untouched by `scaledFor`), through one helper `pixel_surface.hoverFace`. Precedence on the face is pressed > hovered > rest; the focus ring and label are unchanged (focused + hovered shows the ring and the tinted face); a disabled control shows no hover face. No new repaints (`hit_test.applyHover` already dirties both controls). C ABI + C#: `PrismPixelOptions.hover_mix` took the first `_pad2` byte (size 72 and every offset unchanged; read only with `PRISM_PIXEL_OPT_METRICS`, where a zeroed older caller gets 0 = the face it always had) and `PixelMetrics.HoverMix` (C# default 64); c-abi.md §9d no longer says the paint bodies ignore hover. Proofs per control (hovered vs unhovered differ in the face and match outside the rect; mix 0, pressed + hovered, disabled + hovered equal their un-hovered paint; focused + hovered keeps the ring and the tinted face; the exact mixed pixel asserted) plus the C ABI crossing and the layout offset. Sabotaged and reverted: tinting the label instead of the face (all six face tests red), dropping the disabled check, the pressed precedence, the mix-0 identity (each reddens its test), and dropping `hover_mix` in `pixelConfigOf` (the C ABI test reds). Not checked: the look on the 1000HA/Enix metal; Enix sets `hover_mix` in its own theme at its next pin bump.
- **Review, docs only** (review of 01M8X8EN5): the browser host's import list in `web.zig` and rendering-projections.md "Pixel hosts" item 8 still named two imports (`log`, `quit`); it is three with `clipboard`. "Host services" now says a terminal delivers Ctrl+C's ETX to `on_key` only when 3 is not a quit key (`runApp`'s default is empty; a direct `terminal.runOpts` caller keeps `q`/Ctrl-C and must narrow it).
- **Review fix: StackPanel, Grid, UniformGrid, WrapPanel and Canvas scale spacing, margins and positions in arrange** (review of 01M8X8EN3, which fixed only DockPanel). Each measured with `unit_w`/`unit_h` and arranged in raw abstract units, so in the pixel projection a gap, margin or Canvas position reserved `unit` px in measure and moved 1 px in arrange (a StackPanel with a density gap left its slack at the end; a WrapPanel could break lines at different children in the two passes). Each now stores the unit its `measureFn` resolved, as DockPanel does, and `arrangeFn` scales by it. One test per panel at unit 1 and 8x16 (sabotaged by not storing the unit: all five red; restored). `win32_coords`' window-click test placed Canvas children at pixel positions that only the bug honoured; its positions are now in abstract units (the same pixel layout bar a y of 48 instead of 40). A visible change on win32 for any tree with a nonzero panel gap or margin: the gaps grow to the unit measure always reserved.
- **Review fix, win32: native tab pages sit inside the real `TCM_ADJUSTRECT` display rect** (review of 01M8X8EN3, which the task asked for and f89e276 replaced with a static 3 px frame and the `line_height + control_pad` strip estimate). Measured on Windows: the v5 control at 96 dpi reports a 22 px strip and 4 px frame (estimate 17 and 3), and the v6 (manifested) control at 216 dpi a 51 px strip (estimate 38), so the page overlapped the strip by more than `page_pad` covered. `Window.present` and the DPI re-prime now probe a hidden one-tab `SysTabControl32` with the window's font (`tabDisplayInset`, destroyed at once) and set the new `PixelMetrics.tab_display_inset` (device px, untouched by `scaledFor`); `TabControl.measureFn` takes its `top` as `strip_h` and its widest other side as `frame_pad` when present. The drawn projections leave it null and keep the estimate, which their own `paintFn` strip matches. Decoding of the reply is host-tested (`win32_tabpage.insetFromAdjusted`), the consumption too (`tab_control.zig`: sabotaging it reds `expected 22, found 12`), and a `build-win32-verify` test run on Windows through WSL presents a TabControl and checks `strip_h`/`frame_pad` equal the live tab's `TCM_ADJUSTRECT` and the page label lies inside it (sabotaged by dropping the probe: `expected 51, found 38`).
- **Review fix, win32: a tab or group box is sunk below its page widgets, so `WS_CLIPSIBLINGS` actually clips them** (review of 01M8X8EN2). 9bc3bb0 assumed pages created after the tab sit above it in z-order; on real Windows the first-created child is the topmost (`GetWindow(parent, GW_CHILD)`), so the tab stayed above its pages and its clip, which excludes only siblings above it, excluded nothing: a probe with a red-painting "tab" and a blue "page" read red inside the page after a tab repaint, blue once the tab was sent to `HWND_BOTTOM`. `Window.realize` now calls `sinkBelowSiblings` (`SetWindowPos(HWND_BOTTOM)`) on every `clipsSiblings` kind once its subtree is realized (after `realizeTabPages` for a tab, after the child recursion for a group). Proof on real Windows through WSL: a new `build-win32-verify` test presents a TabControl with a label page and walks the z-order (label above tab); with the sink call removed it fails, restored it passes. Not checked: a visual of trk-gui itself.
- **OS clipboard: `prism.clipboard.setText`, win32 + terminal + browser, Ctrl+C from a native ListView, C ABI + C#** (01M8X8EN5, `PRISM_ABI_MINOR` 5 -> 6, additive; `prism_web` ABI 4 -> 5). A process-wide host service (`core/clipboard.zig`, the `glyphs` shape: the loop that owns the platform installs a sink while it runs) answering `ok` / `unsupported` / `failed`; no sink is `unsupported`, invalid UTF-8 is `failed` before a host sees it. win32: `CF_UNICODETEXT` through `win32_clipboard.zig` (UTF-16 via `win32_wide`, LF written as CRLF, the block built before `EmptyClipboard` so a failed allocation keeps the user's clipboard, freed on every path the clipboard did not take it, clipboard closed on every path), installed by `pumpUntilClosed`. Terminal: OSC 52 (`clipboard.osc52`, pure; text over 74994 bytes is `failed`, xterm's payload cap), installed by `terminal.runOpts`. Browser: a third page import `prism_web.clipboard` (`navigator.clipboard.writeText` or the page's `onclipboard`; `abi_version`/`ABI_VERSION` 5, harness refusal test follows). Native list keys: `win32_keys.dispatchChildChord` offers an unmodified Ctrl+C on a focused `.table` to its `on_key` as ETX (3), the terminal's byte, and swallows it when taken. C ABI `prism_clipboard_set_text(text, len)` (c-abi.md §9g; hand export, not a spec.zig control) and C# `PrismTree.SetClipboardText` -> `ClipboardResult`. Proofs, each sabotaged red and reverted: invalid UTF-8 check dropped, OSC 52 terminator changed, the text cap dropped, `uninstall` ignoring its ctx (`clipboard.zig`); `SetClipboardData` failure not freeing the block, close dropped, `EmptyClipboard` before the allocation, CRLF dropped (`win32_clipboard.zig`); Ctrl+C accepted without Ctrl, a taken-or-not swallow, any message accepted (`win32_keys.zig`); the web result mapping, the unhandled promise rejection, the unsupported check, the UTF-8 decode (Node harness); `unsupported` mapped to OK and the UTF-8 check dropped in the C export (`cabi_test.zig`). Not confirmable here: the real USER32/KERNEL32 calls and that another program can paste (windows-gnu cross-build only), that the pump sees a ListView's Ctrl+C and the focus is a `.table`'s HWND (not its header child), that a terminal honours OSC 52 and that `terminal.runOpts` installs the sink (needs a TTY), that a browser grants the write inside a key handler, and the C# `Ok` path (no host in the test process). Not built: the TableView row context menu "Copy", which needs a right-click route to a TableView in both projections (rendering-projections.md "Host services"); the Enix console installs no sink.
- **C ABI + C#: word wrap on TextBlock and RichText** (01M8SDEFG, `PRISM_ABI_MINOR` 4 -> 5, additive): `prism_textblock_set_wrap` / `prism_richtext_set_wrap` (`uint8_t`, through `setWrap` so measure invalidates) and C# `TextBlock.Wrap` / `RichText.Wrap`. New generator `SetterKind.flag` (RichText, mechanical); TextBlock's is in its frozen template. Tests: a wrapped control renders more than one row, and cleared returns to one (`cabi_test.zig`, `WrapTests.cs`); sabotaged by dropping the `setWrap` call in both exports: the cabi tests, the generated round trip, cabi-check and both C# tests all red; reverted.
- **win32: TableView's ListView selects on a click in any column** (01M8X8EN4): `Window.realize` now sends `LVM_SETEXTENDEDLISTVIEWSTYLE` (`LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER`) right after creating a `.table`, before it is populated; before, only a click on the first column's label selected (trk-gui: the ID). The per-kind decision is the host-tested `win32_realize.listViewExStyles` (else-less switch; only `.table` is non-zero). Sabotaged (`.table` -> 0; FULLROWSELECT bit dropped): the test reddens; reverted. Not confirmable here: the message wiring itself (windows-gnu cross-build only) and that a click on a non-first column selects and the refresh no longer flickers on real Windows.
- **`std.unicode.utf8Decode` (deprecated) removed** (01M8XAANS): the four named sites (`cp437.encodeCluster`, `GraphemeIterator.decodeAt`, `win32_wide.fit`, `framebuffer.firstCp`) and four more the task missed (`glyph_atlas` x2, `pixel_surface` x3 incl. the cell flush) now decode through `Utf8View.init(seq)` + `nextCodepoint()` (shared as `framebuffer.decodeSeq` for the render sites); invalid sequences fall back exactly as before. One difference: a lead byte cut short at the end of the string in the two truncating render loops used to decode as its raw lead byte (or trip a `utf8Decode` assert for 2+ bytes) and now falls back to `'?'`. New tests pin an overlong `'A'` (`\xc1\x81`) / surrogate / cut-short sequence per site; sabotaged by making the view unchecked: all six red; reverted.
- **Native tab pages inset from the SysTabControl32 frame; DockPanel margins scaled in arrange** (01M8X8EN3): `TabControl.pageRect` now insets the page by `frame_pad` (3 px, left/right/bottom, the static `TCM_ADJUSTRECT` stand-in) plus the new `PixelMetrics.tab_page_pad` (`page_pad`, 4 px, all four sides, DPI-scaled), both gated on `unit_h > 1` so the cell projection and Enix's native-look projection lose nothing; measure reserves the same chrome. `realizeTabPages` uses `win32_tabpage.pageRect` (new, host-tested; build.zig leg), and an agreement test drives it and `arrangeFn` from one measured `TabControl` in both projections. `DockPanel.measureFn` stores the resolved `unit_w`/`unit_h` and `arrangeFn` scales every margin by them (it applied them raw, so a pixel-projection margin of 1 reserved `unit_w` px in measure but offset 1 px in arrange); tests prove the left-docked and bottom-docked extents agree at unit 1 and at 8x16. Sabotaged (unscaled margin in arrange; win32 pageRect dropping the x inset; TabControl dropping the strip-side pad): each reddens its tests; reverted. Not confirmable here: the real inset values against a live SysTabControl32 (`TCM_ADJUSTRECT`) and the look on Windows. Grid, StackPanel, WrapPanel, UniformGrid and Canvas arrange carried the same bug and were left (fixed in review, entry above).
- **`scripts/gate.sh` gained a `fmt` leg** (01M8WC0MF): `zig fmt --check` over `src`, `build.zig`, `examples`, `tools` and `probes`, listing the unformatted files on failure. A mis-spaced `const` that every other leg passed (win32.zig, 1342074) now reds the gate. The tree was already clean after the 0.17.1 `zig fmt`. Sabotaged (one mis-formatted line in `src/core/time.zig`): FAIL naming the file; reverted.
- **win32: SysTabControl32 no longer paints over its page widgets** (01M8X8EN2). Page widgets are siblings of the tab control under the one top-level HWND, and the tab was created without `WS_CLIPSIBLINGS`, so its first paint and every hot-track hover filled the whole client rect over the labels. `win32_realize.clipsSiblings(kind)` (else-less switch; true for `.tab` and `.group`) now adds `WS_CLIPSIBLINGS` in `Window.realize`. (Review: the flag alone did nothing, because a later-created child sits BELOW the earlier ones; see the review entry above.) Host-tested: `clipsSiblings` pins the set (sabotage: `.tab` -> false reds it); the style wiring itself is covered by the windows-gnu cross-build only, the visual confirmation needs real Windows.
- **Zig 0.16 -> 0.17.1** (01M8R43NS), so prism can depend on wgz and share the ecosystem's toolchain. `minimum_zig_version` is `0.17.1`
  (0.17.0 had #37006). Source renames: `std.mem.indexOf*` -> `find*`, `fmt.allocPrint`/`bufPrint` -> `Allocator.print`/`mem.print`,
  `copyForwards`/`copyBackwards` -> `@memmove`, `builtin.os`/`cpu`/`abi` -> `builtin.target.*`, `@intFromEnum`/`@enumFromInt` ->
  `@backingInt`/`@fromBackingInt` (generated C ABI sources and `prism_c.h` regenerated), `std.meta.fields` and friends -> `@typeInfo`
  `field_names`/`field_values`/`decl_names`, `std.builtin.OptimizeMode` -> `std.lang.Optimize`, array `**` -> `@splat` at 107 code sites,
  the deprecated aliases `std.ArrayListUnmanaged` -> `std.ArrayList` and `std.fs.path` -> `std.Io.Dir.path`, `-Doptimize=ReleaseSafe`
  -> `-Doptimize=safe` in the C# binding's pack/validate scripts, and a whole-tree `zig fmt`.
- **`build.zig` redesigned for the configurer/maker split.** No path is resolved at configure time: gen-cabi write/check take their files
  through `addFileArg2`/`addDirectoryArg2`, `run-<example>` forwards args with `addPassthruArgs`, `web-test` takes the install dir and the
  harness script as step arguments. `cabi-gen` writes the source tree in place (it also deletes stale `Generated/Controls` files, which
  `UpdateSourceFiles` cannot) and always runs. `cabi-check` regenerates into `addOutputDirectoryArg2("cabi-check")` and is cached: a
  directory arg is hashed by path only, so each `Generated/Controls` file is also a file input, listed at configure time under
  `dependOnDirectoryMetadata`. A one-byte edit to any committed artifact, an extra Controls file or a template change fails it; it prints
  nothing on success (0.17 reports a Run step's stderr as a diagnostic with a `failed command:` line). The web-bench executables are named
  from `@tagName(std.lang.Optimize)`: `web_bench_fast_*` / `web_bench_small_*`, and `tools/web-bench.mjs` follows.
- **`scripts/gate.sh` host leg runs `zig build test -Dtest-rerun`.** 0.17 caches a passed test run and counts only the runs it executed, so
  a plain `zig build test` reports no count when cached and a partial one when partly cached (2063/2063 for a 2101-test suite).
  `-Dtest-rerun` re-executes every test binary without recompiling, and the leg requires the full "N/N tests passed".
- **Adopted**: `@divCeil` at the nine hand-written ceil divisions (`UniformGrid.effectiveGrid`, `CellAdapter.init`, `CellAdapter.flushRegion`,
  `PixelSession.snapToCells`). `Io.Threaded.global_single_threaded` was already in use (`terminal.zig`).
- **Kept, deprecated**: `addWin32ResourceFile` (`build.zig`, two call sites) is deprecated in 0.17.1 and moves to the
  `codeberg.org/ziglang/rc` package; that package has only a `main` line tracking Zig master (0.18-dev) and would be prism's first
  dependency, so the call stays for 0.17 pending an owner decision.
- **Verified**: every gate leg PASS on 0.17.1 (host incl. cabi-check, windows cross, wasm32, web, web-test, cite); 2101/2101 host unit
  tests, the same count as 0.16.0 on the pre-upgrade tree (both uncached); the C# binding tests (89/89) and web-shot pass.
- **Known-regression watchlist exposure** (all open after 0.17.1): #36269 (SafeAllocator/SmpAllocator lock spin) reaches the tests
  through `std.testing.allocator`, now a `SafeAllocator`; no gate run has hung. #36375 (ReleaseFast vector-code performance, loop
  vectorisation disabled) reaches the software rasteriser and glyph blit paths; prism has no performance gate, so it is a watch item, not
  a measured change. #31421 (unused `std.Io` not optimised out) reaches the wasm bundle size; the web leg has no size bound to trip.

## 2026-12-02
- **win32_gallery: five "W32 …" check pages + an on-screen event log walk the real-Windows checklist from one program** (01M8QEP4K). `examples/win32_checks_view.zig` (projection-agnostic, imports only `prism`, host-tested like `gallery_view.zig`) carries one labelled check per checklist item testable from prism: a Zig-host `ContextMenu.open` with a leaf, a cap-gated leaf (a checkbox swaps `menu.invoke_caps` at runtime), a separator and a branch, per-row fire counters in the log (1-5), "close the menu from code in 3 s" via the window's `on_tick` (5), a Popup on the overlay and a Repl with the completion-popup seam wired (6-8), StatusBar units/`.fit`/truncating panes (10), a horizontal and a stacked SplitView over native controls with `min_pane` (11), a masked TextInput + `setMask` toggle logging length only (12), a ScrollViewer holding TreeView/TableView/Slider/NumericUpDown/themed button (13), a List sharing a ScrollViewer and a lone List (14), cursor-from-code buttons, a no-selection List and a lazily filled TreeNode (15), `List.setItems`/`ComboBox.setItems` swap + confirm log (16), a ComboBox (17), TextInput/TextArea `on_change` counts (18). The tick hook also logs overlay open/close transitions and user-made cursor moves, so a light-dismiss or choice shows up. Items 9 and 19 are not in-program (the page says so). `GalleryScene` gains `addPage`/`pageCount`/`MAX_EXTRA_PAGES` (additive: `tab_pages`, `NUM_PAGES`, `pageFocusItems` unchanged; the 8 built-in pages are untouched) so the host appends pages to the one tab strip; `win32_gallery` mounts the log under the tabs in a stacked split. A second Windows executable, `prism-win32_gallery_nomanifest`, is the same program without the comctl32-v6 manifest (checklist 17). Host tests: 14 in the view module, 1 in the scene.
- **win32: a runtime mask toggle draws the control's own glyph (v5 star / v6 bullet)** (01M8WC0MA). `sync` turned a mask on with a hardcoded `EM_SETPASSWORDCHAR '*'`, so under comctl32 v6 a field toggled off and on changed from the created-masked bullet (U+25CF) to a star. The glyph is now read, not assumed: `maskChar` probes once per process with a hidden `ES_PASSWORD` EDIT (`EM_GETPASSWORDCHAR`, then destroyed; only on the first toggle-on, since a field created unmasked has no char to read and the manifest is per process, so this is right with or without it). Decision in host-tested `win32_edit.defaultMaskChar` (probe reply, '*' only if the probe failed) and `passwordCharChange(has, want, mask_char)`.
- **win32: a masked TextInput's typing reaches the model (ES_PASSWORD EDIT)** (01M8WBF80). A masked field realized as a plain EDIT holding prism's stars and was never read back, so typing a password never reached `on_change`/`on_submit`, and Enter's `set_text` readback would have loaded the stars as the secret. `NativeWidget` gains `password` + `native_text` (read only through `editText()`); `TextInput.widgetFn` sets them while `text` stays the star string, so the semantic tree, wire, remote pane, C ABI and agent surfaces see exactly what they did (the only consumer of `editText()` is the win32 EDIT push/readback). The EDIT is created with `ES_PASSWORD`, holds the real text, and reads back through `native_edit` like any field (`nativeEditHook` no longer refuses a masked field). A runtime `mask` toggle (`TextInput.setMask`, new: it dirties the control so `sync` sees it) is applied in `sync` by `EM_SETPASSWORDCHAR` + `InvalidateRect` (`passwordCharChange`, host-tested).
- **win32: the scroll host forwards the whole child-to-parent notification family, not only `WM_COMMAND`** (01M8WBF7Z). A TreeView, ListView, owner-draw
  button, trackbar, spinner or tab strip inside a ScrollViewer reports to its immediate parent, the `PrismScrollHost`, which dropped everything but
  `WM_COMMAND`: no `TVN_*`/`LVN_*`/`TCN_*`/`UDN_DELTAPOS`, no themed `NM_CUSTOMDRAW`, no `WM_DRAWITEM`, a slider never moved its model. `scrollHostProc`
  now sends `WM_NOTIFY`, `WM_NOTIFYFORMAT`, `WM_DRAWITEM`/`MEASUREITEM`/`DELETEITEM`/`COMPAREITEM`, `WM_VKEYTOITEM`/`CHARTOITEM`, `WM_CTLCOLOR*` and a
  child's `WM_HSCROLL`/`WM_VSCROLL` to its parent and returns that LRESULT (a `TVN_ITEMEXPANDING` veto, `CDRF_*` flags, a brush). The host's own
  frame-bar scroll (lParam 0) stays local. The decision is the host-tested `win32_notify.zig` (`forwardsToParent`); a nested ScrollViewer forwards
  twice through the same path. The `PrismSash` strip has no children, so it has no gap.

- **win32: PgUp/PgDn in a List sharing a ScrollViewer pages by the viewport** (01M8W8AAR, residual of 01M8SX6ET). In the `.host_scrolls`
  shape the LISTBOX is as tall as every row, so its native page (client height / row height) was the whole list and PgDn landed on the
  last row. Chosen over the filed direction (size the LISTBOX to its visible slice, keep `LB_SETTOPINDEX` in step with the host, and
  mirror a keyboard self-scroll back into the host): that couples two scrollers with no scroll notification to hear the LISTBOX
  with, re-sizes and re-tops it on every host scroll tick, and leaves its own scrollbar and integral-height snapping showing inside
  the clip, while the existing model (full-height child, host scrolls, `revealListRow` follows the selection) is already right for
  arrows, Home/End, clicks and the wheel. Only paging was wrong, so the LISTBOX is subclassed (`listHookProc`) for VK_PRIOR/VK_NEXT:
  the row a page away is `pageTarget(dir, cur, count, pageRows(visibleSliceH(..), row_h))`, the page being the whole rows of the
  list's part inside the host viewport, and it selects through `onCommand` exactly as a click does (`setSelected`, then the host
  reveal). A self-scrolling LISTBOX, and Ctrl/Alt chords, keep native paging (`pagesByHost`). The decisions are host-tested in
  `win32_listscroll.zig`. Also fixed: the scroll host forwards `WM_COMMAND` from its native children to its parent (a plain window
  dropped it, so a hosted LISTBOX's `LBN_SELCHANGE`, and a hosted button's click, never reached `onCommand`). The Win32 glue only
  cross-builds.

- **win32: SplitView is a native container with a sash window; `min_pane` floors every projection** (01M8W93NCZ). `SplitView` was an owner-draw island, so
  a native list/table/edit inside it was rasterized into a bitmap. It now carries `VTable.sash` (a `core.Sash`: the divider strip and its axis) instead of
  `owner_draw`: `realize` creates one `PrismSash` child window at the strip and descends into both panes, which realize as themselves (a nested split,
  a scroll host, a LISTBOX/ListView/EDIT). A sash WINDOW, not parent hit-testing, because it owns its `WM_SETCURSOR` (`IDC_SIZEWE`/`IDC_SIZENS`), its
  capture and its focus without entering the top-level pointer routing, and it parents correctly under a scroll host (`repositionScrollChildren` places it
  via `entryRect`). It holds no drag arithmetic: it forwards its pointer to the control's own `on_pointer_event` and its arrows to `on_key`, so keyboard
  resizing is parity (Left/Right for side by side, Up/Down for stacked, a focus rectangle on the strip; click-to-focus, no Tab stop reachable because the
  pump has no `IsDialogMessage`), and the clamp is the one the cell projection uses. A moved ratio (drag, key, or the app's `setRatio`) goes through
  `Window.settleSashes` -> the existing `relayout`. New `LayoutContext.sash_px` (win32 sets it from the DPI-scaled bevel, floor 4 px) makes the divider a grab
  strip natively; `0` elsewhere, so cell and pixel layouts are unchanged. New `SplitView.min_pane` (layout units, scaled by `unit_w`/`unit_h`, default 0)
  floors each pane beside `min_ratio` in every projection through one `geometry` (arrange, measure, render, pixel paint, sash, drag, keys; panes split evenly
  when the extent cannot honor both floors). A drag now keeps the grab offset on a wide sash. The decisions are host-tested in `split_view.zig` and the
  new `win32_sash.zig` (point translation, cursor, key map, strip move test) and `win32_realize.zig` (the split descends), each sabotaged and reddened; the
  Windows cross-build compiles the glue (not run on a real window).
- **StatusBar: pane widths are layout units, `.fit` panes, and truncated native parts get a tooltip** (01M8W93NC). `widths` used to be "the context's
  unit" — cells in a terminal but raw pixels natively (`paneEdges` fed `SB_SETPARTS` directly), so one list could not serve both (trk-gui's
  `initWidths(&panes, &.{ 24, 28 })` made 24 px / 28 px parts). They are now abstract units scaled by `LayoutContext.unit_w` exactly like
  `Grid.Track.fixed`, in every projection (cell render, software-pixel paint via the context `measure` remembers, win32 `SB_SETPARTS`, C ABI).
  `initWidths` is source-compatible; the new `initSized(panes, &.{ .{ .units = 6 }, .fit })` takes a `PaneWidth` union whose `.fit` sizes a pane to its
  current text (`textWidth` + `fitChrome`: gap/divider in cells, bevel+pad+divider in pixels, the live `SB_GETBORDERS` + theme pad natively),
  re-applied at every edge computation (every layout, `WM_SIZE` and sync), the last pane still filling. win32 bars are created `SBARS_TOOLTIPS`
  and `setStatusParts` sets `SB_SETTIPTEXTW` to the full text for a part measured as truncated (`StatusBar.truncatedIn`) and clears it for the rest,
  so the outcome does not depend on whether Windows shows tips for all parts or only truncated ones (MSDN describes the latter; not runtime-verified).
  C ABI: `prism_statusbar_new_widths` widths are now units (a Windows C host that passed pixels must divide by the font's average char width), and
  `PRISM_PANE_FIT` (0xFFFF) selects fit. Decisions are host-tested in `status_bar.zig` and the new `win32_statusbar.zig` (constants, border-derived
  chrome, tip text), each sabotaged and reddened; the Windows cross-build compiles the glue (not run on a real window).

- **win32: a cursor the app moves reaches the native TableView / TreeView selection** (01M8SF097). `syncTable` and the same-shape `syncTree`
  left selection OS-driven, so after `setRows` + `setRowCursor` (a master/detail refresh) the SysListView32 kept highlighting the old row while the
  control's cursor named another. `sync` now pushes the model cursor when it differs from the row last pushed (`WidgetEntry.sel_pushed`, now also
  kept for tree/table; a rebuild and realize record theirs): `LVM_SETITEMSTATE` LVIS_SELECTED|FOCUSED + `LVM_ENSUREVISIBLE` for the table, `TVM_SELECTITEM`
  for the tree. `sel_pushed` is the native selection: a user's pick records it as its notification arrives, before the model hears it, so a
  cursor equal to it (the click the model absorbed) is left alone and one the app's handler sent elsewhere (a veto) is pushed; a selected row
  deleted by a shrinking table forgets its push so the clamped cursor lands. The resulting `LVN_ITEMCHANGED` runs under the new `g_table_echo` (the tree's under `g_tree_echo`)
  and never reaches the model. The TableView has no "no selection" state (its cursor is always clamped), so a cursor past the rows pushes nothing.
  Decisions are host-tested in `win32_tree.zig` (`cursorToPush`, `pushedAfterRows`, `userTableRow`), each sabotaged and reddened.

- **win32: a TextInput's / TextArea's EDIT reports typing back** (01M8SF096). `onCommand` ignored `EN_CHANGE` for an EDIT, so an app's
  `on_change` was dead in native mode (and `Enter`'s readback silently cut text at 1024 units). `EN_CHANGE` now reads the whole text
  (`GetWindowTextLengthW`-sized, UTF-16 to UTF-8 via `win32_edit.Narrow`: stack when it fits, allocation when not) and
  `win32_edit.applyEnChange` loads it through the new `Control.native_edit` hook (`TextInput`: `setText` + `notifyChange`; `TextArea`:
  CRLF split into lines + `notifyChange`), so `on_change` / `out_sig` fire exactly as for a typed key. Our own `SetWindowTextW` push
  sends `EN_CHANGE` synchronously, so it runs under `g_edit_echo`; and `sync` skips a push when the EDIT already holds the model's text
  (`needsPush`), which would otherwise reset the caret under the user. A masked TextInput is never read back (its EDIT shows the stars), and
  `native_edit` returns whether the model took the text, so the declined keystroke triggers no sync that would push the stars back over it.
  Host-tested in `win32_edit.zig` with the echo guard, the equal-text check and the `Narrow` sizing each sabotaged and reddened; the
  Windows cross-build compiles the glue (not run on a real window).

- **win32: a List sharing a ScrollViewer reveals its selected row on every selection push** (01M8W8AAQ, residual of 01M8SX6ET). Only
  `LBN_SELCHANGE` revealed the row, so a selection the app moved (`List.setSelected`, a bound `Signal(usize)` set) reached the
  LISTBOX via `LB_SETCURSEL` but never scrolled into the host's viewport. `sync`'s `.listbox` arm now reveals the row
  (`LB_GETITEMRECT`) when the pushed selection differs from the last one pushed (`WidgetEntry.sel_pushed`), is a row (not
  cleared), and the host is the scroller; an unchanged selection leaves a manual host scroll alone. The decision is
  `win32_listscroll.revealOnPush`, host-tested with each of its three conditions sabotaged and reddened. The host's own sync arm
  precedes its children and has already run, so the reveal now pushes the host's range and child positions itself
  (`pushScrollHost`, shared with `relayout` and the host arm). The Win32 glue only cross-builds.

- **win32: a List inside a ScrollViewer scrolls itself, or the host follows its selection** (01M8SX6ET, split from 01M8SSJT9).
  `List.measureFn` reports every row's height, so a List under a ScrollViewer realized as a scroll host around a LISTBOX as
  tall as its item count: the LISTBOX's own scrollbar never engaged, keyboard selection (arrows, PgDn, End) moved inside a
  window the host never scrolled, PgDn jumped by the whole list, and a long list overran the 16-bit window extent. Neither
  offered design is right alone, so the shape follows what the ScrollViewer holds (`win32_listscroll.shapeOf`). (a) A List that
  is the ScrollViewer's only content realizes as a LISTBOX sized to the viewport; the host's range is its viewport (no bar, no
  offset) and the wheel is left to the LISTBOX, so native keyboard, paging, type-ahead and wheel all work. (b) With other content
  beside the List, shrinking it would leave a gap in the model's arrangement and the host's extent, so the host stays the
  scroller and `LBN_SELCHANGE` reveals the row (`LB_GETITEMRECT` into `ScrollViewer.ensureVisible`, the model's own tested
  path; `sync` pushes it). The cell and pixel projections are untouched: only win32 realize/relayout/sync/wheel consult the
  shape. Also fixed on the way: `relayout` flat-moved scroll-host children to their unscrolled model rects after the host had
  placed them (it now skips the move for `scroll_child` entries, which `repositionScrollChildren` owns; a nested host still refreshes its own range). Proven by the pure module's host
  tests (shape for lone/shared/non-list content, range/offset, placement, wheel ownership, reveal scroll targets), each
  sabotaged and reddened; the Win32 glue only cross-builds. Residual: a shared-content List still gets the full-height LISTBOX
  (a very long list there remains bounded by the window extent).

- **win32: a List with no selection shows no row selected natively** (01M8SXDGK, found reviewing 01M8SSJT9). `List.widgetFn`
  projected `selected = selectedIndex() orelse 0`, so `realize` and every `sync` pushed `LB_SETCURSEL(0)` for a List whose model
  selection was null, and a later `LBN_DBLCLK` confirmed a row the model never selected. `NativeWidget` gains an additive
  `has_selection` (default true; `selected` keeps its type, so combo/tab/table/tree are untouched); `List` reports it false when
  `selectedIndex()` is null, and `win32_list.selectionToPush` now takes `?usize` and returns -1 for null, used by both the
  LISTBOX realize and `sync`. Tests: `selectionToPush` null/empty cases (host) and `List: widget descriptor reports NO selection`,
  each sabotaged (null treated as 0; `has_selection` forced true) and reddened.

## 2026-12-01

- **win32: a List's / ComboBox's items reach the native control after `setItems`; `prism.wrap` exported** (01M8SSJT9, from
  trk-gui's detail pane). A LISTBOX/COMBOBOX was filled once at realize and `sync` pushed only the selection, so after
  `List.setItems` the native rows stayed stale and a double-click acted on a different item than the one shown. `List` and
  `ComboBox` now carry an `items_gen` counter bumped by every mutator (new `ComboBox.setItems`), published as
  `NativeWidget.items_gen`; `sync` compares it (plus slice pointer/length, for a direct `items =` write) to the entry's last
  push (`win32_list.zig`: `needsRefill`) and refills (`*_RESETCONTENT` + `*_ADDSTRING` inside `WM_SETREDRAW`), re-sizes a
  combo whose row count moved (`comboHwndHeight`), then re-pushes the clamped selection (-1 when empty). The pushes run under
  an echo guard and the `LBN_`/`CBN_SELCHANGE` handlers go through `win32_list.userSelection`, so a refill never reads as a
  user's pick. Proven by the pure module's host tests plus the control-side generation tests; the Win32 glue itself only
  cross-builds (no Windows here). `text/wrap.zig` is exported as `prism.wrap` (`forEachLine`) for a scrollable body.
- **win32: native TreeView expansion reaches the model; a rebuild keeps selection and expansion; terminal Shift-Tab reverses focus**
  (01M8SVY7H, from trk-gui's arc view). (1) A SysTreeView32 holds only the projected visible rows, so a native `+` opened
  nothing and a lazy-loading app never heard of it. `TVN_ITEMEXPANDINGW` now routes to the new `TreeView.setRowExpanded`
  (the keyboard's own path) and vetoes the OS change; the next sync rebuilds the forest with the branch open or shut.
  `TreeView.on_expand` (new, with `on_expand_ctx`) fires after `expanded` is set and before the rows re-flatten, so children
  the app fills in are projected at once. (2) `rebuildTree` (the structural `syncTree` fallback) and `populateTree` now
  open every branch the model has expanded (`TVM_EXPAND`, in one pre-order pass over the finished forest) and select the
  model cursor (`TVM_SELECTITEM`), with the notifications those pushes and the `TVM_DELETEITEM` raise marked by an echo
  guard so they never reach the model (deleting the selected item reported a null-item selection that read as row 0 and
  jumped the cursor to the first root). The decisions are the host-tested `src/backends/win32_tree.zig` (`decideExpanding`,
  `userSelection`, `isOpen`, `selectionAfterRebuild`, `EchoGuard`); `win32.zig` is glue. (3) `enix_term.Decoder` maps
  `ESC [ Z` to `Key.back_tab` (0x19, the code `FocusRing` reverses focus on); it was swallowed as an unmodeled final. Host
  tests: 7 in `win32_tree`, 1 `TreeView.setRowExpanded`/`on_expand`, 1 decoder, 1 `pumpInput` through the ring. Not verified on a
  real Windows desktop (the backend only cross-builds). The cursor push for an unchanged-shape sync is still 01M8SF097's.

- **win32: native combos show their dropdown without the comctl32-v6 manifest; the manifest ships as a build helper**
  (01M8SGNB3, found by trk-gui `--mode native`, which embedded no manifest). A combo HWND's height is its selection field
  plus its dropped list; prism handed it the layout cell height, so a pre-v6 control (no manifest) had a zero-pixel list and
  v6 only worked because it floats its own. `Window.realize`, `relayout` and `repositionScrollChildren` now give every
  `.combo` HWND `field + min(items, 8) rows + borders` (queried from the control: CB_GETITEMHEIGHT / CB_GETCOUNT, after
  WM_SETFONT and population) while `Control.rect` stays the cell height; the arithmetic is the host-tested
  `src/backends/win32_combo.zig` (`windowHeight`, `fieldOrFallback`). The CBN_DROPDOWN z-order raise stays (a pre-v6 list is
  still drawn inside the parent's child stack). `build.zig` exports `addWin32Manifest(dep, exe)` (comctl32 v6 + PMv2 in one
  call, `.rc` plus its include path); prism's own exes use it too. `prism_c.dll` no longer embeds the manifest: Windows
  honours RT_MANIFEST id 1 only for the process's executable, so the embedding promised themed controls it never delivered;
  c-abi.md and the README now say a C ABI host carries its own manifest. Not verified on a real Windows desktop (the backend
  only cross-builds).

- **win32: `realize` no longer descends into a native table/tree/list's semantic children** (01M8SGNB1, found by trk-gui
  `--mode native`: changing the state combo re-queried, `TableView.setRows` freed the old cells, and `Window.sync`
  segfaulted on them). A `.table`'s `children()` are `RowItem`s whose `CellField`s advertise `.edit` (a `.tree`'s `TreeItem`s
  carry `.label` `LabelField`s), so the trailing recursion built a hidden EDIT/STATIC HWND and a `widgets[]` entry per
  cell/node, pointing into arena memory the rebuild frees, and filled `MAX_WIDGETS` on long tables. The decision now lives
  in the host-tested `src/backends/win32_realize.zig` (`descendsIntoChildren`, an exhaustive per-kind switch; only
  `.group` walks its children there, `.tab`/`.scrollviewer`/`.rebar`/`.toolbar` host theirs in their own branches) and
  `Window.realize` recurses through `childrenToRealize`. `CellField`/`LabelField` keep their widget descriptor: it is the
  semantic face's value channel (`semantic/projection.zig` reads an `.edit` widget's text), so the backend, not the
  control, owns the rule. Tests walk a 3x2 table, a tree, a list and a group; the post-`setRows` walk names only the table.

- **Terminal: a frame bigger than `AnsiBuf` is presented whole, never truncated** (01M8SDVNT, found by trk-gui in a
  ~120-column console: the first full repaint stopped mid-border and the rest never appeared). `AnsiBuf` is a fixed 8 KiB
  buffer that clamped on overflow, and each host swapped front/back as if the whole frame had landed, so the dropped cells
  counted as on-screen forever. `diffChunk` is now resumable (a `DiffCursor`; a cell is emitted whole or not at all) and
  `diffPresent` loops it, writing each chunk through a sink; `diffToAnsi` returns false when the frame did not fit. Still
  allocator-free (one stack buffer), so the shared compositor stays freestanding-safe. Every user was moved to
  `diffPresent`: `terminal.zig` run loop and modal, `enix_term.presentDiff`, and the live_gallery example (projections
  keeps the single buffer, asserting its tiny delta fits). Test: a blank 120x30 front against a full back (over 8 KiB)
  emits every cell across several chunks; `diffToAnsi` reports the overflow.
- **Win32: UTF-16 conversions are sized before they write; long text no longer panics** (01M8SDAEJ, found by trk-gui:
  a TextBlock over 512 UTF-16 units panicked in `gdiTextWidth` during measure). `std.unicode.utf8ToUtf16Le` never checks
  the destination length (a panic in Debug/ReleaseSafe, an overwrite in ReleaseFast), so its `catch` fallbacks never fired,
  and `calcUtf16LeLen` slices past a sequence cut off at the end. `win32_wide.zig` (pure, host-tested) counts first with a
  bounds-checked walk. Bounded strings (menu, tab, tree, list-cell, status, toolbar, rebar, title text) truncate at a
  code-point boundary to fit their buffer. Unbounded text goes on the heap when it outgrows the stack buffer and is never
  truncated: a control's window text at create and sync, the TextArea log push, a message-box body and GDI measurement.
  `gdiTextWidth` now measures the widest line, so a newline is no longer counted as a glyph.

- **TextBlock and RichText: opt-in word wrap to the arranged width** (01M8SCYGT, asked for by trk-gui). `wrap = true` (or
  `setWrap`, which invalidates measure) breaks the text with `text.wrap`: a greedy breaker over grapheme clusters that
  prefers whitespace (trimmed at the break), hard-breaks a word wider than the line, always breaks at explicit newlines, and
  never splits a cluster. Measure reports the widest line and `lines × line_height`, so StackPanel, Grid and ScrollViewer
  size the block. Widths come from each projection's own measure, applied to the same pieces the painter draws: display
  columns in cells, the `LayoutContext` in measure, the face's `FontMetrics` in pixel paint (kerning within a piece
  included), so the drawn lines match the measured ones. RichText wraps across run boundaries and keeps each run's colours.
  Win32: `NativeWidget.wrap` picks the STATIC's style, SS_LEFT (wrapping) or SS_LEFTNOWORDWRAP; a non-wrapping label now
  clips to one row like the cell face, where it used to wrap into a row its rect could not show, and a `wrap` change after
  realize restyles the window. The STATIC breaks by GDI's own rules, so its break points can differ
  slightly from the measured ones. The semantic face is unchanged. Not exposed through the C ABI yet.

## 2026-11-30

- **Review of 0b01886..f997edd: twelve verified findings fixed, each pinned by a test that failed first** (no tracker task).
  *Win32 (decisions pure and host-tested; the wiring cross-builds only):* an up that lands over an owner-draw island after a
  press that began on the host area now reaches the router as a missed up (`coords.hostRoute`), so the buttons and the OS
  capture end and no click completes at a cell-space point, where the up was dropped and every island stayed dead until a full
  host click; the island repaints and syncs only on a consumed message, a hover change or a press edge
  (`ptr.islandRepaint`), not on every WM_MOUSEMOVE; WM_SYSKEYUP routes as an up (a key consumed before Alt went down still
  ends; WM_SYSKEYDOWN stays the system's) and the key edge is offered before the PgUp/PgDn log paging, both through
  `keys.dispatch`. *C ABI:* `prism_tree_layout_px(_opts)` from a handler a pixel-seam route is running is `PRISM_ERR_STATE`
  (the relayout freed the `PixelSession` the export was still writing into), c-abi.md section 9d; a test pins that a held-caps
  drag does not leave its caps on a later caps-free route. *C#:* the tree releases every `Image` pin on `Dispose`
  (`PinnedPixels.IsPinned`); `PointerEvent` tracks the held mask when `buttons` is left out, so a default-argument Down, Move,
  Up is one drag. *Controls:* Console and ScrollViewer match `KeySentinel.pgup/pgdn` instead of raw 0x21/0x22 (typing `!` or
  `"` no longer scrolls or is swallowed; real PgUp/PgDn page), and `overlay.LoopKeys` aliases the sentinels; TableView and
  TreeView window their rows like List and empty the rect of every row scrolled out (re-windowed on wheel, cursor-follow, a
  sort and `setRows`), so a stale rect no longer wins the hit-test, under a sort too. *Browser:* a multi-line text field keeps
  Up/Down at its first/last line (`VTable.text_multiline`; single-line still leaves); an unfocused range stepped twice before
  a frame takes both steps; `focus(false)` retires the mirror generation. *Terminal:* `winMouseReport` reports every button a
  coalesced console record changed (L|R -> 0 released only the lowest). **For the real-Windows session (01M8QEP4K):** a host
  press released over an island, then a click on an island and on a native child; Alt held while a consumed key is released,
  Alt-F4 and Alt-menu chords unchanged; PgUp/PgDn with an edge consumer focused and a follow-tail log present; island repaint
  on a mouse move over a button.

- **Win32 native: the pointer through a PointerRouter** (01M8QSBE6; `pointer-model.md` item 8). `src/backends/win32_pointer.zig`
  (a new host-test root) decodes WM_MOUSEMOVE, the L/R/M button pairs, WM_MOUSEWHEEL/HWHEEL, WM_MOUSELEAVE and
  WM_CAPTURECHANGED into `PointerInput`: signed client points, a wheel's screen point made client-relative, `WHEEL_DELTA`
  times `SPI_GETWHEELSCROLLLINES` as 120ths of a line (`WHEEL_PAGESCROLL` a page, the chars setting for the horizontal
  wheel, zero settings route nothing), plus the leave `Tracker`, `captureAction` and `wheelEvent`. `win32_coords.zig` gains
  `signedFromLParam`, `islandInput` (floor into cells), `routeIsland` / `releaseIsland` (an island's router, run inside
  its layout scope), `islandAt` / `inIslandSlot`. The `Window` holds the top-level router and each island its own;
  `SetCapture` follows capture or a held button, `TrackMouseEvent` arms the leave, WM_KILLFOCUS and WM_CAPTURECHANGED
  take a held press away, and WM_LBUTTONDOWN stops activating: the click runs on release (the island's old
  invoke-on-press is gone). The `.scrollviewer` host's wheel scrolls through the ScrollViewer's `on_wheel`. Host tests: 13
  in `win32_pointer`, 5 added to `win32_coords` (a press-release clicks the cell once, a different release or a cancel
  clicks nothing, floor division, the island slot guard, focus-loss release). Gate: cross-build only for the win32 wiring.
  **For the real-Windows session (01M8QEP4K):** a drag in an owner-draw island that leaves the window and releases outside,
  click-on-release in an island and in the host tree, a wheel over a cell composite and over a `.scrollviewer` host
  (including nested hosts and a half-detent high-resolution wheel), whether `DefWindowProcW` bubbles WM_MOUSEWHEEL
  synchronously (the `wheel_bubbling` guard assumes it does), `ScreenToClient` under per-monitor DPI, `WM_MOUSELEAVE`
  after leaving to a child HWND, the capture release on WM_KILLFOCUS, and the cost of re-laying an island out on every
  move.

- **C ABI: the pointer stream over the pixel seam** (01M8QSBE5; `c-abi.md` §9d, `PRISM_ABI_MINOR` 3 → 4,
  additive). `prism_tree_pointer_event` (kind, button, held-buttons mask, mods, per-call caps; flags and hit
  out), `prism_tree_pointer_wheel` and `prism_tree_release_input` reach `PixelSession.pointerReported` /
  `wheelReported` / `releaseInput`. The browser host's missed-up recovery moved into `pointerReported` and
  `web_core` calls it, so the page and the C ABI share one implementation (`PointerKind`, `PointerFlags` and
  the 24-bit coordinate limit moved to `input/pointer.zig` with it). Tags and reserved bits are
  check-converted (`PRISM_ERR_ARG`, nothing routed); `enum prism_pointer_kind`, `prism_pointer_button`,
  `prism_wheel_unit`, `PRISM_BUTTONS_*` and `PRISM_POINTER_*` and the C# `PrismPointerKind` / `PrismPointerButton` /
  `PrismWheelUnit` / `PrismButtons` / `PrismPointerFlags` are generated from the prism types.
  C#: `PrismTree.PointerEvent` / `PointerWheel` / `ReleaseInput`. Proofs in `cabi_test.zig` and `PixelSeamTests.cs`:
  a slider dragged through the stream (outside the surface too), a mask lacking the held button ends the drag
  without a click, an out-of-range tag or reserved bit delivers nothing, caps gate a drag, `release_input`
  mid-drag delivers one synthetic up and the late real up none, a wheel is consumed over a scroller and not
  over a label, and `prism_tree_pointer` / `prism_tree_pointer_move` are unchanged.
- **Win32 native: key edges and an Image's pixel source** (01M8QEP4D). `src/backends/win32_keys.zig` (a new
  host-test root) holds the decisions: scancode + extended bit to `Key` (a compile-time table, every `Key`
  reachable from exactly one scancode), the `lParam` decode (bit 30 = repeat), and "a consumed edge is not
  translated". `Window.pumpUntilClosed` feeds WM_KEYDOWN/WM_KEYUP for the top-level window through its own
  `KeyEdges` before `TranslateMessage`, so a consumed down posts no WM_CHAR; WM_KILLFOCUS calls `releaseAll`.
  `Image` gains `fit`, `fromControl` and `renderSourceInto` (the paint and `sourcePoint` now share `fit`), and
  `paintOwnerDraw` blits a bound source (integer scale, centred, window-colour letterbox) instead of the alt-text
  box. Host tests: 7 in `win32_keys` (known and unassigned scancodes, extended split, full coverage, decode,
  no-translate), 3 in `image.zig`. Gate: cross-build only for the win32 wiring. **For the real-Windows session
  (01KYPBMPZ):** edge delivery and WM_CHAR suppression, WM_KILLFOCUS release (including focus moving to a
  native child), GetKeyState modifiers, AltGr (reports Ctrl-left fake scancode then E0 38), Shift+navigation
  fake shifts, WM_SYSKEYDOWN/UP (not delivered), and the Image island's look and repaint on a new frame.
- **C ABI: key edges and Image pixels cross the pixel seam** (01M8QEP4D; `c-abi.md` §9e, `PRISM_ABI_MINOR`
  2 → 3, additive). `prism_tree_key_edge` / `prism_tree_host_focus` reach `PixelSession.keyEdge` / `hostFocus`
  (the session now shares the tree's focus ring, so an edge goes to the focused control); `key`, `action`, `mods`
  are check-converted (`PRISM_ERR_ARG`), and `enum prism_key`, `enum prism_key_action`, `PRISM_MOD_*` and the C#
  `PrismKey` / `PrismKeyAction` / `PrismMods` are generated from `prism.Key` / `KeyAction` / `Mods`.
  `prism_image_set_pixels(img, pixels, len, w, h)` / `prism_image_clear_pixels` borrow a host buffer for an
  `Image` (`len` is an argument so `w * h > len` is refused); C# `Image.BindPixels` returns a pinning
  `PinnedPixels`. Zig: 5 `cabi_test.zig` tests; xunit: 2 (84 pass). The C# proof of edge delivery is the Zig one:
  no stock control consumes an edge.
- **Fixes from the review of 1e9eb83..0b01886 (web, mirror, keys).** (1) The mirror's generation is retired by
  input that may have run a handler (a successful non-focus `act`, a consumed pointer/wheel/key edge, a handled
  translated key, committed text): `act` answers stale until the next painted frame rebuilds the stream under a
  new generation, so a handler that rebuilds a control in place cannot have its successor run by a second act
  on the generation the user was shown. (2) The mirror stream is version 2: flag bit 2 is a scroll bar's
  horizontal axis; the page emits `aria-orientation` and a vertical bar's range input sends Down and Up (it
  declines Left and Right, which moved focus). A page built for version 1 fails closed. (3) `KeyEdges.route`
  offers Tab and Shift-Tab only to a focused control that `wants_tab`, so an edge consumer (the web demo's
  Image) cannot trap focus; `translateKey` maps Shift-Tab to the back-tab code (it sent Tab). (4) A
  `Sample.missed` up (the page's recovered release) ends a gesture without completing a click. (5) In the
  browser host a text control that declines Left or Right stays focused (the arrow no longer moves focus at the
  caret's edge). (6) `core.KeySentinel` (also `prism.KeySentinel`) names the `0xF002..0xF00D` stream codes;
  every control and test now matches the names, and Up/Down, swapped in Slider, NumericUpDown, TimePicker,
  Calendar and SplitView (vertical), are corrected. No tracker task; review of 1e9eb83..0b01886.
- **Fixes from the review of 1e9eb83..0b01886 (pointer, hit test, terminal).** (1) `hit_test.Hit` carries the
  click point in the `activate_at` handler's own space (`handler_x`, `handler_y`: after every enclosing
  `content_view` shift), and `pointerDown` (so the router's click) passes it: a TreeView in a scrolled
  ScrollViewer selected the row arranged under the surface point, not the one shown. (2) The native `List`
  arranges only its visible window, relative to `scroll_top`, and re-arranges when it moves (layout, wheel,
  cursor-follow); an absolute `i * nat_lh` saturated u16 near row 8191, so later rows hit-tested as the List.
  (3) `Decoder`: ESC ESC yields Escape and keeps the second ESC (`redo`), so an Escape before a mouse report no
  longer types the report's tail. (4) `PointerRouter.buttonless_motion` (false in both terminal loops) drops
  the hover after a wheel and after the last release, as a terminal sends no leave. (5) The hosted terminal
  loop's input became `pumpInput`, host-tested over a scripted terminal, with one decoder kept across reads
  (a report split across reads continues; an idle poll abandons an open sequence). (6) Windows console mouse:
  `Terminal.setMouse` (both backends) and `enix_term.winMouseReport` translating `MOUSE_EVENT_RECORD`s to SGR
  reports; the translation is host-tested, the kernel32 wiring compile-verified only. (7) `ScrollBar` keys
  used swapped Up/Down and the printable `!` `"` as PageUp/PageDown; now `Key.up/down/pgup/pgdn`.
  (8) `TableView`/`TreeView` clamp the window to `rows - viewport` and re-follow the cursor after a shrink.
  (9) `wheelRows` takes a partial row. `pointer-model.md` brought in line (limits stated).
  No tracker task; review of 1e9eb83..0b01886.
- **The browser host's accessibility mirror** (01M8QSBEC, `accessibility-web.md`). `semantic/mirror_sink.zig`'s
  `SemanticMirror` is a fourth sink on `semanticView` (the walk tells a sink that declares `at` which node an
  `open` or `tomb` is for): allocator-backed and unbounded, per node the control's address as key, role, a
  fixed wire code for the `WidgetKind`, state without `hovered`, ring and text flags, the shown rect in
  surface pixels (`core.shownRect`, times the cell in the cell look, empty when clipped), the cap-attenuated
  verbs, name, value, typed value and numeric value, behind a versioned header carrying a generation, with a
  `Reader`. `resolveByKey` runs `projectForest` and compares the key with each emitted address, never
  dereferencing it. `WebApp` rebuilds and hashes the stream on every painted frame while the mirror is on; a
  changed hash bumps the generation and sets `FrameFlags.semantic`; `act(key, verb, generation)` refuses a
  stale generation or unknown key, runs `invokeAction` under `cfg.caps`, or `FocusRing.focus` for `focus`.
  Exports `prism_web_mirror`, `prism_web_act`, `prism_web_a11y`; ABI 4. `prism_web.js`'s `mount` takes
  `a11y` (on unless `"off"`, `{ label }`): a fixed, `pointer-events: none` container of nested keyed
  elements (reused by key and mapped role, written only where they differ, moved by a longest-run diff, a
  role change replaces and restores focus), the ARIA role table, native `<input type=range>` for sliders and
  scrollbars, `click` as `act`, a foreign `focus` as `act(focus)`, key listeners on the container, the canvas
  `aria-hidden`, and the one input element standing for a focused text control (named and holding its value).
  To make arrows reach a Slider or a caret, `PixelSession.Config.arrows_to_control` (on in the browser host)
  offers an arrow key to the focused control before the ring moves; a control that declines it still moves
  focus. `web_demo` names its input and rows. Proofs: a 150-node tree arrives whole; a Button in a scrolled
  viewer carries its shown rect and an empty one scrolled out; an Image frame and a hover keep the
  generation while a label, a focus move and an opened overlay each bump it once; a held cap runs the handler
  once and an unheld cap, a stale generation and a wild key run nothing; an unheld `observe_cap` leaks no
  byte of the name; on both wasm tags the Pause button is a `role=button` element whose box is `focusRect`,
  a `click` toggles it, a counter's element is reused with new text, Tab and a foreign `focus` move
  `activeElement` and the ring, the stand-in input carries the TextInput's name and value, a range input
  moves the Slider, `a11y: "off"` creates nothing and never reads the mirror; the keyed diff on hand-made
  streams. Sabotages that each reddened its proof: the sink bounded at 64, a constant hash, no generation
  check, the key dereferenced, projecting with every cap. Bench (`tools/web-bench.mjs`, Node 20, the gallery
  at 1920x1080, the Image repainting every frame, nine alternating runs): `frame()` median 0.875 ms off,
  0.888 ms on (+1.5%) at ReleaseFast, 0.833 ms off, 0.844 ms on (+1.3%) at ReleaseSmall, so the 5% rule keeps
  the default on. A headless Chromium DOM dump shows the overlay built at the right CSS boxes
  (`scripts/web-shot.sh` still passes). Not observed: any screen reader (`01M8QSBED`).
- **The hosted terminal takes the mouse, opt-in** (01M8QSBE8, `pointer-model.md` item 8).
  `enix_term.Decoder{ .mouse = true }` decodes SGR 1006 reports (`CSI < b ; x ; y M|m`) into a `.pointer`
  result: press, drag (the motion bit), release, the four wheel buttons as one line each, modifier bits as
  `Mods`; a malformed or unmodeled report is swallowed with no pointer and no key. `RunOptions.mouse` /
  `run_app.Options.mouse` enable DECSET 1002 and 1006 and disable them in a `defer` on every return, and the
  hosted `runOpts` and the Enix `runEnixTerminal` each route through a `PointerRouter` (the hosted one
  released on resize). Also: `enix_term`'s own tests had never been part of `zig build test`; `prism.zig`'s
  test block now pulls them in. Proofs: the decoder cases, a scripted `runEnixTerminal` session that wheels a
  ScrollViewer and clicks a Button on release (a bare press does not), and no enable bytes with mouse off.
  Not observable here: a real terminal emulator and the Windows console, and the hosted `runOpts` loop
  itself (no TTY).
- **The browser host takes buttons, capture and the wheel** (01M8QSBE4, `pointer-model.md` item 8).
  `prism_web_pointer(kind, x, y, button, buttons, mods)` (signed pixels; `cancel` kind; answers `consumed`
  and `captured`) and `prism_web_wheel(x, y, dx, dy, unit, mods)`, ABI 3, with check-converted tags. The
  page's `buttons` mask recovers a missed `up` (a move or down whose mask lacks a held button gets that
  `up` first). `prism_web.js` forwards primary pointers and known buttons, captures on down, maps
  `pointercancel` and a mid-gesture `lostpointercapture` to `cancel`, turns a chorded button into a `down`,
  registers `wheel` non-passive (line and page in 120ths, pixels scaled by the backing ratio) and prevents
  its default only when consumed. `web_demo` gains a Slider and a ScrollViewer; the harness proves a drag
  outside the canvas, a cancel, a missed up, out-of-range tags, the wheel's `preventDefault` at and short
  of the limit, and the version-2 refusal, on both wasm tags.
- **Controls take the wheel and the drag** (01M8QSBE2, `pointer-model.md` item 7). `ScrollViewer.on_wheel`
  scrolls by `line_h` per line (one notch is three lines in the cell and the native look), by pixels in the
  native look, by the viewport less a line per page, and declines at its limit; its gutter drags in both
  looks through `on_pointer_event` (thumb grab, a press on the track takes the thumb by its middle, the end
  arrows step a line), the thumb's proportions now one `thumbMetrics` shared by both paints and the hook.
  `List` (native look), `TableView` and `TreeView` (both looks) wheel `scroll_top` by rows and never the
  selection; cursor-follow runs through `scroll_cursor.Follow` when the selection or the viewport changed, no
  longer on every arrange, so a wheeled view stays put (a cell-look `List` has no window and declines, so the
  enclosing `ScrollViewer` scrolls). `TextArea` (`follow_tail`) wheels through the paged anchor
  (`scrollLines`, re-pinning at the tail), `Console` through `scrollUp`/`scrollDown`. `Slider` and
  `ScrollBar` take a primary press (the value from the position, a ScrollBar's arrows step) and drag it
  wherever the pointer goes; a control that offers `set_value` needs that cap held (`Control.verbHeld`).
  `SplitView`'s `onPointerDown/Move/Up` left the public API and became its `on_pointer_event`.
  `Image.sourcePoint(x, y) ?Image.Point` is the inverse of the centred integer-scale blit, null in the
  letterbox. Proofs: each notch/limit/drag/cap case above, a wheeled `List` keeping its view across an
  arrange pass (red when the arrange follows again), a cell `List` in a `ScrollViewer` through the router,
  and a wheeled `ScrollViewer`'s native pixels differing from an unwheeled one's.

- **`PointerRouter`: pointer events to a control, capture, a wheel with its unit; `PixelSession.pointer` on
  it** (01M8QSBE0, `pointer-model.md` items 2-6 and the `PixelSession` bullet of 8). `input/pointer.zig`:
  `PointerEvent { phase: enter|move|down|up|leave, x, y, button, buttons, mods, synthetic }` (signed, relative
  to the recipient's shown origin), `WheelEvent { dx, dy, unit: line|pixel|page, mods }`, `WheelAccum`
  (a delta to whole consumer units, remainder kept), `PointerInput` and `PointerRouter` with
  `sample(pos, buttons, mods)` for mask hosts. `Control.on_pointer_event` and `Control.on_wheel`, per
  instance; the vtable's click fallback `on_pointer` is renamed `activate_at`. A `down` focuses the
  nearest ring member at or above the hit and bubbles outward; the first consuming hook holds capture
  (every `move` and the `up`, wherever the pointer goes, no click), else the click gesture is unchanged. A
  wheel bubbles to the first `on_wheel` that moved (shift swaps axes) and an unconsumed one is the host's.
  Pairing follows the key edges: every `enter` a `leave`, every consumed `down` an `up`, `synthetic` when
  the router makes them, on `hostFocus(false)`, `resize`, `setPolicy`, `replaceRoot`, `deinit` and the new
  `PixelSession.releaseInput()`; a relayout does not end capture. Hover is re-resolved after a consumed
  wheel and after a frame whose gate ran a layout pass, replacing "drop on relayout" (the C ABI re-resolves
  its cached handle with it). `PixelSession.pointer` takes a `PointerInput` in signed surface pixels
  (floor-divided into cells in the cell look) and returns `consumed` and `captured` beside `hit` and
  `hover_changed`; `PixelSession.Point` stays for `click`. `web_core` and `cabi` adapt with no change to
  what they pass. `OverlayLayer.hitTestAt` and `hit_test.hitTestAt` hit-test a signed point. No built-in
  control takes the hooks yet.

- **Shown geometry: `VTable.content_view`, `core.shownRect`; `hitTest` descends through scrolled content**
  (01M8QSBDY, `pointer-model.md` item 1). `ContentView = { dx, dy, clip }` says where a control shows its
  children; `ScrollViewer` (both looks, gutter outside the clip) and the native `List` implement it, and the
  native `List` now arranges every row `nat_lh` apart rather than stopping at its bottom edge. `hitTest` and
  `hitTestPath` (so `OverlayLayer.hitTest`) compare in the child space and a point outside the clip hits the
  container; `core.shownRect`/`shownRectOf` walk `Control.parent`. `PixelSession.textAnchor` and
  `WebApp.focusRect` read them, so a TextInput in a scrolled viewer anchors where it is drawn and has no
  anchor once scrolled out. A scrolled ScrollViewer used to answer the row arranged under the point (a viewer
  at y = 5 scrolled by 3 answered row 5 where row 3 is shown). `TableView` and `TreeView` already arrange
  their visible rows where shown and need no hook. Stale "Control has no parent pointer" comment fixed.

- **Designed, not built: the pointer remainder, a desktop window host, and the accessibility mirror**
  (01M8QEP4FK, 01M8QEP4H, 01M8QEP4GM). Three `[candidate]` docs. `pointer-model.md`: shown geometry
  (`VTable.content_view`, `core.shownRect`), a `PointerRouter` every host composes, per-instance
  `on_pointer_event` and `on_wheel`, capture with the key edges' pairing rule, a wheel delta that keeps its
  unit, and the crossing of each host. `desktop-host.md`: a platform-free `DesktopApp` behind a narrow
  `Shell`, entered through `Mode.window`; the first shell (SDL3 recommended, opt-in at build) and the first
  platform are open decisions for Scott. `accessibility-web.md`: a `SemanticMirror` stream with rects and
  per-generation keys, compared by hash each painted frame, applied by `prism_web.js` to positioned DOM
  elements; activation through `invokeAction`, the `FocusRing` the one focus authority, a `Role` by
  `WidgetKind` to ARIA table. Found while designing, reproduced with a throwaway test: `hitTest` inside a
  scrolled `ScrollViewer` resolves the control at the content-space point, not the one shown (a viewer at
  y = 5 scrolled by 3 answers row 5 where row 3 is shown), so hover and click are wrong there today.
  `rendering-projections.md`, `c-abi.md` §9d and the README point at the new docs.

- **Review fixes, review of 434e50c..1e9eb83.** `WebApp.resize` no longer traps on a huge page-supplied
  `dpr_milli` (the scale rounding is done in u64 and clamped; a test resizes with `maxInt(u32)`).
  `runEnixTerminal` keeps waiting for a UTF-8 sequence's continuations across idle reads (`C3, idle, A9` is
  "é"); after `utf8_idle_flush` (8) consecutive idle reads a truncated sequence flushes to U+FFFD, and a
  lone Escape still flushes on the first idle. `messageBoxModal` re-feeds the decoder's redo byte, so an
  Enter/Esc right after a broken sequence is no longer lost. `prism_web.js`: a keyup during a composition is
  still forwarded (downs stay skipped), and `applySize` asks the module first and resizes the canvas only on
  acceptance (a refused resize no longer blanks it). `run_app.zig` documents that on wasm every borrowed
  `Options` pointer must have static or heap lifetime (`runApp` returns while the session lives on) and
  that `ring`/`overlay` reach the wasm session; `rendering-projections.md` no longer lists `text` among the
  `PixelSession` verbs (it is on `WebApp`). Proofs, each red before its fix: the u32 dpr test, the idle-split
  UTF-8 test (both bounded-flush arms), and two Node harness tests (composition keyup, refused resize).

- **Browser host checked in a real browser** (01M8QEP4E). `scripts/web-shot.sh` serves the demo page, shoots it in
  headless Chromium (swiftshader; Linux, no Windows interop) and asserts from the PNG: the requested size and a
  centred 160x120 block of chromatic pixels (the plasma is animated, so chroma, not one colour), and no such
  block when the `.wasm` is missing. Orchestrator-run, not a gate leg. The hands-on list (IME, HiDPI, touch,
  held keys across alt-tab, Escape focus, Firefox/Safari) is in `rendering-projections.md` "Pixel hosts" item 9.
- **Pixel paint no longer panics under an atlas face** (01M8QPKXK). Fourteen controls (Button, Image, Avatar,
  GroupBox, TabControl, TextInput, TextArea, Console, Breadcrumb, Pagination, TimePicker, PropertyGrid,
  RichText, RemotePane) measured text at paint time through `metrics.textWidth(null, ...)`, and the atlas
  face dereferences that context. `FontMetrics` now owns its context: the function pointer is
  `textWidthFn`, the context is `text_ctx` (set by `atlasMetrics`), and `textWidth(str)` is the one way to
  measure, so the null form no longer exists. `layoutContext`/`layoutContextNative` also pass `text_ctx`
  (they passed null, wrong for an atlas face). Proof: a `PixelSession` atlas test paints Image, Avatar,
  GroupBox, Pagination, TimePicker, TextInput, Breadcrumb, RichText and TabControl; it crashed at HEAD, and
  restoring a null call site in Avatar crashes it again.

- **Damage-clipped pixel repaint** (01M8QNGP6). A frame-rate `Image` no longer repaints the whole surface.
  `Control.invalidate(.visual)` marks the control itself (`Control.damaged`, not bubbled);
  `Scheduler.frameLayout` reads the marks before its passes clear the flags into `Scheduler.damage` (a
  `Damage`: one union rect, or `full`). Any measure or arrange pass, resize, look or policy switch, tree
  replacement or overlay change is `full`; a `paints_subtree` control (scroll viewer, list) is damaged whole
  when anything under it is; a dirty control no marked child explains is damaged whole.
  `PixelSession.frame` snaps the damage to the cell grid, clears only it and paints through
  `paintSurfaceClipped` (`OverlayLayer.paintPixelsClipped` for the entries); `damage()` reports the rect and
  `repaintAll()` forces a whole one. A fixed-cell text run starting before the clip's leading edge is cut
  through a scratch (`PixelSurface.drawTextPixelLead`; the old `PixelPainter.drawText` dropped the whole run
  there, which the differential test caught as a stale button label); an atlas run cannot start mid-glyph, so
  it sets `PixelSurface.clip_unsafe` and the session repaints whole for that frame. Web host: `toRgba`
  converts only the damage, `prism_web_damage` / `WebApp.damage` / `PrismApp.damage()` report it, `pumpFrame`
  presents it with the dirty-rect `putImageData`, and the ABI version is 2 (a page that presents the rect
  needs the export; `ABI_VERSION` in `prism_web.js`, `abi_version` in `web_core.zig`, the harness refusal test
  follow). `rendering-projections.md` "Pixel hosts" item 2a is new; item 8 "Present" no longer claims a
  whole frame fits. The C ABI pixel seam is a PixelSession (`prism_tree_frame_px` paints damage-clipped into a buffer that stays complete, and does not expose the damage rect); only Win32 paints whole.
  Proofs, each reddened by its sabotage: a clipped paint equals a whole paint inside the clip and leaves
  every pixel outside it (clip ignored); a second session forced whole after every step matches the clipped
  one through Image frames, hover, focus, host focus, a relayout, and the overlay opening, hovering and
  closing over the Image, and with a scroll viewer scrolled and a child inside it changed (the
  paints_subtree rule removed reddens that and its scheduler test); the accumulator unions and resets per
  frame (union replaced by overwrite), and a dirty control no marked child explains is damaged whole (that
  rule removed reddens its scheduler test only); resize, look switch, layout change and overlay change are whole-surface (the layout
  rule removed reddens the C ABI seam tests too); a leading-edge text cut equals the whole draw (the cut
  removed); an atlas run falls back whole (the fallback removed); the Node harness asserts the reported rect
  for an Image-only frame, the whole rect after a resize, that `putImageData` got exactly it, and that a
  canvas fed only dirty rects equals the full buffer (the export made inexact).
  Measured (`tools/web-bench.mjs`, Image invalidated every frame, Node v20 on WSL2, ReleaseFast, `frame()`
  median / p99 ms, before in parentheses from the entry below): demo 640x480 0.33 / 5.6 (1.1 / 4.3), 1280x720
  0.63 / 3.1 (3.4 / 7.8), 1920x1080 0.97 / 3.7 (8.5 / 14.8); gallery 1920x1080 0.94 / 4.0 (9.6 / 15.2).
  ReleaseSmall 1920x1080: 0.96 / 4.8 (demo), 0.96 / 4.7 (gallery). The damage is the Image control's rect,
  which the demo and bench stacks stretch to the full surface width (full width x about 128 rows), not the
  160x120 picture, so cost still grows with width (about 0.3 / 0.63 / 0.97 ms across the three sizes). The
  ~4 ms p99 bar holds at 1920x1080 under ReleaseFast and is just over under ReleaseSmall; p99 is scheduler
  noise on WSL2 (the 640x480 p99 exceeds the 1080p one), one run per cell. Not measured: a browser.

- **Measured: a whole-surface repaint + RGBA conversion per frame in the browser host** (01M8QEP4F).
  `tools/web-bench.mjs` (not a gate leg) drives `zig build web-bench-build`'s eight `examples/web_bench.zig`
  builds (ReleaseFast and ReleaseSmall, the web_demo tree with and without the 49-control `GalleryScene`,
  with and without the RGBA conversion; `web_core.zig`'s `toRgba` returns early only when the program's
  root declares `prism_web_bench_stub_rgba`) under Node v20 on WSL2 x86_64: 600 frames per cell after 120
  warmup, the Image invalidated every frame, `frame()` and `frame()` + `frameImage()`. ReleaseFast, ms,
  median / p99 of `frame()`; paint = the conversion-stubbed build's `frame()` (it includes the app tick's
  160x120 plasma); conversion = the median difference. Two runs, the second in parentheses where it differs
  by more than noise:

  | tree | size | frame | paint | conversion |
  |---|---|---|---|---|
  | demo | 640x480 | 1.08 / 4.3 | 0.82 / 3.8 | 0.25 (23%) |
  | demo | 1280x720 | 3.4 / 7.8 | 2.5 / 6.7 | 0.9 (26%) |
  | demo | 1920x1080 | 8.5 / 14.8 | 6.2 / 12.6 | 2.1-2.4 (28%) |
  | gallery | 640x480 | 1.5 / 5.4 | 1.2 / 4.5 | 0.25 (17%) |
  | gallery | 1280x720 | 4.1 / 8.1 (7.4 / 28.6) | 3.3 / 7.2 | 0.8 (20%) |
  | gallery | 1920x1080 | 9.6 / 15.2 (10.2 / 22.3) | 8.0 / 21.1 (9.1 / 23.5) | 1.1-1.6 (17%) |

  ReleaseSmall is within noise of ReleaseFast (largest cell: gallery 1920x1080 frame 10.0-10.5 / 18-26.5,
  paint 7.8-8.1, conversion 2.2-2.4). `frame()` + the view read is within noise of `frame()` alone (the view
  is a typed-array header, no copy). Cost scales with pixel count (about 4 ns per pixel, paint about 3x the
  conversion); the largest cell's p99 is 15-26 ms against the ~4 ms bar, so whole-frame present does not
  stand at 1920x1080 and paint, not conversion, dominates: the damage-clipped pixel paint task is filed as 01M8QNGP6.
  Caveats: Node, not a browser (no `putImageData`, no compositor); WSL2, so p99 carries scheduler noise;
  it measures the wasm half only.

- **Text entry and IME in the browser host** (01M8QEP4CK). `VTable.text_caret` (the caret's rect in the
  active layout unit, read from the unit the control was last measured in) on every `accepts_text` control:
  TextInput (the first line's width before the caret, through the same grapheme walk both faces paint),
  TextArea (the active row in its follow_tail window), Console and Repl (the input row after the prompt);
  `Control.expectTextCaret` is the check each control's test block runs. `PixelSession.textAnchor()` is the
  focused text control's caret rect in surface pixels (cell look multiplied by the cell size), null for any
  other control; `WebApp.textAnchor` and `prism_web_text_anchor` read it, and the old whole-control rect
  is now `focusRect` / `prism_web_focus_rect`. `prism_web.js` `mount` owns one transparent `<textarea>`
  placed at the anchor each frame; it holds DOM focus while `text_focus` is set and the canvas otherwise;
  `input` outside a composition and `compositionend`'s string go through `text` (a repeated commit after
  `compositionend` is dropped); nothing is forwarded between `compositionstart` and `compositionend`,
  keydown included; printable keys are no longer translated with the element focused, so text enters once;
  a soft keyboard's `beforeinput` Backspace and line break are translated. The harness gained a fake DOM
  and ten proofs (input, composition, keys, placement, focus hand-off), `# SKIP` for what needs a real IME
  or touch keyboard (01M8NKJ0Q, 01M8QEP4E).
- **The browser host, page half** (01M8QEP4C). `src/backends/web/prism_web.js`: a DOM-free core
  (`instantiate` merges the caller's imports with `prism_web.log/quit`, runs `_initialize` else `_start`,
  refuses an unknown ABI version; `resize`, `frame`, `pointer`, `key`, `translated`, `text` in
  scalar-aligned chunks, `focus`, `textAnchor`, `keyMap()` built from `prism_web_key_code`, `semantic()`,
  `frameImage()` re-deriving its RGBA view whenever `memory.buffer` changes; `pumpFrame` presents only on
  `painted`; `translateKey`) and `mount(canvas, app)` (ResizeObserver, rAF loop, pointer capture, keys by
  `code` with `preventDefault` exactly when consumed or translated, blur/visibility -> `focus(false)`,
  unclaimed Escape -> `canvas.blur()`, `quit` -> `exited`). `examples/web/index.html`.
  `tools/web-harness.mjs` (TAP, Node) loads both built wasm tags: first frame and its colour for `now`, idle
  frames, key map, edges, pairing on blur, click, `memory.grow` surviving, text chunking, ABI refusal;
  real-DOM values, screen pixels and HiDPI are `# SKIP needs a browser` (01M8NKJ0Q). `zig build web-test`
  and a `scripts/gate.sh` leg that requires the TAP plan line. `examples/web_demo.zig` gained a Pause
  button and names its status line in the semantic face, so a page-side reader sees the counters.
- **The browser host, Zig half** (01M8QEP4BQ). `src/backends/web_core.zig`: `WebApp` over a `PixelSession` as
  plain host-tested functions (`resize`, `frame` -> `FrameFlags { painted, quit, text_focus }` converting
  the painted `0x00RRGGBB` words to RGBA8888 with opaque alpha only on a painted frame, `pixels`, `pointer`,
  `key` -> `KeyFlags`, `translated`, `text` with whole-buffer UTF-8 validation, `textAnchor`, `focus`,
  `keyCode` from an `EnumArray(Key, []const u8)` that does not compile with a key missing, `semantic`),
  every entry behind a re-entrancy latch, and the instance's one registration (`error.AlreadyRunning`).
  `src/backends/web.zig` (`prism_web`): the scalar `export fn prism_web_*` shell, imports `log`/`quit`,
  `logFn` and `panic`; `@compileError`s off wasm32 and on wasm32-wasi as a command. `run_app.zig`: a wasm
  arm ahead of the freestanding split (`.window` registers the session, `.terminal`/`.native` are
  `error.Unsupported`, `.semantic` goes through `log`), `default_mode` (`.window` on wasm) as `Options.mode`'s
  default, new `Options.theme`/`policy`/`font`; `prism_terminal` is not imported on wasm.
  `PixelSession.setMetrics`/`cellSize` for the dpr-scaled bitmap face. `examples/web_demo.zig`, built for
  wasm32-freestanding and wasm32-wasi reactor into `zig-out/web/`; `zig build check-web` (both builds, the
  refusal probes) is a `scripts/gate.sh` leg.

- **Terminal hosts assemble UTF-8** (01M8QEP4G). Typed non-ASCII arrived as one key per byte ("é" as
  U+00C3 U+00A9). `enix_term.Decoder` ground state now opens a pending UTF-8 scalar on a lead byte and emits
  one key; a stray continuation, invalid lead, overlong, surrogate or out-of-range scalar is U+FFFD
  (`enix_term.replacement`); a byte that breaks a sequence is kept in `Decoder.redo` (`takeRedo`) and re-fed
  by the host, and `flush` resolves a truncated scalar on idle. `terminal.zig` `run` and `runEnixTerminal`
  both drain it; the message-box loop discards continuation bytes. Proofs: decoder unit test and a
  `runEnixTerminal` run into a TextInput ("é", "あ", lone 0xA9 then 'x').
- **Key edges** (01M8QEP4B). `input/key.zig`: `Key` (physical keys by US-layout legend, the W3C `code` set,
  append-only ordinals), `Mods`, `KeyEdge { key, action: down | repeat | up, mods, synthetic }`.
  `Control.on_key_edge` and `Control.accepts_text` (set by TextInput, TextArea, Console and Repl).
  `input/key_edges.zig`: `KeyEdges` records the recipient (host hook or control) that consumed each `down`;
  `repeat` and `up` go to that recipient whatever has focus, an unpaired `up` is dropped, a re-`down`
  first delivers a synthetic `up`, and `releaseAll` synthesizes an `up` for every record. No delivery
  while an overlay entry owns the keyboard. `PixelSession.keyEdge`, `Config.on_key_edge`/`key_edge_ctx`
  (and the same pair on `run_app.Options`), `replaceRoot`/`replaceRing`; `hostFocus(false)`, either
  replacement and `deinit` release. Fixed: `routeLoopKey` sent only keys below 0x100 to the ring, so a
  scalar above U+00FF never reached a focused TextInput; every key now routes, and the text controls decline
  the `0xF000..0xF00F` command sentinels (`core.isKeySentinel`) instead of inserting them. Proofs
  sabotage-checked: an `up` routed to the focused control and the restored `key < 0x100` both red.

- **The tick carries frame time** (01M8QEP4AV). `on_tick` is now `fn (ctx: ?*anyopaque, tick: Tick) void`
  on every host: `run_app.Options`, `terminal.RunOptions`, `win32.Window` and `PixelSession.Config`; an
  un-migrated call site is a compile error. `core/time.zig` (`prism.Tick`, `Instant`, `Duration`): an
  `Instant` is an opaque monotonic microsecond count from an unspecified origin, minted only by
  `Instant.fromMicros`; `since` saturates at zero and `Duration` reads out by `us()`/`ms()`. The hosted
  terminal and Win32 read the OS monotonic clock themselves; `enix_term.Io` gains a required `now` beside
  `write`/`readByte`, so a freestanding caller that omits it does not compile; `PixelSession.frame` takes
  an `Instant` and hands it to the tick. The C ABI keeps `void(*)(void*)`: its trampoline drops the tick,
  and the C pixel seam passes a zero `Instant` (it sets no tick). `zig build probe-tick-time` (part of
  `test`) compiles `probes/tick_*.zig` expecting the u64, arithmetic and old-signature diagnostics plus the
  positive `since` form. Enix-side call sites (`prismsh`, `prismtui`, commlink) wire `Io.now` to their
  monotonic time syscall in the Enix repository.

- **`Image` shows an app-owned pixel buffer** (01M8QEP4A). `Image.bindPixels(comptime w, comptime h,
  *const [w*h]u32)` makes a mis-sized buffer a compile error (zero extent is a `@compileError`);
  `bindPixelSlice` returns `error.BadGeometry`; `clearPixels` restores the placeholder. Pixel paint
  fills the theme background and blits via the new `PixelPainter.blitScaled` (nearest, painter clip,
  `origin_y`) at the largest integer scale that fits, centred; pixel measure asks for the source extent
  clamped to avail. Cell and semantic faces unchanged. Repaint is the caller's `invalidate(.visual)`.
  `zig build probe-image-bind` (part of `test`) compiles `probes/*.zig` expecting the two misuse
  diagnostics and the positive form. README control list updated.

- **`FrameGate` + `PixelSession`: one stepped pixel host core** (01M8QEP49). `FrameGate` (`scheduling/
  frame_gate.zig`, `prism.FrameGate`) is the frame half every loop shares: `begin(bounds, force)` publishes
  the surface as the overlay's bounds, folds an overlay change or a forced repaint into `invalidateAll`,
  runs the dirty passes and says whether to rasterize. The hosted terminal loop, `runEnixTerminal` and the
  C ABI cell seam (`prism_tree_layout`/`_frame`) now compose it instead of four hand-copied sequences.
  `PixelSession` (`render/pixel_session.zig`, `prism.PixelSession`) owns the pixel buffer, cell grid, gate,
  themes, face, hover/press targets and host focus behind `resize`, `frame(now) -> idle|painted|quit`,
  `pixels`, `pointer` (move/down/up/leave; the click is a gesture: `down` records the target and focuses a
  ring member, `up` over the same target runs `click`), `click`, `key`, `hostFocus` and `setPolicy`. Both
  looks live in it (native pixel paint; cell render flushed through `CellAdapter`), chosen by
  `BackendPolicy.resolve(theme)` and switchable at runtime; in the cell look it divides pointer pixels
  into cells itself. `FocusRing.focus(*Control) bool`. The C ABI pixel seam (`prism_tree_layout_px(_opts)`,
  `_frame_px`, `_pixels`, `_pointer`, `_pointer_move`) is now this session: no `px_*` field is left on
  `Tree`; no ABI or header change (`cabi-check` clean). Proofs: painted vs idle, overlay generation, two
  looks differ and the cell look equals `renderToPixelSurface`, cell-look pointer, click gesture, focus on
  click, quit-in-tick, each sabotage-checked.

- **wasm targets: clear terminal-backend error, `zig build -Dtarget=wasm32-wasi` path** (01M8NEWYS).
  `prism_terminal` now `@compileError`s on wasi/emscripten/wasm freestanding naming the target and
  pointing at the `prism` module (previously failed in `term_posix` termios); `prism_app` reaches it
  through its terminal import, so it reports the same message. `build.zig` skips installing `prism_c`
  and the terminal/`prism_app` examples (dashboard, live_gallery, runapp_demo) on wasm, leaving
  projections, a11y_reader, cell_gallery, fb_gallery. Verified: `zig build -Dtarget=wasm32-wasi`
  succeeds and emits those four `.wasm` files; importing `prism_terminal` on wasm32-wasi fails with the
  new message; prism-gate host 1756/1756, windows-gnu and check-wasm32 clean.

## 2026-11-29

- **prism compiles for wasm32** (01M8MSAQQ). `Control.vtable` is now `align(8)`, so `Control` is
  8-aligned on every target and `@fieldParentPtr` from a `*Control` is valid for parents holding
  8-byte fields where pointers are 4 bytes (it failed 12 sites in `scroll_viewer.zig`/`text_area.zig`).
  New `zig build check-wasm32` cross-compiles the library module (`src/wasm32_check.zig` forces
  analysis of its declarations) for wasm32-freestanding; `scripts/prism-gate.sh` runs it as a third
  leg beside the x86_64-windows-gnu cross-build. Examples/backends stay out of scope (std.Io.Threaded
  does not build for wasm). `Surface.dumpPlain` now takes a `*std.Io.Writer` instead of printing
  through `std.debug` (whose stderr path does not compile for wasm32); the two examples that call it
  lock stderr themselves. Verified: host 1756/1756, windows-gnu and wasm32 cross-builds clean; with
  `align(8)` removed `check-wasm32` goes red on the 12 `@fieldParentPtr` sites.

## 2026-09-22

- **`src/prism.zig`'s root carries the Enix no-prism-linked canary** (01M3426SR, Enix
  Enix's `one-off-verb.md` §"Making it testable"). A root `comptime` block reads a `prism_canary` options
  module and does `@compileLog("prism root was analyzed")` when it is armed. So a build that arms it
  fails the moment anything analyzes this library's root. Every `src/prism.zig`-rooted module in this
  `build.zig` (`prism`, `spec_host_prism`, `win32_verify_prism`) now supplies it DISARMED through
  `disarmedCanary`. Only the Enix build's `-Dassert_no_prism` arms it, and only for its
  `assert-no-prism*` check steps. A new `prism.zig`-rooted module needs the same `addImport`, or it
  fails to resolve `prism_canary`. Verified: `zig build test` and the `-Dtarget=x86_64-windows-gnu`
  cross-build are both green with the canary in place.

## 2026-09-21

- **TableView's native (SysListView32) widget path now honours the sort permutation, and
  `setRowCursor`'s doc comment stops calling `row_cursor` a data index** (01M2M0GMX, found building
  01M28J533; `table_view.zig`). `widgetFn` handed the native backend `self.rows` UNPERMUTED while
  `selected` stayed a DISPLAY index, so under an active sort the SysListView32 showed data order while
  the cell/pixel renderer painted sorted order, and `selected` named a different row in each.
  - **`perm_rows`** — `rows` reordered into display order, rebuilt alongside `perm` by `rebuildPerm`
    (identity/OOM: both fall back to `null`, matching the pre-existing `perm`-only OOM behavior).
    `widgetFn` now hands the native descriptor `perm_rows orelse rows`, so the SysListView32's row order
    and `selected` agree with the cell renderer by construction — the native control stays a projection
    of prism's own sort permutation rather than a second sorting authority.
  - **`setRowCursor`'s doc comment corrected** to say DISPLAY-row index, not data-row index — confirmed
    by reading the win32 backend's `onListItemChange`, which feeds it `nmlv.iItem`, the index into the
    ListView it itself populated from `widgetFn`'s (now display-ordered) `table_rows`.
  - One new host-unit test (1755 total; was 1754) asserts the native descriptor's row order and
    `wgt.table_rows[wgt.selected]` agree with the cell side's own `rows[sortedRow(row_cursor)]` lookup,
    both at the default cursor and after a cursor move — paired against the pre-existing no-sort test
    (identity order, unaffected). Sabotage-proved in a cold throwaway cache: reverting `widgetFn` to the
    unpermuted `self.rows` turns the new test red (`expected "alice", found "charlie"`) and nothing
    else.
  - The native `.table` descriptor's own consumers were read, not assumed: no C ABI or win32 realize
    path maps `.table_rows` back to model rows by index, so permuting the descriptor breaks nothing
    downstream — the (a)-vs-(b) design fork this task raised (permute the descriptor vs. push the sort
    into the native control via `LVM_SORTITEMS`) is unaffected by that read and stays open as decision
    01M2VMXA3X0ZB45EQ7K3PA0E1R; this lands the (a) shape per the task's own directive, not a ruling on
    that decision.
  - Verified: `zig build test` (incl. `cabi-check`) 1755/1755, `x86_64-windows-gnu` cross-build clean
    (23/23 steps).

## 2026-09-16

- **The host-embed seam's other two knobs: the pointer half that is not a click, and the caller's own
  theme** (01M2M8MQ7; `c-abi.md` §9d, `PRISM_ABI_MINOR` 1 → 2, additive — an ABI-4.1 caller links and
  runs unchanged). The two §9c named and did not cross.
  - **`prism_tree_pointer_move(t, x, y, &hit, &changed)`** routes a host's MOVES over the same forest a
    click takes (overlay stack top-down, then the main root) through the new `OverlayLayer.pointerMove`,
    the layer's hover twin of `pointerDown`. It is a SEPARATE export rather than an event-kind tag on
    `prism_tree_pointer` because the two differ in arguments and in enforcement, not in a label: a click
    takes `caps` and fires `invokeAction`, a move invokes nothing and must not be cap-gated, and a
    click's routing carries an `on_pointer`-ancestor fallback a move has no use for. The library already
    draws that line (`hit_test.pointerDown`/`pointerMove` are two functions), so the ABI mirrors its own
    seam; and "the export that can run a caller's handler" stays at exactly one export.
  - **`*out_changed` is the whole answer to move RATE, and coalescing stays the host's.** prism owns no
    loop or timer at this seam, so a coalescer would have nothing to flush with; and the expensive thing
    — the repaint — is already coalesced structurally rather than temporally, since
    `hit_test.applyHover` (the transition rule, split out of `pointerMove` so the forest router cannot
    re-derive it differently) dirties nothing when the hit is unchanged. N moves across one control cost
    one repaint, asserted against `prism_tree_frame_px`'s own `painted` flag in both directions.
  - **`prev` lives on the tree**, with its handle cached beside it so the no-transition path costs no
    `controlToHandle` scan. A relayout DROPS the hover, flag included: every rect just moved and this
    seam holds no pointer position to re-resolve against, and the semantic projection carries that flag,
    so a stale one is a lie a reader can see.
  - **`prism_tree_layout_px_opts(t, root, w, h, *PrismPixelOptions)`** takes a caller's own palette, box
    metrics, DPI and font. VERSIONED (`struct_size` first, §10a) rather than a bare struct, so each of
    those groups can gain a field later without spending another major bump; no pointer and no `size_t`
    in it, so the layout and the header's stated `72` hold on every target. `prism_tree_layout_px` is
    retained and implemented AS this call with a default-filled value — one implementation, asserted
    byte-identical.
  - **The palette had to reach the PALETTE, not just the role fields** — the subtlety the tests caught
    and the reason the first shape was wrong. A `paint` body never reads `PixelTheme`'s role fields: it
    asks `theme.color(token)` for a cell `Color` and resolves that through `resolveCell`, which routes
    every named color through the 8-entry `palette` and consults the role fields only for `.default`.
    Overriding the role fields alone changed the surface clear and not one widget. The crossing remaps
    the eight tokens onto the eight distinct palette slots (comptime-pinned against `paletteIndex`) and
    fills them with the caller's colors; the visible consequence — under a caller palette an explicit
    `prism_color` N resolves to `colors[N-1]` — is stated in the header.
  - **Font crosses as a selector plus an integer scale, which is forced, not a shortcut.** A prism
    `FontMetrics` is three function pointers and a glyph table, so it cannot cross as data; a caller
    names a built-in face (`enum prism_font`) and `pixel_surface.scaledBitmapMetrics` — new, the metrics
    twin of `BitmapFont.scaled`, monomorphizing `textWidth` on the scaled cell width — supplies the
    sizes in between. The resolved metrics are stored on the tree and fed to BOTH the pixel
    `LayoutContext` and the `PixelSurface`, because a measure that disagrees with the draw lays a label
    out for a size it is not rendered at. `dpi` rescales the box model per field (`scaledFor`), glyph
    size being `font_scale`'s job.
  - **Validation before commit:** struct size, unknown flag bits, both enum tags and the font-scale
    range are checked before the tree's theme/metrics/hover state is touched, so a rejected options
    struct leaves a surface the host is already blitting exactly as it was — asserted.
  - **UNVERIFIED, in §9c's own terms:** no window is opened here either, so the blit and a host's real
    `WM_MOUSEMOVE` coordinates arriving at `prism_tree_pointer_move` are reasoned, never observed
    (`01M2M8MF59` is the desktop sample that would observe them). Covered: 12 host-unit tests in
    `cabi_test.zig`, 3 library tests (`OverlayLayer.pointerMove`, two for `scaledBitmapMetrics`) and 6
    xunit facts, each with its paired negative. Five sabotages in a cold throwaway cache produced five
    reds: drop the token→palette remap, report every move as a transition, scale the glyph cell without
    the advance, accept any flag bit, keep the hover across a relayout.
  - **Found and filed, not silently absorbed:** no pixel `paint` body varies on `sem_state.hovered`
    (only the CELL render of `Button` does), so under this seam a hover repaints identical output today
    — the flag is real and read by the semantic projection and `Tooltip`, but the affordance is not
    painted. It is a visual change to a body Enix's own `prism_windowed.zig` presents through, which
    this gate cannot cover: `01M2MVMPJ`.

- **The host-embed pixel seam — prism content rendered into a window the HOST owns** (01M1TT63N;
  `c-abi.md` §9c, `PRISM_ABI_MINOR` 0 → 1, purely additive). The third hosting mode, and the one defined
  by the negation of the other two: `prism_tree_run`'s terminal and native-USER32 modes each have prism
  own both the OS surface and the event loop, which a WinForms/WPF/Avalonia host — already owning both —
  can use for nothing. §9's cell seam has the right shape (pull-based, host-driven) and the wrong output:
  `row_text` returns UTF-8 rows, so a host could assert on a tree and not draw one, and the ABI had no
  pointer surface at all. Four exports close that:
  - **`prism_tree_layout_px(t, root, w, h, theme)`** measures + arranges at PIXEL extent and paints
    through `pixel_surface.paintSurface` — the truecolor native-widget dispatch Enix's own
    `user/prism_windowed.zig` presents through, driven the way that (metal-proven) caller drives it:
    `setNativePaintAll`, `layoutContextNative`, and the CellAdapter's cell buffer left BLANK so a
    paintless container resolves to the theme background rather than to a cell render mispositioned by
    pixel-unit rects. A size change reallocates and forces a full repaint; the host's resize handler.
  - **`prism_tree_frame_px`** is the incremental twin of `prism_tree_frame` — the host's PAINT handler,
    so a repaint is not a relayout and `painted == 0` says to skip the blit entirely.
  - **`prism_tree_pixels`** BORROWS the `0x00RRGGBB` buffer (a per-frame copy across the boundary was
    rejected on the path most sensitive to one). Lifetime is §3's rule one seam out: valid until the next
    `_layout_px`, repainted IN PLACE by `_frame_px` — so the pointer survives a frame and the contents do
    not. `pitch` rides beside `w` because every host bitmap API takes a stride.
  - **`prism_tree_pointer`** routes the host's own device through `hit_test.pointerDown`: overlay stack
    top-down first (the order `prism_tree_key` already routes keys in), then the main root. Cap-checked
    by the SAME `invokeAction` an agent's verb goes through, so the first pointer surface in this ABI
    opens no enforcement hole — a denied click still reports its hit and runs nothing. No `in_callback`
    bracket of its own: the guard lives on the action trampoline, which is what keeps `prism_tree_destroy`
    refusing while a click handler is on the stack (asserted).
  - **Pixels on BOTH sides at once.** The tree is arranged on the pixel `LayoutContext`, so
    `prism_control_rect` reports pixels under this seam (§9b's rule extended) and a host passes its
    client-area mouse coordinate through unconverted. The authoring model is untouched — a tree is still
    written in CELLS; pixels appear only at the projection boundary.
  - **Two library-level pieces the seam needed, both earning their place beyond it.**
    `Scheduler.frameLayout` is `frame`'s dirty passes WITHOUT the cell render, because reaching
    incrementality through `frame` would mean handing it a cell `Surface` while the tree is arranged in
    pixels — wrong output guarded by a clip, at O(w·h) per panel per frame. `OverlayLayer.paintPixels` is
    `render`'s pixel twin, so an entry pushed by an embedded program is as visible as in a terminal run;
    its ARRANGE half is load-bearing beyond the pixels, since `hitTest` needs absolute rects on an
    entry's CHILDREN and a never-composited layer would route every click to the entry ROOT and look
    right while being wrong. `pixel_surface.pixelThemeFrom` derives any cell theme's truecolor twin
    through the palette lookup `default_pixel_theme` was hand-derived with, comptime-pinned against it.
  - **C#: `PixelBuffer` is a `readonly ref struct`** — the borrow rule carried by the type system rather
    than by a doc comment, since a ref struct cannot be stored in a field, captured by a lambda, or used
    as a generic argument. `PrismTree.LayoutPixels/FramePixels/Pixels/PointerDown` + a `PrismTheme` enum
    complete the object model.
  - **UNVERIFIED, and why:** no window is ever opened. The gate is headless on both legs (`zig build
    test` + the Windows cross-build; xunit with no display), so the one step nothing executes is the
    BLIT — `WriteableBitmap.WritePixels` / `Bitmap.LockBits` from `PixelBuffer.Data` at
    `PixelBuffer.Stride` — plus the host's own resize/paint/mouse wiring, and with it the claim that
    `0x00RRGGBB` is byte-compatible with `Bgr32`/`Format32bppRgb`/`Bgra8888` (reasoned from the layout,
    never observed). `01M2M8MF59` is the desktop sample that would observe it. Everything below that line
    is covered: 7 host-unit tests in `cabi_test.zig` and 6 xunit facts in `Prism.Tests/PixelSeamTests.cs`,
    each with its paired negative, and the three load-bearing ones sabotage-checked (drop `paintSurface`
    → the pixels test reds; ignore the new w/h → the resize test reds; route the pointer at a fixed
    coordinate → the routing test reds).
  - Deliberately NOT crossed, carrier named: pointer MOVE/hover and a caller-supplied `PixelTheme` /
    `FontMetrics` (which wants `PrismRunOptions`' versioned-struct treatment, not a bare struct) —
    `01M2M8MQ74`.

- **The generator's own ctor path now uses the one narrowing idiom it emits everywhere else**
  (01M2F8E5X; `c-abi.md` §12). 01M2F31M8's `bodyOf` sweep converted every guarded body access in
  generated.zig, the 16 frozen templates and `cabi.zig`, but left `emitZigCtor`'s ctor-time signal
  subscribe and its OOM-rollback unsubscribe writing `&node.body.<name>.control`. The skip carried no
  recorded reason in either the task or the commit — and the sweep's own record says it converted the
  constructors it found, with radiobutton.zig.txt and contextmenu.zig.txt taking exactly this bind
  (`const b = node.bodyOf(.<k>).?`, sound because the body was just written). So the two sites were an
  oversight the follow-on task read as deliberate, and the generator was left disagreeing with the
  templates it is meant to be the single definer of.
  - Converted: one `const b` bound right after `node.* = ...`, reached by both the `trySubscribe` and the
    rollback `unsubscribe`, emitted only when a ctor actually has a `.signal` arg (an unused local is a
    compile error in the GENERATED file, which is the wrong place to learn it). A ctor arg named `b`
    would shadow the bind, so `validateSpecs` refuses one at generate time — the generator's standing
    premise that a table mistake is a compile error HERE, not a surprise one file away.
  - **The artifacts do not move, and that is the measurement.** No entry in `specs` uses `.signal` on a
    mechanical (non-frozen) row — RadioButton's is frozen and never reaches `emitZigCtor` — so
    `zig build cabi-gen` reproduces the committed files byte-for-byte and the Debug frame cost of the two
    sites was, today, zero. What the conversion buys is that the FIRST mechanical control with a
    ctor-time signal cannot ship the pre-sweep shape by inheritance: the hand-written emit path is
    precisely where the generator's guarantees would otherwise stop.
  - Pinned by `gen-cabi.zig`'s own host-unit tests against the synthetic spec (the emit path has no real
    consumer to regress): the bind exists, is ordered body-write → bind → subscribe → rollback, and
    `node.body.synthsignal` appears NOWHERE in the output — plus a second, signal-less fixture whose
    output must contain no bind at all, so `has_signal_arg` is pinned in both directions rather than to
    "always". Sabotage-checked in a throwaway cold cache: reverting the emit alone reds 2 of 1739.
- **`TextAreaTyped.initInPlace` — a large control initialised through the caller's pointer, not through
  two stack copies** (01M2F8E60). `init` builds a named `Self` local and returns it by value: in an
  unoptimised build that is two `Self`-sized objects in `init`'s own frame plus a third in the caller's
  assignment temporary. Harmless at the stock `TextArea` (16×128); fatal at Enix `commlink`'s
  `TextAreaTyped(200, 256)` (~155 KiB), measured in a `-Doptimize=Debug` Enix build at `init` 310,340 B
  and its caller `commlink.buildTree` 158,204 B — a 468 KiB chain against a 256 KiB ring-3 stack, so a
  Debug `commlink` died in its own tree-builder. `initInPlace` assigns the aggregate literal through
  `self`, making the caller's storage the result location: nothing `Self`-sized is materialised at all.
  After the switch `init` is no longer emitted for that instantiation and `buildTree` is 3,040 B.
  `init` stays, as the by-value form small instantiations use everywhere. Host-unit asserted both arms
  (poisoned storage in, `init()`'s exact state out, then a working append) and sabotage-checked.

## 2026-09-15

- **The C# bindings ship as a NuGet package, and it cannot pair a `Prism.dll` with a native of another
  ABI major** (01M1TT63W; `c-abi.md` §11a). `Enix.Prism` = `lib/net10.0/Prism.dll` +
  `runtimes/linux-x64/native/libprism_c.so` + `runtimes/win-x64/native/prism_c.dll`, version
  `PRISM_ABI_MAJOR.MINOR.<patch>` read out of `include/prism_c.h` at pack time, so a consumer's version
  range is an ABI range. Id is `Enix.Prism`, not `Prism` — that id belongs to the Prism MVVM library on
  nuget.org; the assembly, namespace and types are unchanged.
  - **The layout is the resolver's probe list, not a convention followed on faith.**
    `NativeMethods.ProbePaths` now walks `runtimes/<rid>/native/` under the assembly's directory as well
    as beside it, and both ends assert the same strings: `Prism.Tests/NativeResolverTests` from the
    resolver's side, `pack-test.sh` from the nupkg's. Measured while sabotage-checking: with that probe
    removed a `dotnet build` consumer still resolves the native through the host's deps.json, so the
    probe is not what makes the common case work — it is what makes the shipped layout resolvable
    without host machinery the package does not control, and what lets the two lists be pinned together.
  - **`prism_abi_stamp`** — a `PRISM_ABI_STAMP=<major>.<minor>` marker linked into every `prism_c` binary,
    so the ABI can be read out of a `.so`/`.dll` FILE. `prism_abi_version()` answers the same question
    but only to a process that loaded the library, and the packaging host cannot load a `prism_c.dll`
    cross-compiled for Windows. Pack refuses unless the header, `NativeMethods.AbiMajor` (the constant in
    the `Prism.dll` being packed) and every native's stamp agree — the stamp being the only one of the
    three that is a property of the ARTIFACT, which is what catches a stale `zig-out/` from before a bump.
  - **`dotnet pack` packages the natives; it never builds them, and none is committed.** `pack.sh` builds
    both ReleaseSafe into `zig-out-pack/<rid>/` (kept out of the `zig-out/` the `test.sh` dev loop owns,
    so a Debug `.so` can't be what ships) and then packs. A bare `dotnet pack` with a native missing or
    stale fails naming the exact `zig build` command — a checked precondition, not a silent one.
  - **Verified by consuming the package, not by asserting a file exists**: `pack-test.sh` reads the
    nupkg's entry list, then restores it into `Prism.PackConsumer` from a local feed with every other
    source cleared, builds with NO RuntimeIdentifier (the mode that does not flatten the native beside
    the assembly) and runs it, checking via `/proc/self/maps` that the library that loaded came from
    `runtimes/<rid>/native` and renders a row through the ABI. The win-x64 half is inspected, never
    executed — there is no Windows runtime on the build host.
- **TableView control columns cross the C ABI — a per-CELL callback, and two sort-mapping defects found
  building it** (01M28J533; `c-abi.md` §4b, `views.md`). `Column.buttons` — one embedded interactive
  `Button` per data row, prism's `DataGridViewButtonColumn` — was the last of the three surfaces
  01M1SZMYSK filed out of the class-C wave. The filing task's premise that it was an OverlayLayer
  consumer was wrong and is corrected in the task and in §9a: a cell button is painted and hit-tested
  in place by TableView itself, nothing floats.
  - **`prism_cell_fn(control, row, col, user)`** — `prism_index_fn`'s shape with the second coordinate,
    because a cell's identity is a pair in a grid, not a position in a sequence. Everything else follows
    the existing per-item idiom exactly: ONE callback registered per control
    (`prism_tableview_on_cell_invoke`), each cell's own arena `{node, row, col}` (`cabi.CellCtx`,
    `IdxCtx` one coordinate wider) recovered by one shared trampoline, the TableView's handle as
    `control`, `in_callback` tracked. A packed `(row << 16) | col` was rejected: it defines an unpacking
    convention every binding must re-implement and truncates past 65 535 rows.
  - **The buttons are ctor data, so `PRISM_ABI_MAJOR` 3 → 4** (minor resets to 0). `TableView.init` ->
    `buildRows` consumes `Column.buttons` to build the cells' child controls, so no additive setter can
    place one without rebuilding every row — the ctor's ARITY changes instead, which is what a major
    bump is for. A second constructor beside the first was rejected: `spec.zig` carries one ctor row per
    control and that row IS the descriptor mirror, the generated ctor test and the C# signature.
  - **One flat `PrismCellButtonDesc[]` keyed by (row, col)**, with a coverage rule that is not a
    convenience check: `prism.Column.buttons` is a slice parallel to the rows, so a HOLE has no
    representation and would silently become another row's button. A column mentioned by any descriptor
    must be covered contiguously from row 0 (rows `0..k-1`, each once, `k <= rows_n`; rows past `k` stay
    text cells) — anything else is `PRISM_ERR_ARG`.
  - **Per-cell `invoke_caps`**, via the first `DescFieldKind.caps` field (a `(const uint16_t*, size_t)`
    pair inside a descriptor, widening the way `.str` already does). Omitting it would have recreated the
    BUG-3 asymmetry — an action that fires from a click and is silently dead from the keyboard — one
    control further on; `prism_control_set_invoke_caps` still refuses `.tableview`, now for the stated
    reason that each cell carries its own.
  - **Two defects in the activation path, both display-vs-data row confusion** (`table_view.zig`).
    `row_cursor` is a DISPLAY index, and `refreshCellFocus` lights `sortedRow(row_cursor)` — but `onKey`'s
    Enter passed the raw cursor to `cellButton`, so under an active sort the keyboard fired a DIFFERENT
    record's button than the one the cursor was lighting. The cell-mode `arrangeFn` had the same bug one
    level out: it walked `items` in DATA order and placed row `di`'s rect on the line where row
    `sortedRow(di)`'s text is painted, so a click hit-tested onto the wrong record's cell button — with
    the right-looking label under the pointer. `arrangeNative` already mapped correctly; both now match
    it and `renderFn`.
  - **The C# binding's `AbiMajor` is now build-checked** against `prism_abi_version`, the way the header
    already was. That constant is hand-written, the major-3 bump left it at 2, and every `new PrismTree()`
    threw until someone ran the wrapper on a real Windows desktop (2026-09-14 below) — this annex's gate
    never executes the C# leg, so the check reads the committed `.cs` from the Zig test instead.
  - C# side: `TableView`'s ctor takes an optional `CellButton[]`, `CellInvoked` is its event
    (`ICellInvoked` + `Trampolines.CellFn`), and `DescMarshal.PinCaps` is `PinUtf8`'s cap-set twin.
  - 1718 → 1728 host tests (7 C ABI, 2 library, 1 ABI-agreement) and 63 → 65 xunit tests. Sabotage-proved
    in a cold throwaway cache, five arms: each sort mapping reverted, the trampoline's row made a
    constant, the coverage guard neutered, and the C# constant set back to 3 — every one turns its own
    test red and nothing else.

## 2026-09-14

- **The C# wrapper's first real-Windows run: five defects, four of them invisible to the cross-build**
  (01M2EYVG6, 01M2EZYZ1S, 01M2F3HZZ, 01M2F31M8; partial results on 01KYPBMPZ; `c-abi.md` §2 and §9b).
  Scott ran the wrapper's visual tests on an actual Windows desktop for the first time. The annex gate —
  host tests plus the `x86_64-windows-gnu` cross-build — proves ABI and link correctness and nothing
  about behavior, and every item below sat behind it.
  - **The binding was unloadable at HEAD**, two counts deep. `Prism.Sample` did not compile: the
    generated `Prism.Controls.Console` collides with `System.Console` under `using Prism.Controls;`.
    Behind that, every `new PrismTree()` threw — the ABI-3 bump (`bf1c5f918`) updated
    `PrismMenuItemDesc` and its marshalling but left `NativeMethods.AbiMajor` at 2. The version guard
    worked exactly as designed; nothing had re-run the C# leg since.
  - **`Node.control()` carried a 1.68 MB stack frame** and blew .NET's 1.5 MB main thread at the first
    control constructor. `switch (self.kind)` — the parallel field — left no proof of `body`'s active
    tag, so all 56 arms were unproven tagged-union accesses, each lowered in Debug to a whole-union
    (31,368-byte) stack copy to read one tag byte. Now `switch (self.body) { inline else => |*p|
    &p.control }`: the tag is the switch's own premise. Windows-only in effect (Linux Debug's max frame
    was 17,984), and the symptom — "Stack overflow." at a P/Invoke — reads as a marshalling bug.
  - **The pattern was systemic**, not local to that one accessor. A generated
    `Node.bodyOf(comptime k) ?*Payload` now makes the kind check and the narrowing one act, swept
    through the generator, the 16 frozen templates and `src/cabi/cabi.zig`. Debug frames ≥ 50 KB: 31 →
    26, with none of the survivors prism's by this pattern.
  - **The mouse was strictly weaker than the keyboard.** `win32.zig`'s `onCommand` invoked every
    control's verb with an empty `CapSet` while every keyboard path presents the control's own
    `invoke_caps`, so a cap-gated action fired on Enter/Space and was silent on a click — with no error,
    because `Denied` is swallowed by design. The decision moved to `win32_activation.zig`, a
    host-testable peer of `win32_theme`/`tooltip`/`coords`/`overlay`, so it can be asserted at all.
  - **Per-Monitor-V2 DPI awareness.** The window was DPI-unaware, so at 216 dpi Windows bitmap-stretched
    it and `GetWindowRect` returned virtualized pixels that disagreed with the screen's. PMv2 is entered
    via `SetThreadDpiAwarenessContext` resolved at runtime through `GetProcAddress` (a link-time import
    of a 1607+ symbol would make the dll fail to *load* on older Windows), thread-scoped so a host's own
    windows are never re-scaled, and held for the window's whole life — DPI virtualization is a property
    of the calling thread as much as of the window. `PixelMetrics.scaledFor(dpi)`, `scaleRefPx` for the
    loose literals and the initial window size, and `BitmapFont.scale` with a replicating blit for the
    8×8 owner-draw asset carry the rest; `WM_DPICHANGED` adopts the OS's suggested rect and re-sends
    `WM_SETFONT`. The font itself needed no code: a stock `HFONT` realizes against the DC it is selected
    into, so once the thread is aware it already comes out right (13 px unaware, 29 px aware, same
    object) — hand-scaling `lfHeight` double-scaled it to 63, and the fix was deleting that path.
  - **`c-abi.md` §9b now says which pixels.** Placement under a native run is physical device pixels,
    and the device-independent unit is the CELL — a prism tree is authored in cells and the projection
    converts through the window's own DPI-primed font metrics, so pixels appear only at the boundary and
    on both sides of it at once. Cells are to prism what DIPs are to WPF/WinUI.
  - **Sample**: `Prism.Sample` gained a ContextMenu (leaf, cap-gated leaf, separator, cascade branch,
    every row id'd), an overlay-pushed Popup, and `--admin` so the cap gate is observable rather than a
    silent non-event; its placement numbers are picked off `mode`, because the same call means cells
    under `--mode terminal` and client pixels under `--mode native`.
  - Assertions, since none of this path runs under any gate: `PixelMetrics.scaledFor`, three
    `BitmapFont.scaled`/blit tests (one pinning every scaled pixel against the *unscaled* render rather
    than hand-copied constants), and four `win32_activation` tests whose negative and same-kind-fixture
    halves defeat an implementation that returns "holds everything" or ignores its argument. Each was
    break-and-confirmed against the real pre-fix behavior.
  - Verified: host tests + `cabi-check` PASS, `x86_64-windows-gnu` cross-build green, `dotnet test`
    63/63, native run exits clean, and the cap gate and overlay re-checked live at 216 dpi — a C ABI
    `prism_contextmenu_open` producing a real `#32768` window, and an overlay push of (80,96,320,56)
    landing at client+(80,96) sized 320×56 to the pixel.

## 2026-09-11

- **What floats above the tree is on the semantic face: the projection is a forest** (01M28TCAF;
  Enix's `semantic-ui.md` "What floats above the tree", `focus-model.md` "The forest", `c-abi.md` §10). An open
  ContextMenu, Popup, CompletionPopup or Tooltip used to be invisible to every agent/AT reader, and the
  base's focus target still projected `focused` while a menu owned the keys. `semanticView` now takes
  the layer in `ViewCtx.overlay` (no default — every call site states it) and emits the base tree, then
  each entry in stack order behind a new `layer` event whose `keys` bit marks the key owner;
  `resolveProjected`/`resolveById` walk the same forest, so a menu row is addressed at the ordinal it was
  read at and base ordinals do not move when a menu opens. `focused` becomes `n.focused and key_target
  and host_focused` — only the sub-root the keys are routed to may claim it. `OverlayLayer.Entry` gains
  an `anchor` (stated at every `push`): an entry projects only where its anchor was opened in the same
  walk, so a Repl's popup or a cascade child inherits its opener's redaction. ContextMenu's face now
  carries the highlight (`selected` + the tree-local `focused` on the cursor row). Wire: stream version
  2 — the two-byte `layer` record `[4][flags]`, and `streamWellFormed` enforces the forest grammar (a
  layer only at the top level, after an opened root, one subtree each, at most one `keys`). Sinks:
  `SemanticText` prints an `overlay [*keys]` heading, `A11yReader` records each entry's layer and
  narrates "popup", `remote_pane.reconstruct` records `ReconNode.layer` + `ReconResult.key_layer` and
  RemotePane marks a floating root `^`. C ABI: `prism_tree_semantic` projects `tree.overlay`;
  `PRISM_SEM_WIRE_VERSION` 2, `PRISM_ABI_MINOR` 3; C# `Limits.SemanticWireVersion` 2.
  **Defect fixed on the way:** `OverlayLayer.routeKey` read only the TOP entry, so a key-transparent
  entry (a tooltip) pushed over an open menu handed the keys back to the focus ring, Escape included;
  the key owner is now `keyOwner()`, the topmost entry WITH an `on_key`, which routing and the
  projection both read. Host tests (each red against the pre-change behavior — root-only walk, base
  always the key target, no highlight on the face, top-only routing, no forest grammar — in a cold
  cache): the menu floats after the base in the text and wire sinks; its highlight moves with Down;
  focus is the menu's while open and the base's after Escape; a background window focuses nothing while
  `keys` still names the owner; a cascade parent keeps `selected` without `focused`; a tooltip over the
  menu changes neither routing nor focus; an owner-only menu is absent from PUBLIC (no marker, base
  unfocused) and whole for OWNER, tombstoned as `<sealed: list>`; a PUBLIC popup anchored to an
  owner-only control is redacted with it; ordinals/ids resolve over the forest; the validator's grammar
  cases; the reconstruct/render of a layered stream; `prism_tree_semantic` over an open cascade, an
  owner-only root taking its child out of PUBLIC. Enix consumers updated in the same change (the
  compositor store's forest publish + act-gate test, the boot fixture's version byte and `pre_layer`
  past shape, every publisher's `.overlay = null`, `prism_embed.execAct`/`pollAct` taking the layer).
- **`streamWellFormed`: the consumer-side check is now "could `serialize` have produced this?", not
  "does every byte decode?"** (01M28SJNJ; `wire_sink.zig`, exported as `prism.streamWellFormed`). The
  typed-value field above exposed the gap: a stream one wire-shape behind (a pre-value-field `Run`
  button + close) decoded under the current layout as ONE open with three verbs, consuming the buffer
  exactly — a silent misparse, which is what the Enix compositor store's byte-level decode gate then
  accepted. The validator now also requires `open`/`close` to nest with matching roles, `tomb`/`close`
  to carry no payload, and every open node to be closed unless the header carries `FLAG_TRUNCATED`
  (the event-count clamp drops a suffix, so an honest truncated stream is a well-nested prefix; the
  byte-budget clamp sets no flag and is refused either way). The Enix store's `decodes()` delegates to
  it, so the validator lives beside the encoder it mirrors. Host tests: every honest shape accepted
  (nested, redacted, tombstone, typed value, empty projection); the clamped prefix accepted only with
  its flag (paired: same bytes, flag cleared ⇒ refused); an unclosed open / stray close /
  role-mismatched close / payload-bearing close / trailing byte each refused off one mutation of a
  real serialized base; both past wire shapes refused, paired with the current shape proven equal to
  `serialize`'s output. Sabotage: restoring the byte-level-only check turns those three tests red.
- **The native projection names its coordinate spaces in the types; two coordinate bugs in the win32
  backend fixed** (01M28TC8H; rendering-projections.md §3a). Found by reading the code, never observed
  on Windows. `src/backends/win32_coords.zig` (a pure host-test root, like `win32_theme.zig`) types every
  point, size and rect by its space: `host_px` (the client pixels of the HWND a tree is laid out in),
  `island_px` (an owner-draw child's client pixels), `island_cell` (its cell grid). No function converts
  host pixels to cells, so the first bug's shape no longer compiles. Swapping the tag at the main
  window's call site fails the Windows cross-build with `expected type 'Point(.host_px)', found
  'Point(.island_cell)'`.
  - **Main-window clicks.** `WM_LBUTTONDOWN` divided the click's pixels by the 8×8 owner-draw cell and
    hit-tested the result against a tree `layoutTree` had arranged in pixels, so a click on bare parent
    area at (x, y) invoked whatever control covered (x/8, y/8). `windowClick` hit-tests the pixels
    as they are. It also refuses a point inside an owner-draw slot: that island's HWND takes its own
    clicks, and its subtree is laid out in cells, which a pixel point must never be compared against.
  - **Owner-draw paint.** `paintOwnerDraw` measured and arranged the composite root at (0, 0, cols,
    rows) on every paint, leaving its `rect` and `desired` in island cells until the next `layoutTree`.
    Any reader in between got cells for pixels: the parent's hit test, `prism_control_rect`, and a host
    re-arrange that reads the composite's `desired`. The island layout is now a scope
    (`renderIsland`/`islandTarget`/`settleIsland`) that puts the composite's slot and `desired` back
    before returning. `layoutTree` and `realizeOwnerDraw` settle every island after a host pass, so a
    descendant's rect is in island cells between passes. The island click lays the island out itself,
    so it no longer depends on a paint having run since the last relayout (a queued click runs before
    WM_PAINT, which Windows delivers only when the queue is empty).
  - Six host tests, each shown red against HEAD's logic transcribed into the extracted functions (px/8;
    no slot restore; no settle; the island hit against whatever the rects last held).

- **ABI major 2: ContextMenu's submenu cascade, TreeView's strict §3a depth rule, and Repl's
  popup/suffix completion seams** (01M28J4MT/01M28K41M/01M28J4W2/01M28K4A8; c-abi.md §3a/§4a/§9b) —
  the three consumers `01M1TT62Z`'s OverlayLayer primitive was left open for. `PRISM_ABI_MAJOR` 1→2,
  `PRISM_ABI_MINOR` reset to 0 (the header's own versioning rule: a major bump starts a new
  compatibility line).
  - **§3a, ONE depth-sequence rule, shared.** `cabi.checkDepthSeq` (`rows[0].depth == 0`, each row at
    most one deeper than its predecessor) replaces TreeView's own former two-direction-lax inline
    check (a nonzero first-row depth taken as the root level; a child group allowed to jump more than
    one level) and is reused by ContextMenu's cascade — the same encoding, one implementation.
  - **ContextMenu cascade.** `PrismMenuItemDesc` gains `depth`: one flat §3a array carries the WHOLE
    menu tree at every nesting level, rebuilt into the cap-carrying `Item.sub_items` tree
    (`buildMenuLevel`, mirroring `treeview.zig.txt`'s `buildForest`) with each row's cap
    PRE-attenuated against its already-attenuated parent at construction (equivalent to the core
    `attenuateChildCap`'s "re-applies at each open" contract for a tree that never mutates after
    construction). `prism_contextmenu_open(c, ax, ay)` pushes a ROOT at `rectFor`'s anchored rect;
    `prism_contextmenu_open_submenu(c, caps, n)` opens the highlighted branch's child — ONE Node per
    branch row, lazily allocated and REUSED (re-`initInPlace`'d) on every re-open, same handle every
    time; `prism_contextmenu_close_submenu(c)` closes the cascade opened from `c`, recursively.
    `on_invoke` stays root-only (`PRISM_ERR_STATE` on a cascade child) and reports a fired leaf's §3a
    flat index at any depth. `context_menu.zig`'s `Item.selectable` made `pub` (the cabi adapter needs
    it; was module-private). C#: `MenuItem.Children`, flattened exactly like `TreeView.Flatten`;
    `ContextMenu.Open`/`OpenSubmenu`/`CloseSubmenu`, the last caching child wrappers by native handle so
    the SAME managed object comes back for the SAME branch.
  - **Repl's popup seam is REPL-OWNED, not caller-supplied** (Rejected in c-abi.md: the Repl rewrites
    a popup's `candidates`/`ctx`/`on_accept` every Tab, so a caller's own registration would silently
    die). `prism_repl_on_candidates(c, prism_strlist_fn)` allocates a `CompletionPopup` Node once and
    wires `repl.popup`/`repl.popup_layer` straight to `&tree.overlay`; `prism_repl_popup(c)` adopts its
    handle. Candidates cross through the NEW §4a `PrismStrSink` convention — `prism_strsink_push`
    copies each string in from inside the one callback that received the sink; a 0 return or any
    failed push discards the whole list (`cabi.StrSinkNode`, tree-owned, reused across calls, freed
    with the tree). `prism_completionpopup_on_accept` is `PRISM_ERR_STATE` on a Repl-owned popup (the
    seam owns that hook). `prism_repl_on_complete(c, prism_eval_fn)` is the suffix seam, reusing
    `on_eval`'s out-buffer convention on its OWN `complete_cb` slot (a separate hook that happens to
    share a wire shape). Both seams needed the core `Repl.on_candidates`/`on_complete` hooks migrated
    to `(*Control, prefix, ctx)` — `on_eval`'s own shape, so a C trampoline can find its node — fixing
    every in-tree caller (`user/shell/prismsh.zig`'s `completeWord`). `prism_repl_key(c, key, out_consumed)`
    (new, mirrors `prism_treeview_key`): `prism_tree_key`'s generic `FocusRing` hard-codes Tab/Shift-Tab
    as focus-cycle keys and NEVER reaches a focused control at all (`FocusRing.handleKey`), so
    Tab-driven completion needed a per-control key export the same way TreeView already does;
    `prism_tree_key` and `prism_repl_key` both now compare the overlay stack before/after their call
    and set `overlay_dirty` themselves (repl.zig's Tab handler pushes/pops through the core
    `OverlayLayer` API directly, bypassing the tracked `prism_tree_overlay_push`/`_pop` exports — c-abi.md
    §9b's "no control is trusted to raise it" rule, now covering this path too). C#:
    `Repl.OnCandidates`/`Popup`/`OnComplete`/`SendKey`; `CompletionPopup.AdoptReplOwned` wraps an
    existing handle rather than constructing a new one.
  - 22 new Zig host-unit tests (`cabi_test.zig`: 3 TreeView §3a rejections, 6 ContextMenu cascade +
    attenuation + rejection cases, 2 `PrismStrSink` push/discard-window tests, 3 Repl
    candidates/complete/key tests) + 4 new C# xunit tests (`ClassCRemainderTests.cs`: a 3-level
    cascade + reopen-same-handle, `MenuItem.Children` flatten, `Repl.OnCandidates` wiring/adoption,
    `Repl.OnComplete` end-to-end). Gate: `zig build test` 1605/1605 (was 1591) + `cabi-check` PASS,
    `x86_64-windows-gnu` cross-build clean, `dotnet test bindings/csharp/Prism.Tests` 63/63 (was 59),
    repo-root `make build` clean (Repl/prismsh are kernel-side consumers).
- **The OverlayLayer C surface lands** (01M1TT62Z; c-abi.md §9a). `prism_tree_overlay_push/pop/
  is_empty/top/hit_test` give a C caller the same "float a control subtree ABOVE the main tree,
  hit-tested first" primitive `render/overlay.zig`'s `OverlayLayer` gives Zig — a fixed
  `PRISM_MAX_OVERLAYS`-deep stack of borrowed handles per tree. The headless seam
  (`prism_tree_layout`/`prism_tree_frame`) composites the stack over the base `Surface` after every
  repaint, forcing a full `Scheduler.invalidateAll` when only the overlay (not the main tree) changed
  since the last frame, so a popup's open/close is never left stale on the surface; `prism_tree_key`
  routes to the topmost overlay's `on_key` before the `FocusRing` when one is wired (additive/inert
  today — no floating control wires a generic `on_key` yet). `PRISM_ABI_MINOR` 6→7. 4 new Zig
  host-unit tests (`cabi_test.zig`) + 2 new C# xunit tests (`TreeTests.cs`); C# `PrismTree.PushOverlay`/
  `PopOverlay`/`OverlayIsEmpty`/`OverlayTop`/`HitTestOverlay` reuse the existing `user`-pointer handle
  registry rather than adding a second one. Gate: `zig build test` (incl. `cabi-check`) green,
  `x86_64-windows-gnu` cross-build clean, `dotnet test bindings/csharp/Prism.Tests` 58/58.
  The three controls this primitive exists to serve (`TableView` cell buttons, `ContextMenu` submenu
  cascades, `Repl`'s `CompletionPopup` seam) each turned out to need a NEW descriptor/callback
  convention once checked against the landed primitive, not just mechanical wiring — filed separately
  (`01M28J4MT`/`01M28J4W2`/`01M28J533`) rather than built unreviewed; `01M1TT62Z` stays open pending
  them.
- **The `(NULL, 0)` empty-OUT-string rule goes uniform; mechanical tests reach 11 of the 18 frozen
  controls** (01M1TT636, 01M1TT63E; c-abi.md). `prism_textblock_get_text` was the sole named exception
  the preamble carved out (its frozen slice-1 body predates the rule) — applied now
  (`frozen/textblock.zig.txt` + the preamble's conventions block), `PRISM_ABI_MINOR` 5→6 (a behavior
  change within 1.x, not an export-count change — still 207 exports; recorded because a caller could
  observe the old non-NULL-for-empty pointer). The C# `TextBlock.Text` getter needed no change (already
  branches on `len == 0` before touching `ptr`). Separately, `gen-cabi.zig`'s mechanical test emitter
  gained `ControlSpec.ctor_accurate` (spec.zig) so it can tell a frozen entry's accurate `ctor`/`binds`
  metadata from a placeholder — 11 of the 18 frozen controls now get a generated ctor-non-NULL test
  (List's borrowed `items` array, ScrollViewer's plain `(t, child_h)` ctor, …), and List/TextBlock's
  `bind_selected`/`bind_text` (mirroring the mechanical Bind contract exactly) also get the generated
  bind-repaint + cross-tree-signal-rejection tests; the other 7 frozen controls stay `ctor_accurate =
  false`, untested here, unchanged. Found along the way: List's selection highlight is fg-color-only
  (`renderFn`, list.zig) — no glyph change — so it joined Calendar/Stepper in `isColorOnlyRender`'s
  skip-the-row-diff list, not a library defect (see the 01M28KC9J entry below for the follow-up that
  closed this specific gap for List via `sem_state.selected` instead). `generated_test.zig`: 93 → 110
  tests (+17); library total 1564 → 1582 (+17 generator tests, +1 new NULL-rule host-unit test). Gate:
  `zig build test` 1582/1582, `cabi-check` PASS, `x86_64-windows-gnu` cross-build clean, `dotnet test
  Prism.Tests` 56/56.
- **Tooling-batch review fixes: List's bind-repaint test proves the new selection RENDERS, not just that
  it invalidated; the C# Eval trampoline stops splitting UTF-8** (01M28KC9J, 01M28K4R6; c-abi.md,
  `CHANGELOG.md` itself). RISK 6: the generated `prism_list_bind_selected` test's `painted == 1` check
  proved subscribe+invalidate but not that the new row actually painted — a stale render (still
  highlighting the OLD row) passed silently. `list.zig`'s module doc comment had always promised
  `sem_state.selected` on the selected row; it was never actually written. Fixed (`renderFn`, computed
  fresh every render — the same pattern `radio_button.zig`/`checkbox.zig` use for their own `sem_state`
  bits) and wired into the generated bind test via `prism_tree_semantic` (`gen-cabi.zig`'s
  `emitBindTest`, list-specific). Calendar/Stepper can't get the same check — both render their whole
  selection into a single leaf `Control` with no per-item child to hang it on — filed as a design
  question rather than decided here (`01M28M28Q`, `scott-decision`). Plus 4 review NITs: `c-abi.md`'s
  stale `1564 → 1581` count (the commit's own `1582` was right; the counts/dates for that landing moved
  here, above, per doc discipline); `cabi.zig`'s stale "`prism_textblock_get_text`'s deliberate
  exception" comment (01M1TT636 removed that exception); `gen-cabi.zig`'s generated-test header claim
  ("every NON-FROZEN spec entry") and a paragraph that had been spliced into the middle of an unrelated
  enumerated list; `cabi_test.zig`'s `ptr = null`/`len = 0` sentinels set BEFORE asserting `ptr ==
  null`/`len == 0`, which pass vacuously against an export that never writes `op.*`/`ol.*` at all — now
  a non-NULL/non-zero sentinel that proves the write happened.
  Separately (01M28K4R6): `Trampolines.cs`'s `Eval` truncated a long `on_eval` result at a raw BYTE
  count (`Math.Min(bytes.Length, outCap)`), so a result crossing `PRISM_EVAL_OUT_CAP` mid-code-point
  handed the Repl a split UTF-8 sequence. Fixed by backing the cut off to the last code-point boundary
  (walk back over `0b10xxxxxx` continuation bytes) whenever a truncation actually occurs. Verified
  genuinely failable: a temporary revert of the backoff logic makes the new xunit case fail (`12` vs the
  expected `10`) against the pre-fix body, confirming it isn't a vacuous check. Checked every other
  trampoline for the same raw-byte-cap-copy pattern — `Eval` is the only one; every other `byte[]`→
  native-buffer path in the C# bindings passes the FULL length, no fixed cap involved.
  `generated_test.zig` gains no new test (an existing test's body was strengthened, not a new one); 2
  new Zig host-unit tests (`list.zig`) + 1 new C# xunit test (`ClassCRemainderTests.cs`). Zig library
  total 1586 → 1588 (+2); C# 58 → 59 (+1). Gate: `zig build test` 1588/1588, `cabi-check` PASS,
  `x86_64-windows-gnu` cross-build clean, `dotnet test Prism.Tests` 59/59.

- **`ContextMenu.openSubmenu` no longer leaves a child's semantic face pointing into a dead stack
  frame** (01M28K3BR). `openSubmenu` built the child at `context_menu.zig:328` via
  `child.* = ContextMenu.init(child_slice)` — `init`'s self-referential `sem_nodes`/`sem_kids`/
  `sem_actions`/`sem_names` wiring (`buildSemNodes`) was baked in against `init`'s OWN local `self`,
  then copied by value into `child.*`, so the child's semantic stubs pointed into a frame dead the
  instant `openSubmenu` returned — the SAME class of bug the C ABI's `prism_contextmenu_new` already
  had to work around for the ROOT menu (a `buildSemNodes()` re-fixup after construction, 01M1SZMYSK).
  Fixed at the source rather than mirrored: `ContextMenu.initInPlace(self: *ContextMenu, items)`
  builds the wiring directly against `self`'s own (already-final, caller-owned) address — no
  intermediate by-value copy for a caller to forget to re-fix — and `openSubmenu` now calls
  `child.initInPlace(child_slice)` instead of the by-value `init`; `init` itself is now a thin
  `initInPlace`-on-a-local-then-return wrapper (unchanged behavior for the common caller that never
  moves the result). New regression test opens a submenu from a callee frame, clobbers the stack that
  frame occupied, then asserts BOTH the child's semantic content (`Sub1`/`Sub2`, role, actions) AND —
  the structural, luck-independent pin — that `sem_names`/`sem_nodes` pointers actually address the
  child's OWN storage. Audited every other `buildSemNodes`-shaped control for the same footgun:
  `Accordion._accordion` has the identical by-value-return back-pointer bug, but only at the C ABI
  construction boundary, already fixed there the same way (`generated.zig`'s `prism_accordion_new`
  fixup) — no Zig-internal caller re-inits an Accordion after construction, so it isn't live;
  `TreeView.TreeItem.fixup()` already re-seats its own back-pointer internally after every
  copy-in-place (the correct shape ContextMenu now also has); `Repl` avoids the pattern entirely (its
  own doc comment: reads a child's fields directly, "never via a stored back-pointer"). `ContextMenu`
  was the only LIVE, library-internal instance. Gate: `zig build test` (incl. `cabi-check`) green,
  `x86_64-windows-gnu` cross-build clean, `dotnet test bindings/csharp/Prism.Tests` 58/58 — no C# ABI
  surface touched. `zig fmt` clean.

- **`prism_tree_run` composites the overlay stack in a real terminal run, not just the headless seam**
  (01M28K3PP; c-abi.md §9a/§9b). `run_app.Options` had no `overlay` field at all, so a C# caller's
  `prism_tree_overlay_push`'d popup (a ContextMenu cascade, a Popup, the Repl completion popup)
  rendered only through the headless `prism_tree_frame`/`_layout` polling seam — never in an actual
  `.terminal`-mode run, hosted OR freestanding. Fixed by mirroring the headless seam's own
  `overlay_dirty` → `Scheduler.invalidateAll` fold (`cabi.zig`'s `prism_tree_frame`) in BOTH run
  loops that drive `Options`: `render/overlay.zig`'s `OverlayLayer` gained its own `dirty: bool`
  (set by `push`/`pop`/`remove`/`clear`), read-and-cleared once per frame to force a full base
  repaint whenever the stack itself changed (open: would otherwise never paint; close: would
  otherwise never erase); the composite itself (`OverlayLayer.render`, "main tree then overlays on
  top") runs right after the base repaints. Wired into `terminal.zig`'s hosted `runOpts` (new
  `RunOptions.overlay`) AND `run_app.zig`'s freestanding `runEnixTerminal` (both share `Options`).
  Key routing: the topmost overlay's `Control.on_key` (when wired) now gets first crack at every key
  in BOTH loops before their own default routing — mirrors `prism_tree_key`'s "overlay top first"
  rule, additive/inert for every shipping control (none wires a generic `on_key` yet, same as the C
  ABI note). `prism_tree_run` forwards `&tree.overlay` through; `.native` mode is unaffected on
  purpose — its ContextMenu/CompletionPopup already map to a native `TrackPopupMenuEx`/`WS_POPUP`
  shell (`win32.zig`'s `showContextMenu`) rather than compositing this layer, a separate mechanism
  this doesn't touch (still needs its own design pass, per the tracker item — not resolved here).
  New tests: `terminal.zig`'s hosted arm has no host-testable run-loop seam at all (a real TTY,
  `cabi_test.zig`'s own "the run loop itself needs a real TTY" note), so the regression is pinned on
  the shared, host-testable freestanding arm instead — two new `run_app.zig` host-unit tests via the
  existing `FakeIo`/`ScriptedIo` seams: one pushes an overlay and asserts the composited `Surface`
  shows BOTH the base render and the overlay's own content at its pushed rect; the other proves the
  topmost overlay's `on_key` is offered every key before the default route. Both fail on the
  pre-fix code (verified: reverting the compositing + `overlayFirst` calls makes both fail with the
  overlay row blank / the handler never firing) and pass with it. Gate: `zig build test` (incl.
  `cabi-check`) green, `x86_64-windows-gnu` cross-build clean, `dotnet test bindings/csharp/Prism.Tests`
  58/58 — no C# ABI surface touched. `zig fmt` clean. Also touches Enix-imported code
  (`run_app.zig`/`terminal.zig` compile into `prismdemo`/`prismtui`/`prismsh`) — `make build` at the
  Enix repo root (production-shape, embeds the full `user_programs` set including prismtui/prismsh)
  verified clean.

- **Calendar/Stepper publish their selection as a typed semantic PROPERTY, general mechanism, not a
  per-control special case** (01M28M28Q, Scott 2026-09-11: "Calendar can expose a 'Selected' property
  as a datetime or something, it doesn't need subcontrols exposed — those are just implementation
  details"). Both controls render their whole selection into a single leaf `Control` (no per-day/
  per-step child nodes), and the wire's existing per-node live-text field (`Event.value`, sourced from
  `Control.vtable.widget(node).text`) is deliberately restricted to `.edit`-kind widgets — neither
  control has a native-widget mapping at all, so that channel was closed to them. Rather than lift the
  `.edit` restriction (reopening the cosmetic-glyph-as-value noise it exists to prevent) or encode a
  typed value as tagged text (stringly-typed), the semantic model gained a NEW sibling field:
  `Event.typed` (`core.SemanticValue` — a small closed union `none`/`date`/`index`/`text`), read via a
  new optional `Control.vtable.semanticValue` accessor parallel to (but independent of) `.widget`.
  Calendar returns `.date{year,month,day}` — the SAME fields the control already stores internally, not
  a lossy days-since-epoch conversion; `day == 0` (Calendar's own "no selection" sentinel) returns
  `.none` instead, so a consumer never has to know that convention. Stepper returns
  `.index{index,count}` (`label` stays empty — the model carries no per-step labels today). Both read
  the CURRENT value live off `currentDay()`/`currentStep()` (which read through a bound `Signal` when
  one is bound) on every projection walk — never a cached copy — so a `setDay`/`setCurrent`/`sig.set`
  reaches the very next `semanticView`/`prism_tree_semantic` call with NO render pass in between (the
  same lesson List's `sem_state.selected` learned the hard way, applied here by construction instead of
  by an explicit render-time sync — there is no copy to go stale). Every sink in the `open()` protocol
  (`SemanticText`, `A11yReader`, `SemanticWire`) updated to carry the new value through; `SemanticWire`
  encodes it as a trailing per-event `[value_tag:u8][payload…]` (`ValueTag`: none/date/index/text) after
  the existing verbs field, decoded by `Reader.next()` with the same fail-closed bounds/tag validation
  every other field gets. `RemotePane`'s `ReconNode`/`reconstruct` carry it through cross-process
  reconstruction too (field-wise storage, not a stored slice, so the value survives the struct's
  by-value copy into the consumer's node array). No new C export: `prism_tree_semantic` already
  surfaces the raw wire bytes generically, so a caller that hand-parses the stream sees the new field
  the same way it already sees `.name`/`.value`/`.verbs` — but `PRISM_ABI_MINOR` 0→1 (`cabi.zig`,
  c-abi.md §10) because a multi-event hand-walker must know about the new trailing field or it misreads
  the next event's `kind` byte (additive per the header's own "minor on an additive one" rule, not the
  incompatible-change major bump). `gen-cabi.zig`'s `emitBindTest` gained the same class of FAILABLE
  check List's own `sem_state.selected` bind test has: Calendar's/Stepper's generated bind-repaint test
  now reads the typed property back through `prism_tree_semantic` and asserts it moved to the changed
  bound value, not merely that `painted == 1` — closing the "invalidated but not verified re-rendered"
  gap `isColorOnlyRender`'s row-diff skip alone left open for both (the row-diff skip itself is
  unchanged and correct: recoloring a digit is genuinely invisible to `row_text`, an orthogonal fact).
  New tests: wire round-trip (date/index, `wire_sink.zig`), no-render-pass immediacy (both controls'
  own files + `wire_sink.zig`), cross-process reconstruction (`remote_pane.zig`), and an old-reader
  compat proof (a control with no `semanticValue` round-trips `.typed = .none` with every other field
  byte-for-byte unchanged, `wire_sink.zig`). Gate: `zig build test` (incl. `cabi-check`) 1612/1612
  green, `x86_64-windows-gnu` cross-build clean, `dotnet test bindings/csharp/Prism.Tests` 63/63,
  `zig fmt` clean. Also touches Enix-imported code (the semantic wire `user/win/compositor_sem_store.zig`,
  `user/win/progman/core.zig`, and every `RemotePane`/`SemWireReader` consumer decode) — `make build` at
  the Enix repo root AND a `-Dtest=true -Dcompositor=true` compile-only build (the actual wire-consumer
  surface, not lazily skipped) both verified clean. Design: Enix's `semantic-embed.md`
  "The shape".

- **Generated tests reach all 18 frozen controls; every descriptor mirror now comes from the table**
  (01M28HAJA; c-abi.md §12). The 7 frozen controls 01M1TT63E left `ctor_accurate = false`
  (RadioButton, RemotePane, Accordion, TreeView, TableView, Breadcrumb, ContextMenu) now have exact
  `spec.zig` rows, and `ctor_accurate` is gone: the generated ctor test calls each template's
  `prism_<name>_new` with one argument per `ctor` row, so an inaccurate row fails to compile.
  - **The duplicate-emission defect, fixed at its root.** Five frozen templates declared their own
    `Prism<X>Desc` (Zig + header + C#) while `collectDescs` emitted a mirror for every `items_struct` row,
    frozen entries included, so populating one of those rows defined the struct twice. The generator is
    now the one definer: the five hand copies are deleted from `tools/frozen/*.{zig,h,cs}.txt`, the
    templates consume the generated mirror (the C# wrappers reference `Prism.Native.Prism<X>Desc`, no
    longer nested in `NativeMethods`), and `DescField.doc` carries the header comments the hand copies had.
    Two guards keep it that way: `checkTemplatesDeclareNoDescs` refuses a template that declares a mirror
    (this matters most for C#, where a nested copy would compile as a second, distinct type), and a
    comptime check refuses one `desc_name` carrying two field lists (`collectDescs` dedups by name, so
    the second list used to be dropped without a word). Struct layouts are unchanged, so there is no ABI bump.
  - **Vocabulary.** `ArgKind.usize` (TableView's `rows_n`), `.signal` + `CtorArg.signal_kind`
    (RadioButton's construction-bound group), `.caps` (RemotePane's cap set) describe the three shapes
    nothing rendered. They're frozen-only: using one on a mechanical entry is a comptime error, and
    01M28T65K carries their mechanical rendering (`signal` also needs its subscription semantics decided).
    `target_ty` is now required only on mechanical `items_struct` rows.
  - **Observing a recolor-only value.** `isColorOnlyRender`'s name list became spec data,
    `ControlSpec.observe` (`glyphs` / `selected_row` / `typed_value`). `selected_row` is a generic
    emitted check (`selectedRow` asserts exactly one direct semantic child is selected and it is the
    changed index). It replaces List's name-matched bind check and covers TreeView's `set_cursor` and
    TableView's `set_row_cursor` round trips. Stepper's setter round trip gains the typed-value read-back
    its bind test already had. The Calendar/Stepper bind-test assertions (01M28M28Q) are byte-identical.
  - **New generated tests: 13 (110→123).** A ctor-non-NULL test for all 7; the wrong-kind test for
    RadioButton/TreeView/TableView; the TreeView/TableView setter round trips; RadioButton's `on_change`
    registration (it fires from `select()`, not a setter, so the firing stays in `cabi_test.zig`).
    Sabotage proofs, cold throwaway cache: TreeView `set_cursor` landing one row short → `expected 3,
    found 2`; Accordion's ctor rejecting >1 section → the generated ctor test aborts on NULL; dropping
    `single_expand` from Accordion's row → `expected 4 argument(s), found 3` at compile; a C# template
    re-declaring `PrismSegmentDesc` → generation refused by name.
  - Also fixed: `bindings/csharp/test.sh`/`win-validate.sh` hardcoded the main checkout's Zig local cache,
    which served a worktree run a sibling's binary (01M1BH1CE); they now derive it via the repo's
    `scripts/cache-dir.sh`. Gate: `zig build test` (incl. `cabi-check`) 1631/1631, `x86_64-windows-gnu`
    cross-build clean, `dotnet test bindings/csharp/Prism.Tests` 63/63.

- **Review 3 of the overlay/typed-value batch: 7 bugs, 8 risks, the nits, and DatePicker's typed date**
  (01M28T85G, with 01M28TBWV; c-abi.md §3a/§9a/§9b/§10, rendering-projections.md §3a). `PRISM_ABI_MINOR`
  1→2. Every bug got a test that failed on the unfixed tree first (two of them crashed it).
  - **Open-state is overlay membership, for every popup** (01M28TBWV, subsuming BUG 5). `CompletionPopup`
    and `Popup` lose their `open` flags (and `hide`/`onEscape`); `OverlayLayer.contains` is the answer,
    `Repl.isPopupOpen` reads it. A host's generic `prism_tree_overlay_pop`, an unwire, a clear — every
    close is whole, so a Repl no longer routes keys to a popup that is no longer on screen.
  - **The run loops route keys the way `prism_tree_key` does, and a ContextMenu owns the keyboard**
    (RISK 9). One rule, `OverlayLayer.routeKey`/`prism.routeLoopKey`, in `prism_tree_key` and both
    terminal loops: the top entry with an `on_key` takes every key exclusively. ContextMenu gains a real
    generic `on_key` (Up/Down, Enter/Space fire-or-enter, Right enters, Left/Escape close a level, a
    fired leaf closes the cascade) with its keyboard context (`layer`, `parent_menu`, `invoke_caps`,
    `bounds`, a `Submenu` storage hook; `ContextMenu.Cascade(n)` for a Zig host). The C ABI arms every
    menu Node, and `prism_control_set_invoke_caps` now takes a ContextMenu. Escape with a menu open used
    to reach the ring and quit the app. Also fixed: `onKeyInOverlay` matched Right as 0xF004 (the
    decoder's LEFT) and Left as 0xF001 (no key).
  - **The overlay's changes are per consumer** (RISK 10/11). `OverlayLayer.dirty` became a generation
    each consumer reads with its own `seen` (`changedSince`), folding an entry's own invalidation in, so a
    headless `prism_tree_frame` can't steal a running loop's open/close and a menu highlight move repaints.
    The running loop publishes its surface as `OverlayLayer.bounds`, which `prism_contextmenu_open`/
    `_open_submenu` and the Repl popup size against.
  - **C ABI cascade** (BUG 3, BUG 7, RISK 16, contextmenu.zig.txt). A reopen resets the child
    (`ContextMenu.resetForOpen`) instead of re-initializing it — it had nulled `ctx`, so a reopened
    child's `prism_control_invoke` panicked. Cascade children and the Repl's popup are born `parented`. A
    level whose semantic face would drop rows or labels (`ContextMenu.semFaceFits`) is `PRISM_ERR_ARG`,
    the root included. The export and the keyboard share one open path (`openSubmenuOf`).
  - **ContextMenu is a movable value** (BUG 6). Its semantic stubs are derived at the walked address on
    every `children()` call, so `init` by value (the gallery, the C ABI) no longer leaves self-pointers
    into a dead frame; the C ABI's fix-up is gone. Audit of the same class: TabControl and DatePicker
    already derived per call (TabControl's re-derived stubs were born dirty, so a tree holding one never
    went idle — now born clean); TreeItem's construct-then-`fixup` became derive-per-call; Accordion
    re-seats its sections' back-pointer on every walk.
  - **Repl** (BUG 4, RISK 14). The Tab re-reads the seam after `on_candidates` (a re-entrant unwire used
    to panic), and `prism_repl_on_candidates` is `PRISM_ERR_STATE` from inside the callback. A focused
    Repl gets Tab before the ring cycles focus (`Control.wants_tab`), so completion works in
    `prism_tree_run`; the popup opens above the input row when it wouldn't fit below.
  - **Semantic** (BUG 2, RISK 12, RISK 15, the DatePicker ruling). Both human sinks narrate a typed date
    and index in full (the date went through a buffer one byte short and always read `<date>`), with no
    fixed buffer whose format error could be swallowed (`core.decimalPadded`), no `index + 1` overflow,
    and the A11yReader owns its copy of a typed label/text. The stream carries its own format version
    (byte 1 = `0x80 | WIRE_VERSION`; `Reader.bad_version`): any reader fails closed on a layout it
    doesn't know, including readers older than the version byte. DatePicker's own node carries its date.
  - **ABI version honesty** (BUG 8). The header said minor 0 while the library said 1; a test now
    reads the committed header (embedded via build.zig) and fails on any disagreement, including the new
    `PRISM_SEM_WIRE_VERSION`. The major-2 note no longer calls `depth` a layout change.
  - **Proving the render** (RISK 13). A recolor-only control's generated setter/bind test first asserts
    the surface's accent cells moved (`accentMask`), since its semantic read-back is current with no paint.
  - Nits: Console carries a code point split across two `append` calls onto one line; the duplicated
    `openSubmenu` comment; c-abi.md's stale "TreeView's parse is lax".
  - Sabotage proofs (rule 5), each re-run then reverted: List painting a stuck selection fails the
    generated bind test at the accent-moved check; disabling the entry-dirt fold fails both RISK 11 tests;
    TabControl stubs born dirty fail its idle test; a ContextMenu without `on_key` plus fall-through
    routing fails all three RISK 9 tests. On 01M28SJNJ's merged sem-wire work: its `streamWellFormed`
    tests now assume the two-byte header, and the Enix boot fixture (`src/test/sem_wire_fixture.zig`)
    gained the `pre_version` layout with `current` carrying the version byte, as its own procedure says.
    Gate (after merging main): `zig build test` (incl. `cabi-check`) 1670/1670, `x86_64-windows-gnu`
    cross-build clean, `dotnet test bindings/csharp/Prism.Tests` 63/63, Enix `make` clean, `make
    unit-fast` host units 7538/7542 (4 skipped) with `user/win/compositor_sem_store.zig`'s one-wire-shape-behind
    test given the same `pre_version` row (its `current` literal gains the version byte).

- **CompletionPopup and Tooltip get real semantic faces — 01M28TCAF's forest reaches open overlay
  entries, but these two controls' OWN faces were empty** (01M296F5M). `CompletionPopup` used
  `children = core.noopChildren`: an open popup projected as a bare `list` with no candidates and no
  selection. It now derives a `.listitem` stub per candidate (name = the candidate text,
  `sem_state.selected` on the cursor row) at the popup's current address on every walk, exactly as
  `ContextMenu.deriveSemFace` does — bounded to a new `MAX_SEM_ITEMS`/`SEM_NAMES_CAP` pair (the surplus
  past the bound dropped from the FACE only; the visual render is unaffected, still scrolling through
  every candidate). No row ever carries `focused`: the popup is key-transparent, so `selected` is the
  only cursor marker it needs. **Never-clamp-silently at the Repl seam**: `CompletionPopup.semFaceFits`
  mirrors `ContextMenu.semFaceFits`, and `repl.zig`'s Tab handling now calls it on the committed
  candidate list — an over-long list is discarded WHOLE (as if `on_candidates` had returned nothing)
  rather than opening a popup whose face would silently truncate while the visual list kept scrolling,
  the same rule ContextMenu's own C-ABI construction path already follows (c-abi.md §9b/Invariants).
  The file doc's `role = .listbox` claim was also wrong (prism has no such `Role` — `.listbox` is
  `core.WidgetKind`'s native-mapping tag, a different enum); fixed to `.list`.
  `Tooltip` had `role = .label, name = ""` — a shown tooltip projected as an unnamed label. **Decision:
  `name` derives from `text` at every projection walk, not author-set once at construction.** A new
  `Control.VTable.semanticName` hook (the sibling of the existing `semanticValue` hook, same "read live,
  never a stored copy to go stale" shape) lets `semantic/projection.zig`'s `open()` visitor prefer it
  over the plain `name` field; `Tooltip.semanticName` returns `self.text`. Argument: a live Tooltip is
  ONE instance a host reuses and re-texts per hovered target with no setter (`win32_tooltip.zig`'s
  `showTooltip` already "re-derives a fresh TOOLINFOW on every call (add, update-text, track-activate)"
  for exactly this reason) — an author-set `name` copied once at `init` would go stale the instant a
  host wrote a new `.text` into an existing instance, the same baked-in-value bug class 01M28T85G's
  ContextMenu fix closed for `children()`. **Rejected: a `setText` method that also writes `name`.**
  Every existing/future caller (the win32 backend, a Zig host) would have to remember to route through
  it instead of the plain field `renderFn`/`paintFn` already read live, reopening the exact
  two-sources-of-truth drift this fix exists to close — and nothing forces that discipline the way a
  vtable hook, consulted unconditionally by the one projection walk, does.
  Tests (each red against the pre-change behavior): N candidates project N `.listitem` rows with the
  right one selected and the cursor's move re-selects the right row; a `MAX_SEM_ITEMS + 10`-candidate
  list is bounded to `MAX_SEM_ITEMS` rows in the face while `candidates.len` itself is untouched; no
  popup row ever carries `focused`; the Repl's Tab refuses that same over-long list whole (popup stays
  closed, `candidates` stays empty); a Tooltip's `semanticName` tracks an in-place `.text` rewrite with
  no render pass in between, proven both as a direct hook call and end-to-end through `semanticView`.
  Gate: `zig build test` (incl. `cabi-check`) 1690/1690, `x86_64-windows-gnu` cross-build clean
  (`prism_c.dll` built).

- **ContextMenu rows get a stable automation id, so their verbs stop being withheld on the wire**
  (01M296ERP; c-abi.md §9b, Enix's semantic-ui.md §Relocation). 01M28TCAF/01M296F5M put an open ContextMenu's
  rows on the semantic face, but `ContextMenu.Item` carried no id: `deriveSemFace` built every row's stub
  with `id = ""`, so the id authoring gate (`wire_sink.zig`'s `SemanticWire.open`, unchanged) correctly
  refused every row's `invoke`/`scroll` verb (`FLAG_BAD_ID`) — an agent could SEE an open menu but could
  not act on any row in it. **The id scheme is not a new convention** — Enix's semantic-ui.md §Relocation already
  rules the act address is an author-assigned TEXT id (never positional/derived), and every other actable
  prism control already carries one, assigned once at construction (`.control.id = "run"`). ContextMenu
  cannot follow that literally because its rows are re-derived stub `Control`s at the menu's current
  address on EVERY walk (01M28T85G BUG 6), not persistent author-held controls — so `Item` gains
  `id: []const u8 = ""`, the author sets it once on the data the author DOES hold, and `deriveSemFace`
  copies it verbatim onto that walk's stub. This is what makes it stable under a rebuild that inserts a
  sibling: the id travels with the `Item` value, never recomputed from the row's flat index or label
  (an index-derived id shifts under exactly that edit; a label-derived one collides on a duplicate or
  breaks under localization — the same class of bug session-rag finding 20260728182455 names for an
  unrelated tool: an identifier derived over a population is unstable once that population changes).
  C ABI: `PrismMenuItemDesc` gains `id_ptr`/`id_len` (the same `(ptr,len)` shape every `.str` desc field
  uses) — a REAL layout break, not a `depth`-style tail-padding one (`sizeof` 24→40 on x86_64, 12→20 on
  i686), so `PRISM_ABI_MAJOR` 2→3 (minor resets to 0). The frozen ctor (`tools/frozen/contextmenu.zig.txt`)
  copies `id_ptr`/`id_len` into the arena and onto the built `Item.id` for both leaf and branch rows; the
  C# wrapper (`tools/frozen/contextmenu.ctrl.cs.txt`) gains `MenuItem.Id` (default `""`), marshaled the
  same way `Label` is.
  Tests (each red without the fix): a row authored with an id gets its verb disclosed on the wire
  (`FLAG_BAD_ID` clear, `SemWireReader` shows the verb) for both a leaf (`invoke`) and a branch
  (`scroll`); a paired negative in the SAME stream — a sibling row left with the default empty id still
  has its verb withheld, proving the fix didn't touch the gate, only fed it; and an id survives a rebuild
  that inserts a new sibling row before/after it (an index-derived id would have followed the row's OLD
  position instead).
  Gate: `zig build test` (incl. `cabi-check`) clean (0 compile/test failures; the one interim break was a
  stale hand-written `PrismMenuItemDesc` literal in `tools/gen-cabi.zig`'s own `MenuItemDesc` test-value
  template — the type has no field defaults, so it needed the same two-field addition as every other
  hand-written literal in `cabi_test.zig`), `x86_64-windows-gnu` cross-build clean (`prism_c.dll` built).
- **Mechanical rendering for `ArgKind.usize`/`.signal`/`.caps`** (01M28T65K; `c-abi.md` §12). These three
  described a FROZEN template's real ctor only (TableView's `rows_n`, RadioButton's `group`, RemotePane's
  `caps` — 01M28HAJA) and the generator refused them on a mechanical entry. `gen-cabi.zig` now derives all
  four artifacts for them (`emitZigCtor`/`emitHeaderProto`/`emitNativeMethodsDecl`/`emitCsCtorAndCreate`),
  matching the established per-kind conventions exactly (`.usize` is a bare `size_t`/`usize`/`nuint`
  scalar — one C ABI, so no width fork was needed; `.caps` mirrors `.items_track`'s flat-array-plus-count
  shape and arena-dupes into an untyped `.{ .held = copy }` literal, like remotepane.zig.txt; `.signal`
  mirrors `.child`'s handle-param shape). The real design content was `.signal`'s ctor-time subscription:
  a new `CtorArg.signal_level` (required on a mechanical entry, mirroring `Bind.level`) drives a
  `trySubscribe(&node.body.<name>.control, signal_level)` emitted right AFTER the Node reaches its stable
  arena address (the earliest point a subscription can name a permanent `&control` — mirrors
  radiobutton.zig.txt's own hand shape), with `PRISM_ERR_FULL` on a full subscriber list and an
  unsubscribe rollback if the following `tree.node_list.append` OOMs. No teardown export is ever emitted:
  this ABI has no per-control destroy (only whole-tree `prism_tree_destroy`, freeing every Node/SignalNode
  it owns in one arena together), so a ctor-time subscriber and its signal always share one tree and die
  in the same instant — the pre-construction same-tree check (BUG-1, 01M1TAHM6C's ctor-time twin) is what
  makes that atomic co-ownership hold, since smuggling in a cross-tree handle is the only way one could
  otherwise outlive the other here. RadioButton's frozen `group` still does not convert: `RadioButton.init`
  only STORES the pointer (the real, assert-based `bindGroup` subscribe is a separate call the ABI must
  never make), a genuinely different contract from `.signal`'s ctor-time-subscribe, not a rendering gap —
  left frozen and filed nowhere further (a design mismatch, not a remainder). No entry in `specs` uses
  these three kinds mechanically yet, so `cabi-check`'s byte-diff never reaches this code (confirmed: a
  fresh `zig build cabi-gen` against the current table is byte-identical to every committed artifact);
  seven new host-unit tests inside `gen-cabi.zig` itself call the four emitters directly against a
  synthetic `ControlSpec` and assert on the generated TEXT (validate-before-construct ordering, the
  same-tree check, the OOM rollback, the CapSet literal, the header/P-Invoke/wrapper param shapes) so the
  rendering has a test that can fail — verified red by temporarily breaking the CapSet field name and the
  same-tree check, then reverted. Gate: `zig build test` 22/22 steps, 1690/1690 tests (was 1683 — the 7
  new tests), `x86_64-windows-gnu` cross-build clean.
- **The native projection reconciles `tree.overlay` into owned OS surfaces — the layer is its one
  open-state source, in both directions** (01M28MT3F; `rendering-projections.md` §3a, `c-abi.md` §9b).
  Under `.native` a pushed entry used to be invisible: ContextMenu/CompletionPopup were opened by a host
  calling `Window.showContextMenu`/`showPopup`/`showCompletionPopup`/`showTooltip`, so a C ABI caller
  (which has no `Window`), an agent opening a menu by verb, and a Repl whose popup seam was wired all got
  nothing on screen — while the Repl went on routing every key to a popup nobody could see. `runNative`
  now forwards `Options.overlay` and `Window.sync` reconciles the native surface set against it, gated on
  the layer's change generation read through the window's OWN last-seen value. The `show*`/`hide*` pair is
  gone as a public API: realization is by kind (§3a item 2) — `.context_menu` → one `TrackPopupMenuEx`
  over the whole `sub_items` cascade, `.completion_list` → the non-activating LISTBOX shell, `.tooltip` →
  the tracking tooltip, everything else → an owned shell realized by the main tree's own realize rule.
  A cascade child opened above a natively-projected root is **subsumed into that root's OS object, by
  LINEAGE recorded at open** (`ContextMenu.parent_menu`), never by stack position — the shortcut that
  breaks the moment anything is pushed between a parent and its child. Keys are the one rule every
  projection shares: `Window.routeKey` offers `OverlayLayer.routeKey` first, and the surfaces that must
  not become a second key authority are created `WS_EX_NOACTIVATE` + shown `SW_SHOWNA` and answer
  `MA_NOACTIVATE` (§3a item 3). Dismissal runs through the model both ways: a model close ends the
  surface (`EndMenu` for a tracked menu), and every view close — a menu cancel or choice, `WA_INACTIVE`,
  an outside click on a non-activating surface, Escape in an activating shell — runs the control's own
  model step and then `layer.remove`s the entry. `TrackPopupMenuEx` is entered from a POSTED
  `WM_APP`-range message with the entry marked projected first, so the modal loop is never nested in the
  mutation that asked for it and a re-entrant `sync` finds it already projected (§3a item 5). Placement
  composes island cells → island px → that island HWND's screen origin from `Entry.anchor` (§3a item 6);
  the cell projections ignore the field. The OS's own view state folds back into the model (§3a item 7):
  `WM_MENUSELECT` → `ContextMenu.highlight`, `WM_INITMENUPOPUP` → the control's own `submenu` hook (the
  same open the keyboard runs), so the semantic face never shows a stale cursor or misses a cascade the
  human sees; a chosen row fires by pointing `highlight` at it and running `activate`, so native and
  keyboard are one model step. C ABI: the native window publishes its client PIXELS as
  `OverlayLayer.bounds` every sync, which is what makes `prism_contextmenu_open` work under a native run;
  `prism_c.h`'s `prism_control_rect` comment now says "the active projection's layout unit" instead of
  "(cells)". **Deleted, not kept:** `acceptCompletionAndDismiss` and `dismissPopupShell`'s re-implemented
  accept/hide, and the `pumpUntilClosed` Escape/Enter shell intercepts they needed — patches for the
  activating completion shell §3a rejects outright. **Defect fixed on the way:** a ContextMenu item whose
  label failed `toWide` was SKIPPED, shifting every later row's native position and command id relative to
  the model; it now occupies its position with an empty label, which is what lets `WM_MENUSELECT`'s
  position index address `items` directly. New host-testable module `src/backends/win32_overlay.zig` (the
  reconcile's decision half — win32.zig is `@compileError`-guarded, so nothing inside it can be asserted
  on the host), wired into `zig build test` beside `win32_theme`/`win32_coords`. Gate: `zig build test`
  (incl. `cabi-check`) 1693/1693, `x86_64-windows-gnu` cross-build clean, `zig fmt --check` clean. NOT
  verified on a real Windows session — §3a keeps its `[candidate]` tag until 01KYPBMPZ runs it there.

## 2026-09-06

- **Review-fallout #3 — the tail review's five bugs, over the C ABI** (01M1TAHM6C; c-abi.md §2, §4, §6).
  A signal could be bound across trees (`SignalNode.tree` was written and never read): destroying either
  tree left the other reading, or writing through, a freed pointer — now `PRISM_ERR_ARG` in every
  `bind_*` (template + frozen + RadioButton's ctor group) with a managed `ArgumentException` twin, and the
  preamble states the rule for signals as it did for controls. The duplicate-child fix from fallout #2 had
  covered `.children` arrays only; a duplicate inside a descriptor array (TabControl pages, Accordion
  sections) still committed element 0 and then failed — a seen-set now runs through PASS 0 across every
  child-bearing argument, so no `parented` bit is written before every handle is validated. A closable Tag
  with a non-PUBLIC cap could never be closed from the keyboard because `set_invoke_caps` rejected `.tag`
  — accepted now (TableView's `invoke_caps` is per-cell, documented as still `ERR_KIND`), with the positive
  test the landed negative lacked. Two fields bound to ONE signal then one unbound killed the other
  (`unbindOptional` dropped the single shared entry) — the unbind now checks its sibling field. And the
  fallout-#2 write-through fix had introduced its own bug: TextInput/TextArea compared against a shadow
  of what they last pushed instead of the signal's live value, so an external `prism_signal_str_set`
  followed by a `set_text` diverged forever — the real compare is OR'd back in. Also: `CheckThread` now
  folds in the disposed check (a Control member after `Dispose` throws instead of calling native with a
  dangling handle); TreeView's expand/collapse re-flatten no longer grows the tree arena per keypress
  (its own resettable scratch); `buildForest` rejects a depth sequence that leaves nodes unconsumed;
  comptime asserts pin `callbacks.len <= 1` and the hybrid-control list; the last unchecked narrowing
  cast; `prism_signal_str_get` follows the `(NULL, 0)` rule; out-of-range indices are uniformly
  `ERR_ARG`; the 4 KB eval buffer moved off every Node (`@sizeOf(Node)` 35768 → 31688); frozen C#
  templates use `Bind<Suffix>`; the vacuous BUG-C C# facts and three no-throw class-C facts assert
  something. Gate: `zig build test` 1564/1564 + cabi-check, fmt clean, `x86_64-windows-gnu` clean,
  `test.sh` 56/56, `nm` 207 == header 207, `make unit` green.

## 2026-09-05

- **The C# per-control wrappers are now GENERATED — BUG-F closed, plus the C# half of review-fallout #2**
  (01M1T2JKAH, 01M1T5HZV; c-abi.md §11, §12). The 56 files under `bindings/csharp/Prism/Generated/Controls/`
  had been hand-written under a "GENERATED" banner while three docs said the generator emitted them, so a
  `spec.zig` edit could leave every wrapper stale under a green `cabi-check`. Ruled as the doc reads:
  `gen-cabi` now derives one `.cs` per table entry (a ctor per ArgKind mirroring `emitZigCtor`'s own switch,
  a property/method per setter, `Bind<Suffix>`/`Unbind<Suffix>` per bind, an event per callback through the
  existing trampolines); the 18 frozen controls splice `tools/frozen/<name>.ctrl.cs.txt` templates (relocated
  byte-for-byte from the old hand files); four hybrids (Tag, PropertyGrid, CompletionPopup, StatusBar) get a
  generated `partial` class plus a hand-written `Controls/<Name>.Extra.cs` for their bespoke exports. The
  directory is the FIFTH `cabi-gen`/`cabi-check` artifact, diffed file-by-file — a hand edit, a missing file,
  or an extra file all fail the lint (demonstrated). Public C# renames for uniformity: `Bind`/`Unbind` →
  `Bind<Suffix>`/`Unbind<Suffix>` (Slider, ScrollBar, ProgressBar, NumericUpDown, ComboBox, TabControl,
  Stepper, Pagination); descriptor records `Run` → `RichTextRun`, `Page` → `TabPage` (= `spec.zig`'s
  `desc_name`). Also: `Control`'s base ctor runs `CheckThread`; the trampolines' `nuint → int` casts are
  `checked`; every generated ctor throws `ArgumentNullException` on a null array; Grid gets a managed
  `ArgumentException` twin of the native length check; and the five weak C# facts the review named now
  assert something (`Calendar_binds…` had zero assertions; `ScrollBar_rejects…` tested no rejection) plus a
  same-signal-rebind test, a Grid length-mismatch test (managed + native), and a second-thread ctor test.
  Gate: `test.sh` 54/54, `dotnet build -warnaserror` clean, cabi-check PASS on all five artifacts.

- **Review-fallout #2, the Zig side** (01M1T5HZV; c-abi.md §3, §4). Two core defects of the BUG-1 shape
  (a signal set from a buffer its own value already aliases, so `Signal.set`'s equality compare sees the
  new bytes on both sides and a same-length edit never notifies): `TextArea.notifyChange` now compares
  each chunk against the OLD bytes (which live in `lines[]`, separate from `sig_buf`) and notifies
  directly; `TextInput.bindOutput`, which has no separate old copy, keeps a shadow `out_prev` buffer.
  `TextInput.setText` invalidates `.measure` (width always, and multiline height, derive from content —
  `.visual` alone left a 3-line set at its 1-line size). `prism_tag_new_closable` now runs `seedBuiltins`
  like every other ctor, and a `syncTagCloseAction` keeps `Tag.close_action.{cap,handler}` in lockstep with
  the Node's slot 0 when `add_action` replaces it — the keyboard path and the agent-invoke path used to
  cap-check against DIFFERENT caps. The `prism_signal_str_new` OOM `errdefer` gained the failing-reachable
  test it lacked (a two-tier allocator: real arena, `FailingAllocator` on the general allocator). Ruled and
  applied: an empty `get_*` result is `(NULL, 0)` (TextInput/TextArea now match Console/Repl; the header
  conventions block says so). `gen-cabi` emits `<name>_ptr/<name>_len` for a ctor with two `str` args
  (no current control has one — byte-identical artifacts). Gate: `zig build test` 1539/1539 + cabi-check,
  fmt clean, `x86_64-windows-gnu` clean, `test.sh` 50/50, `nm` 207 == header 207.

- **The last class-C controls + review-fallout #2 over the C ABI** (01M1SZMYSK, 01M1T2JKAH BUG-A..E;
  c-abi.md §12). Accordion, TreeView (a flattened pre-order + depth descriptor rebuilt into the real
  recursive tree in the arena), List and TableView (allocator at init, `!` mapped to a status), Breadcrumb
  and ContextMenu (top level; per-item actions through a `{node, index}` ctx record) land; so do the small
  omissions — `CompletionPopup.on_accept`, `StatusBar.initWidths`, `PropertyGrid.selected`/`on_commit`,
  `Repl.on_eval`. Three new callback shapes: `prism_index_fn` (item index), `prism_index_str_fn` (index +
  text), and `prism_eval_fn` — the ONE callback that returns data, through a tree-owned scratch buffer.
  Coverage: **56 controls / 207 exports**, ABI minor → 5. Two pre-existing core defects of the same class
  surfaced when two controls shared one tree: `Accordion.init`'s `_accordion` back-pointer and
  `ContextMenu.buildSemNodes`'s semantic-stub backing were both built against `init()`'s LOCAL address (a
  dangling self-pointer once the value is moved) — the ContextMenu one was a reproducible segfault; both
  fixed. Review-fallout #2 (Opus, over the generator + the four control waves) folded in: a Grid whose
  `placement` length differs from `children`, or with more than `MAX_GRID_TRACKS` tracks, used to PANIC at
  the next layout — now `PRISM_ERR_ARG` at the ctor via a new `CtorArg.parallel_to` length check and an
  exported `PRISM_MAX_GRID_TRACKS`; re-binding the SAME signal killed the binding in every `bind_*`
  (`trySubscribe` is idempotent, so the following unsubscribe removed the only entry) — fixed in the
  template + the frozen TextBlock, with a re-bind test; `copyStrArray` panicked on a NULL element it
  documented as "empty string"; a multi-child ctor that failed part-way left earlier children parented
  forever — `emitZigCtor` now validates every child of every arg before mutating anything;
  `parentChildren` rejects the same handle twice; `emitZigBind`'s unbind-dispatch list is asserted at
  generate time. Filed, not built: TableView cell buttons, ContextMenu submenus, Repl's completion popup
  (all need an `OverlayLayer` C surface); the remaining RISK/NIT items (01M1T5HZV); BUG-F, the C# per-control
  emitter (the wrappers are hand-written under a "generated" banner and outside the drift lint — ruled to
  be emitted). Gate: `zig build test` 1534/1534 + cabi-check, `zig fmt --check` clean, `x86_64-windows-gnu`
  clean, `test.sh` 50/50, `nm` 207 == header 207.

- **Classes C, B, and D over the C ABI — descriptor arrays, the fixed-buffer text controls, and the four
  hand adapters** (01M1ST0DX, 01M1ST0DP, 01M1ST0E4; c-abi.md §12). Two lanes in parallel, disjoint by
  region, merged and regenerated at integration. *Class C* adds three `ArgKind`s to the table:
  `items_str` (`(ptrs, lens, n)` → an arena-copied `[]const []const u8`), `items_struct` (a generated POD
  mirror per descriptor — Zig `extern struct`, C `typedef struct`, C# `[StructLayout(Sequential)]` — converted
  field-by-field into the control's real descriptor type), and `items_track` (Grid's tagged-union `Track` as
  `{kind, v}`). Landed: ComboBox, CompletionPopup, StatusBar, PropertyGrid, RichText, TabControl (pages as
  ONE `{title, child}` array), and **Grid** — a hand test builds `examples/app_tree.zig`'s grid through the
  generated C ctors and asserts row-for-row equality with the Zig-built one, and the C# suite replays it
  against that dump. Found + fixed a real library defect on the way: `ComboBox.selectedIndex` never clamped
  a bound index signal, so an out-of-range signal value indexed past `items` (the generated bind test hit
  it first run). *Class B* (TextInput, TextArea, Console, Repl at their barrel-default instantiations) and
  *class D* (RadioButton with its group `u32` signal taken at construction, `Tag.initClosable` as
  `prism_tag_new_closable`, RemotePane with a tree-owned cap-set, ScrollViewer) land as hand adapters
  through the frozen-template path slice 1 established, plus a new `prism_str_fn(control, ptr, len, user)`
  callback for str-valued hooks. Boundary rulings the source forced: `TextInput.setText` clamps silently but
  the ABI returns `PRISM_ERR_ARG` over the 256-byte cap; RadioButton's own `bindGroup` calls the assert-based
  `subscribe` (a panic across the FFI on a full signal), so the ctor uses `trySubscribe`; Tag's close action
  bypasses the generic action table, so the callback is wired into both paths; and `Tree.deinit` never
  freed a ScrollViewer's scratch Surface — a genuine leak, fixed. Task-body hypotheses corrected against
  source: Console has no output signal, TextArea's `on_change` carries no value, ScrollViewer's init is
  infallible. Coverage: **51 controls / 178 exports** (from 36 / 116), ABI minor → 4. Remainder filed as
  01M1SZMYSK: Accordion + TreeView (mutable retained copies, recursive flatten), List + TableView (allocator
  at init), Breadcrumb / TableView columns / ContextMenu (per-item actions), `CompletionPopup.on_accept`
  (a `(ctx, []const u8)` hook with no `*Control` — needs its own shape), `StatusBar.initWidths`,
  `PropertyGrid.on_commit`, `Repl.on_eval` (returns data). Gate: `zig build test` 1514/1514 + cabi-check,
  `zig fmt --check` clean, `x86_64-windows-gnu` clean, `test.sh` 39/39, `nm` 178 == header 178.

- **The one-table generator + the full class-A control set over the C ABI** (01M1SKSW98, 01M1ST0DE,
  01M1ST89S, review fallout 01M1SQ5S3; c-abi.md §12). `src/cabi/spec.zig` is the ONE table — a
  `ControlSpec` per control (Type, ctor args, setters, binds, callbacks) — and `tools/gen-cabi.zig`
  walks it, validating every entry against the real control type at comptime (`@hasField`/`@hasDecl`:
  a spec naming a field the control lacks is a compile error in the generator, never a runtime
  surprise), and emits FOUR artifacts: `src/cabi/generated.zig` (the per-control exports; the five
  slice-1 controls regenerate symbol-for-symbol from frozen templates), `include/prism_c.h` (the whole
  header — no longer hand-edited), `bindings/csharp/Prism/Generated/*.cs` (NativeMethods partial + one
  wrapper per control), and `src/cabi/generated_test.zig` (mechanical per-control tests: ctor, wrong-kind
  handle, every setter round-trip observed through `row_text`, every bind repaints on a signal set,
  every callback fires). `zig build cabi-gen` regenerates; `zig build cabi-check` (in `zig build test`)
  fails on a byte of drift — the same shape as `scenarios/generated.mk`. Emitted Zig is rendered through
  `std.zig.Ast`, so it is `zig fmt`-canonical by construction. Coverage: 36 controls / 116 exports (from
  5 / 50) — all class-A plus TimePicker and ColorPicker via two new callback shapes (`u8_u8`, `u8_enum`).
  Class B (fixed-buffer text controls), C (descriptor-array controls), and D (four hand adapters) are
  filed (01M1ST0DP / 01M1ST0DX / 01M1ST0E4). ABI minor → 2.

  *Review fallout folded in* (Opus batch review of slice 1, 6 BUG / 10 RISK): `prism_signal_str_set`
  read the buffer it had just freed; `prism_tree_set_focus` during `run` freed the loop's live
  `FocusRing.items` (now ONE ring shared by `prism_tree_key` and the run loop; `set_focus` is
  `PRISM_ERR_STATE` while running); `bind_*`/`unbind_*` never invalidated (a bind after layout rendered
  stale); `run` mapped `error.Unsupported` to `PRISM_ERR_IO`; a `set_<field>` on a bound field was
  silently shadowed (now `PRISM_ERR_STATE`); `row_text` NULL-buf panic; str_new OOM leak; C# trampolines'
  catch body could itself throw; `RethrowIfParked` ordering; `Dispose` thread check; managed action slot
  leaked on a failed native register. Plus one core defect the review's NIT exposed: `FocusRing.handleKey`
  claimed Tab consumed on an EMPTY ring (`src/input/focus.zig`, fixed + tested).

  *Integration defects caught at merge, all fixed:* the generator split had DROPPED the 20 Zig-side cabi
  tests (the suite total fell only 1380 → 1362 because 8 C# tests were added — a green run hiding a
  coverage loss; restored in `src/cabi/cabi_test.zig` + a test per review fix, with two hand revert-checks
  confirming each can fail); the two wave-3 lanes composed into the predicted shared-enum break (new
  `CbKind` members vs the new test emitter's exhaustive switches); the generated files were not
  fmt-clean (failing `fmt-guard` and, transitively, prove-teeth's kernel-build arm); and NumericUpDown's
  default `decimals = 0` rendered the emitted 0.5 → 0.9 round trip as "1" both times (the emitter now
  writes the range floor for range-bearing ctors). Gate: `zig build test` 1469/1469 + cabi-check PASS,
  `zig fmt --check` clean, `x86_64-windows-gnu` clean, `test.sh` 26/26, `nm` 116 == header 116, and the
  Windows native run re-verified on the 116-export build (`win-validate.sh`).

- **The C ABI + C# bindings, slice 1** (arc 01M1SKR9W; 01M1SKSVKB5 Zig, 01M1SKSVT8 C#, 01M1SKSW1W
  red-team; `c-abi.md`, contract `include/prism_c.h`). prism programs can now be authored from C#
  over a shared library built from this tree: `src/cabi/cabi.zig` (the `prism_c` module →
  `libprism_c.so` / `prism_c.dll`, the `cabi` build step) exports 50 functions — TextBlock, Button,
  Checkbox, StackPanel, Border; str/u8/u32/f32 signals (the set every `bindX` in `controls/` actually
  uses, per the red-team census); the headless seam (`layout` / `frame` / `row_text` / `set_focus` /
  `key` / `control_invoke` / `semantic`) that lets a foreign test suite drive a tree with no TTY; and
  `prism_tree_run` over the new `run_app.runRoot` (terminal + native), with `prism_tree_request_quit`.
  Handles are kind-tagged C-layer node records (a wrong-typed handle is `PRISM_ERR_KIND`, not UB),
  tree-owned with no per-control free; strings cross as `(ptr,len)` UTF-8, staged on set so
  `set_text(c, get_text(c))` aliasing is safe; every export returns a status, nothing panics across the
  boundary. `bindings/csharp/` is the C# object model over it (`LibraryImport` interop, `PrismTree`,
  per-control wrappers, typed signals, exception parking in the `UnmanagedCallersOnly` trampolines, a
  creating-thread check) + xunit + a sample; `test.sh` builds the .so and runs the suite against it.
  Backend-layer changes the ABI needed: `runApp` split into `buildTree` + `pub fn runRoot`;
  `terminal.RunOptions` / `run_app.Options` gained `quit_requested`; `SubscriberList.trySubscribe`
  (the 17th bind returns `PRISM_ERR_FULL` instead of tripping the internal assert). The contract was
  red-teamed once before either side hardened (11 BUGs, all folded in at 9846dd75 — frame must
  re-measure, the borrow rule for bound text, invoke_caps, built-in action seeding, destroy-during-run,
  versioned options struct). Gate: `zig build test` 1380/1380 (20 new cabi tests + 2 subscriber-list),
  `-Dtarget=x86_64-windows-gnu` clean, `dotnet test` 14/14 against the .so. The Windows native-mode run
  (the doc's promotion trigger) landed the same day — next entry; the one-table generator for the
  remaining control set is the in-flight follow-on (01M1SKSW98).
- **C# bindings: native-USER32 mode verified on real Windows via WSL interop** (01M1SKSWG8, arc
  01M1SKR9W). Slice 1 was Linux-only proven (host suite, the `x86_64-windows-gnu` cross-build linking,
  and the xunit suite 14/14 against `libprism_c.so`); `c-abi.md`'s promotion trigger — the same
  managed code opening a native window on Windows — had never run. Cross-built `prism_c.dll` (`zig
  build cabi -Dtarget=x86_64-windows-gnu`); its export table carries exactly the 50 `prism_*` symbols
  in `include/prism_c.h` (verified via `objdump -p`'s PE export directory). Added
  `Prism.Sample`/`Program.cs` flags: `--exit-after-ticks <n>` (counts `OnTick` firings, which fire on
  the run thread per c-abi.md §8, and calls `RequestQuit` on the n-th — the only sound way to end a run
  programmatically, since `RequestQuit` cannot be called off the run thread) and `--print-rows`
  (`Layout(60,12)` + `Text()` to stdout before `Run`, proving the headless seam independent of run
  mode). Published self-contained win-x64 and ran the exe directly from WSL bash (finding
  2026-07-16): `--mode native --exit-after-ticks 20 --print-rows` opened a real USER32 window, pumped
  20 ticks through the ABI, and closed via `RequestQuit`, exit 0 — this is the trigger. Also ran
  `--mode terminal --exit-after-ticks 5` on Linux under a `script`-allocated pty (no TTY in the driving
  shell), exit 0. Windows terminal (console) mode was attempted but not reachable this session: run
  directly it hits `PRISM_ERR_IO` (no console attached over bare WSL interop), and the harness's own
  worktree-isolation guard refuses `cmd.exe` outright; native mode is what the promotion trigger names,
  so `c-abi.md`'s status flips `[candidate]` → `[active]`. `bindings/csharp/win-validate.sh`
  scripts steps 1-3 end to end for later re-verification.

## 2026-08-25

- **`TabControl`: one page-rect source for arrange + paint** (01M0XH5MX; `controls/tab_control.zig`).
  `arrangeFn` and `paintFn` used to compute the page rect two different ways: arrange subtracted
  `frame_pad` from the page height, paint didn't; paint also re-derived `strip_h` from painter
  metrics instead of reading the stored `self.strip_h` set at measure. Both now call one `pageRect`
  helper. `measureFn`'s `self.strip_h` formula changed to match what `paintFn` needed (`line_height +
  control_pad` in a pixel projection, `line_height` alone in the cell one) so the stored value is the
  single source both paths read — nothing re-derives it independently anymore.

  *frame_pad decision.* `frame_pad` reserves room for a native tab frame's OWN border/chrome OUTSIDE
  prism's own draw output (its doc comment: content must not lap that frame's edge) — not a margin
  prism's own page panel should paint into. So the panel `paintFn` fills + bevels is exactly the page
  CONTENT's rect (frame_pad subtracted, matching arrange), not the full area below the strip; the
  `frame_pad` band along the control's true bottom/right edge is left for that external chrome, in
  both paths alike.

  Test: a non-trivial-`frame_pad` fixture (forced via `ctx.unit_h > 1`) asserting the painted
  page-panel's bottom bevel edge lands exactly at the arranged page rect's last row, with a paired
  check that one row further (the `frame_pad` band, the true control edge) stays unpainted. Revert-
  proofed by hand: restoring `paintFn`'s old `.h = rect.h - strip_h` (re-derived, no `frame_pad`) form
  turned the test red (`ps.get(5, 46) != 0` failed — the panel no longer stopped where content did);
  restoring the fix turned it green again (1358/1358 host tests).

  *Follow-up re-verify (01M0XRV3H), same day.* `self.strip_h` has a THIRD reader beyond
  `arrangeFn`/`paintFn`: `tabAt` (the strip hit-test). Before this fix, `strip_h` stayed bare
  `line_height` even in a pixel projection while `paintFn` already drew `line_height + control_pad` —
  so `tabAt` missed the bottom `control_pad` px of every painted tab (dead to clicks); this fix closed
  that silently, alongside the frame_pad unification. Also confirmed: `win32.zig`'s `realizeTabPages`
  reads `tc.strip_h`/`tc.frame_pad` too, so non-selected native tab pages there shift by `control_pad`
  (4px) from this change — `frame_pad` reaches ONLY win32 (its `layoutPx` is the one context with
  `unit_h > 1`; Enix's own `layoutContextNative` hardcodes `unit_h = 1`, so the arrange/paint
  `frame_pad` divergence this task fixed was never reachable in Enix production, only in host tests
  that manually forced `unit_h > 1`). Ruled: `line_height + control_pad` stays the win32 formula
  as-is — it matches this backend's established chrome-approximation architecture (every native-look
  control sizes from static Win9x-literal `PixelMetrics`, never a live query), so a `TCM_ADJUSTRECT`
  read for `TabControl` alone would be the one inconsistent control, not an improvement. Added a
  `tabAt` pixel-context hit-test regression (control_pad genuinely non-zero) and documented the
  measure-height reach at both `tab_control.zig`'s `measureFn` and `win32.zig`'s `realizeTabPages`.
  Revert-proofed the same way (1359/1359 green; both new and pre-existing regression tests turn red
  under the same sabotage).

- **`TextArea` paged-up log anchor STAYS PUT under arrivals** (01M00N960; `controls/text_area.zig`).
  The scrollback anchor moved from an offset-from-the-TAIL to a LINE IDENTITY: `anchor_seq` names the
  monotonic sequence number of the first visible line (`null` = pinned to the tail), and both software
  faces resolve it through one shared `firstVisible`, so the cell and pixel projections can no longer
  disagree about what "paged up" means. `pageUp`/`pageDown` keep their signatures — hosts are
  unchanged — and `pageDown` reaching the tail re-pins to follow-tail exactly as before.

  *Why.* v1 stored lines-from-the-tail because that is trivially eviction-stable, and accepted a
  documented cost: every arriving line slid a paged-up reader's window by one, so text someone was
  mid-way through reading crawled upward under them. Measured on the 1000HA (2026-08-14, commlink's
  log under a live peer) and ruled (Scott, 2026-08-25): an arrival must not move what a paged-up
  reader is looking at — the behavior every shipped pager has. What v1 actually ruled out was a raw
  line INDEX, which does slide as the ring shifts; a monotonic SEQUENCE does not, because it names
  the line rather than its position. `firstVisible` clamps a seq whose line has since been evicted to
  the oldest line still held, so the anchor can never dangle.

  Tests (both directions): a paged-up view whose first visible line is unchanged across four
  arrivals, paired with PgDn-to-tail re-pinning so "stays put" cannot be satisfied by never moving at
  all; the eviction clamp; and a face-agreement test pinning cell and pixel to the same resolver
  across pinned / paged / clamped / viewport-taller-than-the-log states.

- **`WindowLeaf` identity field renamed `epoch` → `incarnation`** (01M0VEQCX; `controls/window_leaf.zig`).
  The field, `init`/`rebind`/`isStale`/`matches` params, and every doc comment now name the token the
  leaf actually needs: the winpool ALLOC-ONLY slot-reuse generation (resize-INVARIANT), not the
  resize-sensitive pixel-stride `epoch` its comments had named since birth (2026-07-01) — a died-and-
  reused slot must invalidate a bound leaf, but a mere RESIZE of the SAME window must not (the leaf's
  pane and backing identity are unchanged). The behavior these tests pin was already correct (this
  file's own consumer, `prism.WindowLeaf`, was never fed a resize-bumped token), but the doc/code split
  was real: the field's comment claimed the epoch contract while the type's actual Enix-side caller
  needed — and, after this task's Enix-side half, now gets — the incarnation one. Both-direction tests
  renamed to match (`isStale`/`rebind`/`fromControl` cases); no behavioral change to this library. The
  Enix-side adoption (threading `WinInfo.incarnation` through `compositor.zig`'s `onWindows` seam into
  `PrismTiling`, replacing the `WinInfo.epoch` it had been feeding) is recorded in Enix's `CHANGELOG.md`.
  Gate: `zig build test` green + the x86_64-windows-gnu cross-build.

## 2026-08-20

- **TableView: sort-vs-focus coherence** — `clickHeader` now recomputes item state after
  `rebuildPerm()` (the only perm-mutation site that skipped it; pre-relocation `renderFn` had
  self-healed the stale cell cursor every frame, so the 01M0DSSXS render-independence fix exposed
  the gap), and `refreshItemState`'s row-level `selected` bit maps through `sortedRow()` like the
  cell-focus bit already did — under an active sort both cues now name the same data row the
  cursor sits on. Two probe-verified host tests (each reverted fix fails exactly its own test);
  `focus-model.md`'s "cursor-move is the ONLY edge" sentence corrected (a sort changes which cell
  the same cursor names). Gate: `zig build test` 1340/1340 + the x86_64-windows-gnu cross-build.

## prism — the `.visual`/`.measure`/`.arrange` bubble's short-circuit was unsound; walk unconditionally instead (2026-08-19)
Opus review findings 1 and 8 against the two entries below (no tracker id filed — an in-flight review
fix, not a scheduled task). **Finding 1 (bug):** the `.visual` short-circuit's debug assert (added by
the entry two below) fires on the FIRST click of any win32 app. `win32.zig`'s `realize()` creates a
`WidgetEntry` — and so ever clears `needs_render` — only for a control with a non-null `vtable.widget`;
a layout-only panel (StackPanel: no native mapping) is never realized, so its `needs_render` stays at
the field default (`true`) forever, while a realized ancestor further up the SAME spine (GroupBox:
native `.group` mapping) DOES get cleared by `present()`. A tree shaped GroupBox → StackPanel →
RadioButton is therefore already in a violating state (a clean ancestor above a dirty one) the instant
`present()` returns, with no invalidate involved at all. The short-circuit then stopped at StackPanel
(read dirty) and left GroupBox wrongly clean — panicking the assert on the very first click (Debug/
ReleaseSafe), or silently dropping the GroupBox repaint where the assert doesn't run (ReleaseFast).
`.measure`/`.arrange` had the same class of bug one level worse: their break condition checked
`needs_measure`/`needs_arrange`, flags `win32.zig` never clears anywhere, so they read `true` forever
and the walk broke at the very FIRST parent on every single `.measure`/`.arrange` invalidate, never
propagating `needs_render` past one level. This falsifies the closing claim of the entry two below
(corrected in place there) that win32.zig's clears "can't violate [the invariant] on their own" — that
review checked only that each individual write was a clear, never the unevenness of which nodes get
cleared AT ALL.

Fix: walk unconditionally to the root on all three invalidation levels instead of relying on the
short-circuit's invariant to hold. Tree depth is small (~10), so the extra writes past the first dirty
ancestor are nil cost. This supersedes the entry two below entirely — its `std.debug.assert`, the
`ancestorsRenderDirty` helper, its `INVARIANT:` doc comment, and its two dedicated tests are all
removed (**Finding 8**, the helper's unbounded walk on a parent cycle, is moot with the helper gone).
Reworked the "stops at the first already-dirty ancestor" test into one that pins the actual fix: a
GroupBox(cleared)/StackPanel(never cleared)/RadioButton(cleared) shaped spine, where the walk must now
reach and dirty the clean grandparent instead of stopping at the already-dirty middle node. Added the
analogous `.measure` pin (the same partially-dirty-spine shape, one level down). `zig build test`, the
`x86_64-windows-gnu` cross-build, and root `zig build -Dtest=true` (prism is vendored into user
programs) all green.

## prism — PgUp/PgDn routes by FOCUS first, not the first follow-tail textarea (2026-08-19)
Tracker 01KZZK04P (partial — left open, see below). `Window.pumpUntilClosed`'s PgUp/PgDn intercept
previously called `firstFollowTailTextarea()` unconditionally whenever ANY follow-tail textarea
existed anywhere in the tree — a genuine live defect beyond the documented "one log per window" v1
scope: a second textarea (or even an unrelated control) with focus went inert on PgUp/PgDn, its
keys silently hijacked to a log elsewhere in the window that didn't have focus.

Fixed the unambiguous half: the intercept now checks `msg.hwnd` (the focused HWND receiving the
WM_KEYDOWN) via `widgetByHwnd` first — if it's itself a realized `.textarea` (a follow-tail log OR a
plain editor), `EM_SCROLL` targets it directly, never a sibling. Only when focus is on neither (the
chat's prompt EDIT, a button, …) does it fall back to `firstFollowTailTextarea()`, unchanged — the
one-log consumer shape (commlink)'s existing behavior.

**Left open**: the fallback's first-match choice among TWO OR MORE *unfocused* follow-tail
textareas is still a placeholder — no proximity tie-break metric (geometric rect distance? z-order?
registration order?) has a consumer to validate it against, and this codebase has no existing
screen-distance convention to borrow (`hit_test.zig`'s "nearest" means nearest tree ANCESTOR, not
screen distance). Per the task's own pick-up trigger, this resolves when a real second-textarea
(both unfocused) consumer exists.

No test coverage is possible for either half: `win32.zig` is Windows-only
(`@compileError`-guarded off non-Windows targets), so `zig build test` never compiles it on a Linux
host — only the `x86_64-windows-gnu` cross-build exercises it, and that's compile-only (no Windows
runtime here to run `pumpUntilClosed`'s message loop against). Both gates green at landing;
real-world Windows-visual verification is separate/later, per every other `win32.zig` change here.

## prism — `.visual` invalidate bubbles up the parent spine (2026-08-19)
Tracker 01KZZ6HWJ (known gap: signal-driven dirt inside a `children()`-hiding composite never
repaints). `Control.invalidate(.visual)` only set `self.needs_render` — unlike `.measure`/`.arrange`,
which already cascade up the `parent` spine. A composite that deliberately hides its internals from
`children()` (Repl's embedded Console — "not a separate tree node") has no downward path from its
root to a dirtied child, so win32.zig's owner-draw `subtreeNeedsRender` walk (gated on `children()`)
can't see a child-local `.visual` mark that isn't also routed through a parent wrapper method.

Fix: `.visual` now bubbles up the SAME parent spine `.measure`/`.arrange` already use (stopping at
the first already-render-dirty ancestor). `Repl.measureFn` wires `console.control.parent` to the live
`c` pointer it receives (not at `init`, which only holds a stack-temporary before the caller's copy
settles at its final address) — mirroring the base walk's own "wired during the walk" convention,
since the generic child-wiring loop in `Control.measure`/`arrange` never reaches a `children()`-hidden
child.

No live consumer hit the originally-described gap (commlink moved to standard controls; Console has
no `Signal` bindings of its own), but the fix also retroactively closes a real, currently-live shape
in Repl itself: typing an ordinary character delegates straight to Console's `onKey` and invalidates
only `console.control` — before this fix that dirt was invisible to the outer Repl's
`subtreeNeedsRender` walk until Enter (or another Repl-wrapped mutation) happened to also dirty the
root. win32.zig's `routeKey` already patches the keyboard-focused-entry case as a backstop (found live
in the commlink win GUI, 2026-08-14); this fix makes that patch redundant for Repl specifically but
leaves it in place as defense-in-depth for every other owner-draw composite.

Tests: `core/control.zig` locks the general `.visual` bubbling contract (propagates to the parent,
stops at the first already-dirty ancestor, leaves a clean sibling untouched — mirroring the existing
`.measure`/`.arrange` convergence tests). `controls/repl.zig` adds two tests: a directly-invalidated
`console.control` bubbling to the outer Repl (the described Signal-dirt shape), and the live
typed-character case. `zig build test` and the `x86_64-windows-gnu` cross-build both green.

## prism — `.visual` bubble's short-circuit invariant: doc + debug assert + a test that can fail (2026-08-19)
Tracker 01M0DSSY7 (Opus review D S9 on the commit above). The `.visual` bubble stops at the first
already-render-dirty ancestor — sound only if `needs_render(x) ⇒ needs_render(parent(x))` holds
transitively to the root, so that finding one dirty ancestor means the whole rest of the spine above
it is already dirty too. That invariant was never named or checked, and the commit's own "stops at the
first already-dirty ancestor" test *constructed* a violating spine (root dirty, grandparent clean) and
then asserted the lossy consequence — grandparent staying clean — as if it were the correct outcome,
rather than asserting the construction itself is illegal.

Fix: added an `INVARIANT:` doc comment on the bubble path in `Control.invalidate`'s `.visual` case,
plus a `std.debug.assert` at the exact short-circuit point, checked via a new `ancestorsRenderDirty`
helper (walks from the stopping ancestor's parent to the root, false at the first clean node).
Reworked the "stops at the first already-dirty ancestor" test to construct an invariant-respecting
spine (both root and grandparent already dirty) instead of the violating one. Added two direct tests
of `ancestorsRenderDirty` — true on an intact spine, false on the exact "root dirty, grandparent
clean" shape the old test used to enshrine — so the checker is proven able to fail, not just proven to
compile (Enix's debugging.md's diagnostic-integrity rule). win32.zig's direct per-entry `needs_render`
writes were reviewed against the invariant and are all clears (`= false`); **that review was
incomplete — corrected by the entry above this one**, which found the invariant DOES break: `realize()`
clears `needs_render` only on nodes it gives a `WidgetEntry` (a non-null `vtable.widget`), so a
layout-only panel's clear never happens at all while a realized ANCESTOR's clear does — a clear on an
ancestor while an unrealized descendant stays dirty forever IS a violation, live in every win32 tree
from the instant `present()` returns. `zig build test` and the `x86_64-windows-gnu`
cross-build both green; root `zig build -Dtest=true` (prism is vendored into user programs) also green.

## prism — the visual focus gate's own paired test (2026-08-15)
Tracker 01KZTV1BY, closing the residual the 2026-08-13 entry above named ("no dedicated visual pair
yet"). `Surface.host_focused`/`PixelSurface.host_focused` and every focus-cue ink site reading the
conjunction (`c.focused and s.host_focused` / `painter.ps.host_focused`) were already landed on `main`
as part of that entry — verified at HEAD, not rebuilt. What was missing was the visual consumption
point's OWN paired test (`focus-model.md` §"Test obligation" called this out explicitly as still
open), so a revert of one ink site's `and s.host_focused` compiled clean and was caught by nothing.

Two new paired tests in `src/controls/button.zig`, one per consumption point, both against the SAME
focused `Button` tree rendered/painted into instances differing ONLY in `host_focused`:
- **Cell (`Surface`)**: the label cell's color at `host_focused=true` vs `host_focused=false` — POSITIVE
  (they differ: `host_focused` genuinely gates the ink) and NEGATIVE (the `host_focused=false` cell is
  not merely different, it's byte-identical to a THIRD, distinct `Button` instance whose `control.focused`
  was never set at all — the cue is genuinely absent, not just recolored).
- **Pixel (`PixelSurface`)**: same shape over the native `paintFn`'s focus ring, comparing whole
  `pixels` buffers (`expectEqualSlices`) rather than scanning for one ring pixel, so a ring that merely
  moved or recolored would still fail the match.
Revert-proof, empirically confirmed at landing (not merely reasoned): deleting `and s.host_focused` from
`renderFn`'s `col` expression fails the cell test; deleting `and painter.ps.host_focused` from `paintFn`'s
focus-ring gate fails the pixel test with a 49th-index buffer mismatch. Both reverted after confirming.
1332/1332 host tests and the `x86_64-windows-gnu` cross-build green on the restored tree.

`focus-model.md`'s "Test obligation" section and its opening `[built]` line updated to record this
pair as landed — the visual half's dedicated test is no longer a named gap.

## prism — log scrollback-paging + the terminal host-key seam (2026-08-14)
Tracker 01KZZ6HWB (Scott's ruling: PgUp/PgDn paging yes; input history no — chat, not shell).
- **TextArea paging (log stance)**: `page_offset` — lines paged UP from the TAIL (offset-from-tail
  on purpose: stable under `appendLine`'s drop-oldest eviction; the documented v1 cost is a paged
  reader's window sliding one line per arrival) — consumed by BOTH software faces (cell render +
  pixel paint, same clamped math); `pageUp()/pageDown()` stride by the last-seen viewport height
  and re-pin at the bottom (offset 0 → follow_tail resumes). The win32 native EDIT owns its own
  scroll state instead: the backend EM_SCROLLs it directly on VK_PRIOR/VK_NEXT (first follow-tail
  textarea — the one-log consumer shape), and the sync arm's scroll-to-end now GATES on
  was-already-at-bottom (GetScrollInfo before the text push) so a paged-up reader is never yanked
  down by an arriving message — the standard chat-log contract, all faces.
- **enix_term**: `Key.pgup/pgdn` (0xF00C/0xF00D — prism-internal sentinels; wire/display.zig's
  WIN_SEM lockstep hasn't adopted pgup and is that surface's to extend) + the Decoder's
  `~`-family parse by parameter VALUE (`ESC[5~`/`6~`; `ESC[15~` — F5 — must never read as PgUp,
  and a `;`-modifier form is swallowed whole; unit-tested both ways).
- **terminal.zig `RunOptions.on_key`** — a host-first key hook tried before the loop's default
  routing on both the ground and VT-sequence paths. commlink's TUI face uses it for PgUp/PgDn (the
  log is outside the focus ring — no default path could reach it) AND to send Left/Right to the
  focused input's caret instead of the arrows→focus-move default (arrows-edit, the chat ruling).
  Null = historical behavior, other consumers untouched.
Gate: host tests + the windows-gnu cross-build, green (+ Enix -Dtest compile / zig build unit).

## prism — the native status bar is window chrome: the dead-band fix (2026-08-14)
Scott's win32 commlink eyeball (the 01KZZ6HW4 check): no overlap — the opposite, a ~2-row dead
band between the prompt row and the bar. Root cause, measured via `--layout-debug` rect dumps: the
dock reserved a `nativeControlH` bottom slot for the StatusBar control, but `msctls_statusbar32`
(CCS_BOTTOM) IGNORES its assigned rect and auto-docks at the true client bottom — so the reserved
slot was pure dead space and the bar drew over the Border's bottom margin below it. Fix, the
standard win32 shape: `LayoutContext.statusbar_is_chrome` (set ONLY by the win32 backend — the
software-pixel projections carry PixelMetrics but draw their bar in-tree and leave it false),
`StatusBar.measure` collapses its slot to 0 under it, and `layoutTree` lays the tree out in
client-minus-live-bar-height (`GetWindowRect` on the bar HWND — DPI-true; `present` runs one
correcting relayout after the first `realize` since the pre-realize pass has no HWND to measure).
Verified by before/after rect dumps (656x473 → layout area 656x453 with the OS bar at 453..473,
prompt row directly above at the Border's symmetric inset) + the both-directions measure unit test.
Gate: host tests + the windows-gnu cross-build, green.

## prism — the prompt-line + log contracts: TextInput `on_submit`/native Enter readback, TextArea log stance (2026-08-14)
Tracker 01KZYVNDZ + 01KZYVNE8 (the commlink standard-controls rework — Scott's ruling after the
custom-console shape burned two live sessions). Three pieces:
- **TextInput `on_submit`** — single-line Enter fires the hook with the current text and is
  CONSUMED (unset: passes through, the historical behavior; multiline: still inserts `\n`). The
  win32 native face honors the SAME hook with no new plumbing: `pumpUntilClosed` intercepts
  VK_RETURN on a focused `.edit` HWND, reads the native text back into the model through the new
  `Control.set_text` instance hook (`GetWindowTextW` → UTF-8 → `TextInput.setText`; the backend's
  text push was one-way model→HWND before this), then synthesizes `'\r'` through the control's own
  `on_key` — the cell face's exact submit path. A consumed submit syncs immediately (the handler
  typically `setText("")`s, and the push clears the EDIT).
- **TextArea as a LOG** — `appendLine` (fills the initial empty line, grows, drops the OLDEST at
  `max_lines` by shifting; truncates at `line_cap`) + two stance flags surfaced through
  `NativeWidget`: `follow_tail` (cell render windows onto the LAST rows that fit — the cell face
  had NO viewport at all, a log taller than its rect rendered from the top; native: EM_SETSEL end +
  EM_SCROLLCARET after every text push and at realize) and `read_only` (native EM_SETREADONLY at
  realize; the cell-face equivalent is the host not focusing the log). The `.textarea` sync push
  also moved to a 16K-unit module scratch — the old 512-unit stack buffer made `toWide` FAIL
  (error, not truncate) once a log grew, silently vanishing the push.
- Host tests: submit consume/pass-through/multiline, `set_text` injection, appendLine
  fill/grow/drop/truncate, follow_tail tail-window vs top-anchored default.
Gate: host `zig build test` + the win-gnu cross-build, green. First consumer: commlink (all
faces); the Enix `-w` face metal-verified same day (live prompt echo + Enter→log on the panel).
FOLLOW-UP same day (Scott's live report — the Enix log didn't scroll): `follow_tail` had been
wired into the CELL render only, but the Enix `-w` window presents through the windowed-PIXEL
path, whose `paintFn` line loop was top-anchored — and only the cell face had a test, so the gap
shipped invisibly (the win32 native EDIT masked it there). `paintFn` now tail-windows identically,
with a paint-divergence host test (same content, both stances, outputs MUST differ once lines
exceed the field — the test shape that would have caught the shipped gap). Metal-verified: a
40-message flood shows its tail pinned to the bottom of the panel log.

## prism — win32 native mode grows its input half: FocusRing keyboard routing + `Window.on_tick` (2026-08-13)
Tracker 01KZYA166 (the commlink win GUI face). Native mode could paint a cell-composite (`owner_draw`
DIB-blit) and click it (sub-cell hit-test) but had NO character input path at all — typed text only ever
reached native EDIT widgets, so a Repl/Console composite was read-only in a native window.
`backends/win32.zig`: the top-level wndProc now routes WM_CHAR through an app-installed
`prism.FocusRing` (`Window.setFocusRing`; UTF-16 surrogate pairs folded to one u21) and maps the arrow
VKs from WM_KEYDOWN to the `enix_term.Key` private-use codes — the terminal loop's exact `handleKey`
dispatch, same codes, so Tab cycles focus and a Repl gets its history/eval keys unchanged. A consumed
key triggers an immediate `sync()` (echo never waits out the timer). Native child widgets keep their own
OS keyboard focus and never bubble WM_CHAR to the top level — the two focus authorities partition
(rendering-projections.md §3). `Window.on_tick`/`tick_ctx` fire from the sync timer's WM_TIMER before
the dirty-control push — the native analog of `RunOptions.on_tick` (below), for the same first consumer:
`run_app.zig`'s `native` arm now wires `focus_from`/`focus_items` + the new `Options.on_tick` through
(its `terminal` arm forwards `on_tick` via `runOpts` too). First consumer: the Enix repo's
`commlink-win`, whose Windows default face is now a native win32 GUI of the SAME Repl tree (`--tui`
keeps the shell face). Gate: host `zig build test` + the win-gnu cross-build, both green.
LIVE-VERIFIED on Scott's real Windows session same day — which surfaced two fixes. (1) `sync()`'s
owner-draw arm gated on the composite ROOT's `needs_render`, but a `.visual` invalidate marks only
the touched node (no upward spine walk), and a Repl keystroke dirties its Console CHILD — so typed
input never echoed until Enter happened to dirty the root. The owner-draw dirty test is now a
subtree walk (`subtreeNeedsRender`/`clearSubtreeRender`), which any whole-composite consumer of
mark-only-self `.visual` semantics requires. (2) `cellGridFor` rounded the cell grid UP ("the blit
clips the overhang") — wrong for bottom-anchored content: the Console places its input line on the
LAST grid row, so a non-multiple owner-draw height showed only the input line's top pixels
(screenshot-diagnosed). It now floors — every returned row fully paintable, the partial edge a bg
strip. Also new: `prism_win32.debug_layout` (a host-settable flag, e.g. commlink's
`--layout-debug`) dumps the arranged rect tree to stderr on present/relayout — the remote-machine
layout probe this hunt built.

## prism — `runOpts`: an `on_tick` pump + configurable quit keys on the terminal loop (2026-08-13)
`backends/terminal.zig` gains `RunOptions { on_tick, tick_ctx, quit_keys }` and `runOpts(root,
focus_items, opts)`; `run` delegates with the defaults, byte-for-byte behavior-unchanged for every
existing caller. `on_tick` fires once per loop iteration (bounded by `readByte`'s ~100 ms poll
window) — the side-channel pump a networked app needs to drain a socket/queue inside the loop; a
control mutated from the tick invalidates exactly like a key, so the next frame paints it with no
extra plumbing. `quit_keys` (default `{'q', 3}` — the historical pair) lets an app whose input line
must be able to TYPE `q` (a chat, an editor) narrow quitting to Ctrl-C; a lone Escape still quits
via the decoder's no-continuation resolution. First consumer: the Enix repo's `commlink`
cross-platform chat tester (`tools/commlink` — its win32/linux host legs run this loop; verified
live cross-stack win32↔WSL). Gate: host `zig build test` + the win-gnu cross-build, both green.

## prism — the focus projection gate + the tree-local bit leaves the wire `State` (2026-08-13)
Tracker 01KZTV4VN/01KZTTZMA, `focus-model.md` (now `[built]`). `semanticView` gains `ViewCtx { caps,
host_focused }` (`host_focused` carries no default — every call site is a compile error until it states
one); the walk's `Adapter.open` emits `.focused = n.focused and view.host_focused` — the conjunction,
computed once, at the single chokepoint every sink (`SemanticWire`/`A11yReader`/`SemanticText`) rides.
`core/control.zig` splits what was one `State` type into two: `TreeState` (`Control.sem_state`'s type —
`disabled`/`checked`/`selected`/`hovered`, no `focused` field at all) and `State` (the WIRE/PROJECTED
type, byte-layout-unchanged, still carrying `focused` as the value the two consumption points
synthesize fresh). The tree-local INPUT moved to a sibling field, `Control.focused`, written by
`FocusRing`/`TableView`'s cursor/an app's ad-hoc focus exactly as before. `sem_state.focused = x` and a
paint site reading `sem_state.focused` are now compile errors — the write-back race finding 01KZTA4B3
diagnosed (a per-frame-recomputed `TableView` cursor cell always beats an edge-written focus-clear mask)
is structurally closed, not merely fixed at the one site that tripped it. The visual consumption point
(`Surface.host_focused`/`PixelSurface.host_focused`, defaulting `true`) lands alongside it — every
ink site across the library (button/checkbox/combo_box/radio_button/slider/accordion/color_picker/
console/date_picker/expander/numeric_up_down/tag/text_area/text_input/time_picker/table_view) now reads
`c.focused and s.host_focused`, never the raw bit. ~130 call sites revisited, all compiler-named.

Paired host-unit tests (`zig build test` + the Windows cross-build), against a tree whose focus state is
RECOMPUTED BY RENDER (a `TableView` control column, rendered so `renderFn` actually wrote the cursor
cell's base bit) — a fixture that only ever *sets* the bit cannot catch the race the ruling closes:
`host_focused = false` ⇒ no emitted event carries `state.focused`; `host_focused = true` ⇒ exactly one
does, and it is the cursor cell. A second pair over a `FocusRing`-lit `Button` proves the gate is
control-agnostic. Revert-proof empirically confirmed at landing: deleting `and view.host_focused` from
the Adapter makes both new tests fail (1320/1322 pass, exactly the 2 gate tests fail), and the visual
ink-site edits were verified via `zig build test` compiling clean end-to-end (no dedicated visual pair
yet — that is tracker 01KZTV1BY).

## prism — small-dedup batch: 7 extractions + a latent `TextBlock.bindText` dangling-subscriber fix (2026-08-11)
Reuse-sweep batch (tracker 01KZQJR5A, items (a)–(h) of the 2026-08-11 followups list; item (b)
scrollToCursor dissolved on reading — already extracted 2026-08-03 as `controls/scroll_cursor.zig`):
leaf-stub `noopArrange`/`noopChildren` mixins in `core/control.zig` (27 controls converged);
`panels/panel_attrs.zig` `attrsAt` shared by all 6 panels; byte-scalar `nextScalar`/`prevScalar`
hoisted to `text/unicode.zig` (text_input's 3×-inlined copies included); `controls/frame_geom.zig`
framed-child measure/arrange shared by Border/GroupBox; `signal.zig` `bindOptional`/`unbindOptional`
converging 12 bind/unbind pairs — which also FIXED a real latent bug (`TextBlock.bindText` never
unsubscribed the old signal on re-bind; `radio_button.bindGroup` deliberately left distinct);
`examples/projections.zig` moved onto `app_tree.buildTree`; shared `framebuffer.blitBitmapGlyph`
for the 1-bit glyph inner loop. Verified: `zig build test` + windows cross-build green, plus live
`run-projections`/`run-a11y_reader` runtime checks (act denial, seal/reveal, checkbox).

## prism — `backends/terminal.zig` drives the shared `enix_term.Decoder` instead of two hand-rolled ESC/CSI decoders (2026-08-11)
Reuse-sweep finding (Enix's `docs/audits/.../followups-2026-08-11-user-prism.md` task 5, tracker 01KZQJR52):
`run()`'s arrow-key handling and `messageBoxModal()`'s key-decode `blk:` block each hand-rolled the
same VT `ESC [ <params> <final>` / `ESC O <final>` state machine that `enix_term.Decoder` (already
built for exactly this, `backends/enix_term.zig`) already implements and host-tests. Both now call
`prism.enix_term.Decoder.feed()`/`.state`, reachable via the barrel (`prism.enix_term`) without a new
import — `enix_term.zig` was already written to be re-exported that way.

Converted conservatively, not mechanically: read both hand-rolled decoders byte-for-byte before
touching anything, since the two already DISAGREED on one edge case — `run()` treated "ESC followed by
a non-CSI byte" (e.g. an Alt-combo) as consumed-and-ignored, while `messageBoxModal()` treated the same
case as a lone Escape (cancel). `Decoder.feed()` only expresses the `messageBoxModal()` reading (ESC +
anything-not-`[`/`O` always resolves to `Key.esc`) — but the two call sites (`feed()` returning
`Key.esc` mid-drain vs. `flush()`/the `orelse` idle branch resolving a genuinely dangling ESC) stayed
distinguishable at each call site, so `run()`'s original behavior reproduces exactly: check `dec.feed()`
vs. the idle path separately rather than collapsing both to one "quit on Escape" branch. Also found (and
fixed, in the same change): the decoder's `.csi` state returns `.pending` both while still waiting on
CSI param bytes AND once it has silently resolved an unmodeled final (Home/End/F-keys) back to
`.ground` — the `Result` alone can't tell those apart, so a naive `.pending => continue` would treat the
NEXT keypress as more of the same escape sequence. Distinguished via `dec.state != .csi` at each drain
site. Both loops kept the original SYNCHRONOUS read-ahead structure (a fresh `Decoder` per top-level
key, draining the whole VT sequence within one `readByte` burst) rather than switching to a
persistent-across-ticks decoder — the latter is the more idiomatic use of `Decoder`'s designed
per-tick-feed API, but would have added up to ~400ms of input latency to arrow/Escape handling (each
outer-loop iteration re-renders before polling again), a real regression for a feature with no host TTY
gate to catch it.

Verified: `zig build` and `zig build -Dtarget=x86_64-windows-gnu` both compile clean (dashboard/
live_gallery are the two examples that reach `run()`/`messageBoxModal()` respectively; both native and
`.exe` artifacts confirmed freshly built), plus `zig build test` (unaffected — no new host-testable seam
was introduced; the existing `enix_term.Decoder` tests are unchanged). **Residual: no behavioral
verification.** `terminal.zig` has never been host-unit-tested (needs a real TTY, same as
`term_posix.zig`) and this reconciliation added no new pure/host-testable seam — it's entirely
compile-checked. Arrow-key focus movement, Tab/Enter/Space routing, Esc-quit, the message-box modal's
button navigation, and the Alt-combo/Home/End-key edge cases all need a metal or manual TTY check before
this is trusted behaviorally (`prism-dashboard`/`prism-live_gallery`, interactively, in a real terminal).

## prism — background render contract documented: the harness clears, controls don't fill (2026-08-11)
The 2026-08-03 reuse sweep found 5 of 7 panels (Canvas/DockPanel/UniformGrid/WrapPanel/TileBox) and
RemotePane's cell path never fill their rect background while StackPanel/Grid do — one question, three
sites: is a control responsible for its own background? Tracing every in-tree host settled it: the
presenting harness clears the whole surface every frame (`enix_term.present` and prism_windowed's
`DualMode.arrange` `@memset` the cell surface; `presentNative` fills the pixel canvas with the theme bg
first, its own comment saying why), so the non-filling panels were latent-by-contract, not bugs. Ruling
recorded at the family root (`core/control.zig` module doc, "RENDER CONTRACT — backgrounds"): controls
are NOT individually responsible for their background; ScrollViewer's full-rect cover is its own
double-buffering need, not the family norm. Residual assumption, revisit if it breaks: prism controls
are never region roots in a host that doesn't clear per frame. (Tracker 01KZ3BW1N.)

## prism — radio_button/tab_control teardown: unbindGroup + unbindSelected close the dangling-subscriber gap (2026-08-08)
`RadioButton.bindGroup` and `TabControl.bindSelected` subscribed into a shared `Signal(usize)`'s
subscriber list with no way back out — every OTHER bindable control (`ComboBox.bindIndex`/`unbind`,
`Calendar.bindDay`/`unbindDay`, `List`/`Pagination`/`NumericUpDown`/`ProgressBar`/`ScrollBar`/`Slider`/
`Stepper`/`TimePicker`) already ships the paired unsubscribe; these two didn't, so a destroyed or
storage-reused control left a dangling `*Control` in the group/selection signal's fixed subscriber
list — the next `set()` on that signal walks it (use-after-free). Fixed on the same template:
- `RadioButton.unbindGroup()` — unsubscribes from `self.group`.
- `TabControl.unbindSelected()` — unsubscribes from `self.selected_sig`, clears it (falls back to the
  local `self.selected` mirror), mirroring `ComboBox.unbind`.
- `TabControl.bindSelected` now also unsubscribes any PRIOR bound signal before subscribing the new
  one (it previously didn't — a second `bindSelected` call, e.g. re-binding a `TabControl` to a
  different signal, silently accumulated a stale subscription on the old one).

Two live call sites in `examples/` were already hand-rolling the missing unsubscribe via
`group.unsubscribe(&radio.control)` directly against the VM's raw signal (with a comment noting
"RadioButton has no unbindGroup helper") — `gallery_view.zig`'s and `win32_window_view.zig`'s
`deinit()` now call the new `unbindGroup()` instead.

Each new method got a **negative-control-proven** host test (`RadioButton: unbindGroup stops signal
invalidation`, `TabControl: unbindSelected stops signal invalidation`, `TabControl: bindSelected
re-binding unsubscribes the PRIOR signal`): temporarily reverting the fix to a no-op body reliably
failed all three (plus the two example-file teardown tests that now depend on the real
`unbindGroup`), then the real implementation was restored and re-verified. 1308/1308 host tests +
the `x86_64-windows-gnu` cross-build green.

## prism — reuse sweep: five collapses, zero net behaviour change (2026-08-03)
Prism gate green (1305 host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Implementation
lane off Enix's `docs/audits/2026-08-03-reuse-sweep/{prism-core-render,prism-controls}.md` (the
latter never landed in this worktree; findings were relayed directly and independently re-verified
against source at HEAD before any deletion). Five collapses, each its own commit so a bad one can be
bisected out:
1. **45 `paintEngages` wrappers** (`src/controls/*.zig` ×44 + `decorators/border.zig`) — every one a
   3-line pass-through to the already-`pub` `Control.paintEngages`, confirmed byte-identical by
   diffing every extracted body programmatically, not spot-checked. Deleted; call sites now read
   `self.control.paintEngages` directly.
2. **Popup-family bordered-box chrome** (`popup.zig`, `tooltip.zig`, `completion_popup.zig`,
   `context_menu.zig`, `message_box.zig`) — new `src/controls/box_chrome.zig` owns `box()`/`drawBox()`.
   `Popup.drawBox`'s dead unused `fg` parameter (`_ = fg;`) is dropped in the shared version, along
   with the now-unused `const fg = ...` at its one call site.
3. **Reactivity subscriber-list machinery** (`signal.zig`, `computed.zig`) — new
   `src/reactivity/subscriber_list.zig` owns `SubscriberList(MAX)` (subscribe/unsubscribe/notify) +
   the paired `contentEql` value-equality helper. `computed.zig`/`two_way.zig`'s byte-identical no-op
   `Control.VTable` stub collapses to one `nop_control.zig` constant.
4. **The cursor-follow scroll adjustment** (`list.zig`, `tree_view.zig`, `table_view.zig`,
   `completion_popup.zig`) — new `src/controls/scroll_cursor.zig` owns `followCursor`. Each
   control's own "how many rows fit" computation stays separate: read line-by-line, `List`/
   `TreeView`/`TableView`'s cell-mode branches genuinely diverge (full row count vs. raw rect height
   vs. header-row-adjusted), so merging them would have been wrong, not just verbose.
   `ScrollViewer.ensureVisible` (a continuous range, not a discrete cursor) is untouched.
5. **The frame `Glyphs` type + single-line glyph set** (`decorators/border.zig`, `group_box.zig`,
   `card.zig`) — new `src/controls/frame_glyphs.zig`. `Border` keeps its own thickness-aware picker
   (it alone supports a double-line frame); `Border`'s and `GroupBox`'s near-identical `arrangeFn`
   was left alone (2 sites, modest win, judged not worth an `anytype`-generic wrapper around a
   vtable-dispatched function).

Reported, not fixed (a behaviour call for Scott, per the audit's own scope fence): 5 of 7 panels
(`Canvas`/`DockPanel`/`UniformGrid`/`WrapPanel`/`TileBox`) skip the background fill `StackPanel`/
`Grid` do before rendering children; `TabControl.bindSelected` and `RadioButton.bindGroup` both
subscribe a Control to a shared `Signal` with no paired `unbind`/teardown anywhere in either file
(the group signal in the radio case typically outlives an individual radio — a real dangling-
subscriber risk).

## prism — win32 native ContextMenu gets the capability-attenuation membrane (2026-07-25, `main`)
Prism gate green (1293 host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). The native
`ContextMenu` path (`src/backends/win32.zig`) graded each leaf `MF_GRAYED` against its *raw declared*
cap and never called `attenuateChildCap` — so a submenu's leaves didn't inherit the parent branch's
attenuated capability, unlike the cell/pixel `openSubmenu` path. Since `TrackPopupMenuEx` has no
submenu-open callback, `appendContextMenuItems` now pre-attenuates the whole `sub_items` tree eagerly
at build time (each recursion passes down the branch's own effective cap) and grays a branch header
whose effective cap isn't held. A real enforcement bug surfaced alongside: the post-selection fail-safe
recheck validated the *raw* cap, so an over-broad child correctly grayed in the UI could still fire if
the user held its declared cap — fixed by storing the effective cap in `id_map` and rechecking that.
Residual (a genuine Win32 limitation, documented in-code): `TrackPopupMenuEx` needs the whole `HMENU`
built up front, so an unauthorized branch's item *labels* exist transiently in the native object — a
label-presence difference, not an authority/invocation gap (every entry stays cap-gated + re-checked on
fire). (01KXMM6)

## prism — golden real-font rasterization tests close the winding-rule coverage hole (2026-07-17, `main`)
Prism gate green (1286 host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Four golden
tests in `src/render/font.zig` pin the embedded Lato rasterization against the real engine: `i`
(two disjoint contours + verified gap row), `l` (contrast: unbroken stem), `H` (contiguous
crossbar + inter-stem gap), `o` (center hole — non-zero-winding cancellation, which every prior
fixture — a synthetic single-contour square — structurally could not exercise; a winding bug
filling counters solid would have passed the whole suite). Provenance note: the TTF engine itself
(runtime parser, baked kern, size-keyed atlas cache, `PixelSurface.atlas` present-path wiring with
the 8×16 fallback) shipped 2026-07-03 (`7f95221c`); tracker 01KXK310X was filed 07-15 off
Enix's `render-mode.md`'s stale open question — the doc is now reconciled and the task closed with this
test-hardening delta.

## prism — author-assigned automation ids on the semantic wire (2026-07-10, `main`)
Prism gate green (1272 host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). The prism half of the
Enix act-leg text-id ruling (Enix's `semantic-ui.md` §Relocation, ruled 2026-07-10 off the
act-leg gate red-team) — the cross-process act address becomes an author-assigned text id instead of a
positional ordinal.
- **`Control.id`** (`src/core/control.zig`): the author-assigned automation id, ≤ **`ID_MAX`=16** bytes;
  REQUIRED on an action-bearing node, optional elsewhere. The authoring contract: stable across runs and
  app versions — the published ids ARE the app's declared automation API. Scope ruling: the requirement
  binds AUTHOR-facing controls only; a composite's library-generated internal affordances (stepper +/−,
  tab scroll arrows) carry no ids and stay wire-invisible — the composite's own semantic verb is its
  automation API.
- **The id rides the projection**: `semanticView` passes it to every sink (`open` gains an `id` param;
  the text/a11y sinks discard it — they read content, they don't address it); `SemanticWire.serialize`
  emits `[id_len][id…]` after the name in each open event; `Reader` decodes it fail-closed (an id_len
  over `ID_MAX` kills the decode like a garbage enum tag — no honest producer emits one).
- **The id authoring gate, enforced at emit** (`wire_sink.open`): an actable node with a missing or
  oversize id has its verbs WITHHELD (an unaddressable control is never advertised as actable —
  fail-closed) and the stream is flagged `FLAG_BAD_ID`; an oversize id is dropped whole, never truncated
  (a clipped id could collide with a sibling's). Surfaced on `Reader.bad_id`.
- **`resolveById`** (`src/semantic/projection.zig`): the executor-side twin of `resolveProjected` —
  resolves an id to its `*Control` through the SAME `projectWalk` redaction predicate (one walk, one
  predicate: a node the viewer can't observe is unresolvable by construction; a tombstoned node's id is
  never addressable). **`streamIdsUnique`** (`wire_sink.zig`): the consumer-side duplicate reject — a
  stream with two identical non-empty open-ids is rejected wholesale ("which one did you mean" stays
  unrepresentable).
- Host tests: id round-trip, the authoring gate + revert-proof, oversize-drop + crafted oversize-id_len
  decode-fail, duplicate-reject + distinct-pass, `resolveById` under both classes + tombstone.

## prism — arrow-key vocabulary convergence (0xF00x) + ScrollViewer pixel-mode arrow stride (2026-07-09, `main`)
Prism gate green (host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Two cleanups; a third
(Presenter canvas explicit-zero) turned out to target `user/prism_windowed.zig` — outside `annex/prism` —
so it's left for the Enix-side owner (see the tracker note on 01KWSYADN).
- **on_key arrow-key vocabulary, converged on the 0xF00x private-use block** (`src/controls/list.zig`,
  `scroll_viewer.zig`, `tab_control.zig`, `table_view.zig`, `tree_view.zig`). These five controls were the
  last holdouts on the VK-style `0x25`/`0x26`/`0x27`/`0x28` (Left/Up/Right/Down) codes; every other
  arrow-consuming control (`combo_box`, `calendar`, `console`, `color_picker`, `date_picker`,
  `completion_popup`, `context_menu`, `message_box`, `numeric_up_down`) already spoke the `enix_term.Key`
  block (`0xF002`=Up, `0xF003`=Down, `0xF004`=Left, `0xF005`=Right — the same codes the terminal-backend
  CSI decoder emits). Remapped every on_key switch arm + every host-test call site (~90 sites across the
  five files) to the 0xF00x codes; PageUp/PageDown (`0x21`/`0x22`, `ScrollViewer` only) are untouched — a
  separate vocabulary, out of this convergence's scope. One arrow vocabulary end-to-end inside prism now;
  no control speaks VK codes. **Open question for the Enix side:** `user/prism_windowed.zig`'s
  `toPrismKey` still MAPS arrow specials to the retired VK codes (`0x25`..`0x28`) — it needs the matching
  update (to `0xF002`..`0xF005`) or these five controls stop receiving arrow keys when driven through the
  windowed-app harness. That file is outside `annex/prism`, so the edit belongs to whoever owns
  `user/` (tracker 01KWWVTM5 carries the note).
- **`ScrollViewer` pixel-mode arrow-key stride** (`src/controls/scroll_viewer.zig`): arrow-key scrolling
  advanced 1px per press in pixel/native mode (the same raw `step` field cell mode uses, unscaled). Added
  `line_h` (cached from `LayoutContext.line_height` in `measureFn`: 1 in cell mode, the font's line height
  in pixel mode) and scaled the arrow stride by it (`step *| line_h`) in `onKey`. Cell mode is
  byte-identical (`line_h == 1` ⇒ stride == `step`, unchanged); pixel mode now advances a whole line per
  press instead of crawling 1px at a time. Two new host tests: a pixel-mode stride/clamp case (font8x8,
  8px line height) and a cell-mode non-regression case pinning `line_h == 1`.

## prism — the pixel scroll-origin primitive: viewport-banded native ScrollViewer scratch (Projection 2) (2026-07-06, `main`)
Prism gate green (1262 host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Closes the FOLLOW-ON the
previous ScrollViewer entry named — the pixel scratch is no longer full-extent — and completes arc 01KW17's
last native-render primitive. Design: `rendering-projections.md` §"The pixel scroll-origin primitive".
- **`PixelSurface.origin_y`** (`src/render/pixel_surface.zig`) — the pixel twin of `core.Surface.origin_y`.
  A write/read at absolute pixel row `y` folds to buffer row `y − origin_y`; rows outside
  `[origin_y, origin_y + height)` wrap huge and clip. Honored UNIFORMLY by `put`/`get`/`fillRect`/`blit`/
  `drawTextPixel`/`drawTextAtlas` AND by `CellAdapter.flushRegion` (the two direct-`glyphDraw` sites), so a
  MIXED cell/native child folds coherently. `origin_y == 0` is byte-identical to before (the translate is a
  wrapping-subtract of 0 and the fold window spans the whole buffer) — every existing native-render path is
  untouched. A fixed-cell glyph whose TOP straddles the band edge is skipped whole (the bitmap `glyphDraw`
  can't start mid-glyph); fills/shapes/blits fold per-pixel regardless.
- **`ScrollViewer.paintFn` now bands the pixel scratch to the VIEWPORT** (`src/controls/scroll_viewer.zig`),
  not the child: a 100 000-px-tall child no longer allocates a 100 000-px scratch (the cell path's row-band
  memory win, now on the pixel path). The child still arranges at full extent; only the banded rows land in
  the scratch via `origin_y`.
- **The origin is CELL-ALIGNED + a sub-cell remainder blit** — the reason it's a clean primitive: the
  cell-adapter grid is indivisible, so the fold can only happen on whole-cell boundaries. The scratch origin
  is `⌊scroll_y/line_h⌋·line_h`, the scratch carries one line of overhang, and `rem = scroll_y − origin` is
  applied as the blit read-offset. Result: a native scroll is a smooth **sub-cell pixel** translate (not
  row-quantized like the cell path) while the scratch stays viewport-bounded.
- **Six new host tests**: `origin_y` fold for `put`/`get`, `fillRect` straddle-clip, `drawTextPixel`
  fold + top-straddle skip, `flushRegion` cell-row fold; and a ScrollViewer SUB-CELL (4px) scroll proving
  content translates by the exact pixel remainder. All prior ScrollViewer/native-paint tests unchanged + green.

## prism — ScrollViewer native pixel-scroll composite (Projection 2) (2026-07-05, `main`)
Prism gate green (host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Advances arc 01KW17
(native-widget render, Projection 2) — closes the ScrollViewer deferral the RichText entry named as the
one genuine remaining sub-slice.
- **`ScrollViewer` gains a `paint` vtable + `paints_subtree = true`** (`src/controls/scroll_viewer.zig`).
  In native/pixel mode the scroll is composited in PIXELS (the pixel twin of the cell row-band path):
  fill the viewport bg, render the child into a private full-extent `PixelSurface` scratch via the same
  native pipeline the surface root uses (`child.render` → `paintControlPolicy`, so a mixed cell/native
  child subtree composites correctly), then pixel-scroll-BLIT the viewport window (offset by `scroll_x`/
  `scroll_y`, which are pixel units because the tree was arranged on the pixel `LayoutContext`) into the
  viewer's rect. Every write routes through `PixelPainter.put` → clipped to the painter's clip, so a
  child larger than the viewport is truncated at the viewport edge.
- **`paints_subtree = true`** makes the pixel `paintNode` walk treat ScrollViewer as a content-owning
  paint LEAF: it does NOT recurse into the child a second time at the child's own (unscrolled, unclipped)
  arranged rect — the ScrollViewer alone owns where the child's pixels land (the List/TableView
  discipline). The flag is read ONLY by the pixel walk, so the cell composite (`renderFn`, the row-band
  cell `Surface`) is byte-identical — the dual-mode invariant.
- **Mixed-coord hazard (S10 finding) closed** by keeping ONE coordinate unit end-to-end: cell mode
  arranges + composites in cells (the existing row-band scratch), pixel mode arranges + composites in
  pixels. There is no cell↔pixel coord crossing in either pass — that crossing is exactly the hazard.
- **Pixel scrollbar gutter** re-draws as a proportional accent thumb + ▲/▼ arrow triangles
  (`renderGutterPx`, `fillRect`/`fillTriangle`), mirroring the cell `renderGutter` ratio/travel math.
- **Five new host tests**: vertical scroll blits the correct child band and shifts on scroll; content
  outside the viewport is pixel-clipped (a sentinel-fill proves the out-of-viewport pixels are untouched);
  `paintFn` is a no-op under a cell-only theme (dual-mode gate); the pixel thumb renders and slides down
  when scrolled; and the `paint` + `paints_subtree` wiring (with `widget` still null).
- **Follow-on (not this slice)**: the pixel scratch is FULL-extent (`child_w × child_h` px), not
  row-banded — `PixelSurface` has no `origin_y` translate and rects are unsigned, so the cell path's
  row-band memory trick has no pixel analog without a new surface-origin primitive. A `ScrollViewer` over
  a very tall child allocates a proportionally tall pixel scratch in native mode; the cell path is
  unaffected. There is still NO win32 native-WIDGET mapping (`widget = null` — a toolkit scrolled-window
  is Projection 3).

## prism — RichText native-mode paint (Projection 2) (2026-07-05, `main`)
Prism gate green (1252 host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Advances arc 01KW17
(native-widget render, Projection 2).
- **`RichText` gains a `paint` vtable** (`src/controls/rich_text.zig`) — the last cell-only *text* leaf.
  Its sibling `TextBlock` already painted native (a frameless USER32 STATIC); `RichText` is the same
  Label with per-run fg **and** bg. The `paintFn` lays the runs inline left-to-right, advancing each by
  its pixel `textWidth` (the `Breadcrumb` advance idiom), inking each run's own resolved fg over its own
  resolved bg (a `.default` run color resolves to the theme fg/bg). Frameless like the label: MEASURE =
  bare `textWidth × line_height`, so paint inks at the rect origin and centres vertically only when
  arranged taller than one line — keeping paint agreeing with measure (the descender-clip fix inherited
  from `text_block.zig`).
- **`paintEngages` gates on `native_paint && theme.pixel != null`**, so the `renderFn` cell path is fully
  intact in cell mode (dual-mode invariant). Empty runs contribute no columns in both projections.
- **Three new host tests**: per-run fg inked in each run's own column band (no cross-run bleed), a
  cell-only theme (`pixel == null`) does NOT engage (no crash, nothing drawn natively), and the cell
  render is byte-for-byte unchanged.
- **Projection-2 coverage after this**: every real cell-drawing *leaf* control now has a native `paint`.
  The remaining paintless controls are correct-by-design — `Mount` (transparent swap seam), `Rebar`
  (pure layout tray, tiled by its native toolbar children), `WindowLeaf` (compositor-composited opaque
  leaf), and `menu`/`message_box` (backend-neutral, not retained `Control`s). `ScrollViewer` is the one
  genuine deferral: its native pixel-composite (render the child into a *pixel* scratch, pixel-scroll
  blit + a pixel thumb) is its own slice — it currently composites via a cell scratch `Surface` and is
  documented as a follow-on (`widget = null`).

## prism — RemotePane native-mode rasterization (2026-07-05, `main`)
Prism gate green (1210 host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Closes task 01KWSV.
- **Root cause**: In native (pixel) render mode `DualMode.arrange` leaves the cell buffer blank
  (native widgets paint themselves via their `paint` vtable). `RemotePane` had no `paint` vtable, so
  `paintNode` fell to the cell fallback (`adapter.flushRegion`) which flushed blank cells → blank
  pixels. Metal diag showed page/nodes/rect valid but zero pixels.
- **Fix**: added `paintFn` to `RemotePane`'s vtable (`src/controls/remote_pane.zig`). The paint body
  mirrors `renderInto`'s layout in pixel space — one row per node, indent + role + name/verbs — using
  `PixelPainter.drawText` directly (allocation-free; no scratch cell surface). `Color.yellow` for the
  partial-view indicator resolves through `PixelTheme.resolveCell`. `beginPaint` gates on
  `native_paint && theme.pixel != null`, so the cell path (renderFn) is fully intact in cell mode.
  `owner_draw = true` is preserved for the win32 backend.
- **Three new host tests** (`paintFn rasterizes the projection to pixels in native mode`,
  `paintFn is a no-op in cell mode`, `hasPaint() is true`) verify the fix and guard both dual-mode
  invariants. `hasPaint()` is now true — `paintNode` takes the native branch and never calls the
  blank-cell fallback.

## prism — TreeView native-mode per-row pointer activation (2026-07-05, `main`)
Prism gate green (1204+ host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Closes task 01KWJ743.
- **`TreeView` gains `nat_lh` / `nat_pad` fields** (`src/controls/tree_view.zig`). Captured in
  `measureFn` when `ctx.pixel` is non-null (mirrors `List.nat_lh` / `List.nat_pad` exactly): `nat_lh`
  is the pixel row pitch (`ctx.line_height`), `nat_pad` is the sunken-frame inset (`bevel_width +
  control_pad`). Measured height now adds `2 × nat_pad` in native mode (the same frame-aware
  correction List applies — without it the last row clips past `inner_bottom`).
- **`viewportRows()` helper** mirrors `List.viewportRows`: returns `(rect.h − 2×nat_pad) / nat_lh`
  in native mode, `rect.h` in cell mode. Feeds both `scrollToCursor` and the pointer path.
- **`scrollToCursor` is now pixel-aware**: switched from the raw `rect.h` (pixels in native mode,
  incorrectly treated as a row count) to `viewportRows()`, so keyboard-driven scrolling works correctly
  in native mode too.
- **`onPointer` pixel hit-math fixed** (the primary fix): the old code used `y − rect.y` directly
  as a row index, which in native mode is a pixel offset — far exceeding `rows.len`, so every click
  silently no-opped via the `row >= rows.len` guard. The fix subtracts `nat_pad` first (the frame
  inset), then divides by `nat_lh` (1 in cell mode — identity). Row hit is now precise to the
  pixel row boundary.
- **New host test** (`TreeView native pointer: pixel y resolves to the correct row via nat_lh
  division`): uses `nativeCtxPtr()` / `layoutContextNative` at default `PixelMetrics` (pad=6,
  lh=8), clicks at pixel y=16 (→ row 1) and y=10 (→ row 0), verifies cursor movement and branch
  toggle; also verifies a click in the top frame (y=2 < pad=6) leaves cursor unchanged.
## prism — Image owner_draw native paint fix (2026-07-05, `main`)
Prism gate green (host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Closes task 01KWSYS1.
- **`Image.paintFn` + vtable wire** (`src/controls/image.zig`). `Image` had `owner_draw=true` but no
  `paint` vtable, so `paintNode` fell back to `adapter.flushRegion` with a blank cell buffer — a blank
  pixel rect in native render mode. The fix: a `paintFn` that opens with `beginPaint` (the shared preamble),
  fills the bg, strokes an etched frame around the control rect (the pixel-mode border-box, matching the cell
  render's box-drawing chars), then draws the marker (`[?]`) + optional alt text in the interior — centred
  horizontally when alt is empty, left-aligned when present — mirroring `renderFn`'s layout exactly.
  `resolveColor(self.fg, false)` respects the per-instance fg override as `renderFn` does. `.paint = paintFn`
  added to the vtable; `paintEngages` helper wired. Five new host tests: native paint writes pixels (etched
  frame, alt path and no-alt path separately), cell-only theme is a no-op, cell render is unchanged (dual-mode
  invariant), and `hasPaint()` is true (vtable regression guard).

## prism — RemotePane partial-view indicator (2026-07-05, `main`)
Prism gate green (host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Closes task 01KWJDMTP.
- **`renderInto`/`renderToSurface` gain a `truncated` param + the `TRUNCATED_INDICATOR` row**
  (`src/controls/remote_pane.zig`). `RemotePane.isTruncated()` was exposed and set by `setProjection`
  (from `ReconResult.truncated` — the wire's `FLAG_TRUNCATED` or the consumer node-buffer clamp) but
  `renderFn` never used it, so an embedder couldn't tell its end-user they were looking at a partial
  tree. Now `renderFn` passes `view_truncated`, and a styled `.yellow` "`... (truncated)`" row is
  appended below the last node — subject to the SAME rect clip as a node row (a full pane clips it away,
  the clip covers it). `renderToSurface` threads the flag through too, so semview's serial dump shows
  the marker alongside its existing truncation warn. Three new host-test cases: indicator draws with
  room below, is absent when not truncated, and is bottom-clipped when the pane is exactly node-height.
- **`TabControl.paintFn` narrow-strip guard** (`src/controls/tab_control.zig`). Ports the
  `sel_start >= strip_end` priority pass — already in `renderFn` and `tabAt` — to the native pixel
  `paintFn`. When all preceding tabs' `tab_spans` sum to at least `strip_end`, the selected tab
  is painted alone at the strip start (accent-coloured, taller merge-lap) so the selection
  indicator stays visible at any strip width. Without the guard, the selected tab could be
  entirely clipped at narrow widths, which is inert while progman renders cell-mode but wrong
  once native paint activates. One new host test (`TabControl native paint: narrow-strip priority
  pass renders selected tab at strip start`) verifies the guard via a manually-seeded `tab_spans`
  that forces the condition: asserts accent pixels appear and fg pixels are absent at the strip start.

## prism — cell-mode long-list scroll: ScrollViewer.ensureVisible + List.follow_sv + gallery wiring (2026-07-03, `main`)
Prism gate green (1226 host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). Closes task 01KWBWDEC.
- **`ScrollViewer.ensureVisible(y, h)`** (`src/controls/scroll_viewer.zig`). New public method: adjusts
  `scroll_y` minimally to bring content-space rows `[y, y+h)` into the viewport — snap-up when above the
  top, advance-minimally when below the bottom, always clamped. Intended as the cursor-follow hook for a
  focusable child (e.g. `List`) that manages its own cursor but lives inside a scrolled viewport.
  Four new host tests cover the no-op (already visible), snap-up, advance-down, and clamp-at-max cases.
- **`List.follow_sv`** (`src/controls/list.zig`). New optional `?*ScrollViewer` field (null by default;
  no existing behavior changes). When set, `setSelected` calls `sv.ensureVisible(row.rect.y, row.rect.h)`
  after each selection change, keeping the selected item visible in cell mode. Native mode is unaffected
  (`scrollToSelected`/`paintFn` virtualization handles that path independently). Three new host tests:
  cursor-follow with `setSelected`, null-default no-crash, and arrow-key-driven viewport scroll.
- **Gallery Page 4 wiring** (`src/gallery/gallery.zig`). The long list grows from 10 to 30 items (enough
  to overflow a realistic cell viewport), wrapped in a `ScrollViewer` (`p4_sv_lst`, `show_scrollbar=true`),
  with `follow_sv` wired. Arrow navigation on the List auto-scrolls the viewport; native mode continues
  to use its own built-in virtualization. `pageFocusItems` still exposes the List (not the ScrollViewer)
  as the focus target — the ScrollViewer is a passive layout wrapper; the List owns the key handler.
  One new gallery test verifies the wiring (SV wraps the list, follow link is set, focus stays on List).

## prism — TTF proportional text: embedded font + baked kern + present-path wiring (2026-07-03, `main`)
Prism gate green (1217 host tests + the `-Dtarget=x86_64-windows-gnu` cross-build). The TTF
convergence (rendering-projections.md §2) lands its asset + wiring half: the `ttf` parser and
`glyph_atlas` baker were already host-tested against *synthetic* fixtures with **no font on disk** and
**not wired into any present path** — both closed here.
- **Embedded default font (`src/render/font.zig`, `prism.font`).** `prism.ttf` is now a real embedded
  asset — **Lato Regular, SIL Open Font License 1.1** (`src/render/prism.ttf.LICENSE.txt` carries the
  attribution + full license, as the OFL requires; "Lato" is a Reserved Font Name). Proportional
  (i≈8px, W≈33px @32) with a real kern table, so the baked atlas exercises variable-advance + kerning
  end-to-end, not uniform monospace. `prism.font.embeddedFont()` parses it; `defaultAtlas(alloc, px)`
  bakes a per-codepoint atlas (ASCII + Latin-1 + Latin-Extended-A). The from-scratch parser handles the
  real font unchanged (cmap-4/glyf/loca/kern — validated live).
- **Size-keyed `AtlasCache`.** Memoizes one `OwnedAtlas` per rounded pixel size (a UI at 12/16/20px
  builds each once) with a bounded capacity + LRU eviction + hit/miss/evict counters. Keyed by size
  because a `GlyphAtlas` is baked at one size; per-codepoint mapping is internal to each atlas.
- **Baked kerning (`GlyphAtlas.kern_pairs` / `kernAdjust`).** `fromTtf` now bakes the font's `kern`
  table into a codepoint-pair table (sorted, binary-searched), keyed by codepoint so the atlas stays
  self-contained (no retained `TtfFont`). `measureText` + `drawTextPixelAtlas` apply it — the "AV" pair
  tightens. **Additive + empty by default**: a hand-built atlas or an un-kerned font carries zero pairs
  and every measure/draw is byte-identical to the prior advance-only path (all pre-existing atlas tests
  unchanged).
- **Present-path wiring (`PixelSurface.atlas`).** A new optional `atlas` field: when set, the generic
  `drawTextPixel` — the single seam every control paint body reaches text through (`PixelPainter.drawText`
  → here) — delegates to the proportional `drawTextAtlas`; when `null` (the default) the fixed-cell
  bitmap path is **byte-identical**. So proportional text is opt-in **per surface** with no control-code
  change, and the cell/terminal + bitmap-pixel monospace paths stay first-class (the `CellAdapter`
  transcription path is untouched — it drives `metrics.glyphDraw` directly). The caller pairs the surface
  atlas with `atlasLayoutContext(atlas, …)` so measure and draw agree on advances.
- **Host-verified** (9 new tests): embedded-font parse + proportional advance; `defaultAtlas` metrics +
  codepoint→glyph mapping (exact hits + uncovered→fallback) + baked-kern presence + kerned measure;
  `AtlasCache` hit-vs-miss, size-rounding, LRU eviction, capacity floor; and the present-path routing
  (drawTextPixel-via-atlas == explicit drawTextAtlas, and null-atlas diverges = monospace preserved).
- **Left for adoption (out of scope here):** the Enix-side choice to *select* the proportional backend
  per surface/theme (prismdemo/compositor) is a separate tracker item; antialiased-blend niceties and
  shaping/bidi remain the convergence tail (rendering-projections.md).

## prism — TextBlock native paint agrees with measure (2026-07-03, `main`, metal-found)
Prism gate green; metal-verified on the 1000HA. TextBlock's `paintFn` inked at `+control_pad` on
both axes while `measure` reported bare `textWidth × line_height` — an exact-fit label clipped the
glyph's bottom pad ROWS (`_`, whose only ink is its bottom row, vanished — a typed SSID's
underscores read back as spaces on the Enix wifiui panel — and g/j/p/q/y descenders were silently
amputated in every native label) and last pad COLUMNS. Labels now paint at the rect origin,
vertically centered only in a taller-than-one-line rect; a regression host test pins `_` at both
corners of an exact-fit label. Lesson: a control's paint must land inside its own measure.

## prism — TextInput mask mode (2026-07-02, `main`)
Prism gate green. `TextInput.mask` — a secret field (a passphrase): every DISPLAY face shows one `*`
per grapheme cluster while the buffer keeps the real text (`slice()` stays the trusted read). Masked
faces: the cell render (focused caret-walk + unfocused single-pass + multiline), the pixel `paintFn`,
AND the semantic `widget()` projection (a published tree must not carry the secret). Zero mutable
state — the star view slices a comptime `"*" ** cap` pool by cluster count. Editing semantics
(insert/backspace/caret/selection) unchanged; five host units incl. the masked-projection and
multi-byte-cluster→one-star cases. Driven by the Enix `wifiui` windowed credential panel (01KWJF).

## prism — FocusRing.unlight/relight (2026-07-02, `main`)
Prism gate green. The clear-before-rebuild / re-assert-after-re-init focus-cue ritual every host
re-derived around control rebuilds is now two FocusRing methods (`unlight`/`relight`), host-tested;
prismdemo adopted `unlight`. Extracted during the Enix progman/gallery polish pass.

## prism — the shared gallery scene + Console/Repl native paint (2026-07-02, `main`)
Prism gate (`zig build test` 1197 tests + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **`prism.gallery.GalleryScene`** (src/gallery/gallery.zig) — the 49-control, 8-page gallery as a
  PLATFORM-FREE scene struct (views.md shape: owns its subtree, `init(self, alloc)` in place,
  `root()`/`selectPage`/`pageFocusItems`/`runClicked`), extracted from the retired Enix
  `prismshowcase` so ONE tree serves both the Enix dual-mode root (`user/win/prismdemo.zig`) and the
  win32 native example (`examples/win32_gallery.zig`, converged — no second scene copy). The MVVM
  `gallery_view.zig` demo stays separate by design (a data-binding demo, not a scene copy).
- **Console + Repl `paintFn`** (Projection 2) — the text controls were the last paintless leaves: on
  a native-arranged tree their cell renders read pixel rects as cell coords → a blank pane (exactly
  what a session-mode-following shell would boot into). Console paints the sunken field, scrollback
  window (shared `scroll_up` math), and the prompt/buffer/caret input row; Repl threads focus into
  its by-value Console at paint time (no stored back-pointer — the S9 dangling-pointer trap) and
  delegates. Eight host units incl. the cell-render-unchanged dual-mode invariant per control.

## prism — the progman-extraction wave: Mount, TabControl.tabAt, List/TableView retained-rebuild (2026-07-02, `main`)
Prism gate (`zig build test` 1189 tests + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
Four seams the first View/VM consumer (progman) surfaced, factored into the library:
- **`Mount`** (controls/mount.zig) — a stable one-child mount point: a parent captures `&mount.control`
  once and `set()` swaps the subtree behind it. The primitive views.md's View-swap recipe was missing,
  and what a View whose `root()` can flip (an OOM-degrade placeholder) needs so captured pointers never
  go stale. Pass-through layout/render/semantics; empty mount = zero size. Three host units.
- **`TabControl.tabAt(x, y)`** — the strip hit-test lives beside the renderer that defines the strip.
  Per-tab spans are now captured at MEASURE into `tab_spans` — the ONE span source measure, the cell
  render, the native paint, AND the hit map share (pre-unification the native paint used pad-based
  widths that disagreed with both measure and every host's hand-rolled span math — progman's native
  tab clicks were subtly off). Mirrors the narrow-strip guard; null before any measure/arrange.
- **`List` rows default to NAMED `.listitem`s** — a bare List no longer projects anonymous, nameless
  `.group` rows that vanish from the semantic face (every agent-faced consumer re-augmented by hand).
  Apps still wire per-row ACTIONS themselves: verbs are app policy, identity is not.
- **`List.setItems` / `TableView.setRows`** — the retained-View rebuild path: replace rows (and, for
  TableView, the column schema — control columns carry per-row button slices) IN PLACE from the
  captured allocator, preserving selection/cursors (clamped) and handler wiring; TableView sort state
  retires with the old rows. Ends the save-cursors/re-init/restore dance every rebuild carried.

## prism — narrow-width chrome fixes: bevelEdges + TabControl selected-tab (2026-07-02, `main`)
Prism gate (`zig build test` 1184/1184 + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
Two independent narrow-width bugs (01KWFK2DQ, metal-found via progman's tab strip): `bevelEdges`
positioned the shadow right-band over the lit left-band below `2×thickness` widths (saturating-sub
fix — the lit edge always survives, identical at normal widths); `TabControl.renderFn` (cell mode)
never drew a selected tab at index > 0 once the preceding tabs exhausted a narrow strip (a
`sel_start ≥ strip_end` pass now renders the selected tab alone at the strip start, accent-colored).
Three host units pin both. Residual: `paintFn` (native pixel strip) shares the selected-tab clip —
tracked, inert while progman renders cell-mode.

## prism — TileBox.insertEqual: positional equal-peer insert (2026-07-02, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **`TileBox.insertEqual(idx, child)`** — insert at an arbitrary position with the row's **average
  weight** (the redistribution rule `append` already used; `append` is now `insertEqual(count, …)`).
  Why: the WM drag-move drop (01KWFJ4MS) lands a pane *beside a specific peer*, not at the row's end —
  a positional insert at the raw default weight (1) would land a sliver in a weighted row.
- 1 test: mid-row insert into a 10/30-weighted row joins at avg 20, neighbors' weights untouched.

## prism — TileBox: a mutable N-ary proportional container for the WM tiling tree (2026-07-01, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green — 10 host tests.
- **`TileBox`** (`controls/panels/tile_box.zig`) — an N-ary layout container whose children **mutate at
  runtime**: `orientation` + inline arrays of `*Control` + parallel star-**weights** + a `sash` size.
  `arrange` sizes each peer `weight_i / Σweight` of the extent left after the sashes (rounding remainder
  to the first peer, so peers tile the extent exactly), full cross extent. The mutation grammar the WM
  gestures map onto: `insert`/`append` (equal peer), `removeAt`/`removeChild` (survivors auto-redistribute
  because weights are relative), `move` (reorder carrying weight), `setWeight`, and `resizeBoundary` (shift
  weight between two ADJACENT peers, pair-total held constant → only those two panes change, each clamped
  ≥1). Poolable (inline arrays, no allocation) — it slots into the compositor's PrismTiling node pool as
  the binary `SplitView` did. Why it exists: three equal tiles should be 33/33/33, not the binary tree's
  50/25/25 nested split; drag-move/resize are clean over N-ary peers, fiddly over nested-binary chains.
  `SplitView` stays binary for app use. Adoption (PrismTiling swap + the drag features) is Enix-side work.
  Design: Enix's `tiling-as-prism.md` ("The internal node is N-ary").

## prism — SplitView: configurable divider width (`divider`, default 1; 0 = adjacent panes) (2026-07-01, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **`SplitView.divider: u16 = 1`** — the main-axis extent reserved for the sash between the two panes.
  The default `1` is the existing 1-cell draggable divider (every current consumer is byte-unchanged —
  `firstExtent`/`secondExtent` now take the width, and at `divider == 1` reduce to the old `extent - 1` /
  `+| 1` math). `divider = 0` makes the panes **adjacent**: `first = floor(ratio·extent)`, `second` the
  remainder, no gap, no drawn divider (render + pixel-sash skip it), not draggable (empty sash hit-range).
  This is exactly a gapless binary split — what the compositor's tiling-as-prism tree (01KWDF1HZ) needs to
  produce pane rects pixel-identical to the bespoke `compositor_core` `Tree`; a themed pane gap is
  `divider > 1` (the drag hit-range widens to the whole sash span). Threaded through measure / arrange /
  render / `onPointerDown` / `onPointerMove` / the pixel `paint` sash.
- 2 tests: `divider = 0` → adjacent panes covering the full extent + not draggable; `divider = 2` → a
  2-cell gap with the sash draggable across its whole span.

## prism — WindowLeaf: the opaque-pixel tiling leaf (tiling-as-prism keystone) (2026-07-01, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **`WindowLeaf` — a geometry-only tiling leaf** (01KWDF1HT, `controls/window_leaf.zig`; exported through
  the `controls` barrel + `prism.WindowLeaf`). The KEYSTONE of tiling-as-prism (Enix's `tiling-as-prism.md`):
  the leaf kind that lets a prism control tree drive the WM's tiling geometry for an ARBITRARY program, not
  just a prism-native peer. Where its sibling `RemotePane` embeds a peer's *semantic* projection (useless for
  a program that only blits pixels), `WindowLeaf` carries an OPAQUE window `handle` + an `epoch`, greedily
  fills the pane its parent grants (measure returns `avail`, like RemotePane), and receives an arranged rect
  the COMPOSITOR pixel-composites the window's backing into — exactly as `recomposeTilingBand` does today. It
  paints NO cells: `render` is a deliberate no-op (the pane is a hole the compositor fills), so the whole file
  is host-testable with zero syscalls. Lighter than the deferred `01KVQ9G85` opaque-pixel-embedding path
  because the compositor already composites backings into rects — the only new substrate is a leaf that
  *carries* a handle + receives a rect.
- **The epoch guard** (Enix's tiling-as-prism.md open-question "WindowLeaf ↔ ring/backing lifecycle"). A window
  handle is a winpool SLOT; a died-and-reused slot hosts a different incarnation with a bumped `WinInfo.epoch`
  (the compositor's `pane_win_epoch` axis). `isStale(current_epoch)` is the refusal a leaf makes when its
  bound `epoch` no longer names the live incarnation — the compositor checks it before blitting so a stale
  leaf can't composite the NEW window's backing into the OLD leaf's rect. `matches(handle, epoch)` is the
  exact-identity predicate; `rebind` re-points a leaf at a fresh incarnation (invalidating for a re-blit).
- **`WindowLeaf.fromControl(*Control) ?*WindowLeaf`** — the vtable-keyed downcast the compositor will use to
  pick window leaves out of a mixed prism tiling tree (SplitView internal nodes, WindowLeaf/RemotePane
  leaves) — the seam the follow-on compositor-side layout task (01KWDF1HZ) consumes to blit each leaf's pane.
- 8 host tests: greedy measure, arranged `paneRect`, the no-cell render, the childless/`.region`/no-widget
  shape, the epoch-guard staleness transition, rebind (+ its no-op case), the downcast (+ rejection of a
  foreign control type), and composition as a real `SplitView` half producing arranged pane rects.

## prism — per-subtree incremental arrange (layout perf tail) (2026-06-30, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **`Control.arrange` memoizes per subtree** (01KWBWDEH) — the symmetric twin of the per-subtree
  incremental measure below. Arrange used to re-walk the whole tree every layout pass even when only one
  node moved. The base `arrange` now caches each node's last arranged `final` rect; a CLEAN node (not
  arrange-dirty, arranged into the SAME rect) keeps its cached arrangement WITHOUT re-running the vtable
  (which would re-arrange every child), so only the dirtied spine + any slot-shifted nodes are re-arranged.
  Correctness rests on the SAME `Control.parent` spine the measure memo wired: `invalidate(.arrange)` now
  propagates UP it (a node's re-arrange can shift a child's slot, so each ancestor must re-descend) — the
  missing piece, added mirroring `.measure`. **The crux invariant: measure-dirty IMPLIES arrange-dirty.**
  `invalidate(.measure)` already sets `needs_arrange` on the node AND the whole spine, so any child whose
  measured `desired` changed has already forced its ancestors arrange-dirty; the arrange cache therefore
  skips ONLY when a node is arrange-clean AND its input rect is unchanged — it can never wrongly reuse a
  stale arrangement after a child resized. A changed `final` (an ancestor re-arranged into a shifted/
  resized slot) is detected locally, the arrange analog of measure's changed-`avail` case (so a clean
  sibling whose slot moved is re-arranged). Arrange consumes no `ctx` — only `final` + the children's
  already-measured `desired` — so the rect alone is the cache key (simpler than measure's avail+ctx).
  `Scheduler.invalidateAll` already marks the whole subtree arrange-dirty (it sets all three flags), so a
  forced relayout still defeats the cache. Transparent to the win32 backend, which never clears
  `needs_arrange` (only the scheduler does) ⇒ always cache-misses ⇒ identical behavior — same mechanism
  that keeps the measure memo transparent there. Locked by three host-unit tests mirroring measure's:
  clean-sibling-skipped vs. dirtied-node+ancestor-spine-re-arranged (asserted via a per-control
  arrange-call counter), incremental ≡ full re-arrange (byte-identical final rects — the convergence
  discipline, exercised through a measure-induced sibling shift), and a changed input-rect re-arranges an
  unflagged-clean node.
## prism — per-subtree incremental measure (layout perf tail) (2026-06-30, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **`Control.measure` memoizes per subtree** (01KW1812D) — measure used to re-walk the whole tree every
  layout pass. The base `measure` now caches each node's last `avail`+`ctx`; a CLEAN node (not
  measure-dirty, same constraint + projection) returns its cached `desired` WITHOUT re-running the vtable
  (which would re-walk its children), so only the dirtied spine + any avail-shifted nodes are re-measured.
  Correctness rests on `invalidate(.measure)` propagating UP the spine via a new `Control.parent` link (a
  child's size change can resize every ancestor) — wired during the measure walk — so a re-running ancestor
  re-descends to the dirtied node while clean siblings short-circuit; a changed `avail`/`ctx` is detected
  locally (a resized sibling that shifts a clean node's child-avail re-measures that node too). `Scheduler.
  invalidateAll` now marks the whole subtree (flagging the root alone no longer defeats the per-node cache).
  Transparent to the win32 backend, which never clears `needs_measure` (only the scheduler does) ⇒ always
  cache-misses ⇒ identical behavior. Locked by three host-unit tests: clean-sibling-skipped vs.
  dirtied-node+ancestor-spine-remeasured (asserted via a per-control measure-call counter), incremental ≡
  full re-measure (the convergence discipline), and a changed-avail re-measures an unflagged-clean node.
## prism — win32 layoutPx pixel-metrics + owner-draw incremental sync diff (2026-06-30, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **`layoutPx` carries `PixelMetrics` into the win32 measure pass** (01KW27JMY) — the native/pixel
  projection's `LayoutContext` now sets `.pixel = &win32_pixel_metrics` (the `PixelMetrics{}` Win9x/USER32
  defaults), so each control's `measure` sizes its own slot via `ctx.nativeControlH`/`nativeIndicatorH`
  (bevel stroke + interior padding on top of the font line height — the "sliver button" fix) instead of the
  backend smearing a flat pad. The old `CONTROL_CHROME_PX` flat line-height pad is removed (it would have
  DOUBLE-counted on every bevel control once measure gained per-control chrome); `line_height` is now the
  bare font `tmHeight`, the semantically correct value. Cell projection leaves `.pixel` null, untouched.
- **`sync()` incrementally diffs tree/table content** (01KW27JN2) — the `.tree`/`.table` arms were a no-op
  (a content change left the realized control stale). `syncTable` now does a flat three-phase row delta
  (UPDATE changed cells via LVM_GETITEMTEXTW compare → LVM_SETITEMTEXTW, INSERT trailing rows, DELETE
  trailing rows from the end); `syncTree` walks the live forest in pre-order (TVM_GETNEXTITEM / TVGN_*) and,
  when the structure matches (same count + per-node depth), updates only changed labels in place
  (TVM_SETITEMW) so the OS-owned selection + expand/collapse survive — a structural change falls back to
  clear+repopulate (`rebuildTree`). (Selection push on an unchanged shape: 01M8SF097.) The new
  commctrl.h message/flag literals are win32-only (verified on real Windows).

## prism — win32 NM_CUSTOMDRAW: per-subitem rows + trackbar/toolbar/header theming (2026-06-30, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green; the new win32 ABI
structs (NMLVCUSTOMDRAW.iSubItem, NMTBCUSTOMDRAW) carry `comptime` offset asserts checked at win32-compile.
- **per-subitem (column) themed rows for `SysListView32` report mode** (01KW49SRT) — a themed list-view's
  rows were colored only in column 0: report mode applies the item-prepaint `clrText`/`clrTextBk` to the
  first column only. The custom-draw handler now returns `CDRF_NOTIFYSUBITEMDRAW` (the `CDRF_NOTIFYITEMDRAW`
  bit, reused by listview) from `CDDS_ITEMPREPAINT` and themes EACH column at `CDDS_SUBITEMPREPAINT`, so the
  whole row reads as one themed surface. New `NMLVCUSTOMDRAW` view adds `iSubItem`@88 (the column at the
  sub-item stage; the themed surface is uniform, so every column gets the row's `themedItemColors(theme,
  selected)` — `iSubItem` is exposed for a future per-column tint).
- **NM_CUSTOMDRAW theming extended to trackbar / toolbar / header** (01KW49SRZ) — a `Theme` now paints a
  uniform surface across the remaining comctl32 classes, dispatched by control kind in `handleCustomDraw`:
  the **toolbar** (`ToolbarWindow32`) writes the `NMTBCUSTOMDRAW` button colors (`clrText`/`clrBtnFace`/
  `clrBtnHighlight`/`clrHighlightHotTrack` from `themedToolbarColors`) and returns
  `CDRF_NEWFONT|TBCDRF_USECDCOLORS|TBCDRF_HILITEHOTTRACK`; the **trackbar** (`msctls_trackbar32`, a payload
  with no color fields) `FillRect`s its channel + thumb (`TBCD_CHANNEL`/`TBCD_THUMB` → `themedTrackbarColors`,
  border groove + accent thumb) and `CDRF_SKIPDEFAULT`s those parts; the **header** (`SysHeader32`, the
  listview column band — its HWND captured via `LVM_GETHEADER`) fills its cell + sets the fg/bg via the HDC.
  New pure host-tested helpers `themedToolbarColors`/`themedTrackbarColors` in `win32_theme.zig`; the
  GDI write-back / FillRect paint is win32-only (verified on real Windows). OPEN_QUESTION on the header:
  its notification routes to the listview parent, so delivery to our wndproc likely needs listview
  subclassing — the handler + HWND match are in place for when it arrives (see the slice guess-list).
## prism — TTF advance-width convergence: one source of truth for measure vs. raster (2026-06-30, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **TTF advance convergence** (01KW9S7) — the glyph-atlas *measure* path (`measureText` / the `FontMetrics`
  `textWidth` seam) and the ttf *raster* path (`rasterizeGlyph.advance`, which places ink and drives the
  integer pen step) must agree on every glyph's horizontal advance, or text measures one width and rasterizes
  at another (overlap/gaps). They agreed by construction but nothing **locked** it. Introduced
  `TtfFont.advanceGidPx`/`advancePx` — the single source of truth for whole-pixel advance
  (`clamp(round(hMetrics(gid).advance · scaleFor(px)), 0, 255)`) — and routed `glyph_atlas.fromTtf`'s per-glyph
  entry advance, the fallback (`.notdef`) advance, and the baked-space advance through it (behaviour-preserving:
  the same float expression `rasterizeGlyph` already used, named once). Locked with host-unit convergence
  tests: the atlas's stored advances are re-derived independently via the font (canonical helper AND a fresh
  `rasterizeGlyph` rounding) and asserted equal per glyph; `measureText(str) == Σ advancePx`; fallback + baked
  space converge too. Noted divergence (documented, not a regression): an UNbaked space falls back to the
  `round(px/4)` heuristic, which does NOT match the font's real space advance — `default_codepoints` includes
  U+0020 for exactly this reason. (The broader lift — embed a `prism.ttf` asset, bake a per-codepoint atlas,
  thread `drawTextAtlas` into the freestanding present path — remains open; see `rendering-projections.md`.)

## prism — ContextMenu per-child cap attenuation (the membrane down the menu tree) (2026-06-27, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **ContextMenu per-child capability attenuation** (01KW18218) — a branch's children may now carry their OWN
  caps via the new `ContextMenuItem.sub_items: []const Item` field (a cap-carrying submenu, distinct from the
  neutral, cap-agnostic `menu.MenuItem.children`, which is left untouched and still opens children at `PUBLIC`).
  On `openSubmenu`, each child's declared cap is **attenuated against the parent branch's cap**
  (`attenuateChildCap`): a branch can only delegate authority it itself holds, so a child may require AT MOST
  the parent's cap (`capSubset`: `PUBLIC` ⊆ everything, a cap ⊆ itself, two distinct non-public caps
  incomparable — the honest minimal lattice for opaque single-token caps). A child whose cap exceeds the
  parent's (over-broad / forged) is rewritten to the `UNREACHABLE` sentinel: it stays visible in the
  projection (projection==enforcement) but can never be invoked — `activate` fails closed on it even against a
  malformed `CapSet` that holds the sentinel. Attenuation re-applies at EVERY open, so the membrane **composes
  down arbitrarily deep nesting** — narrowing an intermediate (e.g. an `Item` declaring `PUBLIC` under a cap-7
  parent) restricts its whole subtree. `Item.isBranch()` now keys off `sub_items` OR `menu_item.children`, so a
  `sub_items`-only branch gets the `▶` indicator, the `scroll` semantic verb, and the open/close key routing.
  Host-unit covered (`zig build test`): the lattice helpers, the on-open attenuation of in-scope/PUBLIC/forged
  children, a forged child refusing to fire even when its declared cap is held, the empty-`sub_items`
  (not-a-branch) and lifetime (attenuated COPIES land in the caller buffer; source declarations unmutated)
  red-team cases, and 3-level deep-nesting (authority preserved vs. narrowed-at-intermediate). Resolves the
  prior PUBLIC-children OPEN_QUESTION (the cap binding lives in `ContextMenuItem`, not the neutral model — so
  `menu.MenuItem` stays cap-agnostic for the win32 `HMENU` path). Exported via `prism.ctxAttenuateChildCap` /
  `ctxCapSubset` / `CTX_CAP_UNREACHABLE`.

## prism — win32 NM_CUSTOMDRAW themed tree/list rows (2026-06-27, `main`)
Prism gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **owner-draw themed common controls (`NM_CUSTOMDRAW`)** (01KW18214) — the WM_DRAWITEM themed-button path
  (entry below) has a sibling for the comctl32 classes that can't be flipped to `BS_OWNERDRAW`: a `SysTreeView32`
  / `SysListView32` carrying a `Theme` override now paints its rows in the theme's colors instead of the OS
  system colors. The parent steers the custom-draw protocol in `WM_NOTIFY`: `CDDS_PREPAINT` → `CDRF_NOTIFYITEMDRAW`,
  `CDDS_ITEMPREPAINT` → write `clrText`/`clrTextBk` from `themedItemColors(theme, selected)` (`theme.fg` on
  `theme.bg` normally; `theme.bg` ink on a `theme.accent` fill when selected — the same inversion a pressed
  button uses) then `CDRF_NEWFONT`. New `TreeView.theme`/`TableView.theme` fields (mirroring `Button.theme`)
  propagate the override through the descriptor; the realize path flags the entry `themed_customdraw` only when
  a theme is set, so a no-theme control falls through to the OS visual style. Pure mapping (`themedItemColors`)
  + the x64 `NM{TV,LV}CUSTOMDRAW` ABI layout are host-unit covered; the GDI write-back is win32-only (verified
  on the windows cross-build + a host/windows offset check). Whole-row theming only — per-subitem (column)
  custom-draw + the other custom-draw-capable controls (trackbar/toolbar/header) are follow-ons.

## prism — native-render glyphs + measure chrome + win32 backend wave (2026-06-26, `main`)
A parallel fan-out advancing the Projection-2 (self-rendered) and Projection-3 (win32-hosted) arcs. Full prism
gate (`zig build test` + the `-Dtarget=x86_64-windows-gnu` cross-build) green.
- **Geometric primitives in the S5/S9 controls** (01KW1P) — `fillTriangle`/`strokeLine`/`fillCircle` (from
  01KW1FGEK) replace the `fillRect` approximations across 8 controls: combo/picker/date drop-arrows + numeric/
  time spin chevrons → triangles, tag `×` → crossing strokes, tree branch markers + indent guides → strokes,
  Radio + avatar → discs (`fillCircle` + `strokeCircle` ring). CellAdapter fallback untouched (dual-mode
  preserved); the one corner-pixel avatar test moved to an interior sample.
- **PixelMetrics threaded into the native MEASURE pivot** (01KW1N1) — `LayoutContext.pixel` + the
  `nativeControlH`/`nativeIndicatorH` helpers add bevel + pad chrome to the measured row, fixing the
  sliver-button (a native button measured `line_height` px tall and the bevel ate it). 9 controls updated; the
  cell projection is byte-identical (`pixel == null` → bare `line_height`). New `pixel_surface.layoutContextNative`
  factory injects the metrics without changing the existing `layoutContext` signature.
- **win32 backend enrich** — List native selection (`LBN_SELCHANGE`→`setSelected`, `LBN_DBLCLK`→confirm;
  01KW1820W); native-mode pointer wiring (`WM_LBUTTONDOWN`→`hitTest`→`pointerDown`; 01KW1820E); TabControl
  per-page show/hide HWND cache, no full-subtree re-realize per switch (01KW18210); a Rebar/ReBarWindow32
  ToolBar container, new `rebar.zig` (01KW1820K); owner-draw composites made interactive — click-forward
  through the pointer path, `owner_draw=true` on 18 composites, `WM_NOTIFY` TVN/LVN cursor routing +
  `TreeView`/`TableView` `fromControl`+`setCursor` (01KW1820R; incremental `sync()` content diff + a fuller
  owner-draw font deferred as follow-ons).
- **MessageBox ↔ ModalState** (01KW18128) — verified already wired into the OverlayLayer host loop (200a1ff):
  the modal renders last as a surface painter (wins every cell it covers) and keys route to `modal.step` while
  open. No new code; the integration + tests + export confirmed against HEAD.

## prism — pixel dispatch recurses the control tree: native frames + cell/native children compose (2026-06-26, `main`)
Closed the gap S1/S6/S9 flagged: the Projection-2 pixel dispatch (`render/pixel_surface.zig`) was **flat** —
it painted the ROOT (if native) then `else` flushed the whole `CellAdapter` for the entire tree, so a native
container (Border/GroupBox/Card/TabControl/SplitView) wrapping a child could not paint its frame natively AND
descend into / rasterize its children. Native containers were only correct in isolation. The dispatch now
**recurses** the control tree (`paintControl`/`paintControlPolicy` → the shared `paintNode` walk).
- **`paintNode`** — per node, resolve the backend (the pure `hasPaint()` seam for `paintControl`, or the S7
  `BackendPolicy` for `paintControlPolicy`). A native node paints its OWN frame clipped to its arranged pixel
  rect, then descends into `children()` (each child independently native-or-cell). A cell node/subtree is
  rasterized through the adapter at its region. Three invariants: **clip nesting** (`clip ∩ node.rect`, so a
  child can't paint outside its parent — proved by a child-arranged-past-the-parent test), **no double-flush**
  (an `ancestor_flushed` flag: a cell region is flushed by the topmost covering cell node; a native descendant
  under a cell parent still overpaints — native > cell > native composites), **dual-mode** (backend is
  per-surface, so a force-cell/cell-theme surface never enters the recursion — the root takes the single
  whole-surface flush, **byte-identical** to the legacy flat path, asserted via `expectEqualSlices`).
- **`CellAdapter.flushRegion(PixelRect)`** — rasterizes only the cells covering a pixel region (snapped
  outward to cell boundaries); `flush()` is now `flushRegion` over the full surface, so the recursion and the
  flat fallback share one rasterizer. The cell-subtree-under-a-native-parent path: the caller renders the
  whole cell tree into the adapter up front (unchanged contract), and the dispatcher flushes only the child's
  region.
- 5 host tests: (a) native frame + cell leaf → frame native AND text rasterized inside; (b)/(b′) native frame
  + native child → both native, child clipped inside the parent (incl. an out-of-bounds child clipped away);
  (c) 3-deep native>cell>native composites; (d) fully-cell tree byte-identical to the flat flush. Full prism
  gate (`zig build test`) + the `-Dtarget=x86_64-windows-gnu` cross-build green. The container paint-body
  comments (border/group_box/card/tab_control/split_view) updated from "descent not yet wired" to wired;
  rationale + the remaining arrange-unit contract for a REAL mixed tree (an S10 open-question) in
  `rendering-projections.md` §"The native-widget arc".

## prism — RemotePane: the cross-process semantic-projection consumer becomes a control (2026-06-25, `main`)
The prism-pure heart of the M2 "tree-into-app" consumer — `ReconNode` + `reconstruct(bytes)` + render — **moved into prism** from `user/semview_core.zig` (it only ever imported `prism`: `SemWireReader`, `Surface`, `Role`, `Verb` — no syscalls/crt0), so prism and the Enix `semview` pager now share ONE consumer core (no duplication). `user/semview_core.zig` is a thin re-export driver; `user/win/semview.zig` + its host fixtures (the `ok 46` cap-gate proof) are unchanged.
- **`render/remote_pane.zig`** (in `controls/`): the render generalized to a clip-to-rect form `renderInto(nodes, surface, rect)` — origin-anchored at `rect.{x,y}`, `drawText` clipped at `rect.x+rect.w`, rows truncated at `rect.y+rect.h`; `renderToSurface` is the `{0,0,w,h}` special case.
- **`RemotePane`** — a `Control` holding a remote `(handle, cap-set)`; `setProjection` reconstructs host-paged PUBLIC bytes into a fixed node buffer; renders the reconstructed tree clipped to `control.rect`. An `owner_draw` composite (no native-widget map); `children()` returns empty (the remote tree is reconstructed DATA across the boundary, not live child `Control`s); addresses by handle, not focus (audit A5).
- Barrel: `prism.RemotePane` + `prism.remote_pane`. 8 host tests incl. the cap-gate-by-construction property (a non-owner cap-set yields no secret bytes in the rendered pane) + the owner-sees-secret redaction revert-proof + clip-at-boundary + empty-projection. The Enix-side adoption (the embed arc S1–S3) is in Enix's `CHANGELOG.md`.

## prism — host-library breadth fan-out: submenu cascade · RichText · Repl out_sig · caret-width · popup scroll · TTF→atlas (2026-06-25, `main`)
A 5-slice parallel fan-out (worktree-isolated agents, each gated on `zig build test` + the
`-Dtarget=x86_64-windows-gnu` cross-build), filling the genuine remaining cell-side/host-testable breadth.
All five merged to `main`, full prism gate + cross-build green, and the Enix `-Dtest=true` build (prism
compiles into the ring-3 ELFs) recompiles clean.
- **ContextMenu submenu cascade** (`controls/context_menu.zig`) — invoking a branch item now opens a child
  `ContextMenu` pushed into the same `OverlayLayer`, right-cascade-anchored (`subRectFor`, flips left on
  overflow): `openSubmenu`/`closeSubmenu`/`onKeyInOverlay` (Right/Enter open, Left close, leaf-Enter fires +
  returns the dismiss signal) + a `▶`/`>` branch indicator. Child storage is **caller-owned** (Zig can't
  embed `?ContextMenu` by value — infinite size; the host keeps a stable `var child_cm`, mirroring the
  overlay's caller-owned-`*Control` pattern — zero interior alloc). Cap discipline: the branch's own cap
  gates the open; children inherit PUBLIC (the neutral `MenuItem.children` model is cap-agnostic — per-child
  attenuation is a noted follow-on, a breaking change to the model). 10 host tests. (`b21c02d`)
- **RichText styled-run control** (`controls/rich_text.zig`, new) — inline text as a sequence of
  `{text, fg, bg}` runs, each drawn in its own cell attributes (renders via `putCluster` so the run `bg`
  threads through, which `drawText` can't carry); wide-glyph clip at run + rect boundaries; semantic
  role=label. Native label hint returns the first non-empty run's text (full concatenation needs an
  allocator `widgetFn` lacks — noted). 15 host tests. (`43c9985`)
- **Repl `out_sig` + Console Unicode caret-width** (`controls/repl.zig`, `controls/console.zig`) — `Repl`
  gains the TextArea/TextInput reactive-output idiom (`out_sig: ?*Signal([]const u8)` + `bindOutput`, set to
  the last submitted command, empty-skip mirroring `pushHistory`); the Console input caret advances by
  `unicode.displayWidth` instead of unit count, so double-width CJK/emoji land the caret correctly. 7 host
  tests. (`ecde917`)
- **CompletionPopup scroll window** (`controls/completion_popup.zig`) — `scroll_offset` + `scrollToCursor`
  (mirrors `TableView`) keep the selection visible as the cursor moves past `max_visible`; render iterates
  the scrolled slice with absolute-index accent. 8 host tests. (`fede881`)
- **TTF→`GlyphAtlas` generation + binary-search lookup** (`render/glyph_atlas.zig`) — `fromTtf(alloc, font,
  px, codepoints)` rasterizes a single-row coverage atlas (default set ASCII + Latin-1 Supplement + Latin
  Extended-A = 319 cps) through the existing `render/ttf.zig` rasterizer, as an alternate constructor that
  leaves every consumer call-site unchanged; `entries` are now emitted sorted and `lookup` is a binary
  search (replacing the linear scan). Single-row chosen (multi-row would need a consumer-visible per-entry
  `v_start`); tested against an in-memory synthetic sfnt (full rasterization path, no checked-in `.ttf`).
  5 host tests (820 total pass). (`47dff53`)

## prism — ASCII/cell bevels collapse to one uniform color (the invisible-`]` / black-edge fix) (2026-06-21, `main`)
- **`core/theme.zig` `bevelCell()`** + the five bevel-drawing controls (`Button`, `Checkbox`, `Card`,
  `GroupBox`, `Border`) no longer ink two-tone bevel chrome on the cell/ASCII projection. The old contract
  inked a bevel's lit edge in `bevel_light` and its shadow edge in `bevel_dark`; on the default theme
  (`bevel_dark = .black`, `bg = .black`) every shadow edge painted **black-on-black = invisible** — a
  Button/Checkbox's trailing `]` vanished, and Border/GroupBox/Card showed only their top/left edges (their
  bottom/right frame went missing on a black bg). On metal the prismdemo Run button read `[ Run` with no
  closing bracket.
- **Ruling:** elevation light/dark shading is a *pixel-projection* affordance (real beveled edges); on an
  ASCII cell grid a two-tone frame only ever reads as a bug. So the cell projection ignores elevation and
  draws flat in ONE color — **frame controls (Border/GroupBox/Card) in the `border` token** (their `.flat`
  identity, the ruled visible-border look), **bracket controls (Button/Checkbox) in `bevel_light`** (the
  already-visible lit token, so the `[` is unchanged and the `]` becomes visible to match). `theme.bevel()`
  is **kept** for a future pixel-native renderer; VB-for-DOS drop-shadows are a separate later ASCII nicety.
- Host tests rewritten to the uniform contract (the old two-tone raised/recessed assertions become
  "elevation-independent, uniform color"); full prism `zig build test` green. Metal-verified on the 1000HA
  (`[ Run ]` complete, full green window borders).

## prism — chrome bar/tab layout calculators (the convergence geometry source) (2026-06-20, `arm-uconsole`)
- **`core/theme.zig` chrome layout calculators** — `barLayout(ChromeGeometry, width) → BarLayout` (✕ button
  square, title-glyph origin, glyph inset) + `tabStripLayout(ChromeGeometry, width, ntabs) → TabStripLayout`
  (equal-width tab boxes, `tabIndex`, remainder rides the last tab) + `chrome_glyph_inset`. Pure region
  functions, 5 host tests, exported via `core/core.zig` + the `prism.zig` barrel. These are the SINGLE
  authoritative source for the compositor's SSD title-bar geometry — Enix's `user/theme.zig` mirrors them
  (prism-free, since theme.zig links into prism-free binaries) and `user/win/theme_bridge.zig` host-asserts the
  mirror agrees region-for-region (the geometry half of chrome convergence; the token half converged earlier
  via `defaultFromPrism`). Width-parametric, so pane-offset (DM24b b-1c) geometry is already supported.

## prism — win32_window is now a thin host over WindowView + dynamic controls (2026-06-20, `arm-uconsole`)
- **`win32_window.zig` rewritten as a thin host over `WindowView`/`WindowVM`** (~160 lines of inline handlers +
  file-scope globals → ~75 lines of pure host wiring): `try view.init(&vm, alloc)`, wire the retitle callback
  (`vm.retitle_fn`/`retitle_ctx = &window`), `present(view.root())`, pump, `view.deinit()` before
  `w.deinit()` (correct lifetime — the View releases subscriptions + its arena before the window). All layout/
  handlers/bindings now live in the View; menus (native `MessageBox`, own the HWND) stay a host concern.
- **`WindowView.init` made fallible with an allocator** (`init(self, vm, alloc) !void`, all call sites updated)
  + the **third grid cell populated with a real `TreeView`** (src/ expanded, 4 rows) **+ `TableView`** (Name/Size,
  2 rows), backed by a View-owned inline `ArenaAllocator` (freed in `deinit`); node data is View-inline so the
  controls' caller-supplied slices outlive them without extra heap. Two new revert-proofs guard the dynamic-
  control wiring (remove it → `rows.len == 0` → fail), incl. a semantic-face check (the TableView exposes 2
  `.listitem`s). 785/785 host tests, cross-build clean. **Deferred:** thread `vm` to the host so `onMenuOpen`
  can `vm.announce` (currently a no-op, was decoration); re-add the `Card` owner-draw control to the third cell.

## prism — win32 GUI exes default to the Windows subsystem (no console window) (2026-06-20, `arm-uconsole`)
- **`build.zig`:** the win32 GUI executables (`win32_window`, `win32_gallery`) now build with the **`.Windows`
  linker subsystem by default** — no spurious console window pops up beside the GUI (`exe.subsystem = .Windows`,
  scoped to `.win32` examples on a Windows target). Add **`-Dwin32console=true`** to flip them back to
  `.Console` so a developer gets a console for `std.debug.print`/stdout debug output. Verified by reading the
  PE subsystem byte (offset PE+0x5c): 2=WINDOWS by default, 3=CONSOLE under the flag; the headless/cell/fb/
  terminal tools (`projections`, `gallery`, `cell_gallery`, `fb_gallery`, `dashboard`, `live_gallery`,
  `runapp_demo`, `a11y_reader`) correctly stay CONSOLE. (The runtime `AllocConsole()` opt-in is noted as a
  future "attach-on-demand debug overlay", not a replacement for the build-time knob.)

## prism — Views across three projections + win32_window factored (2026-06-20, `arm-uconsole`)
- **One View, all three hosts.** New thin hosts `examples/cell_gallery.zig` + `examples/fb_gallery.zig`
  render the SAME projection-agnostic `GalleryView` (from `gallery_view.zig`) through the **cell** and
  **framebuffer** projections — `var vm = GalleryVM.init(); view.init(&vm, alloc); <projection>(view.root())`,
  no per-control plumbing, the View file unchanged — proving the Views format is projection-agnostic beyond
  win32 (the "one View, all hosts" claim).
- **`win32_window` factored into a View** (`examples/win32_window_view.zig`: `WindowVM` + `WindowView` + 4
  host tests). Resolves the deferred case where a handler retitles the host `Window` (which fought a View's
  `ctx = self` contract): the VM holds an **opaque retitle callback** (`retitle_fn: ?*const fn(?*anyopaque,
  []const u8) void` + `retitle_ctx`), wired by the host after `view.init` — so a command reaches both the
  View state AND the window, and the View stays platform-free (no `win32` import, host-testable). Revert-proof:
  null the callback → the retitle can't reach the window → the test fails. 783/783 host tests, cross-build 21/21.
  **Deferred:** make `win32_window.zig` itself a thin host over `WindowView` (2-line wiring); add
  `TreeView`/`TableView` to `WindowView`'s third cell (needs `init(…, alloc) !void`).

## prism — win32 control gallery ported to the Views format (2026-06-20, `arm-uconsole`)
- **The win32 control gallery is now a View** (`examples/gallery_view.zig` + thinned `examples/win32_gallery.zig`).
  Ports the gallery demo from the inline/file-scope-`g_*` style to the **View + typed view-model** format
  (`views.md`): a `GalleryVM` (typed signals + command methods, the double-buffered text-signal pattern)
  + a `GalleryView` that owns the whole control subtree, stores the received `*VM`, exposes `root()`, and has
  a `deinit()` that unbinds every subscription (zero dangling subs after teardown — proven). The interactive
  units (counter buttons, checkbox, slider+progress on a shared signal, radio group, combo) became VM
  signals + commands bound in the View; commands reach the VM via the opaque `control.ctx`/`Action.handler`
  wiring (no `@fieldParentPtr`). `win32_gallery.zig` is reduced to a thin native host: `init` the View,
  `present(view.root())`, pump — the win32 native projection (manifest/rc, owner-draw, comctl32-v6) unchanged.
  **The View imports only `prism` — projection-agnostic**, so the cell/framebuffer hosts can reuse it
  verbatim. Host-tested via a new `gallery_view` test root (examples aren't otherwise in the test build),
  incl. a **revert-proof**: invoking the +button's action reaches the VM through `control.ctx` — remove the
  ctx wire and it can't. 779/779 host tests, `-Dtarget=x86_64-windows-gnu` cross-build clean.
  **Deferred:** `win32_window.zig` (its handlers retitle the host `Window`, so `ctx=the Window` fights the
  View's `ctx=self` contract — needs the host `Window` threaded through the VM); hosting `gallery_view` from
  the cell + framebuffer projections too (to prove "one View, all hosts" beyond win32).

## prism — glyph-atlas font backend (proportional text) (2026-06-20, `arm-uconsole`)
- **Glyph-atlas font backend** (`render/glyph_atlas.zig`) — the variable-advance follow-on to the 8×16
  bitmap font, plugging into the live `FontMetrics`/`PixelSurface` seam. A pre-baked u8 **coverage sheet**
  (0=transparent…255=opaque, anti-aliased) + a per-glyph `GlyphEntry` metrics table (codepoint, atlas
  u_start, w/h, bearing_x/y, advance). `drawTextPixelAtlas` renders proportional text (the pen advances by
  each glyph's own `advance`, not a fixed cell), `measureText` sums advances, `blendRgba` blends coverage
  against fg/bg. The atlas is a `[]const u8` comptime-const — a caller pre-bakes it (by hand or a future TTF
  rasterizer); **no runtime rasterizer, no allocation** at the atlas level. Behavior-preserving: the
  `FontMetrics` interface + the existing `font8x8`/`font8x16` bitmap path + `CellAdapter` are untouched
  (atlas is documented as cell-grid-incompatible — variable advance and a fixed cell stride don't compose).
  13 host tests incl. the revert-proof (`"iW"` measures 13 px proportional vs 16 px fixed-cell — fails if
  the fixed path is restored). 771/771 host tests, `-Dtarget=x86_64-windows-gnu` cross-build clean.
  **Deferred (seam documented):** the runtime TrueType rasterizer (`GlyphAtlas.init(alloc, ttf_bytes,
  size)` fills the same struct; every call site unchanged), a `FontMetrics.glyphDraw` ctx pointer for
  in-seam atlas draws, multi-row atlas packing, and a binary-search glyph lookup.

## prism — 8×16 font, owner-draw themed Button, chrome geometry bridge (2026-06-20, `arm-uconsole`)
A fan-out wave (host-tested + `-Dtarget=x86_64-windows-gnu` cross-build green):
- **8×16 bitmap font + selectable `font8x16_metrics`** — a taller, legible glyph set past the 8×8 default,
  selected through the live `FontMetrics` seam (the pixel `Surface` backend's metrics indirection). `present`
  rasterizes at the 16-tall pitch; the `CellAdapter` tiles at the 16-px cell height. The Enix consumer is
  `prismdemo -Dbigfont` (recorded Enix-side). The TTF→atlas backend is the named follow-on the seam exists for.
- **owner-draw themed Button (`WM_DRAWITEM`)** — the native win32 Button now has a themed owner-draw path: the
  control's prism `Theme` paints the button face/border/pressed state instead of the default comctl32 chrome,
  so a native projection matches the cell/framebuffer projections' theme. (Distinct from wave-3's owner-draw
  *composite click* hit-test.)
- **chrome geometry bridge (the SAFE half of chrome convergence)** — a shared `ChromeGeometry` contract +
  `theme_bridge` so the compositor's SSD title-bar geometry and prism's `Theme` derive from one source
  (`defaultFromPrism()` == the Enix `user/theme.zig` default, host-bridge-tested). Behavior-preserving: the
  compositor chrome renderer is untouched this wave; the full TitleBar-rendered-through-prism convergence is
  the follow-on (now unblocked by the pixel-Surface present path).
- **richer prismsh `Repl` reuse** — the prism `Repl` control's history/completion is reused by the Enix
  windowed shell (the Enix wiring is recorded in Enix's `CHANGELOG.md`).

## prism — fan-out wave 3: TextInput multi-line, TreeView/TableView `.field`, NumericUpDown native (2026-06-19, `arm-uconsole`)
- **TextInput multi-line** — `multiline` mode: Enter inserts `\n`, Up/Down navigate lines preserving visual
  column, line-scoped Home/End, `measure`/`render` lay out N rows; single-line path preserved.
- **TreeView / TableView `.field` semantic face** — each tree node / table cell projects a `.field`
  (role/name/value) in `semanticView`, so an a11y/agent consumer reads labelled fields, not a row blob.
- **NumericUpDown → native msctls_updown32** — the multi-HWND buddy-EDIT realize map (`buddy_hwnd`,
  `UDM_SETBUDDY`/`UDM_SETPOS32`, `UDN_DELTAPOS` routing); **List native selection** (`LBN_SELCHANGE` →
  `setSelected`); **owner-draw composite click** (`WM_LBUTTONDOWN` → `invokeAction`). (ToolBar + sub-cell
  owner-draw hit-test deferred; updown constants in the guess-list for the next real-Windows pass.)

## prism — fan-out campaign: virtualization, full Unicode, pixel backend, a11y, native scrollbar, control deepening (2026-06-19, `arm-uconsole`)
A parallel fan-out wave of library tails (all host-tested + `-Dtarget=x86_64-windows-gnu` cross-build green):
- **TreeView / TableView virtualization** — windowed visible-range render (`scroll_top` + overscan; full
  content extent still reported to `ScrollViewer`); large datasets render only the viewport. 10 host tests.
- **Full UAX-#29 grapheme segmentation** (`text/unicode.zig`, Unicode 15.1) — all rules GB1–GB13 + GB999,
  Hangul LV/LVT, InCB Indic conjuncts (GB9c), Extended_Pictographic ZWJ (GB11); the `charWidth`/
  `GraphemeIterator` seam unchanged. 22 vectors (20 verbatim from GraphemeBreakTest). Property-table gaps
  (rarer Indic scripts, full ext-pic set) ride a `gen-unicode.py` resync — conservative-correct meanwhile.
- **Pixel `Surface` backend** (`render/pixel_surface.zig`) — pixel-native `fillRect`/`blit`/`drawTextPixel`
  + a `CellAdapter` bridging the cell render vtable to pixels + a `FontMetrics` seam for a future TTF atlas.
- **`A11yReader`** (`semantic/a11y_reader.zig`) — an AT-style consumer over `semanticView`: a flat
  reading-order transcript (role/name/state/cap-attenuated verbs); load-bearing structural-redaction guard
  (a secret subtree's name never reaches the sink). Proves a11y + agent-substrate share one cap-gate.
- **ScrollBar → native `SCROLLBAR`** (win32, the named open native item) — own `WidgetKind.scrollbar`
  (exhaustiveness-guarded across `mappedClass`/realize/`sync`/`wndProc`), `SetScrollInfo` proportional thumb,
  `WM_HSCROLL`/`WM_VSCROLL` routed by kind. (SBS_*/SB_*/SIF_* guess-list recorded for the next real-Windows
  pass; NumericUpDown/ToolBar deferred — need a multi-HWND buddy realize map.)
- **TextInput** — mid-text caret, shift-selection (inverted render), in-toolkit cut/copy/paste (Ctrl-X/C/V).
  Multi-line + OS-clipboard bridge deferred.
- **SplitView pointer-drag**, **PropertyGrid inline editing** (TextInput inlay + commit/cancel),
  **TextArea `out_sig`** (multi-line value carrier).
- **ContextMenu submenu expansion** (branch items → nested overlay menu) + new **`CompletionPopup`**
  (floating candidate list, the Repl/completion seam).
- **Multi-window measure-font threading** — `LayoutContext` now carries a `(textWidthFn, text_ctx)` pair;
  the win32 backend's module-level `measure_font` global is gone (per-window `WinMeasureCtx`). Layout-protocol
  change, all call sites swept; `ctx.textWidth(str)` call-shape preserved via a method.
- **List selection model** (`selected` + `Signal(usize)`, up/down + confirm), **ScrollViewer row-band scratch**
  (viewport-sized, not full-extent), **WrapPanel** cap-graceful break-table (>256 children).

## prism — control-deepening tails: TableView sort, ScrollViewer gutter, MessageBox modal (2026-06-19, `arm-uconsole`)
- **TableView column sort** — clickable headers (`clickHeader`/`'s'` key) toggle asc/desc, building a stable
  row-index permutation (`std.sort.block`; caller `rows` never mutated); the active header shows a `▲`/`▼`
  (`^`/`v` ascii7) indicator.
- **ScrollViewer scrollbar gutter** — `show_scrollbar` renders an inline proportional vertical thumb (the
  `ScrollBar` glyph convention) from the scroll offset/extent, narrowing the content blit; default off.
- **MessageBox `ModalState`** — a cell-backend (non-terminal) modal state machine (`init`/`render`/`step`/
  `isDone`) over the existing `classifyKey`/`moveFocus`/`resultAt` helpers, so a cell/framebuffer app pops a
  modal via the wave-7 `OverlayLayer` (no TTY). 15 new host tests.

## prism — the structured-wire semantic encoder (`SemanticWire`) (2026-06-19, `arm-uconsole`)
`semantic/wire_sink.zig` — a structured-wire encoder sink (sibling to the test-only `SemanticText`): it
emits TYPED `open`/`tomb`/`close` events (role/state/name + cap-attenuated verbs as enum values, not
`@tagName` strings) with `serialize`/`Reader` for a paged byte stream. Allocator-free (`.bss` + `FixedBuf`
clamp). The cross-process projection format — the wire-side answer to "don't flatten structure at a
boundary" (the text sink stays a debug/test projection). Host-tested; re-exported as `prism.SemanticWire`/
`SemEvent`/`SemEventKind`/`SemWireReader`. (Landed with the Enix M2 slice-1 adoption — the compositor runs
`semanticView(caps, SemanticWire)` and pages it over `WIN_SEM_READ`.)

## prism — legible `font8x8` (2026-06-19, `arm-uconsole`)
`render/framebuffer.font8x8` now ships the full printable-ASCII set (0x20–0x7E) — the public-domain
`font8x8_basic` VGA-ROM glyphs (Daniel Hepper's PD project / Marcel Sondaar's PD VGA ROM), transcribed
verbatim + bit-reversed once for this `BitmapFont`'s MSB-first `present`. Box-drawing glyphs + the tofu
fallback retained. Makes the cell→framebuffer present (host `runApp` window mode + Enix M1 windowed prism)
render readable labels instead of tofu blocks. Host-tested glyph assertions; both gates green. (Landed
with the Enix M1.5 adoption.)

## prism wave 8 — reactivity + theming deepening (2026-06-19, `arm-uconsole`)
Host-fast deepening tails (gates green; 540→556 tests):
- **Computed/derived signals + two-way binding** (`reactivity/computed.zig`, `reactivity/two_way.zig`) —
  `Computed(T)` derives a memoized value from explicitly-declared source signals (recompute only on a
  declared source change; itself subscribable, with teardown); `TwoWay(T)` keeps two `Signal(T)`s in sync
  with a re-entrancy guard. Bridged by a minimal `Control.on_invalidate` hook (one nullable fn-pointer) so
  non-Control reactive nodes are first-class without changing `Signal`'s subscriber type.
- **Theming deepening** — `density` now seeds default panel spacing (StackPanel `spacing: ?u16`, Grid
  `spacing_col/row: ?u16`; `null` resolves from `theme.density.gap`, an explicit value incl. 0 wins; panels
  gained a `theme` field set before measure; the `classic` preset's gap=1 is the first consumer);
  `theme.fillBackground(s, rect)` now actually paints `theme.bg` (panels call it before children render).
- **Control follow-ons** — ProgressBar gains `indeterminate`/marquee mode (a `tick()`-advanced band) +
  `.vertical` orientation; Checkbox gains a recessed/raised mark-box `elevation` bevel (`bevel_dark`/
  `bevel_light` tokens; `.flat` default, ASCII marks only).

## prism wave 7 — overlay layer, runApp, Console/Repl, win32 native enrich + owner-draw (2026-06-19, `arm-uconsole`)
The second fan-out wave: the first paint-above-tree subsystem, the multi-projection entry point, the
shell's reusable core, and the native projection's completion. Host-tested + Windows cross-build green.
- **Overlay / z-layer** (`render/overlay.zig` → `prism.OverlayLayer`) — a fixed-depth stack of
  `{ control, rect }` entries rendered OVER an already-painted Surface (last-painted-wins) and hit-tested
  top-down BEFORE the main tree; absolute coordinates (same space as arranged rects); the layer is a pure
  mechanism, dismiss/modality policy stays with the host. First consumers: **ContextMenu**
  (`context_menu.zig`, over the neutral `menu.MenuItem` model, cap-checked activate), **Popup/Flyout**
  (`popup.zig`, anchored transient container, host-owned light-dismiss), **Tooltip** (`tooltip.zig`,
  hover-triggered label, edge-flip + clamp).
- **`runApp` — the multi-projection entry point** (`backends/run_app.zig` → a new backend-layer `prism_app`
  module; core stays backend-free). `runApp(buildTree, .{ .mode })` builds the platform-free tree once and
  dispatches to `Mode.{terminal,window,native,semantic}`, comptime-gating backends per target (win32 only
  on Windows; an Enix present seam stubbed for a later wave). `window` mode = cell→pixels via
  `framebuffer.present` to an in-memory `Framebuffer` (the exact path Enix M1 reuses; `--ppm` dumps it).
  `examples/app_tree.zig` lifts ONE shared tree; `dashboard` + `runapp_demo` both drive it; the same source
  is now presentable terminal / framebuffer / native / cap-gated-agent — four ways from one tree.
- **Console + Repl** (`controls/console.zig`, `controls/repl.zig`) — the shell's reusable core: a
  fixed-capacity scrollback ring + an editable input line (submit→`on_submit`, scroll Up/Down/PgUp/PgDn,
  auto-follow unless scrolled up) and a Repl wrapping it (command-history ring with Up/Down recall, a
  suffix-only Tab completion seam, `on_eval`). No allocator dep — freestanding-safe for the Enix shell.
- **win32 native enrich + owner-draw fallback** — TreeView→`SysTreeView32` + TableView→`SysListView32`
  report mode (new `.tree`/`.table` `WidgetKind` + node-forest/column-schema descriptors); and the
  **"drawn-controls-within-native"** owner-draw fallback: a composite (`widget == null`, `vtable.owner_draw`)
  gets a `PrismOwnerDraw` child whose WM_PAINT rasterizes the control's cell Surface to a top-down BI_RGB DIB
  (`SetDIBitsToDevice`) — "native where mapped, DRAWN where not", completing the native projection (the
  cell→DIB logic is host-tested in `render/framebuffer.zig`; win32 owns only the GDI plumbing). Flagged on
  Card/Calendar/PropertyGrid/NumericUpDown (one line each to opt more in). An **exhaustiveness guard**
  (else-less `WidgetKind` switches → a new variant is a compile error, never a silent blank) + the missing
  `InitCommonControlsEx`/comctl32 link landed too. Win32 struct-layout guess-list recorded for a Windows run.

## prism wave 6 — control breadth + the hit-test primitive (2026-06-19, `arm-uconsole`)
A fan-out wave adding 17 new cell-composite controls (each its own file, `widget = null` — no native
mapping yet; that's a separate win32 track) plus the pointer/hit-test core. Host-tested + Windows
cross-build green throughout; gallery example unaffected.
- **Layout / navigation** — `SplitView` (`split_view.zig`: two panes + a keyboard-driven divider, both
  orientations, `setRatio` API for the pointer-drag follow-on), `Accordion` (`accordion.zig`: a stack of
  expandable sections, single-expand or independent), `Breadcrumb` (`breadcrumb.zig`: a path trail with
  per-segment invoke actions), `Pagination` (`pagination.zig`: a bound `Signal(usize)` page strip),
  `Stepper` (`stepper.zig`: a wizard step indicator with done/current/pending states).
- **Display / chrome** — `Card` (`card.zig`: elevated bordered container w/ title), `Badge`
  (`badge.zig`: accent-colored count pill), `Tag` (`tag.zig`: a chip, optionally closable via a
  cap-checked action), `Avatar` (`avatar.zig`: initials box), `PropertyGrid` (`property_grid.zig`: a
  2-column name/value grid, read-only v1), `Spinner` (`spinner.zig`: a `tick()`-driven busy indicator,
  braille/ascii glyph tiers).
- **Editing / input** — `TextArea` (`text_area.zig`: `TextAreaTyped(max_lines, line_cap)` multi-line
  field — caret, insert/backspace/split/join, arrow+Home/End navigation, `on_change`).
- **Pickers** — `Calendar` (`calendar.zig`: a month grid; pure Sakamoto weekday math, never reads a
  clock; bound `Signal(u8)` selected day), `DatePicker` (`date_picker.zig`: `YYYY-MM-DD` header +
  embedded Calendar, `[`/`]` month step), `TimePicker` (`time_picker.zig`: HH:MM spinner pair, bound),
  `ColorPicker` (`color_picker.zig`: a palette swatch grid over the named ANSI colors).
- **Hit-test + pointer routing** (`input/hit_test.zig`, the library half of Enix M1.5 + the `runApp`
  window/native pointer modes) — `hitTest(root, x, y) → ?*Control` (topmost-under-point, depth-first over
  `children()` so hidden subtrees are excluded for free; structural groups absorb hits — red-teamed),
  `pointerDown(root, x, y, caps)` (hit-test → cap-checked `invokeAction`, never bypassing the cap), and
  `pointerMove(root, x, y, prev)` (moves the `hovered` flag, `invalidate(.visual)` on transition).
  `Rect.contains` (half-open) added to `core/geometry.zig`. Consumer contract: run measure+arrange
  before hit-testing.

## annex/prism — the semantic-UI substrate as a standalone Zig TUI library, slices 1–5 (2026-06-19, `arm-uconsole`)
The [[semantic-ui]] arc's sequencing ("prove it as a standalone Zig cell-backend TUI library first, then
adopt into Enix as the display-server DM4 GUI + automation-tree foundation") starts landing as real code.
Lives at `annex/prism/` (`annex/` = Enix's home for standalone in-between projects); own `build.zig`, host-
tested, needs Zig 0.16, route the WSL cache to `/tmp`. Design + rationale: Enix's `semantic-ui.md`.
- **Slice 1 — the layout keystone.** `Surface` (a cell buffer) + the `Control` Measure/Arrange/render
  vtable protocol + `StackPanel`/`TextBlock` + render-to-cells.
- **Slice 2 — the dynamic loop.** `Signal(T)` with the ruled **explicit bind-time deps** + three-level
  invalidation (measure/arrange/visual, cascading) — a changing signal invalidates only the bound node;
  plus the **`diffToAnsi` ANSI-diff compositor** emitting the minimal cell delta between two `Surface`s.
- **Slice 3 — the capability-shaped semantic projection.** Every `Control` carries `role`/`state`/`{verb,
  cap}` actions; `semanticView(cap_set)` walks the tree emitting only what a holder may observe + act on —
  **redaction-default** (unheld ⇒ omitted with its subtree), **opt-in tombstones**, **per-action
  attenuation**. Native vocabulary DERIVEd from ARIA, not an interop interface — the distinctive payoff.
- **Slice 4 — the interactive raw-mode loop.** `term.zig`: raw mode + alt-screen + window-size query +
  the live lay-out→render→diff→present-minimal-delta→swap loop, re-sizing each frame, every keypress
  updating a bound `Signal`. Kept *out* of `prism.zig` (the library stays platform-free + host-tested);
  compiled only under `-Dlive`. 20 host tests across slices 1–3; `zig build run` / `run -Dlive` demos.
- **Slice 5 — the correctness floor + the invocation half.** (a) **Grapheme/width text** — `unicode.zig`
  is the segmentation/width **seam** (`GraphemeIterator` + `charWidth`/`displayWidth` over isolated,
  comptime-checked range tables); a `Cell` now holds a whole grapheme cluster (not one `u21`), so
  combining marks + wide CJK + emoji (ZWJ sequences, regional-indicator flags) render correctly and
  measure counts columns not bytes. Hand-seeded v1 (Unicode 15.1) behind the seam; `tools/gen-unicode.py`
  regenerates the tables for a new Unicode release without touching the cell grid (the
  **cluster-cell ruling**: the representation is the expensive-to-retrofit decision, made now; the
  algorithm stays swappable). (b) **`Grid`** (`.fixed`/`.auto`/`.star` tracks, (row,col) placement) +
  **`Border`** (box-drawing decorator) + **focus/routed input** (`FocusRing` explicit tab order + a
  `Control.on_key` hook) + **`Button`** (a focusable interactive leaf that highlights when focused and
  invokes its cap-checked action on Enter/Space). (c) **Dirty-flag `Scheduler`** — runs only the dirty
  passes, skips a fully idle frame (no relayout/paint/present); drives the `-Dlive` loop. (d)
  **`invokeAction(node, verb, caps)`** — an agent drives the UI by verb; the cap that the projection uses
  to *hide* an action is re-checked on invoke, so a guessed hidden verb is still `Denied` (projection =
  discovery, invoke = enforcement). Committed as 5a–5d; ~18 new host tests. The `prism-demo` builds one
  dashboard tree (Border▸StackPanel▸Grid of Buttons + a bound value + Unicode clusters) and shows all
  three projections headless; `-Dlive` makes it interactive (Tab/Enter drive the focused button).

This satisfies the first half of the doc's promotion trigger ("a running cell-backend slice lands"); the
second half (a second consumer — the Enix compositor or a shell program — adopts the tree) is still open,
and so is the red-team gate (fires when the semantic vocabulary / cap-projection first *binds*, i.e. at
the Enix DM4 adoption, not the standalone demo).

**Post-slice-5 (2026-06-19):** (1) the library was reorganized into per-subsystem directories (the barrel
pattern: `core/ reactivity/ text/ render/ controls/{,panels/,decorators/} input/ scheduling/ semantic/
backends/`, root `prism.zig` re-exports; deps point inward), structured for a growing control set — no
behaviour change, public API byte-identical. (2) First control added in the new structure: **`Checkbox`**
(`controls/checkbox.zig`) — a focusable `[x] label` toggle whose flip runs through the same cap-checked
`.toggle` semantic action an agent invokes (`Role.toggle`/`State.checked`/`Verb.toggle`), mirrored into
`sem_state.checked` with an `on_change` callback; in both demo modes. (3) **Glyph-tier capability**
(`core/glyphs.zig`): a library-wide policy `ascii7 ⊂ cp437 ⊂ unicode` (`.auto` follows detection,
default; `force(tier)` overrides). Controls with multiple glyph forms map the tier: **`Border`** (now
glyph-tier-aware) draws box-drawing on `.unicode`/`.cp437` — single vs double by a numeric `thickness`
(GUI line-weight) — and falls back to `+ - |` / `+ = |` on `.ascii7`; **`Checkbox`** uses `☐`/`☑` only on
`.unicode` (CP437 has no ballot box). The terminal backend auto-detects the tier in `Terminal.init`
(reads the locale via `/proc/self/environ` — this Zig has no `posix.getenv`), so a non-UTF-8 terminal
downgrades to ASCII with no app code. `text/cp437.zig` is the (host-tested) Unicode→CP437 byte encoder a
future VGA-text backend uses on its present path (the cells stay Unicode; only serialization differs).
(4) **Cross-platform backends.** `backends/` reorganized into a comptime dispatcher
(`terminal.zig`, selected by `@import("builtin").os.tag`) + the shared live loop, over per-OS terminal
structs: **`term_posix.zig`** (Linux/macOS/BSD — termios + ANSI; per-OS `TIOCGWINSZ`; Linux reads the
locale, macOS/BSD assume UTF-8) and **`term_windows.zig`** (Win32 console via raw `kernel32` externs —
`SetConsoleMode` raw + `ENABLE_VIRTUAL_TERMINAL_PROCESSING` so the same ANSI output renders, `WaitFor-
SingleObject`+`ReadFile` for the read-with-timeout the loop needs). The library is platform-free, so only
the ~5-method terminal struct differs per OS; the demo cross-compiles to Linux/macOS/Windows (x86_64 +
aarch64) from one tree — and the `-Dlive` demo is **runtime-confirmed on Linux, macOS, and Windows**
(Windows in both `cmd` and PowerShell): focus/arrows/activation + terminal-resize reflow all working
(the Windows path reads console input *records* — `ReadConsoleInputW` — so resize arrives as a
`WINDOW_BUFFER_SIZE_EVENT` and keys are translated to the shared VT sequences). Enix isn't a terminal —
`render/vga_text.zig` is its (host-tested) VGA text-mode
present core (`Surface` → CP437 char+attribute words); `backends/enix.zig` is the seam pending the Enix
display server / syscalls.
(5) **Backend-parameterized Measure (`LayoutContext`).** `measure` now takes a `core.LayoutContext`
(by value), threaded to children, so a projection's text metrics are injected not hard-coded; `layout.cell`
is the pure default (display columns × 1-row lines), behaviour-preserving. Controls measure text + drawn
chrome via `ctx.textWidth` and height via `ctx.line_height`; `Border` derives its frame inset from `ctx`.
Threaded, not global (a global would block multi-window + non-hermetic tests). `Grid.Track.fixed` is now
an **abstract unit** scaled by `ctx.unit_w`/`unit_h` (cells = ×1), so one tree's fixed sizes serve every
projection. (6) **Cell-on-framebuffer present** (`render/framebuffer.zig`, host-tested) — rasterizes a
`Surface` into a linear pixel framebuffer with a bitmap font (8-colour palette; a built-in stub 8×8 font);
the cheap Enix graphical-console path (reuses the whole cell render path, no proportional/shaping stack).
`backends/enix.zig` re-exports both VGA-text and framebuffer present cores.
(7) **Views + MVVM + reactive lifecycle.** A **View** is a struct that owns its control subtree, stores a
typed `*VM` (received, not an ambient DataContext), exposes `root() *Control`, binds to the VM's
`Signal`s, and routes commands back to it — the WPF/MVVM heritage made literal (design + red-team:
`views.md`). Landed with the library support the red-team showed it needed:
**`Signal.unsubscribe`** + idempotent `subscribe` + `TextBlock.unbind` (clean View teardown → swap
unblocked); an **opaque-context handler** (`Action.handler`/`Checkbox.on_change` carry `Control.ctx:
?*anyopaque` set at wire time) so commands reach the View regardless of nesting — no `@fieldParentPtr`
walks, no globals; and the dynamic **`List`** control (`controls/list.zig`, arena-allocated rows — the
first allocator-as-service). The `-Dlive` demo is rebuilt as a `DashboardView`/`DashboardVM`, removing
all file-scope `g_*` state with no library change. 58 host tests; demos + Linux/macOS/Windows
cross-compile green.
(8) **Examples moved to `examples/`.** The demo split out of `src/` into standalone example programs
(each its own exe + `zig build run-<name>`, no more `-Dlive` flag): `examples/projections.zig` (the
headless projections tour — the default `zig build run`) and `examples/dashboard.zig` (the interactive
`DashboardView`/`DashboardVM`). The reusable terminal frame loop is promoted out of the demo into a
`prism_terminal` module (`src/backends/terminal.zig`: `Terminal` dispatcher + a generic
`run(root, focus_items)`); an app now just builds its tree + focus order and calls `terminal.run(...)`.
`build.zig` data-drives the example list (one line to add another; examples share code via plain
relative `@import`). 58 host tests; both examples build for Linux/macOS/Windows.
(9) **Win32 native-widget baseline.** First slice of prism's fourth projection (native USER32 widgets,
not a cell `Surface`): `src/backends/win32.zig` = the `prism_win32` module (Windows-only) with a `Window`
wrapper that registers a class, creates an overlapped top-level window (the OS title bar — caption,
system menu, min/max/close, resize frame), shows it, and pumps messages until closed (`setTitle` updates
the caption). Raw user32/kernel32 externs (no std.os.windows dependence). `examples/win32_window.zig`
opens it (`zig build run-win32_window`); build.zig builds it only for `-windows` targets (links USER32),
skipped elsewhere. Body controls (child HWNDs mapped from the Control tree) are deliberately out of scope
for this baseline. Cross-compiles for x86_64-windows-gnu; Linux host build + 58 tests unaffected.
(10) **Win32 native-widget projection — leaf controls.** prism leaf controls now map to real USER32
widgets. A platform-neutral `Control.VTable.widget` descriptor (default null ⇒ LAYOUT-ONLY) that the
leaves set — TextBlock→`.label`, Button→`.button`, Checkbox→`.checkbox` (caption + toggle state) — and
`win32.present(window, root)` lays the tree out in pixels (a pixel `LayoutContext`) then walks it,
creating a child HWND (STATIC / BUTTON / auto-checkbox, GUI-fonted) per widget at its arranged rect.
LAYOUT controls (StackPanel/Grid/Border) create no HWND — they only size + position the inner widgets
(the key split). Baseline: realized once (no resize relayout yet) and commands aren't wired to the tree
yet (the native auto-checkbox self-toggles). `examples/win32_window.zig` presents a StackPanel of
label+button+checkbox. 62 host tests (widget-mapping + layout-only-has-no-widget asserts); cross-compiles
for windows; Linux build + tests unaffected.
(11) **StackPanel.Orientation + win32 resize & command wiring.** `StackPanel` gains an `orientation`
(`.vertical` default / `.horizontal`): the main axis sums child extents, the cross axis takes the max +
stretches (exposed as `prism.Orientation`). The win32 backend now (a) **reflows on resize** — WM_SIZE
re-measures/arranges the tree and `MoveWindow`s each child to its new rect (the control→HWND map +
`*Window` stashed in GWLP_USERDATA), and (b) **routes commands** — each child gets a control id, and
WM_COMMAND drives the bound control by verb (button → `.invoke`, auto-checkbox → `.toggle`) through the
SAME cap-checked `invokeAction` path the keyboard/an agent uses. `examples/win32_window.zig` is now a 2×1
Grid of a vertical + a horizontal StackPanel; resizing reflows both, and clicks/toggles retitle the
window. 63 host tests (+horizontal-orientation); cross-compiles for windows; Linux build + tests
unaffected.
(12) **prism wave 1 — theme contract, layout polish, two controls, win32 MVVM + GDI.** Five tracks landed
(host-tested; win32 cross-compiled): **(a) theme contract** — `src/core/theme.zig`: a `Theme` mapping
semantic roles to tokens `{bg,fg,accent,danger,hover,border,bevel_light,bevel_dark}` + `Density{pad,gap}`,
carried per-window on `Surface.theme` (zero vtable churn — `render` already takes `*Surface`), default =
the ruled black/green hacker identity; Button/Checkbox/TextBlock/Border cell renders now resolve colors
through `s.theme` (an explicit non-`.default` fg is the legible escape hatch). Red-teamed: theme is NOT
folded into `LayoutContext` (per-projection measurement *mechanism* vs per-user appearance *policy* —
different authority + lifetime; a pixel backend BUILDS its LayoutContext font metrics FROM the theme,
composition not merge). **(b) layout polish** — StackPanel/Grid gain `spacing` (inter-child gap in abstract
units) + per-side `Thickness` margins (panel-local parallel `child_attrs` slices, mirroring `GridPos`, so
the Control base stays lean); StackPanel gains per-child cross-axis `Alignment` (stretch default /
start/center/end). **(c) TextInput** — a neutral single-line editable field (role `.field`, caret,
insert/backspace/arrow keys, write-through `out_sig`/`on_change`) → new `WidgetKind.edit`. **(d)
ProgressBar** — value 0–1 display control (role `.region`, value readable via `NativeWidget.value` for
agents) → new `WidgetKind.progress`. **(e) win32 MVVM + GDI** — `Window.sync()` + a WM_TIMER tick push
bound-Signal changes to native HWNDs (`SetWindowTextW`/`BM_SETCHECK`), closing the native MVVM loop;
real per-font text measurement via `GetTextExtentPoint32W` + `tmHeight` replaces the fixed cell→pixel
approximation; and `WidgetKind.edit`→EDIT / `.progress`→msctls_progress32 mappings (PBM_SETRANGE32/SETPOS).
~38 new host tests (110 total); Windows cross-build + host tests green. Follow-ons: List→LISTBOX, theme→
GetSysColor, multi-window measurement-font threading.
(13) **prism wave 2 — the control + panel build-out (VB6/WPF/Avalonia/GTK/Cocoa parity).** Ten new
neutral controls/panels + their win32 native mappings (host-tested; Windows cross-compiled): **form
controls** — `RadioButton` (mutual exclusion via a shared `Signal(usize)` group), `ComboBox`
(dropdown selection from `[]const []const u8`), `Slider` (bound numeric in [min,max] with a thumb);
**container controls** — `GroupBox` (titled frame, layout-only-but-themed → `WidgetKind.group`),
`TabControl` (page switching; only the selected page is measured/arranged/a child — red-teamed as the
correct default for focus + semantic projection), `ScrollViewer` (clips an oversized child via a private
scratch surface blitted to the viewport — clipping made structurally impossible, red-teamed); **layout
panels** — `Canvas` (absolute x/y), `DockPanel` (edge docking + fill), `WrapPanel` (flow with wrap),
`UniformGrid` (equal cells, auto rows/cols). All panels honor per-child `Thickness` margins via the
panel-local `child_attrs` parallel-slice pattern (Control base stays lean). **win32:** the five new
`WidgetKind`s map to real USER32/commctrl widgets (radio→BS_AUTORADIOBUTTON, group→BS_GROUPBOX,
slider→msctls_trackbar32 with TBM_SETRANGE/SETPOS, combo→COMBOBOX with CB_ADDSTRING/SETCURSEL,
tab→SysTabControl32 with TCM_INSERTITEMW), plus **List→native LISTBOX** (new `WidgetKind.listbox`,
LB_ADDSTRING); `NativeWidget` gained `items`/`selected` (additive) so item-bearing controls populate the
native list; and the class background moved to **COLOR_BTNFACE** with a `GetSysColor`→prism-`Color`
bridge (honest note: standard controls draw their own colors from the OS visual style — the bridge READS
system colors for a future owner-draw path). ~89 new host tests (199 total); Windows cross-build + host
tests green. Win32 guess-lists (interpolated commctrl constants/TCITEMW layout) recorded in the wave's
agent reports for targeted Windows validation. Follow-ons: tab page-HWND swap on TCN_SELCHANGE, slider
WM_HSCROLL change events, MessageBox/Menu/StatusBar.
(14) **prism wave 3 — data controls, the long tail, and the dialog/menu/status surface.** Ten more
controls (host-tested; win32 cross-compiled): **data controls** — `TreeView` (hierarchical, indented,
expand/collapse; collapsed children excluded from `children()` — the "project only the visible subtree"
rule, now affirmed in a second control after TabControl) and `TableView` (columned header + rows, the
DataGrid/ListView-report shape); **long tail** — `Separator`, `NumericUpDown` (bound int/float with
spinner + min/max/step), `Image` (cell-projection placeholder: bordered box + alt-text, real pixels
await a pixel `Surface`), `Expander` (collapsible header+content, content hidden when collapsed), `ToolBar`
(themed horizontal strip of children); **the win32 feature surface** — `MessageBox` (neutral
`Request→Result` value API in `controls/message_box.zig` + a cell modal renderer + `MessageBoxW`), `Menu`
(neutral `MenuItem` tree with `&File` mnemonic parsing in `controls/menu.zig` → win32 HMENU bar via
CreateMenu/AppendMenuW/SetMenu, WM_COMMAND menu ids namespaced at 0x8000+ to avoid child-id collision),
and `StatusBar` (N-pane bottom-docked control → new `WidgetKind.statusbar` → msctls_statusbar32 with
SB_SETPARTS/SB_SETTEXTW). The data/long-tail controls are composite (`widget` null — native TreeView/
ListView/updown mapping is a noted follow-on). ~54 new host tests (250 total); Windows cross-build + host
tests green; win32 guess-lists (MB_*/MF_*/HMENU/STATUSCLASSNAME/SB_* constants) in the agent reports.
Follow-ons: native composite-control mappings, menu accelerator table, terminal modal input loop,
per-pane status widths. **Also produced: a concrete Enix-adoption plan (M0–M2)** — prism core verified
freestanding-safe (only `backends/terminal.zig` uses `std.os`; one debug-only print sits in a test block).
(15) **prism wave 4 — win32 native enrich + ScrollBar + a control gallery.** The deferred win32
interaction wiring (Windows cross-compiled): **TabControl** page-content HWND swap on
`WM_NOTIFY`/`TCN_SELCHANGE` (destroy old page's children, re-realize the selected subtree) +
`widget()` now populates the tab titles; **Slider** `WM_HSCROLL`→`TBM_GETPOS`→`setValue` (the same
reactive path as keys); **ComboBox** `CBN_SELCHANGE`→`CB_GETCURSEL`→`setIndex` (WM_COMMAND HIWORD
decode); a **menu accelerator table** built from the neutral Menu's `&`-mnemonics
(`CreateAcceleratorTableW`/`TranslateAcceleratorW`); **StatusBar** per-pane widths with `SB_SETPARTS`
re-divide on `WM_SIZE`. Plus a neutral **`ScrollBar`** control (the visible gutter — proportional thumb
from a value/viewport ratio, bound `Signal`, theme-colored) and **`examples/gallery.zig`** — a headless
72×50 cell render composing ~20 control kinds in one tree (`zig build run-gallery`), proving the surface
composes + lays out together. Win32 guess-list constants now header-verified (TCN_/TCM_/TBM_/CBN_/
WM_NOTIFY/ACCEL). ~21 new host tests (~275 total); host + Windows cross-build green.
(16) **Enix adopts prism — display-server DM4 M0 (QEMU-verified).** The prism UI toolkit
(`annex/prism`) now compiles into an Enix ring-3 ELF and RUNS: `build.zig` wires a `prism` module
(the platform-free core barrel — `backends/` excluded) to a new `prismdemo` user program. `prismdemo`
builds a `Border ▸ StackPanel(TextBlock, Button, Checkbox, ProgressBar)` tree, lays it out + renders
into a static-`.bss` cell `Surface` with **no allocator** (ascii7 glyph tier for the freestanding
console), and dumps it. A new QEMU-TAP case (`shellCase`) execs it and asserts the `[prismdemo] ok`
marker — printed only after the full prism layout+render path ran in ring 3 without faulting. The
suite is **259 ok / 0 not-ok (1..259), gate PASS**; the rendered UI (framed title, `[ Run ]` button,
`[x] ready` checkbox, half-filled `█/░` progress bar) lands in serial as visible proof. M0 = static
render done; M1 (route the Surface through `presentVgaText`/framebuffer), M2 (cap-gated `semanticView`
over the window protocol) follow. (Enix's `display-server.md` DM4.)
(17) **prism wave 5 — theming deepening + interactive terminal demos.** Four preset themes
(`default` black/green, `light`, `high_contrast` accessibility, `classic` Win9x) + `presetByName`;
the carried-but-unused tokens now consumed — `bevel_light`/`bevel_dark` drive raised/recessed
**elevation** on Border/Button/GroupBox (per-control field, red-teamed vs a Control-base field — bevel
is only meaningful where there's an edge-pair), `theme.bg` via a `Surface.fillBackground` helper.
Plus the **MessageBox terminal input loop** (a host-tested button-focus state machine — `classifyKey`/
`moveFocus`/`resultAt` — + `messageBoxModal` in the terminal runtime) and **`examples/live_gallery`**
(`run-live_gallery`): an interactive terminal dashboard with a FocusRing over Button/Checkbox/Slider/
RadioButton-group/TextInput/ComboBox driving a live bound counter+progress, `m` pops the modal. ~21 new
host tests (~301 total); host + Windows cross-build + all examples (gallery/live_gallery, Linux+Windows)
green. The Enix `-Dtest` integration suite re-verified green (259 ok / 1..259, gate PASS) with the
deepened prism core linked in.
(18) **prism semantic truncation-contract gaps closed (seam audit A4).** Two `truncation-is-surfaced`
violations from the Enix's `docs/audits/2026-07-02/seam-prism-wm-apps.md` seam audit: (a) `wire_sink.zig`
`serialize` clamped names in the (255, NAME\_CAP=1024] range to the u8 wire field without setting
`FLAG_TRUNCATED` — the flag byte was written from `overflowed` BEFORE the loop, so the per-name clamp
was invisible to the reader; fixed by tracking a local `trunc`, writing a placeholder flags byte, and
fixing up `out[0]` after the loop. (b) `a11y_reader.zig` hard-coded `MAX_ENTRY_VERBS = 4`, below the
`Verb` enum's cardinality of 6, so a node offering all verbs would silently drop two — the A11y
transcript is a discovery surface and the under-report was genuine; fixed by deriving
`MAX_ENTRY_VERBS = @typeInfo(Verb).@"enum".fields.len` + a comptime assert (mirroring the
`wire_sink.zig` A4 pattern). One new host-unit test per fix (A4-labelled, revert-proofed). Host tests
and Windows cross-build green.

(19) **pixel cell-backend: wide-glyph continuation cell background fix.** `CellAdapter.flushRegion`
(`pixel_surface.zig`) was skipping `.cont` cells with a bare `continue`, painting nothing — while the
sibling `framebuffer.present` path (the font backend) paints them all-background (all-zero glyph rows).
On the pixel backend the canvas is never cleared between frames, so a width-2 glyph from
`Surface.putCluster` left its cont cell holding prior-frame bytes: visible 8px stale blocks. Fix:
resolve the cont cell's bg and call `ps.fillRect` for the cell block, then continue — matching the
framebuffer path's behavior exactly. A targeted host-unit test pre-poisons the canvas with `0xDEADBEEF`
and asserts the cont block is bg after flush. Host tests + Windows cross-build green.

(20) **win32 P3 follow-on wave: six native mappings + the first real-Windows run (2026-07-16, arc
01KW18).** ScrollViewer (a custom `PrismScrollHost` child window with frame scrollbars, hosting the
child subtree via the Rebar swapped-parent recursion; `setScroll` added), TextArea (multi-line EDIT —
`ES_MULTILINE|ES_AUTOVSCROLL|ES_WANTRETURN|WS_VSCROLL`, CRLF-joined push, distinct `WidgetKind` from
`.edit` by style, the `.numericupdown` trick), ContextMenu (`TrackPopupMenuEx` HMENU cascade, per-leaf
cap-gated `MF_GRAYED`, fail-closed re-check at fire), and Popup/Flyout + CompletionPopup on ONE shared
owned `WS_POPUP` shell (dismiss on `WA_INACTIVE`; Escape/Enter intercepted in `pumpUntilClosed` — no
subclassing). All host-triggered popup-family realizations intercept in `realize()` before
`mappedClass` (the `.statusbar` cast-back precedent); `vtable.widget` stays set as the discoverable
has-a-mapping contract. Tooltip is NOT mapped — blocked on backend hover/overlay plumbing that doesn't
exist (no `WM_MOUSEMOVE`/`TrackMouseEvent`); recorded, constants pre-transcribed (tracker 01KXK2Q75).
**The guess-list era ended the same day:** WSL→Windows interop proved viable, so a new
`build-win32-verify` step cross-builds a headless probe that RAN ON THE REAL HOST — 12/12 structural/
behavioral checks pass after fixing THREE genuine transcription bugs the probe caught
(`TVN_SELCHANGEDW` held the ANSI value — tree selection notifies never matched; `TB_BUTTONSTRUCTSIZE`
held `WM_USER+52` vs the real `+30`; `RB_INSERTBAND_W` held the ANSI `+1` vs the real `+10`). The
probe found two methodology facts now documented in-code: comctl32 paint callbacks need an on-screen
window (not merely `WS_VISIBLE`), and header-forwarding behavior requires the comctl32-v6 manifest.
Non-runtime-exercised guesses are marked CHECKED (header cross-ref) vs VERIFIED (runtime) — honestly.
A force-analysis example (`win32_popup_demo`) is load-bearing: Zig's lazy per-decl analysis let a real
compile error pass the cross-build until the demo referenced the new API. Host tests + Windows
cross-build + the on-Windows probe all green on the merged tree.

## Reuse-sweep collapse + a real theme drift guard (2026-08-03)

Two slices out of the whole-tree reuse sweep (Enix's `docs/audits/2026-08-03-reuse-sweep/`).

**Boilerplate collapse (01KZ2N8C9).** 45 `paintEngages` wrappers deleted — every one extracted and
diffed first, not spot-checked, and all 45 were pure pass-throughs around an already-`pub` base. The
popup chrome `box()`/`drawBox()` pair became `box_chrome.zig` across popup/tooltip/completion_popup/
context_menu/message_box, dropping the dead `fg` parameter only `Popup.drawBox` still carried. Also
shared: `followCursor` (list/tree_view/table_view/completion_popup), `frame_glyphs`
(border/group_box/card), a `SubscriberList` behind `signal`/`computed`, and the no-op `Control.VTable`
that `computed` and `two_way` each declared.

Two things were deliberately **not** collapsed, on a line-by-line read rather than the audit's claim:
`viewportRows` genuinely diverges across List/TreeView/TableView in its cell-mode branch (full row
count vs raw rect height vs header-adjusted), so merging would have been wrong rather than merely
verbose; and `Border`/`GroupBox`'s identical `arrangeFn` is real duplication at only two sites, not
worth an `anytype` wrapper around a vtable-dispatched function. The 259 `@fieldParentPtr` recovery
casts were left entirely alone — `core/control.zig`'s own doc comment records that Zig has no
closures, which makes them structural rather than accidental.

**PixelTheme drift guard (01KZ2XAW6).** `render/pixel_surface.zig`'s `PixelTheme` is a fifth
declaration of the 8-role token vocabulary, found only by tracing `prism_theme.zig`'s
`launcher_pixel` — nobody had listed it. Full `@Type` derivation was attempted and ruled out on
evidence: `std.builtin.Type.Struct` carries no `decls`, so a generated type cannot be handed
`PixelTheme.color()`/`resolveCell()`. Instead a comptime block iterates `ColorToken`'s fields and
asserts via `@hasField`/`@FieldType` that **both** `PixelTheme` (`Rgba`) and `core.Theme` (`Color`)
carry a real field per tag — which closes a gap the existing exhaustive switches never covered, since
a switch arm can be satisfied by a hardcoded value rather than a genuine field. `default_pixel_theme`
claimed by comment to derive from `default_palette` but was a hand-typed literal; it now carries a
per-field `@compileError` guard following `theme_bridge.zig`'s existing convergence idiom.

Both guards were proven to fire, and proven *precisely*: removing `PixelTheme.border` **with the
switch arm patched to a literal**, so only the new guard could catch it, broke the build with the
right message; perturbing `default_pixel_theme.fg` by one broke the convergence guard in isolation.
Both reverted. The two token vocabularies were **not** merged — only field names are cross-checked.

1305/1305 host tests and the `x86_64-windows-gnu` cross-build green on the merged tree.

## 2026-08-24 — runApp's Enix console projection (host-verified) + the review follow-ups

- `run_app.zig`: the multi-projection entry point's `.terminal` arm now drives `prism.enix_term` on freestanding Enix
  through a caller-supplied `Options.enix_terminal` (I/O fn pointers + static front/back Surfaces — no heap, no syscalls
  in the platform-free library), comptime-split from the hosted arms so `modeFromArgs`/`std.debug` are never analyzed on
  freestanding (a first cut shipped a runtime switch and broke every non-`-Dtest` user-ELF flag set; fixed at merge). Gate:
  `zig build test` (1345/1345 at the time of landing) + the x86_64-windows-gnu cross-build. (Enix side: `prismtui` converted,
  `prismsh -t` added — recorded in the Enix CHANGELOG; 01M0TM9H8 / 01M0TMZ71.)
- Host-test coverage for that arm: an `enixRouteKey` table test and fake-Io `runEnixTerminal` tests (both `raw_arrows`
  polarities, the byte-by-byte mid-escape read-ahead, the lone-Escape-via-`Decoder.flush` quit); `runEnixTerminal` returns
  `error.EnixTerminalGeometryMismatch` when a caller's `width`/`height` disagree with its Surfaces.
- Contract changes from the review batches: Escape-only quit (`'q'` is typeable again — a shell input line needs it),
  `Options.enix_raw_arrows` (arrows reach the focused control's `on_key`, for `Repl` history), `Options.quit_keys`
  forwarded to the hosted arm, Escape offered to the focused control before quitting.
- **Gate status:** RED at the wave's end — after the deadline-read change (`readByte() orelse continue`) the host suite
  hangs on an exhausted fake Io (three test binaries measured at 100% CPU); tracked as 01M0TM9H8 (reopened) / 01M0VHVAT.
  The entries above were verified before that change; do not treat this section as a clean gate.

- **`CellAdapter.flushRegion` no longer paints outside the region it was given** (01M0WYPJQ; two
  regression tests, revert-proof executed; metal-verified on the 1000HA). The outward cell snap decides
  which cells to CONSULT — correct, the adapter is a cell grid — but each cell was then painted in FULL,
  so a region whose extent is not a whole multiple of the cell size repainted up to `cell − 1` pixels
  OUTSIDE the node. `glyphDraw` writes straight into the pixel buffer bounded by the SURFACE, not by the
  node, so nothing downstream clipped it. The write is now clipped back to `region` on all four edges; a
  cell straddling the TOP/LEFT edge paints only its in-region background and never its glyph, since that
  glyph belongs to a cell whose origin lies outside the region.

  Found from the far end: progman's status bar had always rendered with the top of every glyph sliced off
  ("Tab: switch" read "lab. switch"). Its TabControl fill region is `h=548` at cell 16, so
  `16 − (548 mod 16) = 12` rows spilled onto the bottom-docked `StatusBar`, and since the fill child paints
  last the bar always lost — including its own sunken-frame left/right edges, which is what ruled out a
  text-positioning bug: a control cannot erase its own frame. Everything in the layout was correct
  throughout — measure, arrange, the paint rect and `inner` all agreed on metal — which is why four
  earlier hypotheses (arranged-vs-measured mismatch, the banded present, damage clipping, List's row loop)
  all died. Confirmed by the arithmetic before the code was read: making the bar 24px taller moved the
  artifact with it and changed the spill from 12 rows to 4, matching `16 − (h mod 16)` exactly.

  The regression tests pin both edges: a non-cell-aligned region must leave a sentinel below it untouched,
  and a region starting mid-cell must leave one above it untouched. Every cell in the fixture carries a
  full-block glyph so a blank cell surface cannot make either pass vacuously. Revert-proof: removing the
  region clamp fails the first with `expected 65280, found 11141120` — the sentinel replaced by the
  spilled cell paint.

- **Gallery family: hoisted the duplicated `GalleryVM`, fixed `gallery_view.zig`'s stale header, retired
  `examples/gallery.zig` + `run-gallery`** (01KZ3BW2M, Scott-ruled option 2 — two trees by purpose). The
  ~63-of-87-line byte-identical `GalleryVM` copy in `examples/live_gallery.zig` (measured by the
  2026-08-03 reuse-sweep audit, confirmed again by the 2026-08-12 evidence map) is gone: `live_gallery.zig`
  now imports `gallery_view.zig`'s `GalleryVM` instead of carrying its own definition. The two demos'
  independent initial-Slider-position choices (0.4 vs 0.3) are real, not accidental, so the shared type
  keeps `init()` (0.4, unchanged for `cell_gallery.zig`/`fb_gallery.zig`) alongside a new
  `initSeeded(slider_seed: f32)` that `live_gallery.zig` calls with `0.3`; `live_gallery.zig`'s two extra
  fields (`text_echo_sig`, `combo_sig`) and its `setText` command moved onto the shared type too — inert
  for `gallery_view.zig`'s own consumers, which never touch them.
  `gallery_view.zig`'s header (lines 6-7) claimed *"`win32_gallery.zig` is now a thin host: it inits this
  View…"* — FALSE at HEAD (and already false when written): `win32_gallery.zig` hosts
  `prism.gallery.GalleryScene` (the 49-control breadth showcase), not this file's `GalleryView`/`GalleryVM`
  MVVM pair. Corrected to name the real split: `GalleryScene` (breadth, hosted by `win32_gallery.zig` +
  Enix's `user/win/prismdemo.zig`) vs. this file's MVVM showcase (hosted by `cell_gallery.zig`/`fb_gallery.zig`,
  and now imported by `live_gallery.zig`).
  `examples/gallery.zig` (a fourth, ad hoc gallery tree — no VM, no test, no importer, no host) and the
  `build.zig` `run-gallery` step it backed are retired; nothing else in the corpus referenced either
  (`README.md`'s "the `examples/gallery` (headless)…" line updated to describe the actual two-tree split).
  `GalleryScene` (`src/gallery/gallery.zig`) is untouched — static/non-VM by design (`views.md`), not
  part of this convergence. Gate: `zig build test` (1359/1359, unchanged — the hoist neither adds nor
  removes a test) + the `x86_64-windows-gnu` cross-build, both green.
