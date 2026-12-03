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
   typed value, the normalized numeric value for a slider, scrollbar or progress bar, and a scroll bar's axis
   (a flag; stream version 2). `tomb`, `close`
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
   click gets. Input that may have run a handler retires the generation: a successful `act` (other than
   `focus`), a consumed pointer press, release or drag, a consumed wheel, a consumed key edge, a handled
   translated key, committed text and a blur (`focus(false)`, which runs the synthetic ups and the leave) each mark the stream retired and repaint, so `act` answers stale
   until the next painted frame has rebuilt the stream under a new generation (a handler can rebuild a
   control in place under the same key, so a second act on the old generation could run what the user was
   never shown). A hover or a leave does not retire it. A range input's change becomes
   focus on its node (skipped when it already holds it, or took it from the previous step of the same generation: the first step's arrow retires the generation, and a second step before the next frame must not be refused as stale) and one translated arrow key, so the control's own key
   path moves the value: Right or Left, Up or Down for a vertical scroll bar (the stream names the axis;
   its value grows downward and it declines Left and Right, which would move focus), Home or End at an end. The browser
   host offers an arrow key to the focused control before the ring does (`PixelSession.Config.arrows_to_control`); a text field that declines an arrow at its edge keeps it (Left and Right always, Up and Down too when the field is multi-line, `VTable.text_multiline`) instead of letting it move focus away.
   `set_value`, `scroll` and `text` have no assistive-technology event and are reached through focus and
   keys.

6. **Focus.** Ring members, and the node the projection says holds focus (a menu row: the menu owns the keys,
   its rows are not ring members), are the mirror's only focusable elements (`tabindex="-1"`). After each sync,
   while the host holds focus, DOM focus is put on the element of the node projected `focused` (the gate's
   conjunction, so a menu that owns the keys takes it and gives it back). The key listeners move to the
   container, so a key on any mirror element takes the path it takes on the canvas; Tab moves the ring and
   focus follows. A `focus` event the page did not cause (the reader moved it) calls `prism_web_act` with
   `focus`, which is `FocusRing.focus` on a member and nothing otherwise. Non-members are read by the
   virtual cursor and never hold focus. No `role=application`: browse mode reads the tree and its Enter
   arrives as the `click` of item 5.

7. **Text.** While a text control holds focus, the host's one input element stands for its node: it loses
   `aria-hidden`, takes the node's name as its label and its value as its content with the caret at the
   end (written outside a composition), and the node's own element is hidden from the tree. Commits enter
   as they do now. A masked field's value is already stars at the source. The caret's index is not on the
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
| `group` | `role=group` when named, else a bare element |
| `region` | `role=region` when named (ARIA requires the name), else bare; `progress` kind: `progressbar` with `aria-valuenow`; a tooltip entry: `tooltip` |
| `region` of kind `scrollviewer` | `region` always, named `Scrollable area` when the control has no name: it is a ring member, so a focusable stop must not be a bare node |
| `label` | a bare element whose text is the name |
| `button` | `button` |
| `toggle` | `checkbox`, or `radio` for the `radio` kind, with `aria-checked` |
| `field` | `edit`: `textbox`; `textarea`: `textbox` with `aria-multiline`; `slider`, `scrollbar`: native `<input type=range>` (a scroll bar adds `aria-orientation`); `numericupdown`: `spinbutton`; no kind: `group` whose text is the value |
| `list` | `listbox`, `completion_list`: `listbox`; `combo`: `combobox`; `tree`: `tree`; `table`: `grid`; `context_menu`: `menu`; else `list` |
| `listitem` | by its parent: `option`, `treeitem`, `row` (a `grid`'s) or `listitem`, with `aria-selected` where the role takes it |
| `menuitem` | `menuitem` under a `menu`, else `button` |
| a `field` of kind `edit` in a `row` | `gridcell`, named by the column, its text the cell's value (a table cell is read-only; ARIA wants a cell inside a row) |
| any other child of a `row` (a control column's `button`) | its own element inside a `gridcell` wrapper that carries the box; the element keeps its role, name, click and focus |
| `disabled`, `checked`, `selected` | `aria-disabled`, `aria-checked`, `aria-selected` |
| typed value | `aria-valuetext` (a date as ISO 8601, an index as "n of m" with its label) |

No ARIA equivalent, and dropped: `hovered`; the `keys` bit of a layer beyond where focus sits; a tombstone's
sealed-ness beyond `aria-disabled`.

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
  does deliver it (the UIA proofs above); NVDA and the mobile readers are still to be seen.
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
  module; focus in the tree following Tab; the opened context menu a `menu` of `menuitem`s with focus inside it.
  Sabotage: a wrong role, a dropped name, a wrong range scale, no focus hand-off, a menu left a `list`, a menu row
  that cannot take focus. Known mismatches, printed and not failed: neither engine uses `aria-valuetext` on a native
  range input (the tree speaks the raw 0..1000 value, not "n%"), The table is a `grid` because ARIA 1.2 allows `aria-selected` on
  a row only inside a `grid` or `treegrid`: Chromium dropped it on a `role=table` row and now reports the selected row. The demo has no checkbox, disabled node or disclosure, so
  `checked`, `disabled` and `expanded` are asserted absent and not yet present.
- Windows UI Automation (`bindings/csharp/win-uia-check.sh`, program `Prism.UiaCheck`; orchestrator-run, needs
  Windows with Edge and an unlocked desktop, run through WSL interop): headed Edge on `web_demo`, a UIA client reads
  the tree the way a screen reader does. `InvokePattern.Invoke` on the Pause button toggles the module's pause, twice;
  the Slider's `RangeValuePattern` reads 0..1000, `SetValue(1000)` and `SetValue(0)` reach the module as End and Home
  and read back exactly, any other value is one step toward it; the table is a `GridPattern` of three rows whose
  `SelectionItemPattern.IsSelected` reads the module's selected row. **Answer to the first fallback: a `click` does reach
  a `pointer-events: none` element when it comes from the platform accessibility API** (Edge's UIA `Invoke` runs the
  element's default action, a DOM `click`, with no pointer), so Flutter's pointer-taking elements are not needed for
  Windows UIA clients. Known mismatch, printed and not failed: `SelectionItemPattern.Select` on an unselected row
  also arrives as a `click` on the row element, and a table row offers no verb, so the module's selection does not
  move (`activate_at` only; see "Not designed here"). Sabotage planned and NOT yet run (the Windows session was locked
  for every attempt, so no assertion here has been seen red): skip `act` in the click listener, a range max of 100,
  End and Home dropped, the table left a `table`, `aria-selected` dropped, the status text emptied, a row left a
  `listitem`. The client passes `--force-renderer-accessibility`: launched through interop it did not reliably count
  as an assistive technology to Chromium. A locked Windows session hides the page and Edge exposes no web tree, so the
  program refuses to run then (exit 2).
- Bench: `frame()` with the mirror on against off, the number in the changelog.
- Hands-on, each recorded seen or not seen: NVDA with Firefox and Chrome, VoiceOver with Safari, TalkBack
  and VoiceOver on a phone exploring by touch; whether transparent elements are announced; whether `click`
  reaches a `pointer-events: none` element through a screen reader other than Windows UIA's Invoke; the range
  input's increment.
