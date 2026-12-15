# prism pointer model — wheel, capture, and pointer events to a control

`[built]` for the router, the controls, the browser host, the C ABI, the hosted terminal and the Win32 native window (a Slider is dragged and a
ScrollViewer wheel-scrolled under it; Win32 is cross-built, not yet run on Windows); the desktop crossing (item 8) is a candidate. Completes `rendering-projections.md` "Pixel hosts" item 6, which stops at hover and the click
gesture. Its shown-geometry primitive (item 1) is also what `desktop-host.md` and `accessibility-web.md`
place things with.

**Problem.** Everything that must remember a pointer between events is missing. A wheel scrolls nothing, a
Slider or SplitView cannot be dragged, and a control cannot receive positions (an emulated mouse, light pen
or touch screen inside an `Image`). `SplitView` has `onPointerDown/Move/Up` that no host calls. Enix carries
its own press/release pairing (`click_gesture.zig`, Enix repository) beside `PixelSession`'s.

**Forces.**
- A control's arranged `rect` is not always where it is shown. `ScrollViewer` arranges its child at (0, 0)
  and applies the scroll at blit time; the native `List` paints row `i` at `inner.y + (i - win.top) * lh`.
  `hit_test.hitTest` compares arranged rects, so inside either it resolves the wrong control: a viewer at
  y = 5 scrolled by 3 answers row 5 for the point where row 3 is shown (reproduced 2026-11-30 with a
  20-row StackPanel). Hover and click are wrong there today; `PixelSession.textAnchor` and `focusRect` read
  the same arranged rects. Every pointer feature below needs the shown geometry first.
- Platforms agree on capture and disagree on how it ends. While a button is held, the DOM (with
  `setPointerCapture`), X11 (automatic grab), Wayland (implicit grab) and AppKit (`mouseDragged:` to the
  mouse-down view) deliver outside moves and the release to the pressing surface; Win32 does so only after
  `SetCapture`. Only the DOM (`lostpointercapture`, `pointercancel`) and Win32 (`WM_CAPTURECHANGED`) say
  when capture was lost; elsewhere a host infers it from focus loss or a leave with buttons down.
  ([Pointer Events](https://w3c.github.io/pointerevents/))
- Wheel deltas come in three units. DOM `deltaMode` is pixel, line or page (Chrome reports pixels, Firefox
  has reported lines); Win32 sends 120 per detent with a system lines-per-detent setting (default 3) and a
  page sentinel; Wayland sends `axis_value120` for wheels and surface-pixel `axis` values for touchpads;
  AppKit sends lines or, with `hasPreciseScrollingDeltas`, pixels. winit and GTK4 keep the unit as a tag
  rather than converting.
  ([deltaMode](https://developer.mozilla.org/en-US/docs/Web/API/WheelEvent/deltaMode),
  [WM_MOUSEWHEEL](https://learn.microsoft.com/windows/win32/inputdev/wm-mousewheel),
  [wl_pointer](https://wayland.app/protocols/wayland#wl_pointer))
- Key edges already set the pairing contract and its vocabulary (`KeyEdges`, `synthetic`, one event on one
  channel). A second contract for the pointer would be a second thing to learn.
- Enix's gesture found that a control address is not an identity across an in-place rebuild: an arena reset
  and replay returns the same addresses for different controls.
- Enix delivers samples (`x`, `y`, a button mask, signed and possibly outside the content), not edges; a
  terminal delivers cells; the C ABI host and Win32 deliver messages. The router must not belong to
  `PixelSession`.

**Chosen shape: shown geometry in `core`, one `PointerRouter` in `input/` that every host composes, and two
per-instance hooks on `Control`.**

1. **Shown geometry** `[built]` (01M8QSBDY). `VTable.content_view: ?*const fn (*const Control) ContentView`, where
   `ContentView = { dx: i32, dy: i32, clip: Rect }`: this control shows its children's arranged rects
   translated by (`dx`, `dy`) and cut to `clip`. `ScrollViewer` returns its rect origin minus the scroll and
   its viewport less the gutter; the native `List` returns its row offset and inner field, as does any
   other control that paints arranged children displaced. The native `List` arranges only the rows of its
   visible window, `geo.pitch` apart from the window's first row (re-arranged when `win.top` moves: a layout
   pass, a wheel, cursor-follow), and gives every other row an empty rect, so a row index of any size stays in
   the u16 pixel range (arranging all rows from row 0 saturated at about row 8191 at an 8-pixel line); the
   cell look arranges the rows that fit from the first and empties the rest, so a `List` shrunk below its
   rows leaves none below it. The window state (`top`, follow, wheel remainder, the arranged `[lo, hi)`) is
   one `scroll_cursor.RowWindow` shared by `List`, `TableView` and `TreeView`. `TableView` and `TreeView`
   arrange their visible rows where they are shown, in both looks (`TreeView`'s native rows sit at
   `rect.y + geo.inset + k * geo.pitch`, `geo.pitch` tall, indented per depth, so `shownRect` and the semantic mirror
   publish the painted band), so they set no `content_view`; a `TableView` re-places its rows when a sort
   reorders them (arrange is memoized, so nothing else would). Paint reads the row geometry (`scroll_cursor.RowStack`: pitch, inset, header) and column advance that
   `measure` captured, so a click lands on the band that was painted even under an atlas layout context. A `TreeView` inside a scrolled `ScrollViewer` maps its click row from the
   point in its own space, which `hit_test.Hit` carries to `activate_at` (`handler_x`, `handler_y`: the point after every
   enclosing `content_view` shift, not the surface point). Two readers:
   - `hitTest` and `hitTestPath` subtract the offset as they descend into such a control, and a point
     outside `clip` hits the container itself.
   - `core.shownRect(c) ?Rect` walks `Control.parent` adding each ancestor's offset and intersecting each
     clip; null when nothing of the control shows. `core.shownRectOf(c, r)` maps any rect in `c`'s space
     (a caret) the same way. `PixelSession.textAnchor`, `WebApp.focusRect`, a pointer
     event's local coordinates and the accessibility mirror's rects read it. No caller reads `rect` to place
     something on screen.

2. **Types** `[built]` (01M8QSBE0; `input/pointer.zig`).
   - `Button = primary | secondary | middle`; `Buttons` is their mask.
   - `PointerEvent = { phase: enter | move | down | up | leave, x: i32, y: i32, button, buttons, mods,
     synthetic }`. `x`, `y` are relative to the recipient's shown origin, in the active layout unit, and may
     be negative or past its extent while it holds capture.
   - `WheelEvent = { dx: i32, dy: i32, unit: line | pixel | page, mods }`. Positive `dy` moves toward later
     content, positive `dx` right. `line` and `page` are in 120ths; `pixel` is surface pixels. A host passes
     its platform's unit through and applies its lines-per-detent setting (3 when it has none), so one wheel
     notch is `dy = 360, unit = line`. `WheelAccum` converts a delta to a consumer's whole units (rows,
     cells, pixels) and keeps the remainder. A row-window consumer (`scroll_cursor.wheelRows`, given its page size explicitly; `RowWindow.wheel` passes the viewport less a row) takes a delta
     that only adds to a partial row (true, nothing moved yet) unless the window is already at that limit, so
     a touchpad's small pixel deltas do not leak to an enclosing scroller one fraction at a time.
   - `Control.on_pointer_event: ?*const fn (*Control, PointerEvent, CapSet) bool` and
     `Control.on_wheel: ?*const fn (*Control, WheelEvent) bool`, per instance like `on_key_edge`, so an
     `Image` instance takes positions without a new control type. The existing `VTable.on_pointer` (the
     click's fallback activation) is renamed `activate_at`.

3. **`PointerRouter`** `[built]` (01M8QSBE0) holds the hover target and recipient, the press target, the capture (recipient and
   the buttons it took), the button mask and the last position. It is platform-free and allocator-free,
   takes points already in the tree's unit, and is driven with the scene (`root`, `overlay`, `ring`, `caps`)
   per call. `PixelSession` composes it as it composes `KeyEdges`; so do the terminal loops, the Win32
   window and Enix's windowed presenter. Its input is
   `PointerInput = move | down | up | wheel | leave | cancel | context`, each with position, buttons and mods (`context` is the
   platform's request for a context menu, or the router's own from an unconsumed secondary click; it reaches
   `Control.on_context_request`, not `on_pointer_event`: rendering-projections.md "Context requests");
   `sample(pos, buttons, mods)` turns a button-mask sample into those, for hosts that deliver samples. It
   answers `{ hit, hover_changed, consumed, captured }`: `consumed` tells a host to suppress its platform
   default, `captured` to hold platform capture.

4. **Routing** `[built]` (01M8QSBE0). The hit is the overlay stack top-down, then the root, as today.
   - *Hover.* The hover recipient is the hit, or its nearest ancestor, with `on_pointer_event`. It gets
     `enter`, then `move`s, then one `leave`; `sem_state.hovered` moves as before. After a consumed wheel,
     and after a frame whose gate ran an arrange pass, the router re-resolves the hover at the last
     position, so scrolled or relaid-out content never leaves a stale hover. This replaces dropping hover
     on relayout.
   - *Down.* Focus moves to the nearest ring member at or above the hit. The `down` is offered from the hit
     outward to each `on_pointer_event`; the first to return true holds capture. With no taker the control
     is the press target of the click gesture, unchanged.
   - *Capture.* The capturing control receives every `move` and the `up` of each button it took, wherever
     the pointer is; nothing else is hit-tested, hover is frozen, and no click runs. Capture ends when its
     last button is released, after which the hover is re-resolved.
   - *Wheel.* Offered from the hit outward to each `on_wheel`; a control returns false when nothing moved,
     so a scroller at its limit hands the wheel to the one around it and finally to the host (the page
     scrolls). Shift with no `dx` swaps the axes. A wheel during capture still goes to the hit.
   - *One event, one channel.* A consumed `down` produces no click; an unconsumed one produces no pointer
     events to that control beyond hover.

5. **Pairing** `[built]` (01M8QSBE0). Every `enter` gets one `leave` and every consumed `down` one `up`, to the same control. The
   router synthesizes them (`synthetic = true`, last known position) on `cancel`, on host focus loss, on
   `resize`, a look or policy switch, `replaceRoot`, and `PixelSession.releaseInput()`. A synthetic `up`
   means the gesture was taken away: a control that commits on release does not commit. A relayout does not
   end capture (a SplitView drag relays out on every move); local coordinates are recomputed from
   `shownRect` at each delivery. A program that rebuilds controls in place calls `releaseInput()` first,
   which releases held keys and the pointer into the old controls; this is the generation rule Enix's
   gesture learned, applied at the one place the program knows a rebuild is coming. A control that rebuilds
   its own children in place (a `TreeView` re-flattening on an expand) does not wait for that call: its items
   sit in pointer-stable storage and are re-initialised at their address, so the router's hover, a capture or
   the focus still name valid memory, the item now at that row (01M970B8E).

6. **Caps** `[built]` (01M8QSBE0). A hook that does what a verb on the control's face does checks that verb's cap against the
   `CapSet` it is handed and declines when unheld (a Slider drag is `set_value`). View state (a scroll
   offset, a split ratio) is unchecked, as its keys already are. The click stays the one route through
   `invokeAction`.

7. **What the controls do** `[built]` (01M8QSBE2).
   - `ScrollViewer`: `on_wheel` scrolls by lines times `line_h`, by pixels in the native look, by the
     viewport less one line per page; the gutter becomes draggable through `on_pointer_event` in both looks
     (a press on the thumb grabs it where it was pressed, one on the track takes it by its middle, the end
     arrows step a line).
   - `List`, `TableView`, `TreeView`: `activate_at` maps the click to a row (`RowStack.rowAt` / `rowAtOffset`, one rule for
     all three: the captured stack's rows start `lead` in from the top edge, `step` apart, from `win.top`) and selects it in the cell and
     pixel looks alike; a `List` click on the already-selected row fires `on_confirm` (the second click of a
     Win32 LISTBOX); a `TableView` click on the header band sorts by the column under it.
   - `List`, `TableView`, `TreeView`: `on_wheel` moves `win.top` by rows and never the selection.
     `TableView` and `TreeView` own a row window in the cell look too and wheel in both looks. Cursor-follow
     runs when the selection or the viewport changed (`scroll_cursor.Follow`: the move itself, the first
     layout, a resize, a bound signal), not on every arrange, which would snap a wheeled view back. In the
     cell look a List has no window of its own and declines, so the enclosing ScrollViewer scrolls.
   - `TextArea`, `Console`: `on_wheel` moves the view by lines (`TextArea.scrollLines`, which is also what PgUp/PgDn
     use on a log; `Console.scrollUp`/`scrollDown`). A TextArea scrolls as an editor too; typing or a caret move brings the caret back. Console's wheel
     is `scroll_cursor.wheelRows` over the top anchored line (a page is the rows less two; a partial row is consumed
     unless the view is at that end). A scrolled-up Console is anchored: each committed line raises `scroll_up`, so the
     same lines stay on screen.
   - `TextInput` (prism-drawn): a primary `down` puts the caret at the nearest cluster boundary through the horizontal view (Shift extends the selection) and takes capture; `move` extends it, clamped to what is shown; past the left or right edge the caret steps one cluster per repeat of the held press (`PointerRouter.held`, below), which scrolls the view; `up` releases. A press commits an IME composition first (`PixelSession`). A disabled field takes no press. View state, so no cap.
   - **Held press repeat.** Controls keep no timers (`Spinner`), so `PointerRouter.held(scene, now)` re-delivers a `move` at the last position with `PointerEvent.repeat` set while a capture holds the primary button, at most once per `repeat_ms` (50 ms) less `repeat_slack_ms` (a quarter of it: a host tick lands a few ms early, a `WM_TIMER` rounding to about 15.6 ms and the frame cadence being 16 ms, and a strict interval would skip every other tick); the first call after the press only starts the wait. `PixelSession.frame` calls it before the gate; a Win32 island's sync tick calls it inside the island's cell scope (`coords.heldIsland`). A host keeps calling `frame` while `PixelSession.repeating()` holds (`DesktopApp.pacing` is `.poll` then; the web page's frame loop always runs; a C ABI host keeps calling `prism_tree_frame_px`, which reads the OS clock).
   - `Slider`, `ScrollBar`: `down` sets the value from the position (a ScrollBar's arrows step), `move` drags
     it. A control that offers `set_value` in its `actions` needs that cap held (`Control.verbHeld`); one
     that does not offer it has nothing to gate. A Slider's or NumericUpDown's keys (`RangeValue.stepKey`) pass the same gate, with the caps in `invoke_caps`; a denied key is still consumed (focus does not move), and win32's native trackbar and spinner input is gated the same way and restored to the model's value.
   - `SplitView`: its three public pointer methods became its `on_pointer_event` and left the public API.
   - `Image`: none built in. A program sets the hooks on its instance and maps a local point to a source
     pixel with `Image.sourcePoint` (the inverse of the centred integer-scale blit; null in the letterbox).

8. **Crossing each host.**
   - *`PixelSession`* `[built]` (01M8QSBE0). `pointer` takes `PointerInput` in signed surface pixels and divides into cells in the
     cell look (floor, so a negative pixel is a negative cell). `click` stays for a host whose toolkit made
     the gesture. `cancel` and `release` leave the
     router's last sampled mask alone, so a button still held in the next sample is not a new press: only a mask that goes
     up and then down makes a `down`.
     The router clamps every position and wheel delta to the 24-bit `coord_limit` itself (`at`, `onWheelRoute`, `sample`);
     no host clamps, and a host only narrows to `i32`.
   - *Browser* `[built]` (01M8QSBE4). `prism_web_pointer(kind, x, y, button, buttons, mods)` and
     `prism_web_wheel(x, y, dx, dy, unit, mods)`, ABI version 3; both answer `hit`, `hover_changed`,
     `consumed` and `captured`. Kind (move, down, up, leave, cancel, context), button (primary, secondary, middle; the
     DOM's 0, 2, 1 map to it in the page) and wheel unit are check-converted: an out-of-range one reaches
     nothing and answers 0. Coordinates are signed and clamped to a 24-bit magnitude. `buttons` is the DOM's
     mask (1, 2, 4), and it is used: a `move` or `down` whose mask lacks a button the router still holds
     is the `up` the page missed (a release outside the window, a capture lost unreported), and the router
     is given that `up` at the new position first, marked `missed`: it ends the gesture and releases a
     capture (the control's `up` is `synthetic`) but completes no click, since the user never released over
     the control. The page forwards only primary pointers and the three
     buttons, calls `setPointerCapture` on every down, maps `pointercancel` and a `lostpointercapture` that
     arrives while a gesture is held to `cancel` (the one after its own `up` is not), turns a button
     pressed while another is held (the DOM sends it as a `pointermove` with a wider mask) into a `down`,
     scales a pixel-mode wheel by the canvas backing ratio and sends line and page deltas in 120ths,
     registers `wheel` non-passive and prevents its default only when `consumed`, so a wheel at a
     viewer's limit scrolls the page. `examples/web_demo.zig` carries a Slider and a ScrollViewer whose
     value and offset show in the status line, which `tools/web-harness.mjs` reads from the semantic bytes.
   - *C ABI* `[built]` (01M8QSBE5). `prism_tree_pointer_event(t, kind, x, y, button, buttons, mods, caps, n,
     &flags, &hit)` with `int32_t` coordinates (clamped to the browser's 24-bit magnitude),
     `prism_tree_pointer_wheel(t, x, y, dx, dy, unit, mods, &consumed)` and `prism_tree_release_input`, ABI
     4.4, additive. Kind, button, unit, the `buttons` mask and `mods` are check-converted: an unknown tag or
     reserved bit is `PRISM_ERR_ARG` and nothing is routed. `buttons` is used as the browser's is: the
     missed-up recovery is `PixelSession.pointerReported`, which `web_core` calls too, so the two hosts
     cannot disagree about it. `caps` are per call, set on the session around the route. The enums
     (`prism_pointer_kind`, `prism_pointer_button`, `prism_wheel_unit`) and `PRISM_BUTTONS_*` /
     `PRISM_POINTER_*` are generated from the prism types. `prism_tree_pointer` (a click the host's toolkit
     made) and `prism_tree_pointer_move` (hover only) remain; a host uses that pair or the stream, not
     both within a gesture. `c-abi.md` §9d's argument for separate exports held while a move carried no
     buttons; a stream that carries buttons and mods on every kind has one argument list.
   - *Win32 native* `[built]` (01M8QSBE6; cross-built, not run on real Windows). `win32_pointer.zig` (host-tested, a test root like
     `win32_keys.zig`) decodes `WM_LBUTTONDOWN/UP` (and R, M), `WM_MOUSEMOVE`, `WM_MOUSEWHEEL`, `WM_MOUSEHWHEEL`,
     `WM_MOUSELEAVE` and `WM_CAPTURECHANGED` (a `cancel`) into `PointerInput`. Coordinates are signed (a captured drag
     past the top or left edge is negative; `win32_coords.signedFromLParam`); a wheel's screen point is made client-relative
     by the caller's `ScreenToClient`. `WHEEL_DELTA` fractions times `SPI_GETWHEELSCROLLLINES` are line units in 120ths
     (`dy = -delta * lines`, so a notch is 360), `WHEEL_PAGESCROLL` a page, `SPI_GETWHEELSCROLLCHARS` the horizontal
     wheel; a high-resolution wheel's half-detent messages accumulate in the consumer's `WheelAccum`. The `Window` holds
     the top-level router and each owner-draw island its own (`OwnerDrawData.router`), the island's pixels
     floor-divided into its cells inside the island's layout scope (`coords.routeIsland`). A router with a capture, or
     any button still down, holds `SetCapture` (so the release outside the client still arrives) and gives it back
     after; `TrackMouseEvent` arms `WM_MOUSELEAVE`. `WM_KILLFOCUS` releases every router (synthetic `up`, `leave`) and
     the capture. A press is no longer an activation: it is the gesture, so the click runs on release over the same
     control, or a control that takes the press holds capture. The host scene carries no overlay (a popup shell is its
     own HWND, and an island-anchored entry's rect is in cells); a host point inside an island's slot is never
     hit-tested (a wheel there is forwarded to the island HWND, a move is a `leave`, a down is the island's; an up
     there with a press held from the host area still reaches the router as a missed up, which clears the button
     and the OS capture and completes no click: `coords.hostRoute`), and an unconsumed island or
     scroll-host wheel bubbles through `DefWindowProcW` without the top level routing it again (`wheel_bubbling`).
     The `.scrollviewer` host's `WM_MOUSEWHEEL/HWHEEL` calls the bound ScrollViewer's `on_wheel` and commits the offset
     to both native bars. Native child widgets keep the OS's mouse, as they keep its focus. Not done on Win32: the
     router's re-resolve of hover after a relayout (a host tree's hover is mostly native widgets).
   - *Desktop window* (`desktop-host.md`). Its shell's button, motion and wheel events, one to one.
   - *Hosted terminal* `[built]` (01M8QSBE8). Opt-in (`RunOptions.mouse`), because mouse reporting takes the terminal's own text
     selection: DECSET 1002 and 1006, `enix_term.Decoder` (its `mouse` flag) parsing `CSI < b ; x ; y M|m`
     into a `.pointer` result in zero-based cells, wheel buttons as one line-detent each (`dy` or `dx` of
     120 in `line` units), the SGR modifier bits as `Mods`. A report that does not parse, or has no router
     input (an extra button, a wheel release), is swallowed whole: no pointer, no stray keys; one cut off
     by an ESC is dropped and the ESC fed fresh, and a lone Escape, an Alt-key and the arrows decode as
     with mouse off; an Escape directly followed by an ESC (an Escape press, then a report) yields the
     Escape and keeps the second ESC to open the next sequence. `terminal.RunOptions.mouse` (and `run_app.Options.mouse`, with `caps`) writes the enable
     bytes after raw mode (`Terminal.setMouse`) and the disable bytes in a `defer` that runs before the terminal is
     restored, so every return, error included, turns reporting off; with it off nothing is written. On POSIX
     that is the DECSET bytes. The Windows console has no VT input here (records are read), so `setMouse`
     sets `ENABLE_MOUSE_INPUT` with quick-edit off instead, and each `MOUSE_EVENT_RECORD` is translated into
     the same SGR report by `enix_term.winMouseReport` (a pure function, host-tested: press, drag, release (one report per changed button, so a coalesced L|R -> 0 releases both),
     both wheels, modifiers; the cell is made window-relative from `srWindow`). The kernel32 wiring is
     compile-verified by the Windows cross-build, not run against a real console. The loop owns a
     `PointerRouter` over the tree, overlay and ring, and `release`s it on a resize. A terminal reports no
     motion without a button and never a leave, so the router runs with `buttonless_motion = false`: it drops
     the hover itself after a wheel and after the last button's release, and a control does not keep its
     hover look after a click. Both terminal loops (hosted and Enix) call the one `enix_term.pumpInput` (host-tested over
     scripted sources), which keeps ONE decoder across reads: a report split across the 100 ms read window mid-sequence
     continues with the next byte instead of its tail being typed, and a whole idle poll abandons an open
     sequence so a stray prefix cannot swallow a later key.
     ([xterm control sequences](https://invisible-island.net/xterm/ctlseqs/ctlseqs.html))
   - *Enix.* The freestanding terminal arm shares the decoder and the routing (`Options.mouse`, covered by
     host tests with a scripted `Io`); it writes the same enable and disable bytes through its `Io`, so a
     program sets it only for a console that reports a mouse. The windowed presenter (Enix repository) feeds a `PointerRouter` through `sample`, sends
     `cancel` on focus loss and on `WIN_EV_DROPPED`, and drops its `*prism.Control` instantiation of the
     gesture; the generic `ClickGestureFor` stays for programs with no prism tree. Enix's window wire has no
     wheel event; adding one is Enix's.

**Rejected.**
- **Hit-test a container's displaced children inside the container** (`TreeView`'s way, for all). Each
  content-owning control would re-implement the descent, and `shownRect` would have no general answer.
- **Arrange scrolled children where they are shown.** A scroll would be an arrange pass over the whole
  child, and the banded scratch depends on the child's rects not moving.
- **Convert every wheel to one unit at the host.** Pixels to 120ths of a line loses a touchpad's
  single-pixel deltas at a 16-pixel line, and a host cannot convert a page without the target's viewport.
- **A separate `cancel` phase.** `KeyEdge` already spells a taken-away release as a synthetic `up`.
- **End capture on relayout**, as hover was dropped. A drag whose own effect is a layout change would end
  itself.
- **Pointer hooks in the vtable.** An `Image` would need a subclass to be an emulator's touch screen.
- **A host-level pointer hook before the tree**, as key edges have. A key has no position, so a host hook is
  the only way to take it globally; a pointer's target is found by hit test, and a program that wants the
  whole surface sets the hook on its root.

**Not designed here.** More than one pointer at a time (multi-touch, pinch); click counts; cursor shapes;
drag and drop between controls; text selection by drag, which is a consumer of the hook.

**Invariants.**
- Every hit test and every on-screen placement goes through the shown geometry; an arranged rect is layout
  state.
- Every `enter` is followed by exactly one `leave`, and every consumed `down` by exactly one `up`, to the
  same control.
- One press enters the tree on one channel: pointer events to a capturing control, or the click gesture.
- A wheel never changes a selection, and an unconsumed wheel is the host's.
- The router compares its targets and delivers only to controls the program has not released.

**Paired proofs a build needs.**
- A scrolled ScrollViewer and a scrolled native List: the hit at a shown row is that row, and a point in the
  gutter or frame hits the container. Sabotage: ignore `content_view` in the descent.
- `shownRect` of a TextInput inside a scrolled viewer equals where its pixels are (a painted-pixel probe),
  and is null once scrolled out. Sabotage: return `rect`.
- A wheel over nested viewers scrolls the inner until its limit, then the outer; at both limits the result
  is not `consumed`. Sabotage: always return true.
- Three 40-unit line deltas scroll one row on the third (`WheelAccum`). Sabotage: drop the remainder.
- A Slider `down`, a `move` outside the surface (negative coordinates), an `up`: the value follows and no
  click runs; the same press on a Button runs its click once.
- `hostFocus(false)` mid-drag delivers one synthetic `up`, and a later real `up` delivers nothing.
  Sabotage: skip the release.
- A SplitView drag across a relayout keeps capture and the ratio follows.
- A wheeled List keeps its view across an arrange pass while the selection is unchanged.
- A consumed wheel re-resolves the hover to the control now under the stationary pointer.
- Harness: a `wheel` listener call is `preventDefault`ed exactly when consumed, and `pointercancel` after a
  consumed down leaves no capture.
- C ABI: an out-of-range kind or button is `PRISM_ERR_ARG` and delivers nothing.
