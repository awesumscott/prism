# prism accessibility mirror — the semantic face's browser binding

`[candidate]` — built and proven under the host tests, the Node harness and a headless Chromium DOM dump; promotes to
`[built]` when a screen reader reads and activates `web_demo` in a real browser.
The browser twin of the UIA bridge `rendering-projections.md` §3 calls "a real bridge to write". The thesis
it binds is Enix's `semantic-ui.md`; the focus rule is `focus-model.md`; node rects come from
`pointer-model.md` item 1.

**Problem.** A canvas is opaque to assistive technology. Under the browser host the semantic projection
reaches the page as `SemanticWire` bytes (`prism_web_semantic`) and nothing presents them to the user.

**Forces.**
- Where the mirror can live. Canvas fallback content is focusable, but its elements have no layout boxes;
  hit regions, the one way to give them bounds, never shipped and left the HTML standard; whether fallback
  content is in the accessibility tree at all is unresolved. Flutter web, Figma and Google Sheets each use
  positioned elements over the canvas, and Figma places them exactly so magnifiers, screen-reader outlines
  and voice control land in the right place. egui on the web has no DOM mirror (AccessKit's web adapter is
  planned, not shipped).
  ([whatwg/html 7490](https://github.com/whatwg/html/issues/7490),
  [Flutter](https://docs.flutter.dev/ui/accessibility/web-accessibility),
  [Figma](https://www.figma.com/blog/building-accessibility-into-a-canvas-based-product/),
  [AccessKit](https://github.com/AccessKit/accesskit))
- How activation arrives. A screen reader's activate becomes a DOM `click` on the element, with synthetic
  pointer events at its centre in some browsers and none in others; NVDA and JAWS in browse mode swallow
  Enter and Space and fire `click`. Flutter's engine listens for `click` for this reason. A touch screen
  reader's tap lands at the centre of the element's box.
- Sliders. Flutter mirrors an adjustable node as a hidden native `<input type=range>` so the browser gives
  assistive technology its increment and decrement; a `div` with `role=slider` is reported not adjustable
  by mobile screen-reader gestures.
- Focus. Real DOM focus on the element is announced everywhere; `aria-activedescendant` is reported to do
  nothing on iOS. `aria-hidden` may not sit on a focusable element. `role=application` turns off browse
  mode, and the Authoring Practices keep it for the narrowest widget that needs it.
  ([WAI-ARIA 1.2](https://www.w3.org/TR/wai-aria-1.2/),
  [APG keyboard practices](https://www.w3.org/WAI/ARIA/apg/practices/keyboard-interface/))
- Element identity. Replacing a focused element drops focus to the body, and Flutter updates by node id
  with minimal moves and treats a role change as the one case that replaces an element.
- `SemanticWire` is the cross-process act wire, and its limits are right for that and wrong here: 64
  events and 1 KiB of names (then `FLAG_TRUNCATED`), no rects, no node key, and verbs withheld from an
  actable node without an automation id. `Control.id` is stable and unique but required only on actable
  nodes and capped at `ID_MAX` (16) bytes, so it cannot key every node of a mirror.
- `Role` has nine values; a radio button and a checkbox are both `toggle`, a slider and a text field both
  `field`. The control's `WidgetKind` already tells them apart.
- prism's rule for facts that cross the tree's edge: compute them where they leave, never store a copy
  (`focus-model.md`).

**Chosen shape: a mirror stream produced in the module on every painted frame and compared by hash, and a
page half that applies it to positioned DOM elements by key. The `FocusRing` stays the one focus authority;
DOM focus follows it.**

1. **`SemanticMirror`** (`semantic/mirror_sink.zig`), a fourth sink on `semanticView`, allocator-backed and
   unbounded. Per `open`: a key, `Role`, the `WidgetKind` tag (or none), state without `hovered`, flags
   (ring member, accepts text), the shown rect in surface pixels (`core.shownRect`, multiplied out in the
   cell look; empty when clipped or unarranged), the attenuated verbs as a bitset, name, live value, the
   typed value, the numeric value (normalized for a scroll bar or progress bar; in the control's units with min, max and step for a slider or numeric up-down), and a scroll bar's axis
   (a flag; stream version 3), a disclosure's `expanded` state (stream version 4), a ring member's Tab-stop bit and group key (stream version 5), and a radio's position and set size and the radio group host flag (stream version 6), the access key of a control it activates (stream version 7), and the kind codes of the controls a target may draw itself or realize natively (stream version 8). `tomb`, `close`
   and `layer` as on the wire. It does not apply the automation-id gate: that rule protects a cross-process
   address, and the mirror's address is the key. The stream opens with its version and a generation.

2. **The key is the control's address, valid for one generation.** It is opaque to the page, which uses it
   only to match elements across updates and to name a node back. It is never dereferenced on the way in:
   `resolveByKey` runs the one projection walk (`projectForest`) under the session's caps and answers the
   node whose address matches, or nothing. An address reused by a rebuilt control is then simply the node
   now at that place, and the generation check in item 5 keeps an act from landing on a tree the user was
   not shown.

3. **In step by comparison, not by notification.** While the mirror is on, each painted frame rebuilds the
   stream and hashes it. A changed hash bumps the generation and sets `FrameFlags.semantic`; the page then
   reads `prism_web_mirror` and applies it. No control marks itself semantically dirty, so none can forget
   to; an idle frame costs nothing; hover and a frame-rate `Image` change no byte of the stream. With the
   mirror off the walk never runs.

4. **The DOM** (`prism_web.js`, `mount`'s `a11y` option).
   - A sibling container over the canvas's box, never fallback content. Each node is an element nested as
     the tree is, `position: absolute` at its shown rect relative to its parent's (surface pixels divided
     by the backing ratio), with no background and transparent text. A node with an empty rect stays in the
     DOM at one pixel, so reading order holds while only what shows can be touched. Document order is
     projection order; a `layer` is a sibling after the base, in stack order.
   - Updates are keyed: an element is reused while its key and mapped role hold, attributes and text are
     written only when they differ, children are moved minimally, and a role change replaces the element
     and restores focus.
   - The elements take no pointer: `pointer-events: none`, so the mouse, a touch and a touch screen
     reader's centre tap reach the canvas and run the ordinary click gesture at that point.
   - With the mirror on the canvas is `aria-hidden` and not focusable; the container's root, named by the
     page (`a11y.label`), is the focus holder when no node is.

5. **Activation.** A `click` event on a mirror element (the form an assistive technology's activate takes
   when it sends no pointer) calls `prism_web_act(key, verb, generation)`. A generation that is not the
   current one is refused and the page re-syncs. Otherwise the key resolves through `resolveByKey` and the
   verb runs through `invokeAction` under the session's human-input caps, the same enforcement a pointer
   click gets. A disabled node refuses every verb (the stream's `disabled` bit is the same fact `invokeAction`
   honours), and so does an action nothing is wired to; both answer `refused`, never `done`. (The C ABI's `prism_control_invoke` answers `PRISM_OK` for an action with a NULL callback: c-abi.md §9.) A mirror rebuild
   that ran out of memory leaves the old generation in place but retires it, so an act on it answers stale. Input that may have run a handler retires the generation: a successful `act` (other than
   `focus`), a consumed pointer press, release or drag, a consumed wheel, a consumed key edge, a handled
   translated key, committed text and a blur (`focus(false)`, which runs the synthetic ups and the leave) each mark the stream retired and repaint, so `act` answers stale
   until the next painted frame has rebuilt the stream under a new generation (a handler can rebuild a
   control in place under the same key, so a second act on the old generation could run what the user was
   never shown). A hover or a leave does not retire it. A range input's change becomes
   focus on its node (skipped when it already holds it, or took it from the previous step of the same generation: the first step's arrow retires the generation, and a second step before the next frame must not be refused as stale) and one translated arrow key, so the control's own key
   path moves the value: Right or Left, Up or Down for a vertical scroll bar (the stream names the axis;
   its value grows downward and it declines Left and Right), Home or End at an end. The browser
   host offers an arrow key to the focused control (`FocusRing.handleArrow`); an arrow never moves focus (Tab and Shift+Tab do), so one the control declines is answered `declined` and the page leaves its default alone. A text field that declines an arrow at its edge keeps it (Left and Right always, Up and Down too for a TextArea, the only control that answers `VTable.text_multiline`). A radio group and a ToolBar are each one Tab stop with arrows inside (item 6 for how the mirror shows that).
   `set_value`, `scroll` and `text` have no assistive-technology event and are reached through focus and
   keys.

6. **Focus.** Ring members, and the node the projection says holds focus (a menu row: the menu owns the keys,
   its rows are not ring members), are the mirror's only focusable elements. After each sync,
   while the host holds focus, DOM focus is put on the element of the node projected `focused` (the gate's
   conjunction, so a menu that owns the keys takes it and gives it back; when the focused element is removed with the menu, a sync hands focus to the node projected focused, else the container, rather than leaving it on `<body>`). The key listeners move to the
   container, so a key on any mirror element takes the path it takes on the canvas; Tab moves the ring and
   focus follows.

   *Groups and the roving tabindex.* Each ring member carries a Tab-stop bit (`FocusRing.isTabStop`: the one member of a group the ring's Tab stops on, every ungrouped member) and a group key (`FocusRing.groupKey`: `VTable.radioGroup` for a radio, a shared `Signal`; `VTable.roving` for a ToolBar's children, the ToolBar's own address), one concept for both group kinds. A member's `tabindex` is `0` on a stop and `-1` otherwise, so the page's Tab sequence has the one stop per group the ring has (the module still takes every Tab: the key listener consumes it). A ToolBar is a container node, kind code 22: `role=toolbar` with `aria-orientation=horizontal`. A radio group's `radiogroup` is its host (`FocusRing.groupHost`: the named plain container that holds the group's radios and no other ring member, found from the ring once per build): the node carries flag bit 4 and, in `group`, the group's key, and the page makes it `role=radiogroup` with its name as `aria-label` (it has one by rule). The radios sit under their real parents, through any unnamed intermediates; there is no synthesized element. Every radio carries `group_pos` and `group_size` (`FocusRing.radioPosition`: ring order, a disabled member counted, across every parent), which the page writes as `aria-posinset` / `aria-setsize`, so a group split across columns is one set. A group with no host (unnamed, or sharing its container with other focusable controls) emits no group element: its radios keep their position and size, and a named ancestor, if any, is their `group` context. An app names a group by naming the container that holds the radios (`Control.name`, `prism_control_set_name`), or by framing them in a GroupBox whose caption is then the name. After Escape leaves the mirror (`release`), `park` writes every `tabindex` `-1` until the next focus inside, so the next native Tab does not land on a stop after the blurred element and the page can still be left. A `focus` event the page did not cause (the reader moved it) calls `prism_web_act` with
   `focus`, which is `FocusRing.focus` on a member and nothing otherwise. Non-members are read by the
   virtual cursor and never hold focus. No `role=application`: browse mode reads the tree and its Enter
   arrives as the `click` of item 5.

7. **Text.** While a text control holds focus, the host's one input element stands for its node: it loses
   `aria-hidden`, takes the node's name as its label and its value as its content with the caret at the
   end (written outside a composition), and the node's own element is hidden from the tree. Commits enter
   as they do now. The mirror's value is the field's committed text; a composition in progress is not in it (the focused native element announces the composition itself). A masked field's value is already stars at the source. The caret's index is not on the
   semantic face, so a reader hears the content and not the caret's place in it.

8. **Redaction.** The mirror is projected under the session's `caps`, the set a click at this surface runs
   under: what this user may activate is what their reader is told. An unobservable node is absent, a
   tombstoned one is an unnamed disabled element of its role, and an entry is present only where its anchor
   is.

9. **On by default.** The page mounts the mirror unless told `a11y: "off"`. The cost is one projection
   walk and hash per painted frame and a DOM update per semantic change. The build measures it with
   `tools/web-bench.mjs`; above 5% of `frame()`'s median on the gallery at 1920x1080 the default becomes
   Flutter's opt-in button and the number is recorded. Measured (Node 20, the Image repainting every frame, so
   every frame rebuilds and hashes the stream), `frame()` median on the gallery at 1920x1080, nine alternating
   runs each: ReleaseFast 0.875 ms off, 0.888 ms on (+1.5%); ReleaseSmall 0.833 ms off, 0.844 ms on (+1.3%).
   The default is on.

**Role mapping** (`Role`, refined by `WidgetKind`).

| prism | DOM |
|---|---|
| `group` | `role=group` when named, else a bare element; a radio group's host (flag bit 4): `role=radiogroup`, named; kind `toolbar`: `role=toolbar` with `aria-orientation=horizontal` |
| `region` | `role=region` when named (ARIA requires the name), else bare; `progress` kind: `progressbar` with `aria-valuenow`; a tooltip entry: `tooltip` |
| `region` of kind `scrollviewer` | `region` always, named by the control, else by the page's `a11y.labels.scrollArea` (default `Scrollable area`): it is a ring member, so a focusable stop must not be a bare node |
| `label` | a bare element whose text is the name (a `TextBlock` is a label named by its text, a `RichText` by its runs joined) |
| `button` | `button` |
| `toggle` | `checkbox`, or `radio` for the `radio` kind, with `aria-checked`; a radio carries `aria-posinset` / `aria-setsize` from its group; the group's named host is the `radiogroup` (item 6) |
| `field` | `edit`: `textbox`; `textarea`: `textbox` with `aria-multiline`, its text as the value like `edit` (a read-only TextArea is not marked `aria-readonly`: the projection carries no read-only state bit); `slider`, `scrollbar`: native `<input type=range>` (a scroll bar adds `aria-orientation`); `numericupdown`: `spinbutton`; no kind: `group` whose text is the value |
| `list` | `listbox`, `completion_list`: `listbox`; `combo`: `combobox`; `tree`: `tree`; `table`: `grid`; `context_menu`: `menu`; else `list` |
| `listitem` | by its parent: `option`, `treeitem`, `row` (a `grid`'s) or `listitem`, with `aria-selected` where the role takes it |
| `menuitem` | `menuitem` under a `menu`, else `button` |
| a `field` of kind `edit` in a `row` | `gridcell`, named by the column, its text the cell's value (a table cell is read-only; ARIA wants a cell inside a row) |
| any other child of a `row` (a control column's `button`) | its own element inside a `gridcell` wrapper that carries the box; the element keeps its role, name, click and focus |
| `disabled`, `checked`, `selected`, `expanded` | `aria-disabled`, `aria-checked`, `aria-selected`, `aria-expanded` (written only on a node that is a disclosure: a TreeView branch row; a leaf has none) |
| typed value | `aria-valuetext` (a date as ISO 8601, an index as "n of m" with its label) |

No ARIA equivalent, and dropped: `hovered`; the `keys` bit of a layer beyond where focus sits; a tombstone's
sealed-ness beyond `aria-disabled`.

**Slider value text** `[built]` (tracker 01M8XV7SS). The page used to write a Slider as a native range
scaled 0..1000 with an `aria-valuetext` of "n%" made up from the normalized value, and `ax-values` saw both
engines report the raw number. It now writes the control's own units.

*What was seen is the instruments.* Chromium serializes a range input's value and its `aria-valuetext` as two
attributes (`kValue`, `kAriaValueText`); every platform mapping prefers the text for a range control
(`AXNode::GetAriaValueTextOrValue`: MSAA/IA2 `accValue`, UIA `Value`, UIA `AriaProperties`; Android puts it in
the state description), and the DevTools tree alone builds its `valuetext` property from `kValue`. Chromium 120
still had one attribute holding the text, which is why older write-ups show CDP honouring it. Firefox has honoured
it on the implicit slider role since 63 (`LocalAccessible::Value` tries the attribute first), and Playwright's
`ariaSnapshot` is not Firefox's tree. WebKit returns it as the value description of any range control, and iOS
speaks that in place of the number. So on a native range the text is spoken, by source in all three engines; it
was measured (`Prism.UiaCheck --probe` on `examples/web/range-probe.html`, Edge 158.0.4370.45 on Windows): UIA `Value` reads "low" for a range with `aria-valuetext="low"`, "3" for one without the attribute, and "low" for a `div role=slider` with it, `RangeValue` 3 for each, so Edge's UIA provider speaks the text where there is one, as the source says. Firefox is not installed on that machine and was not run.
([`ax_node.cc`](https://github.com/chromium/chromium/blob/158.0.8127.0/ui/accessibility/ax_node.cc),
[`ax_platform_node_win.cc`](https://github.com/chromium/chromium/blob/158.0.8127.0/ui/accessibility/platform/ax_platform_node_win.cc),
[`inspector_type_builder_helper.cc`](https://github.com/chromium/chromium/blob/158.0.8127.0/third_party/blink/renderer/modules/accessibility/inspector_type_builder_helper.cc),
[`browser_accessibility_android.cc`](https://github.com/chromium/chromium/blob/main/content/browser/accessibility/browser_accessibility_android.cc),
[crbug 512865828](https://crbug.com/512865828),
[Firefox bug 1475376](https://bugzilla.mozilla.org/show_bug.cgi?id=1475376),
[`LocalAccessible.cpp`](https://github.com/mozilla-firefox/firefox/blob/main/accessible/generic/LocalAccessible.cpp),
[`AccessibilityNodeObject.cpp`](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/accessibility/AccessibilityNodeObject.cpp),
[`WebAccessibilityObjectWrapperIOS.mm`](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/accessibility/ios/WebAccessibilityObjectWrapperIOS.mm),
[the same finding in another project's tooling](https://github.com/prism-ds/prism3/issues/2308))

*Decision: the native range stays, in the control's own units, with the value text written from the same number.*
- **`div role=slider` is rejected.** A reader's increment reaches a `div` only as a synthesized arrow key. WebKit
  sends one when it cannot set the value. Chromium sends one only under the runtime feature
  `SynthesizedKeyboardEventsForAccessibilityActions`, `experimental` in 158; without it `AlterSliderOrSpinButtonValue`
  sets the value of a native slider and does nothing for an ARIA one, so TalkBack's adjust on Chrome would announce
  a slider and move nothing, as reported in the field. It would buy a text channel the native range already has.
  ([`ax_node_object.cc`](https://github.com/chromium/chromium/blob/158.0.8127.0/third_party/blink/renderer/modules/accessibility/ax_node_object.cc),
  [`runtime_enabled_features.json5`](https://github.com/chromium/chromium/blob/158.0.8127.0/third_party/blink/renderer/platform/runtime_enabled_features.json5),
  [WebAIM thread 9067](https://webaim.org/discussion/mail_thread?thread=9067),
  [Flutter's `incrementable.dart`](https://github.com/flutter/flutter/blob/master/engine/src/flutter/lib/web_ui/lib/src/engine/semantics/incrementable.dart))
- **Own units**, because a range has two channels and a client picks one: the text, and the number (UIA
  `RangeValue`, Android's `RangeInfo`, the macOS value, iOS's two-decimal number when there is no text). 0..1000
  makes the number a scale nobody chose, and "n%" is wrong for a Slider of 0..10. With `min`, `max` and `value`
  in the control's units and the text the same number, both channels say one true thing, and the design does not
  depend on which a reader takes or on an engine keeping its text mapping.
- **The text is always written** on a Slider (the typed value's text when there is one, else the number): without
  it TalkBack speaks a percentage of the range and iOS two decimals, and the readers disagree.

*For `web_demo`'s "level" (0..100, step 5) at 80.* From source unless marked.

| reader | spoken value | adjust |
|---|---|---|
| Windows UIA client in Edge (measured by the proofs below) | `Value` "80", `RangeValue` 80 of 0..100 | `SetValue` as now |
| NVDA with Edge (measured: `win-nvda-check.sh`, below) | "80 level slider" | arrow keys, the key path |
| JAWS with Chrome or Edge (`accValue`) | "80" | arrow keys, the key path |
| Narrator with Edge | "80" by either pattern | arrow keys |
| NVDA with Firefox | "80" | arrow keys |
| VoiceOver with Safari, macOS | "80" (value description) | VO increment: the input changes, one step |
| VoiceOver with Safari, iOS | "80"; without the text it would be "80.00" | swipe up or down: one step |
| TalkBack with Chrome | "80" (state description); without the text "80 percent" | volume keys or swipe: one step |
| TalkBack with Firefox | not known | not known |

A scroll bar has no units of its own: it is 0..100 with the text "n%".

*The stream, version 8* (`mirror_sink.zig`, `MIRROR_VERSION` in `prism_web.js`). `has_num` is `num_kind`: 0 none; 1 a fraction, `num` in 0..1 (scroll bar, progress
bar); 2 ranged, `num` in the control's units (Slider, NumericUpDown). Three `f32` follow `num` in every `open`:
`min`, `max`, `step`, zero unless ranged. `NativeWidget` carries them in the `slider` and `numericupdown` payloads (`range_min`, `range_max`,
`range_step`, formerly `nud_*`; the Slider and NumericUpDown fill them) with `range_value`, the value
in those units; `value` stays normalized for a Slider, which the Win32 trackbar and agents read. Version 4 added state bits 4 and 5 (`expanded` is known; its value) so a TreeView branch row carries `State.expanded` (`?bool`, `null` = not a disclosure; it was `checked`); `SemanticWire`'s state byte carries it too since wire v3 (bits 5 and 6). Version 5 added flag bit 3 (Tab stop), a `u64` group key after `flags` (0 for none) and kind code 22 (toolbar). Version 6 added flag bit 4 (radio group host; `group` is then the group's key) and a `u16` `group_pos` and `u16` `group_size` after `group` (0, 0 for a node that is no radio). Version 7 added a `u8` `mnemonic` after `group_size`: the ASCII-lowercase access key (`Control.mnemonicChar`, the one the Win32 UIA snapshot carries) of a control whose access key activates it (`on_mnemonic == .activate`: a Button, Checkbox, RadioButton, tab stub, Expander, Accordion header; a caption's `.focus_next` key is not advertised), 0 for none, and 0 for every node while the cues are off (`prism_web_mnemonic_cues(0)`; `mount` turns them off on Apple platforms, where Option+letter composes text and no chord arrives). The page writes `aria-keyshortcuts="Alt+S"`, never `accesskey` (the browser would bind its own modifier and click the element, a second route into the same act); the node's name is already the stripped label. Version 8 added kind codes 23 (calendar), 24 (datepicker), 25 (timepicker) and 26 (separator): Calendar, DatePicker, TimePicker and Separator carry a native-widget descriptor so a target can map them (Win32 `SysMonthCal32`, `SysDateTimePick32`, an etched STATIC); the page writes no new element for them. A page built for
version 7 reads nothing from a version 8 stream, and the reverse. The module ABI is 10 (9: access keys; 10: `prism_web_system_colors`): an Alt (+Shift) chord with an ASCII letter or digit is a keystroke the page sends to `translated` before it prevents the default, and prevents it only on `handled` (a `declined` chord, one no visible control claims, stays the browser's: its menus, Firefox's Alt menu bar). The page does not intercept a lone Alt, so Firefox's menu-bar toggle on Alt's release is unchanged. The chord is keyed by the layout's character; off Apple platforms an Alt press whose character is not ASCII (a Cyrillic or Greek layout) falls back to the physical `KeyboardEvent.code` letter or digit (`translateKey`'s `apple` argument, default `isApplePlatform(navigator)`, makes it text on macOS and iOS, where Option composes). A focused control that consumes the physical edge (the demo's picture counts held keys) takes the chord before the access key is tried.

*The page* (`rangeAttrs`). Numbers from the stream are `f32`; each is written as a seven-digit decimal.
- Slider: `min` and `max` are the control's. `step` is a display grid, a hundredth of the control's step (never
  finer than a hundred-thousandth of the range; a thousandth of the range when the control's step is not
  positive): a pointer drag leaves the Slider between its steps, and a range input rounds its value to its grid, so
  at the control's own step the element would misstate a dragged value and, rounded up to `max`, could no longer be
  incremented. `step="any"` is out: WebKit's increment adds the `step` attribute's number. The value is the
  control's rounded to the grid, and never an end the control is not at (one grid short instead). `aria-valuetext`
  is the typed value's text, else that same number.
- Scroll bar: 0..100, step 1, the value the rounded percentage under the same end rule, text "n%".
- Spin button: gains `aria-valuemin` and `aria-valuemax`.
- The `input` listener compares against the element's own `min` and `max`. One change is
  still one key: the control's key path owns the step.
- The role mapping row is unchanged: `slider` and `scrollbar` are a native range.

*Proofs.*
- Engine premise (`Prism.UiaCheck --probe`, a fixture page `examples/web/range-probe.html`: a range of 0..10 at 3
  with `aria-valuetext="low"`, one without the attribute, a `div role=slider` with it): UIA `Value` reads "low",
  "3" and "low", `RangeValue` 3 each. Sabotage: drop the attribute from the fixture. Run against Firefox too when it
  is installed, reported and not required (not installed on the Windows side; not run). Built: 9 ok, 0 failed.
- Host: a `Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 })` opens with `num_kind` 2, `num` 5, 0, 10, 1; a scroll bar with `num_kind` 1
  and zeros; the header says 3. Built. Sabotage: emit the normalized value.
- Harness, the mapping as a pure function: 0..100 step 5 at 64.93506 gives value and text "64.95" on step "0.05";
  at 99.99 gives "99.95"; a step of 0 gives a thousandth of the range; 0..1 step 0.05 at 0.4 gives "0.4".
  Built. Sabotage: drop the end rule; write the unrounded number as the text.
- Harness (fake DOM, both wasm tags): the demo's range has `min` 0, `max` 100; an `input` at 100 from 0 is End
  (module 100), at 0 is Home, at one grid above is one step (5). Built. Sabotage: compare against 1000.
- Browser (`ax-values`): Chromium's tree gives the slider `valuemin` 0, `valuemax` 100 and a value equal to the
  status line's; in both engines the element's `value`, its `aria-valuetext` and the status line agree after a
  pointer click at 65% and three arrows. Sabotage: the 0..1000 scale; the unrounded text. Built; the mismatch note is gone:
  the DevTools `valuetext` and the ARIA snapshot are not asserted as text.
- Windows UIA (`Prism.UiaCheck`): `RangeValue` is 0..100 and equals the status line's number; `Value` equals that
  number as text; `SetValue(100)` and `SetValue(0)` read back exactly, another value is one step. Sabotage: a
  `max` of 1000; `aria-valuetext` "n%" (the old text) fails `Value`. Built: 20 ok, 0 failed.
- Hands-on, seen or not seen: each row of the table above that is not the UIA client, and that no reader speaks
  the value twice.

Not designed here: a reader's `SetValue` to an exact number stays one step toward it; reaching `set_value` from
the range's `input` would need the verb to take a number.

**Crossing the other hosts.** The sink is the library's. A terminal has the terminal's own reader over its
cells. Win32 native widgets carry the OS's accessibility and its owner-draw islands are opaque; the UIA
bridge of §3 would consume this stream (key, rect, kind), as would AT-SPI or NSAccessibility bridges for
`desktop-host.md`'s window and an additive C ABI export for an embedding host. None of those is designed
here. Enix reads `SemanticWire`, unchanged.

**Rejected.**
- **Canvas fallback content.** Spec-blessed, used by pdf.js, and unable to give a node a place on screen.
- **Extend `SemanticWire`** with rects and keys. It is Enix's act wire with a version every reader checks,
  and the mirror needs neither its bounds nor its id gate.
- **Diff in the module and send patches.** The page needs the whole tree to build elements anyway, and a
  patch protocol is a second format to keep correct for a stream of a few kilobytes.
- **A dirty flag for semantic change.** Every control would have to remember to set it; the hash cannot be
  forgotten.
- **`aria-activedescendant` on one focused container.** One focus hand-off fewer, and no announcement on
  iOS.
- **`role=application`.** It trades browse-mode reading for key pass-through the mirror already gets in
  focus mode.
- **Pointer-taking mirror elements with events forwarded to the canvas** (Flutter's arrangement). It puts
  every pointer path through a second layer to serve an activation the `click` listener already serves. It
  is the fallback if a reader is found not to deliver `click` to a `pointer-events: none` element. Windows UIA in Edge
  does deliver it (the UIA proofs above), and so does NVDA's default action through IAccessible2; the mobile readers are still to be seen.
- **Automation ids as keys.** Absent on most nodes.
- **Two focus authorities partitioned**, as §3 does for Win32. There the OS owns real widgets; here every
  element is the tree's own shadow.

**Not designed here.** Announcements: the semantic face has no live-region notion, so a status line that
changes is heard only when visited. A caret index and selection on the face. A control activated only
through `activate_at` (a TreeView row) offers no verb, so a reader operates it by keys; giving such rows
`.invoke` is a change to the control.

**Invariants.**
- The mirror shows exactly what `semanticView` emits under the session's caps: one walk, one predicate.
- A key is compared, never dereferenced, and an act names the generation it was read in.
- The `FocusRing` is the focus authority; DOM focus is written from it and reaches it only through `act`.
- An activation from the mirror runs `invokeAction`, never a page-side copy of a control's step.
- An element's identity holds while its key and mapped role hold.
- With the mirror off no projection walk runs.

**Paired proofs a build needs.**
- Host: a tree of more than 64 nodes mirrors whole. Sabotage: bound it as the wire is.
- Host: a Button inside a scrolled viewer carries its shown rect; scrolled out, an empty one.
- Host: two frames with only an Image invalidated, or only a hover moved, keep the generation; a changed
  label, a moved focus and an opened overlay each bump it once. Sabotage: hash a constant.
- Host: `act` with a held cap runs the handler once; without it the handler count is unchanged; a stale
  generation or an unknown key runs nothing. Sabotage: skip the generation check; dereference the key. A second act within one generation after a handler
  ran answers stale (sabotage: do not retire on a successful act).
- Host: a node behind an unheld `observe_cap` contributes no byte of its name. Sabotage: project with all
  caps.
- Harness (fake DOM, both wasm tags): the demo's Pause button is an element with `role=button`, its name,
  and a box equal to `focusRect` when focused; a `click` on it toggles the pause; after a counter changes
  the same element object is there with new text; Tab moves `document.activeElement` to the next ring
  member's element; a foreign `focus` event moves `focusRect`; with a TextInput focused the input element
  carries its name and value; `a11y: "off"` creates nothing and never calls `prism_web_mirror`.
- Browser (`scripts/web-check.cjs`, groups `ax-roles`, `ax-values`, `ax-states`, `ax-menu`; orchestrator-run,
  Chromium via CDP `Accessibility.getFullAXTree`, Firefox via Playwright's `ariaSnapshot`, which is the ARIA name
  and role rules applied to the DOM, not Firefox's native tree: Playwright's Firefox exposes none): the computed
  roles and names of the demo's controls and the absence of the canvas; the Slider a range whose value follows the
  module; focus in the tree following Tab; the opened context menu a `menu` of `menuitem`s, focus on its first item when the keyboard opened it and on the `menu` container (tabindex -1) when the pointer did, nothing being highlighted. Each `menuitem` element's rect lies on its painted row.
  Sabotage: a wrong role, a dropped name, a wrong range scale, no focus hand-off, a menu left a `list`, a menu row
  that cannot take focus. The Slider is asserted in its own units (0..100; the element's value equals its
  `aria-valuetext`); the DevTools `valuetext` and the ARIA snapshot are not asserted as text, which is the instruments and
  not the engines ("Slider value text"). The table is a `grid` because ARIA 1.2 allows `aria-selected` on
  a row only inside a `grid` or `treegrid`: Chromium dropped it on a `role=table` row and now reports the selected row. The demo has no checkbox, disabled node or disclosure, so
  `checked`, `disabled` and `expanded` are asserted absent and not yet present. (`aria-expanded` is proved by the Node harness, `mirror diff: a disclosure's expanded state`.)
- Windows UI Automation (`bindings/csharp/win-uia-check.sh`, program `Prism.UiaCheck`; orchestrator-run, needs
  Windows with Edge and an unlocked desktop, run through WSL interop): headed Edge on `web_demo`, a UIA client reads
  the tree the way a screen reader does. `InvokePattern.Invoke` on the Pause button toggles the module's pause, twice;
  the Slider's `RangeValuePattern` reads 0..100 (the status line's number; `Value` is that number as text), `SetValue(100)` and `SetValue(0)` reach the module as End and Home
  and read back exactly, any other value is one step toward it; the table is a `GridPattern` of three rows whose
  `SelectionItemPattern.IsSelected` reads the module's selected row. **Answer to the first fallback: a `click` does reach
  a `pointer-events: none` element when it comes from the platform accessibility API** (Edge's UIA `Invoke` runs the
  element's default action, a DOM `click`, with no pointer), so Flutter's pointer-taking elements are not needed for
  Windows UIA clients. Known mismatch, printed and not failed: `SelectionItemPattern.Select` on an unselected row
  also arrives as a `click` on the row element, and a table row offers no verb, so the module's selection does not
  move (`activate_at` only; see "Not designed here"). Sabotaged, each red: skip `act` in the click listener, a range max of
  1000, End dropped, Home dropped, the table left a `table`, `aria-selected` dropped, the status text emptied, a row
  left a `listitem` (the two grid ones end in an exception after their failed row count, exit 2). The client passes `--force-renderer-accessibility`: launched through interop it did not reliably count
  as an assistive technology to Chromium. A locked Windows session hides the page and Edge exposes no web tree, so the
  program refuses to run then (exit 2).
- NVDA (`bindings/csharp/win-nvda-check.sh`, plugin `tools/nvda/prismdrive.py`; orchestrator-run, needs Windows with
  Edge and an unlocked desktop): a portable NVDA 2026.3.2 (downloaded, sha256-pinned, never installed, under
  `%LOCALAPPDATA%\prism-nvda`) with the "No speech" synthesizer, on headed Edge showing `web_demo`. NVDA follows the
  foreground and takes keys through a keyboard hook, so nothing here is a key: the plugin, inside NVDA, finds the
  document by Edge's process, takes its browse-mode tree interceptor and calls the scripts a key calls (quick
  navigation, activate, `IAccessibleValue::setCurrentValue` for the Slider), and records the speech sequences
  NVDA hands its synthesizer (`speech.extensions.pre_speech`) while a command runs. **Measured, Edge in the
  background:** a quick-nav to the Pause button speaks `Pause button`; the Slider speaks `0 level slider` and, after 16
  one-step sets toward 80 (the mirror moves one step per set), `80 level slider`: own units, no percent sign, and
  the status line reads `slider: 80`; the table speaks `table with 3 rows and 2 columns row 1 column 1 A-101` and its
  rows `row 2 column 1 B-202`, `row 3 column 1 C-303`; NVDA's activate (the default action) on Pause toggles the module
  (`paused: 0`, `1`, `0`, read from the status line in NVDA's buffer). Sabotaged, each red: the button role dropped
  (Pause and the Slider no longer found as button and slider), the accessible names dropped, the Slider text as
  "n%" (`0% level slider`), the table a `list`, a row a `listitem`, `act` skipped in the click listener. Findings that
  shaped it: NVDA puts its in-process code into the browser only when the browser is the foreground window at least once while NVDA runs
  (Edge takes it when it opens; the check hands it straight back, and all assertions run with Edge in the background); a
  window the OS covers needs `--disable-features=CalculateNativeWinOcclusion --disable-backgrounding-occluded-windows`
  or Chromium hides the tab and serves no tree; a minimized window parks its document in a hidden window. Firefox is
  not installed on this machine, so the NVDA with Firefox row is not checked. NVDA's own log is kept off (it can hold
  whatever else is on screen) and the work directory is removed at the end.
- Bench: `frame()` with the mirror on against off, the number in the changelog.
- Hands-on, each recorded seen or not seen: NVDA with Firefox (NVDA with Edge is the check above), VoiceOver with Safari, TalkBack
  and VoiceOver on a phone exploring by touch; whether transparent elements are announced; whether `click`
  reaches a `pointer-events: none` element through a screen reader other than Windows UIA's Invoke; the range
  input's increment.
