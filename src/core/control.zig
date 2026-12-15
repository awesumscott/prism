//! The layout/render protocol + the semantic face it carries. `Control` is a vtable + the fields the
//! base owns (geometry, dirty flags, the cap-shaped semantic data); concrete controls EMBED a `Control`
//! and recover themselves via `@fieldParentPtr` — the fn-pointer model (Zig has no capturing closures),
//! extensible (a DataTemplate can produce any Control subtree) unlike a closed tagged union. The
//! projection + invocation FUNCTIONS that consume the semantic face live in `semantic/`.
//!
//! RENDER CONTRACT — backgrounds (ruled 2026-08-11, tracker 01KZ3BW1N): the presenting harness clears
//! the whole surface every frame BEFORE `render` runs (every in-tree host does — `enix_term.present`
//! and prism_windowed's `DualMode.arrange` `@memset` the cell surface; `PixelSession` fills the pixel
//! canvas with the theme bg first), so a control is NOT responsible for filling its own rect: cells it
//! doesn't write stay background by contract, not by luck. StackPanel/Grid filling their rects is an
//! optimization/idiom, not an obligation the other panels violate; ScrollViewer's full-rect cover is
//! its own double-buffering need (it composites a scratch band across scroll positions). A host that
//! embeds prism controls WITHOUT clearing per frame breaks this contract — clear first, or revisit
//! 01KZ3BW1N before relying on stale-pixel behavior.

const std = @import("std");
const geometry = @import("geometry.zig");
const Size = geometry.Size;
const Rect = geometry.Rect;
const Surface = @import("surface.zig").Surface;
const KeyEdge = @import("../input/key.zig").KeyEdge;
pub const Keystroke = @import("../input/key.zig").Keystroke;
/// Byte range into an IME preedit (declared in `text/edit.zig`, which imports only `unicode`, so no cycle).
pub const PreeditCursor = @import("../text/edit.zig").PreeditCursor;
const pointer = @import("../input/pointer.zig");
const LayoutContext = @import("layout.zig").LayoutContext;
const Theme = @import("theme.zig").Theme;
const Style = @import("style.zig").Style;
const Color = @import("cell.zig").Color;
const DEC_MAX = @import("buf.zig").DEC_MAX;
const decimalPadded = @import("buf.zig").decimalPadded;
const mnemonic = @import("mnemonic.zig");

/// A request for the context menu of what the user pointed at or has focused (`Control.on_context_request`).
/// `x`, `y` are a point in the root's layout space, shown geometry applied, that an overlay push takes
/// unchanged. `hit` is the deepest control under the point for a pointer, null for the keyboard.
pub const ContextRequest = struct {
    pub const Source = enum { pointer, keyboard };
    x: u16,
    y: u16,
    source: Source = .pointer,
    hit: ?*Control = null,
};

/// See `Control.VTable.content_view`. `dx`/`dy` may be negative (a scrolled child is shown above and left of
/// where it was arranged).
pub const ContentView = struct { dx: i32, dy: i32, clip: Rect };

/// The one row-selection rule (01M8Y11TZ): a FOCUSED control fills the selected row with the accent (bg ink
/// over it); an unfocused one keeps the selection visible as accent ink only. Both looks read it: the pixel
/// `PixelPainter.rowText`/`rowBand` and the cell look's `ink` + `render.tintRow`.
pub const RowCue = enum {
    plain,
    selected,
    selected_focused,

    /// The cell look's ink for the row's text: fg, accent, or the bg ink over the accent fill.
    pub fn ink(self: RowCue, theme: *const Theme) Color {
        return theme.color(switch (self) {
            .plain => .fg,
            .selected => .accent,
            .selected_focused => .bg,
        });
    }
};

// ── the capability-shaped semantic face (data; the consuming functions live in semantic/) ────────────
pub const Role = enum { group, region, label, button, field, toggle, list, listitem, menuitem };
/// The tree-local semantic flags a `Control` stores directly. `focused` is deliberately ABSENT — ruled
/// 2026-08-13 (tracker 01KZTV4VN, `focus-model.md` "The tree-local bit leaves the wire
/// State"): it is the one flag with a factor OUTSIDE the tree (the window's keyboard-focus state), so
/// storing it here would let `sem_state.focused = x` / a paint site reading `sem_state.focused` silently
/// re-open the write-back race the ruling closes. The tree-local INPUT lives on `Control.focused`
/// (below); the PROJECTED `State.focused` (the conjunction with `host_focused`) is synthesized fresh at
/// the two consumption points (the projection walk adapter, the visual ink site) and never stored.
pub const TreeState = struct {
    disabled: bool = false,
    checked: bool = false,
    selected: bool = false,
    hovered: bool = false, // pointer is over the control (set by whoever owns the pointer: compositor /
    // native backend / a mouse-event router); the cell render inks the theme's `hover` token for it.
    /// A disclosure's state: `null` = not a disclosure (the default), `true` = expanded, `false` = collapsed
    /// (TreeView's branch rows). Its own flag, so `checked` keeps meaning "a toggle that is on".
    expanded: ?bool = null,
};
/// The PROJECTED/EMITTED semantic state — what a sink receives and what crosses the wire
/// (`wire_sink.zig`'s `stateByte`/`Event.state`). `focused` here is the CONJUNCTION
/// (`Control.focused and host_focused`); it is computed by the projection adapter / the visual ink site
/// and is never itself stored on a `Control` — see `TreeState` above. Kept as its own type (rather than
/// re-adding `focused` to `TreeState`) so the wire byte layout and every existing sink
/// (`SemanticText`/`A11yReader`/`SemanticWire`) stay layout-UNCHANGED by this split — only the STORED tree-local
/// input left the type `Control` keeps. It EMBEDS the stored `TreeState` (`tree`) whole, so a flag added there
/// reaches every sink without a second list to keep in step; `wire_sink.zig` guards the one place that encodes
/// them by name.
pub const State = struct {
    focused: bool = false,
    /// The control's stored tree-local flags, as projected.
    tree: TreeState = .{},

    pub fn of(tree: TreeState, focused: bool) State {
        return .{ .focused = focused, .tree = tree };
    }
};
// Append-only — ordinals are wire-stable (the WIN_SEM_INVOKE `SemVerb` mirror in wire/display.zig matches
// declaration order, and `MAX_VERBS` derives from this cardinality). `text` is the keystroke-AFFORDANCE verb
// (Enix's semantic-embed.md B′): a node that accepts free-form text entry carries a `.text` Action whose `cap` gates
// who may TYPE into it. It is never the keystroke TRANSPORT (that is `on_keystroke`, one `Keystroke`); it is the cap-check
// the compositor's `deliverKey` runs (via the `invokeAction` predicate) BEFORE handing a key to `on_keystroke`, so a
// text affordance is discoverable in the projection (the discovery/enforcement pair) exactly like `.invoke`.
pub const Verb = enum { invoke, toggle, set_value, focus, scroll, text };
/// A set of verbs — what the projection hands a sink: the node's actions attenuated ONCE by the viewer's caps.
pub const VerbSet = std.EnumSet(Verb);

/// A platform-neutral descriptor of the native widget a control maps to, for a native-widget backend
/// (USER32 today; GTK/Cocoa conceivable). LAYOUT-ONLY controls (panels, decorators) have NO widget —
/// they only compute the geometry that sizes + positions the inner widgets, so they leave `VTable.native`
/// null. A leaf control sets it and supplies its caption (and toggle state). The backend maps `kind` to
/// its toolkit's class; this stays neutral.
pub const WidgetKind = enum {
    label,
    button,
    checkbox,
    edit, // single-line editable text field (TextInput → win32 EDIT / GTK Entry)
    progress, // horizontal fill indicator (ProgressBar → win32 msctls_progress32 / GtkProgressBar)
    // ── append-only (sibling agents may add variants on distinct lines) ──────────────────────────
    radio, // mutually-exclusive toggle (RadioButton → win32 BS_AUTORADIOBUTTON / GtkRadioButton)
    combo, // single-selection dropdown (ComboBox → win32 COMBOBOX / GtkComboBox)
    slider, // bound numeric in [min,max] (Slider → win32 msctls_trackbar32 / GtkScale)
    group, // titled frame region (GroupBox → win32 BUTTON+BS_GROUPBOX / GtkFrame)
    tab, // tabbed page container (TabControl → win32 SysTabControl32 / GtkNotebook / NSTabView)
    listbox, // scrollable single-select row list (List → win32 LISTBOX / GtkListBox / NSTableView)
    statusbar, // bottom-docked strip of text panes (StatusBar → win32 msctls_statusbar32 / GtkStatusbar)
    // ── native composite mappings (append-only) ──────────────────────────────────────────────────
    tree, // hierarchical node forest (TreeView → win32 SysTreeView32 / GtkTreeView / NSOutlineView);
    // the descriptor carries `tree_nodes` (a flat pre-order node list with depth + a has-children flag).
    table, // columned data grid (TableView → win32 SysListView32 report mode / GtkTreeView / NSTableView);
    // the descriptor carries `columns` (a title+width schema) + `table_rows` (row × cell-text).
    scrollbar, // proportional scrollbar with a sized thumb (ScrollBar → win32 "SCROLLBAR" / GtkScrollbar);
    // the descriptor carries `value` (position in [0,1]), `thumb_ratio` ([0,1] page/content fraction),
    // and `horizontal` (false = vertical / SBS_VERT, true = horizontal / SBS_HORZ).
    numericupdown, // bounded numeric value with ± spinner (NumericUpDown → win32 msctls_updown32+EDIT buddy /
    // GtkSpinButton); the descriptor carries `value` (current raw value), `range_min`/`range_max` (range bounds),
    // and `range_step`. Two HWNDs per control: a buddy EDIT (at the arranged rect) + the updown spinner
    // (auto-positioned alongside the EDIT by UDM_SETBUDDY; stored as WidgetEntry.buddy_hwnd).
    toolbar, // horizontal button strip (ToolBar → win32 ToolbarWindow32 via TB_ADDBUTTONS; the descriptor
    // carries `items` (the button labels, one per child with a non-empty text); clicking a button id fires
    // .invoke on the matching child. GUESS-LIST: TB_* / TBBUTTON constants for the next real-Windows pass.
    rebar, // a rebar container band that hosts one or more toolbars (Rebar → win32 REBARCLASSNAME); the
    // descriptor carries `items` (the toolbar band captions, one per child ToolBar) and `text` (the rebar
    // frame caption, if any). Children are realized inside REBARBANDINFO bands. GUESS-LIST: all RB_*/RBS_*
    // constants for the next real-Windows pass.
    scrollviewer, // a clipped, scrolled content viewport (ScrollViewer → win32 a custom `PrismScrollHost`
    // child window with its OWN frame scrollbars (WS_HSCROLL|WS_VSCROLL) hosting the single child subtree
    // via the Rebar kind's swapped-parent recursion / GtkScrolledWindow / NSScrollView); the descriptor
    // carries `content_w`/`content_h` (the child's full measured extent) and `scroll_x`/`scroll_y` (the
    // current offset), all in the projection's pixel/cell unit. The viewport size is the control's own
    // arranged `rect`, not carried in the descriptor.
    textarea, // a multi-line editable text field (TextArea → win32 EDIT with ES_MULTILINE|ES_AUTOVSCROLL|
    // ES_WANTRETURN / GTK TextView); a DISTINCT kind from `.edit` (TextInput's single-line mapping) because
    // the win32 class style differs (ES_MULTILINE etc.) even though both realize the same "EDIT" class —
    // the same distinction `.numericupdown` already draws against `.edit` for its buddy field. The
    // descriptor's `text` is the model's text with `\n` line breaks; a backend whose native control wants another
    // convention converts (win32: `win32_edit.Crlf`).
    // ── popup-family + tooltip native mappings (append-only) — OWNED top-level surfaces, not WS_CHILD
    // widgets. A leaf/panel's `native = .{ .widget }` fn is consumed by the GENERIC `realize()` tree walk (which only has
    // a `*Control` + this descriptor to go on); these are instead opened and closed by the backend's
    // OVERLAY RECONCILE, which realizes one owned surface per `OverlayLayer` entry and casts back to the
    // CONCRETE control type for what the descriptor cannot carry (the `.statusbar` kind's
    // `@fieldParentPtr` cast-back is the existing precedent for "the descriptor alone doesn't carry
    // enough — read the concrete struct"). the `.widget` arm stays set on these anyway so `vtable.native == .widget`
    // is a discoverable, host-testable "this control has a native mapping" contract, matching every other
    // mapped control. `realize()` intercepts all of them BEFORE `mappedClass` (which has no arm for them —
    // see win32.zig for the shared shape).
    context_menu, // ContextMenu → win32 `TrackPopupMenuEx` (an HMENU cascade built straight from the
    // control's own `items`/`sub_items`, cap-gated MF_GRAYED against the menu's own `invoke_caps` —
    // TrackPopupMenu owns its own popup HWND, dismiss, and focus, so no shell/window plumbing is
    // needed here at all). The WHOLE cascade is one OS object, so a cascade child is subsumed into it.
    flyout_popup, // Popup/Flyout → win32 an OWNED WS_POPUP shell window hosting the ONE wrapped child
    // subtree (realized recursively into the shell HWND, reusing the existing "reparent for the duration
    // of a sub-realize" trick already used for rebar band children); it takes activation only when it
    // holds native focus targets, and its dismiss — focus loss, or an outside click when it never took
    // focus — removes the ENTRY from the layer rather than hiding the window.
    completion_list, // CompletionPopup → win32 the SAME owned WS_POPUP shell (shared with `.flyout_popup`)
    // hosting a native LISTBOX child populated from the control's own `candidates`/`selected`, and always
    // NON-ACTIVATING: the popup is key-transparent, so its owner (a Repl) keeps the keyboard and Enter /
    // Escape reach the MODEL. A pointer choice (LBN_DBLCLK) runs the control's own `accept`.
    tooltip, // Tooltip → win32 a SHARED `TOOLTIPS_CLASS` (comctl32) control in TRACKING mode (`TTF_TRACK`/
    // `TTM_TRACKACTIVATE`/`TTM_TRACKPOSITION` — see `win32_tooltip.zig`'s module doc for why TRACK mode,
    // not the more common hover-subclass mode: the latter needs backend-owned mouse tracking win32.zig
    // doesn't have; TRACK mode is host-triggered, like the popup family, needing none). Same "OWNED
    // surface, not a WS_CHILD widget" shape as the popup-family kinds above: `realize()` intercepts it
    // BEFORE `mappedClass` (no arm for it there either), and `win32.zig`'s OVERLAY RECONCILE (not the
    // generic tree walk) realizes it, casting back to `*Tooltip`. the `.widget` arm stays set for the same
    // discoverable-contract reason the popup family's does.
    // ── per-target native split (append-only). A kind a target does not realize (`win32_realize.realizes`) takes the
    // island path: the control's own `render` / `paint` draw it, as an `.owner_draw` composite's do. A target that does
    // realize one carries the model through the payload.
    calendar, // Calendar → win32 `SysMonthCal32` (design N2); prism-drawn until a target maps it. Payload: the shown month + selected day.
    datepicker, // DatePicker → win32 `SysDateTimePick32` (N3); payload: the date.
    timepicker, // TimePicker → win32 `SysDateTimePick32` with `DTS_TIMEFORMAT | DTS_UPDOWN` (N3); payload: hour + minute.
    separator, // Separator → win32 an etched STATIC (N4); payload: the axis.
};

/// One node of a `.tree` descriptor's flattened forest: its `label`, its `depth` (0 = a root), and whether
/// it `has_children` (a branch). The flat pre-order list + per-node depth is what a native tree wants to
/// rebuild the parent/child shape (win32 inserts under a depth-stack of `HTREEITEM` parents). Only the
/// *projected* nodes appear — for a TreeView that's the visible (expanded) rows, matching its semantic face.
pub const TreeNodeDesc = struct {
    label: []const u8,
    depth: u16 = 0,
    has_children: bool = false,
};

/// One column of a `.table` descriptor: a header `title` and a `width` in the projection's layout unit
/// (cells; a pixel backend scales it). Mirrors `TableView.Column` but kept neutral on the descriptor.
pub const ColumnDesc = struct {
    title: []const u8,
    width: u16,
};
/// The descriptor of the native widget a control maps to (`VTable.native = .{ .widget = fn }`). What every kind
/// shares sits on the struct (`text`); everything a kind alone reads rides its `payload`
/// arm, so a field is only reachable on the kind that owns it and no backend can read a stale default from
/// another kind. Payload slices are caller-owned and must outlive the realize/sync pass.
pub const NativeWidget = struct {
    /// The caption / text content (the label text, a button caption, an edit's DISPLAY text, a group title, a combo's selected
    /// text). For a masked `.edit` this is the star string; the real secret rides `payload.edit.password_text`.
    text: []const u8 = "",
    payload: Payload,

    /// Rows of an item-bearing widget (List → LISTBOX, ComboBox → COMBOBOX, TabControl → the tab strip titles, StatusBar panes).
    pub const Items = struct {
        /// The selectable rows; the native backend populates the control from this slice.
        items: []const []const u8 = &.{},
        /// Bumped by the control on every change to `items`' contents or identity (`List.setItems`, `ComboBox.setItems`), so a native
        /// backend that filled its control from `items` once can tell a later push is stale even when the slice is the same buffer.
        items_gen: u64 = 0,
        /// The selected/active index into `items` (ComboBox selection, TabControl active page); null = NO selection.
        selected: ?usize = null,
    };
    /// A ranged kind (`.slider`, `.numericupdown`).
    pub const Range = struct {
        /// Slider: normalized position in [0, 1]. NumericUpDown: the raw current value.
        value: f32 = 0,
        /// Range bounds in the control's own units.
        range_min: f32 = 0,
        range_max: f32 = 0,
        /// Step per +/- click / key.
        range_step: f32 = 0,
        /// The current value in `range_min..range_max` units (a Slider's `value` stays normalized).
        range_value: f32 = 0,
    };

    /// A date as the date kinds carry it: `day` 0 is no selection.
    pub const Date = struct {
        year: u16 = 1,
        month: u8 = 1,
        day: u8 = 0,
        /// `datepicker` only (`DatePicker.allow_none`): a `day` of 0 is a state the user may reach and clear back to, not a month with nothing picked.
        allow_none: bool = false,
    };

    /// One arm per `WidgetKind`; `void` where the kind carries nothing beyond `text`.
    pub const Payload = union(WidgetKind) {
        /// `wrap`: word-wrap to the rect (`TextBlock.wrap`); off, the native label clips to one row.
        label: struct { wrap: bool = false },
        button: void,
        checkbox: struct { checked: bool = false },
        /// `password_text`: the REAL text of a masked field (`TextInput.mask`), else null. The native EDIT is realized with ES_PASSWORD and
        /// holds the real text, so the OS draws the mask and typing reads back through `Control.native_edit`; `text` stays the star
        /// display string for every other consumer (semantic tree, wire, C ABI, agent surfaces). Caller-owned.
        edit: struct { password_text: ?[]const u8 = null },
        /// `value` in [0, 1].
        progress: struct { value: f32 = 0 },
        radio: struct { checked: bool = false },
        combo: Items,
        slider: Range,
        group: void,
        tab: Items,
        listbox: Items,
        statusbar: Items,
        /// The flattened (pre-order, depth-tagged) projected node forest; the backend reconstructs parent/child from `depth`.
        /// `selected` is null for an empty forest.
        tree: struct { nodes: []const TreeNodeDesc = &.{}, selected: ?usize = null },
        /// Column schema + data rows (row x cell-text). `selected` is null for an empty table.
        table: struct { columns: []const ColumnDesc = &.{}, rows: []const []const []const u8 = &.{}, selected: ?usize = null },
        /// `value` position in [0,1]; `thumb_ratio` page/content fraction ([0,1], native `nPage`); `horizontal` false = SBS_VERT.
        scrollbar: struct { value: f32 = 0, thumb_ratio: f32 = 0, horizontal: bool = false },
        numericupdown: Range,
        /// The button labels, one per child (empty for a child with no native mapping).
        toolbar: struct { items: []const []const u8 = &.{} },
        /// The toolbar band captions, one per child ToolBar.
        rebar: struct { items: []const []const u8 = &.{} },
        /// The child's full measured extent and the current scroll offset, in the projection's pixel/cell unit.
        scrollviewer: struct { content_w: u16 = 0, content_h: u16 = 0, scroll_x: u16 = 0, scroll_y: u16 = 0 },
        /// LOG stance (the chat-log contract): `follow_tail` pins the view to the END after every content push; `read_only` realizes
        /// the native EDIT with EM_SETREADONLY. `text_room`: how many more bytes the model can take (null = unstated; 0 = full): the
        /// win32 EDIT is limited to its current length plus twice that (`EM_SETLIMITTEXT`, UTF-16 units; a newline is two units for one
        /// byte), and an edit that still overshoots the byte count is undone by the backend. Re-stated on every sync.
        textarea: struct { follow_tail: bool = false, read_only: bool = false, text_room: ?usize = null },
        context_menu: void,
        flyout_popup: void,
        completion_list: Items,
        tooltip: void,
        calendar: Date,
        datepicker: Date,
        timepicker: struct { hour: u8 = 0, minute: u8 = 0 },
        /// `horizontal`: a rule across (the default) or down.
        separator: struct { horizontal: bool = true },
    };

    /// The kind this descriptor is (the payload's tag).
    pub fn kind(self: NativeWidget) WidgetKind {
        return self.payload;
    }

    /// The rows of an item-bearing kind (`combo`, `tab`, `listbox`, `statusbar`, `completion_list`, `toolbar`, `rebar`); empty for the rest.
    pub fn items(self: NativeWidget) []const []const u8 {
        return switch (self.payload) {
            inline .combo, .tab, .listbox, .statusbar, .completion_list, .toolbar, .rebar => |p| p.items,
            else => &.{},
        };
    }

    /// The text the native EDIT holds: the real secret for a masked `edit`, `text` for everything else. NATIVE
    /// BACKENDS' EDIT PUSH/READBACK ONLY; any other surface must read `text`.
    pub fn editText(self: NativeWidget) []const u8 {
        return switch (self.payload) {
            .edit => |e| e.password_text orelse self.text,
            else => self.text,
        };
    }

    /// True for a masked `edit` (the native EDIT is realized with ES_PASSWORD).
    pub fn isPassword(self: NativeWidget) bool {
        return switch (self.payload) {
            .edit => |e| e.password_text != null,
            else => false,
        };
    }
};

/// A text control's caret, selection anchor and where its text is drawn (`VTable.semanticCaret`), as byte offsets into its text.
pub const SemanticCaret = struct {
    caret: usize,
    anchor: usize,
    /// The first drawn row's offset: a row start (`VTable.semanticRows`), or a hard line's start with no hook.
    view: usize = 0,
    /// How many lines (rows) of the text are drawn from `view`, one screen row each from the top of the control; `null` (default) ⇒ as
    /// many as the rect holds. A Console draws the committed scrollback lines only: its input row is no part of its text and a partial
    /// line is not drawn, so a short or scrolled-up scrollback draws fewer than the rect holds.
    view_rows: ?usize = null,
    /// The text's LAST line is drawn on this screen row, apart from the lines counted by `view_rows` (a Repl's input row, always the
    /// control's bottom row); every other line outside `view_rows`, an undrawn partial line included, has no row. `null` (default) ⇒
    /// the last line has no place of its own.
    tail_row: ?usize = null,
    /// A one-row field's horizontal view: the byte offset the text is drawn from (a cluster start). `null` (default) ⇒ the text is not
    /// scrolled sideways (every control but a TextInput).
    hview: ?usize = null,
    /// The byte whose cluster the caret's one-cell `|` is drawn before (the text from it on is a cell to the right of where the columns would put
    /// it); null when no such glyph is drawn (an unfocused field, a selection, a composition). Only with `hview`.
    hcaret: ?usize = null,
    /// The caret moves on its own (a typed input row) though a client cannot set a selection: the node reports caret changes.
    live: bool = false,
};

/// A control's own current VALUE, published as a TYPED semantic property — general mechanism, not a
/// Calendar/Stepper special case (Scott, 2026-09-11, tracker 01M28M28Q: "Calendar can expose a
/// 'Selected' property as a datetime or something, it doesn't need subcontrols exposed — those are
/// just implementation details"). Distinct from `NativeWidget.text`/the wire's live edit-buffer value
/// (`Event.value`, `semantic/projection.zig`'s `.edit`-restricted read): that field is a widget's
/// COSMETIC display text (a Button's glyph is routinely renamed away from its semantic `.name`, so it
/// is deliberately narrow); this is the control's own DECLARED current value — a fact about the model,
/// not the paint. Read via the optional `Control.VTable.semanticValue` accessor, independent of
/// `.edit`/the native widget entirely (Calendar/Stepper have no native-widget mapping at all). A small
/// closed union, not stringly-typed, so a consumer decodes a real value rather than re-parsing text.
pub const SemanticValue = union(enum) {
    /// No declared value (the default — most controls have none).
    none,
    /// A calendar-style date as y/m/d — the SAME fields `Calendar` already stores internally. NOT
    /// encoded as days-since-epoch: the control's own representation IS y/m/d (`Calendar.year`/
    /// `.month`/`.currentDay()`), so an epoch-days round trip would be a lossy conversion through a
    /// format the control never uses, for no benefit (the wire consumer wants the same fields a human
    /// date picker would render). `day == 0` is Calendar's own "no selection" sentinel — a control with
    /// nothing selected returns `.none` instead, so a wire consumer never has to know that convention.
    date: struct { year: u16, month: std.time.epoch.Month, day: u8 },
    /// A 0-based index into an ordered sequence (Stepper's current step) plus the sequence length and
    /// an optional per-item label IF the control's model carries one (empty = none — Stepper's model is
    /// index-only today; a future control with labelled items populates it without a new variant).
    index: struct { index: u32, count: u32 = 0, label: []const u8 = "" },
    /// Free-form text value (reserved for a future control whose declared value is a string, e.g. a
    /// ComboBox's selected label) — not populated by anything as of this wave.
    text: []const u8,
};

/// How `formatTyped` words a value: `lead` introduces it (" @", " value "), `of` joins an index to its count.
pub const TypedStyle = struct { lead: []const u8, of: []const u8 };

/// Write `typed` through `sink.put([]const u8)` as `<lead><value>` — nothing for `.none` and for empty text.
/// The one formatter the human-facing sinks share (`SemanticText`'s outline, `A11yReader`'s narration).
/// Piece by piece, numbers through the infallible `decimalPadded`, never an intermediate fixed buffer whose
/// format error could be swallowed (that once narrated every date as a placeholder, 01M28T85G BUG 2). An
/// index is widened before its +1 (1-based) so maxInt(u32) cannot overflow.
pub fn formatTyped(sink: anytype, typed: SemanticValue, style: TypedStyle) void {
    var n: [DEC_MAX]u8 = undefined;
    switch (typed) {
        .none => {},
        .date => |d| {
            sink.put(style.lead);
            sink.put(decimalPadded(&n, d.year, 4));
            sink.put("-");
            sink.put(decimalPadded(&n, @backingInt(d.month), 2));
            sink.put("-");
            sink.put(decimalPadded(&n, d.day, 2));
        },
        .index => |ix| {
            sink.put(style.lead);
            sink.put(decimalPadded(&n, @as(u64, ix.index) + 1, 0));
            sink.put(style.of);
            sink.put(decimalPadded(&n, ix.count, 0));
            if (ix.label.len > 0) {
                sink.put(" \"");
                sink.put(ix.label);
                sink.put("\"");
            }
        },
        .text => |t| if (t.len > 0) {
            sink.put(style.lead);
            sink.put("\"");
            sink.put(t);
            sink.put("\"");
        },
    }
}

/// A capability id. `0` = public (no cap required — structural nodes, labels). Real caps are opaque
/// tokens a grantor hands an agent membrane; here they're small ids for the standalone lib.
pub const Cap = enum(u16) { public = 0, _ };
pub const PUBLIC: Cap = .public;

/// An action the node offers, gated by `cap`. Invoking it is how an agent/AT drives the UI by VERB
/// (not by synthesizing keystrokes). A holder sees the action only if it holds `cap` (the projection),
/// AND `invokeAction` re-checks `cap` before calling `handler` (the enforcement). `handler` receives the
/// control + the control's `ctx` (an opaque owner pointer set at wire time — typically the owning View),
/// so it reaches its target without position-coupled `@fieldParentPtr` walks. It runs the effect —
/// typically a VM method that writes a `Signal`, which invalidates the bound view.
pub const Action = struct { verb: Verb, cap: Cap = PUBLIC, handler: ?*const fn (*Control, ctx: ?*anyopaque) void = null };

/// Max byte length of a `Control.id` (the author-assigned automation id). Short by design: an id is a
/// stable machine name ("run", "path_input"), not prose, and the act wire carries it inline in a
/// fixed-size IPC message. The wire sink treats a longer id as an authoring defect (fail-closed).
pub const ID_MAX = 16;

/// The set of caps a viewer holds. `PUBLIC` is always held. (A `[]const Cap` for the lib; a real
/// holder's set rides the kernel cap-table.)
pub const CapSet = struct {
    held: []const Cap = &.{},
    pub fn has(self: CapSet, c: Cap) bool {
        if (c == PUBLIC) return true;
        for (self.held) |h| if (h == c) return true;
        return false;
    }
};

/// The three invalidation levels (WPF's InvalidateMeasure/Arrange/Visual). A measure change cascades
/// to arrange + render (size moved ⇒ position + paint stale); arrange cascades to render; visual is
/// paint-only. Most data changes are `visual` → re-paint one node's cells.
pub const Invalidation = enum { measure, arrange, visual };

/// The draggable strip of a split container (`VTable.sash`): where it is, and which way it divides.
pub const Sash = struct {
    /// The strip, in the control's own coordinate space (the same as `Control.rect`). Empty when there is no strip
    /// (a zero `divider`, or no room).
    rect: Rect = .{},
    /// True when the strip is a vertical bar (panes side by side, dragged left/right): the east-west resize cursor.
    vertical_bar: bool = true,
};

pub const Control = struct {
    // `align(8)` keeps Control at least as aligned as any parent control struct (which may hold 8-byte
    // fields), so `@fieldParentPtr` from a `*Control` is valid where pointers are 4 bytes (wasm32).
    vtable: *const VTable align(8),
    /// Per-instance appearance override; see `Style`. Applies to this control and the parts it builds, never
    /// to app-supplied content.
    style: Style = .{},
    desired: Size = .{},
    rect: Rect = .{},
    // Dirty flags consumed by the frame loop (start dirty so the first frame lays out + paints).
    needs_measure: bool = true,
    needs_arrange: bool = true,
    needs_render: bool = true,
    /// Set by `invalidate(.visual)` on the invalidated control ITSELF and never on the spine above it
    /// (`needs_render` bubbles; this does not), so the scheduler can tell which rects changed. A damage
    /// consumer reads and clears it (`Scheduler.frameLayout`); nothing else may.
    damaged: bool = false,
    // ── per-subtree incremental-measure memo ──────────────────────────────────────────────────────
    // `measure` caches each node's last measured inputs so a CLEAN subtree (not measure-dirty,
    // measured against the SAME avail + ctx) is returned from cache instead of re-walked every
    // layout pass. Correctness rests on `invalidate(.measure)` propagating UP the spine via `parent`
    // (a child's size change can resize every ancestor) so a re-running ancestor re-descends to the
    // dirtied node while clean siblings short-circuit; an avail/ctx change is caught locally here
    // (a sibling that resized shifts a clean node's child-avail ⇒ that node re-measures too).
    // `parent` is wired during the measure walk; `last_ctx == null` ⇒ never measured (cache cold).
    parent: ?*Control = null,
    last_avail: Size = .{},
    last_ctx: ?LayoutContext = null,
    // ── per-subtree incremental-arrange memo (the symmetric twin of the measure memo above) ─────────
    // `arrange` caches each node's last arranged `final` rect so a CLEAN subtree (not arrange-dirty,
    // arranged into the SAME rect) keeps its cached arrangement instead of re-running the vtable (which
    // re-arranges every child). Correctness rests on the SAME `parent` spine: `invalidate(.arrange)`
    // propagates UP it (a node's re-arrange may shift a child's slot, so each ancestor must re-descend),
    // AND on the measure-IMPLIES-arrange invariant — `invalidate(.measure)` sets `needs_arrange` on the
    // node + the whole spine, so any child whose measured `desired` changed forces this node arrange-dirty;
    // the cache therefore skips ONLY when this node is arrange-clean AND its input rect is unchanged. A
    // changed `final` (an ancestor that re-arranged into a shifted/resized slot) is caught locally here,
    // the arrange analog of measure's changed-`avail` case. Arrange consumes no `ctx` (only `final` + the
    // children's already-measured `desired`), so the rect alone is the cache key. `arranged` = cache-cold
    // sentinel (a zero rect is a legitimate arranged value, indistinguishable from the `Rect{}` default).
    last_rect: Rect = .{},
    arranged: bool = false,
    // Semantic face (the control tree IS the semantic tree — WPF's UIElement==AutomationPeer, but
    // cap-shaped). Defaults make a plain structural node: a public `group` with no actions.
    role: Role = .group,
    name: []const u8 = "",
    /// This control's label and semantic `name` are `&`-marked text (`core/mnemonic.zig`). Set by the labelled
    /// controls' `init`; an app clears it for a label that is user data, or sets it on a TextBlock used as a caption.
    mnemonics: bool = false,
    /// The author-assigned automation id — the cross-process ACT address (Enix semantic-ui.md
    /// §Relocation, ruled 2026-07-10). REQUIRED on an action-bearing node: the wire sink refuses to
    /// disclose the verbs of an id-less (or over-`ID_MAX`) actable node, so an unaddressable control is
    /// never advertised as actable. Optional on purely-informational nodes. The authoring contract:
    /// stable across runs AND app versions — the published ids ARE the app's declared automation API
    /// (an automator's stored script addresses them with no re-discovery READ). Unique within a tree;
    /// a serialized stream with duplicate ids is rejected wholesale by the consumer's validator.
    id: []const u8 = "",
    sem_state: TreeState = .{},
    /// The tree-local keyboard-focus INPUT — "am I my tree's focus target?" (focus-model.md's first
    /// factor). Deliberately NOT part of `sem_state`/`TreeState`: it is the one flag with a second
    /// factor OUTSIDE the tree (the presenting window's `host_focused`), so it is written by
    /// `FocusRing`/`TableView`'s cursor/an app's ad-hoc focus, and READ ONLY at the two consumption
    /// points that compute the conjunction (`semantic/projection.zig`'s walk adapter; the visual ink
    /// site via `Surface.host_focused`/`PixelSurface.host_focused`). Never read directly by a paint
    /// site or emitted directly onto the wire — that is what `State.focused` (the derived conjunction)
    /// is for.
    focused: bool = false,
    actions: []const Action = &.{},
    observe_cap: Cap = PUBLIC, // a viewer needs this cap to see the node at all (PUBLIC = always)
    tombstone: bool = false, // if unobservable, emit an opaque seal instead of omitting
    // Routed input: a focusable control sets `on_keystroke`; the FocusRing dispatches a keypress to the
    // focused control's handler (returns true if it consumed the key). null ⇒ not interactive.
    /// The translated channel's handler: text arrives as `.text`, every command as a `.chord`. Returns
    /// true when it consumed the keystroke. null = not interactive.
    on_keystroke: ?*const fn (*Control, ks: Keystroke) bool = null,
    /// Physical key edges (down / repeat / up), the second input channel beside `on_keystroke`'s translated
    /// stream. A control that returns true for a `down` is the recipient of that key's `repeat`s and its
    /// one `up` (`KeyEdges`), wherever focus has moved to by then. null = takes no edges.
    on_key_edge: ?*const fn (*Control, edge: KeyEdge) bool = null,
    /// Pointer events (enter / move / down / up / leave), relative to this control's SHOWN origin. A
    /// `down` returning true takes capture: the control then gets every `move` and the `up` wherever
    /// the pointer goes, and no click runs (`PointerRouter`). Per instance like `on_key_edge`, so an
    /// `Image` takes positions without a new control type. A hook that does what a verb does checks
    /// that verb's cap against the `CapSet`; view state is unchecked. null = takes no pointer events.
    on_pointer_event: ?*const fn (*Control, pointer.PointerEvent, CapSet) bool = null,
    /// The wheel, offered from the control under the pointer outward through `parent`. Returns false when
    /// nothing moved (a scroller at its limit), so the wheel passes to the control around it and finally
    /// to the host. Never changes a selection. null = takes no wheel.
    on_wheel: ?*const fn (*Control, pointer.WheelEvent) bool = null,
    /// The context menu was asked for (a secondary press, the Menu key), offered from the control under the
    /// point outward through `parent`; the first to return true takes it. Set by a control type, as `on_keystroke`
    /// and `on_wheel` are, or per instance by a program on a control that has none; it takes no `CapSet`
    /// because it only opens a view (the program pushes the menu; each row is cap-checked when it runs).
    /// null = takes no context request.
    on_context_request: ?*const fn (*Control, ContextRequest) bool = null,
    /// Offer Tab to this control's `on_keystroke` BEFORE the FocusRing cycles focus on it (Win32's
    /// DLGC_WANTTAB): a control with its own use for Tab — a Repl completing the input line — gets it
    /// whenever it is focused, and returns false to let focus move on when it has nothing to do with it.
    /// Default false: Tab is the ring's for every other control.
    wants_tab: bool = false,
    /// Keyboard focus moved onto (`gained`) or off this control: called by `FocusRing` on the actual
    /// transition, after `focused` is written. A control with focus-relative state (a TimePicker's active
    /// field) resets it here. null = no interest.
    on_focus: ?*const fn (*Control, gained: bool) void = null,
    /// Optional model-text injection hook (the native-backend readback seam, 01KZYVNDZ): a backend
    /// that lets the OS own live text (win32's real EDIT — a one-way model→HWND push otherwise)
    /// writes the authoritative native text back into the model through this before synthesizing
    /// the key that acts on it (Enter → the control's own `on_keystroke` submit path). Set by text
    /// controls at init (TextInput); null for everything else.
    set_text: ?*const fn (*Control, text: []const u8) void = null,
    /// Optional typed-edit hook (01M8SF096): the OS owns the live text of a native EDIT, and the user
    /// just changed it (win32 EN_CHANGE). Loads `text` into the model through the SAME path a typed
    /// key takes, so `on_change` / `out_sig` fire, unlike the silent `set_text`. Set by TextInput and
    /// TextArea; null for everything else. Returns true when the model took the text, so the backend syncs only
    /// then. A masked field returns true by design: its EDIT (ES_PASSWORD) holds the real text. False means text the
    /// model already holds (a hook never reports a change that is not one).
    native_edit: ?*const fn (*Control, text: []const u8) bool = null,
    // An opaque owner pointer (typically the View that built this control), set at wire time and handed
    // to the control's callbacks (`Action.handler`, `Checkbox.on_change`) so they reach their context
    // without `@fieldParentPtr` position-coupling. null ⇒ no owner.
    ctx: ?*anyopaque = null,
    // Optional hook called AFTER the dirty bits are set by `invalidate`. Lets non-Control reactive
    // nodes (e.g. `Computed`, `TwoWay`) embed a synthetic stub Control and respond synchronously to
    // source changes without requiring a heap allocation or a separate notification mechanism.
    // Null by default — every existing Control literal is unaffected (the field has a default).
    on_invalidate: ?*const fn (*Control) void = null,

    /// What an access key does on the control that owns it.
    pub const MnemonicAct = union(enum) {
        /// A caption (TextBlock, GroupBox): focus moves to the first control after this one, in tree order, that takes focus.
        focus_next,
        /// Focus the control (or its nearest ancestor that takes focus: a tab stub's TabControl), then run `f`.
        activate: *const fn (*Control) void,
    };

    pub const VTable = struct {
        pub const Native = union(enum) {
            none,
            widget: *const fn (*const Control) NativeWidget,
            owner_draw,
        };

        /// The raw `&`-marked label this control draws, read live. null (default): no label, no mnemonic.
        label: ?*const fn (*const Control) []const u8 = null,
        /// What the control's access key does (see `mnemonicChar`).
        on_mnemonic: MnemonicAct = .focus_next,

        /// Return the size the control wants within `avail`, measuring text through `ctx` (WPF's
        /// MeasureOverride). Pure-ish; the base caches the result in `desired` for Arrange. Pass `ctx`
        /// down to children's `measure` so the whole pass shares one projection's metrics.
        measure: *const fn (*Control, avail: Size, ctx: LayoutContext) Size,
        /// Place the control (and lay out any children) within `final` (WPF's ArrangeOverride).
        arrange: *const fn (*Control, final: Rect) void,
        /// Paint the control's cells into `s`, clipped to its arranged `rect`.
        render: *const fn (*const Control, s: *Surface) void,
        /// The child controls, for tree walks (semantic projection, hit-testing). Leaves return `&.{}`.
        children: *const fn (*Control) []const *Control,
        /// THEME SCOPE (`Themed`): the theme this node's children are painted with: `outer` (the theme the node was
        /// given) with the scope's colours; non-colour fields (`pixel`, `density`) stay `outer`'s. `paintNode`
        /// keeps the value for the node's children; the cell `render` of the same node builds the same value itself.
        /// null (default): children get the theme as given.
        scope_theme: ?*const fn (*const Control, outer: *const Theme) Theme = null,
        /// The paint body draws its OWN `style.bg` face, in a shape that fills less than the rect (`Avatar`'s disc): `paintNode`
        /// skips the rect prefill, so the corners keep the surrounding background and the shape takes `style.bg` itself.
        paints_own_bg: bool = false,
        /// How the native (USER32) backend realizes this control: `.none` (default) for a LAYOUT-ONLY panel/decorator that only positions
        /// its children (nothing of its own; the backend descends into them); `.widget` for a control that maps to a native widget, carrying
        /// the fn that builds its `NativeWidget` descriptor; `.owner_draw` for a COMPOSITE that draws its own cells but has no native mapping,
        /// so the backend gives it a pixel child window painted by rasterizing its cell `Surface` ("native where mapped, DRAWN where not").
        /// One field, so a control cannot be both: the illegal state does not compile.
        native: Native = .none,
        /// OPTIONAL native CONTAINER seam (`SplitView`): the control maps to no OS widget of its own and its children are
        /// real controls the backend realizes as such, but it owns ONE draggable strip between two of them. The native
        /// backend creates a small child window at the returned `Sash.rect` (its arranged strip, in the same space as
        /// `Control.rect`), gives it the resize cursor for `Sash.vertical_bar`, and forwards its pointer and arrow keys to the
        /// control's own `on_pointer_event` / `on_keystroke`, so the drag arithmetic is the control's, not the backend's. Read
        /// live: the rect follows the model's ratio. Default null (no strip).
        sash: ?*const fn (*const Control) Sash = null,
        /// The control's own DECLARED current value as a typed semantic property (`SemanticValue`
        /// above), read live at every projection walk — NEVER cached on `Control` (the same "no stored
        /// copy to go stale" shape `sem_state.focused`'s conjunction uses): a control that reads through
        /// a bound `Signal` (Calendar's `day_sig`, Stepper's `step_sig`) returns the CURRENT signal value
        /// on every call, so a `sig.set(...)` is visible to the very next projection with no render pass
        /// in between. `null` (default) ⇒ `.none` — existing controls are unaffected. Independent of
        /// `widget`/`.edit`: Calendar and Stepper have NO native-widget mapping at all, so this is the
        /// only channel their current value reaches the semantic wire through.
        semanticValue: ?*const fn (*const Control) SemanticValue = null,
        /// The control's semantic `checked` state, derived live at every projection walk instead of read from the
        /// stored `sem_state.checked` — the same "no stored copy to go stale" shape as `semanticValue`. A
        /// RadioButton's checked is a function of its group signal (`group.get() == index`), so a sibling's
        /// `select` or an app `group.set` is visible to the very next projection with no per-sibling re-sync
        /// and no render pass in between; a Checkbox answers from its own state. `null` (default) ⇒ the
        /// plain `sem_state.checked` (Button's armed/pressed affordance, Accordion's expanded flag).
        semChecked: ?*const fn (*const Control) bool = null,
        /// The identity of the radio group this control belongs to (RadioButton: its shared `Signal(usize)`), or
        /// null for a control in none. The `FocusRing` makes the members it holds ONE Tab stop (the checked one,
        /// or the first when none is) and moves among them on an arrow, selecting as it goes; `semChecked` is
        /// the checked answer it reads.
        radioGroup: ?*const fn (*const Control) ?*const anyopaque = null,
        /// Sibling of `radioGroup`: select this member (RadioButton: its own cap-checked toggle with its `invoke_caps`, as its
        /// keystroke does). The `FocusRing` calls it on the member an arrow lands on, so the input layer names no concrete control
        /// and sends no synthetic key. A member without it is moved to but not selected.
        radioSelect: ?*const fn (*Control) void = null,
        /// ON A CONTAINER whose children are a roving-focus group (a ToolBar: the WAI-ARIA toolbar pattern): the
        /// `FocusRing` makes the container's children it holds ONE Tab stop, the one this answers, and moves among them on
        /// Left/Right/Home/End without selecting. Called with a child, it records that child as the current one (the ring does
        /// so whenever it lands focus on a child); called with null, it only answers. The answer is null before any child has
        /// been focused (the ring then uses the first focusable child). Children are found through `Control.parent`, which
        /// `measure` wires.
        roving: ?*const fn (self: *Control, entered: ?*Control) ?*Control = null,
        /// The control's semantic `name`, read live at every projection walk instead of the plain `name`
        /// field — the SAME "no stored copy to go stale" shape `semanticValue` uses, for a control whose
        /// displayed identity derives from ANOTHER field a host mutates directly with no setter (Tooltip's
        /// `text`: the win32 backend's `showTooltip` re-derives a fresh native tooltip "on every call (add,
        /// update-text, track-activate)" because one `*Tooltip` is reused and re-texted per hovered target
        /// — an author-set `name` copied once at construction would go stale the moment that happened,
        /// exactly the class of baked-in-value bug 01M28T85G's ContextMenu fix closed for `children()`).
        /// `null` (default) ⇒ the plain `name` field, unchanged for every other control — most controls'
        /// name is author-set once and never drifts from what it was constructed with.
        semanticName: ?*const fn (*const Control) []const u8 = null,
        /// Long text the control shows that no widget carries (a Console's scrollback), written to `w` when a reader asks for it: the
        /// node table (UI Automation's read-only Value) takes it; the wire, text and mirror projections do not carry it. `null` (default)
        /// ⇒ none.
        semanticText: ?*const fn (*const Control, w: *std.Io.Writer) std.Io.Writer.Error!void = null,
        /// Where a text control's caret and selection sit in the text the node carries (`semanticText`, or an edit's own text), and where
        /// its view starts, for UI Automation's Text pattern. Byte offsets at scalar boundaries; the node table clamps them. `null`
        /// (default) ⇒ a `semanticText` control's caret is its end, a control with neither is no text node. A masked field supplies
        /// it too and the node ignores it (a password's text is never exposed).
        semanticCaret: ?*const fn (*const Control) SemanticCaret = null,
        /// Put the selection at `[lo, hi)` (the caret at `hi`, the anchor at `lo`; equal is a caret): the Text pattern's `Select`. The
        /// control repaints. `null` (default) ⇒ the control has no selection a client can set.
        semanticSelect: ?*const fn (*Control, lo: usize, hi: usize) void = null,
        /// The screen rows of the text the node carries, for the control's CURRENT wrap width: the byte offset of each row's first byte,
        /// ascending, the first 0 (a hard break starts a row, a soft wrap starts one, an empty last line after a final break is a row).
        /// Taken from the control's own wrap code, so a reader's Line unit is what the user sees. The slice is allocated from `alloc`
        /// (the snapshot's arena). `null` (default) ⇒ a hard line is a row (a control that does not wrap).
        semanticRows: ?*const fn (*const Control, alloc: std.mem.Allocator) std.mem.Allocator.Error![]const u32 = null,
        /// Scroll the control so the byte offset `offset` of the text the node carries is visible, at the top of its view (`align_top`)
        /// or at the bottom: the Text pattern's `ScrollIntoView`. The control repaints. `null` (default) ⇒ the control cannot scroll
        /// its text for a client.
        semanticScroll: ?*const fn (*Control, offset: usize, align_top: bool) void = null,
        /// The control's actions when they are DERIVED from the control's own state (a closable Tag's close),
        /// read at the live address on every use, so no stored slice can dangle after a move. Consulted by
        /// `actionList` only when the `actions` field is empty: a host that installs `actions` itself wins.
        /// `null` (default) ⇒ the `actions` field alone.
        derivedActions: ?*const fn (*const Control) []const Action = null,
        /// CONTENT-OWNING PAINT LEAF opt-in (the pixel `paintNode` recursion control). A composite control
        /// whose native `paint` body draws its ENTIRE subtree itself — every row + the selection/cursor
        /// feedback (List, TableView) — sets this `true`. `paintNode` then paints the node but does NOT
        /// recurse into `children()` for the native paint, so the rows the container already drew are not
        /// re-painted a second time at their arranged rects (the metal "doubled-list" bug: container-drawn
        /// rows + recursed child overlay). The children STAY real controls (hit-test, semantic projection,
        /// arrange unchanged — only the paint recursion stops). Default false ⇒ a normal native container
        /// (Border, panel) still recurses so its mixed cell/native children each paint themselves.
        paints_subtree: bool = false,
        /// OPTIONAL pixel-paint vtable (rendering Projection 2 — the self-rendered native-widget look).
        /// A control that wants to draw itself as a graphical native widget (beveled button, sunken edit,
        /// etched frame, proportional text) implements this; it draws into `painter` (a
        /// `*render.pixel_surface.PixelPainter`, passed as `*anyopaque` to keep `core` free of a `render`
        /// import — the same break the `ctx` field uses) within its arranged `rect` (PIXEL coords), reading
        /// appearance from `theme` (semantic tokens + `bevel(elevation)`). DEFAULT NULL: a control that does
        /// NOT implement it falls back to the cell→pixel `CellAdapter` rasterization (the §1b path), so the
        /// cell projection stays a first-class option and unported controls still render. The pixel backend
        /// dispatches via `render.pixel_surface.paintControl` (paint-if-present, else CellAdapter). The cell
        /// `render` path is UNAFFECTED — `paint` is a SECOND, parallel render body, never a replacement.
        paint: ?*const fn (*const Control, painter: *anyopaque, rect: Rect, theme: *const Theme) void = null,
        /// OPTIONAL pointer-activation hook — the click twin of the per-instance `on_keystroke` (the keyboard
        /// transport). A control whose activation lives in `on_keystroke` keyed off an internal cursor/selection
        /// (TreeView toggling the row under the keyboard cursor) exposes NO `.invoke` Action, so a click
        /// `hitTest`s onto it but `invokeAction(.invoke)` finds nothing — the metal "click focuses the
        /// window but never activates the control" gap. `activate_at` closes it: given the pointer `(x,y)` IN THE
        /// CONTROL'S OWN SPACE (the space of its `rect`: surface-absolute, less any enclosing `content_view`
        /// scroll offset) and the viewer's caps, the control maps the point to its own internal target (e.g. y→row),
        /// moves its cursor/selection there, and performs the SAME act keyboard activation does (toggle/run),
        /// returning true if it consumed the click. It is the VTABLE (type-level, like `paint`/`widget`):
        /// every instance of a given control type pointer-routes identically, unlike `on_keystroke` which the
        /// FocusRing wires per-instance. `pointerDown` calls this ONLY as a fallback when the hit (or an
        /// `activate_at`-bearing ancestor captured during the hit-walk) has no `.invoke` — and ONLY on
        /// `ActionNotFound`, never on `Denied`, so a cap denial can never silently re-route to an unguarded
        /// handler. The impl MUST honor `caps` before mutating (the cap invariant: a click is enforced
        /// exactly like an agent's verb). DEFAULT NULL ⇒ existing controls (Button etc. on `.invoke`) are
        /// unaffected.
        activate_at: ?*const fn (*Control, x: u16, y: u16, caps: CapSet) bool = null,
        /// The text caret's rect in the ACTIVE layout unit (cells in the cell look, pixels in the native
        /// look), absolute like `rect`, read from the unit the control was last measured in
        /// (`last_ctx`). A pixel host places its platform input element at it so an IME's candidate
        /// window opens beside the caret. A control with this hook is a text control
        /// (`Control.acceptsText`); null on every other control. A control never measured returns the
        /// empty rect.
        text_caret: ?*const fn (*const Control) Rect = null,
        /// The IME composition in progress, to draw at the caret; never part of the control's text. Empty `text`
        /// clears it. `cursor` is a byte range into `text` (`start == end`: a caret; wider: the clause being
        /// converted). Set only on text controls.
        text_preedit: ?*const fn (*Control, text: []const u8, cursor: ?PreeditCursor) void = null,
        /// Whether this text control is MULTI-LINE right now (Enter inserts a line break and Up/Down move the caret
        /// between lines). The arrow rule (`FocusRing.handleArrow`) keeps
        /// Up/Down in such a field when it declines them at its first or last line, as a native multi-line field does,
        /// where a single-line one declines them (no arrow moves focus). Null reads as single-line; read live (TextInput's flag is set
        /// after init).
        text_multiline: ?*const fn (*const Control) bool = null,
        /// Where this control SHOWS its children, when that is not where it arranged them: the children's
        /// arranged rects translated by (`dx`, `dy`) and cut to `clip` (both in this control's own
        /// space, the space of its `rect`). `ScrollViewer` arranges its child at (0, 0) and scrolls at
        /// blit time; the native `List` paints row `i` at `inner.y + (i - scroll_top) * lh`. `hitTest`
        /// subtracts the offset on descent and `shownRect` adds it walking up. Null (default) means the
        /// children are shown where they were arranged. Read live: the answer follows the scroll.
        content_view: ?*const fn (*const Control) ContentView = null,
    };

    /// The focus-model.md conjunction: this control is the tree's focus target AND its window is the focus
    /// owner. The one place a paint/render site computes "focus-lit"; never read `focused` alone for ink.
    pub fn focusLit(self: *const Control, host_focused: bool) bool {
        return self.focused and host_focused;
    }

    /// How a list-like row (List / TableView / TreeView / CompletionPopup) reads: `rowCue(sel, host_focused)`.
    pub fn rowCue(self: *const Control, selected: bool, host_focused: bool) RowCue {
        if (!selected) return .plain;
        return if (self.focusLit(host_focused)) .selected_focused else .selected;
    }

    /// True for a control whose `on_keystroke` inserts scalars into a text buffer: exactly the controls whose
    /// VTable supplies `text_caret`. A pixel host routes platform text input (IME commits, the OS keyboard)
    /// to the focused control only when this holds; the arrow rule keeps Left/Right in such a control.
    pub fn acceptsText(self: *const Control) bool {
        return self.vtable.text_caret != null;
    }

    pub fn measure(self: *Control, avail: Size, ctx: LayoutContext) Size {
        // Incremental memo: a clean node (not measure-dirty) re-measured with the SAME avail + ctx
        // returns its cached `desired` WITHOUT re-running the vtable (which would re-walk the whole
        // subtree). Any content change marks this node measure-dirty through the up-spine cascade in
        // `invalidate`; a changed constraint (avail) or projection (ctx) is detected right here — so
        // either way a node that could have a different size is re-measured (incremental ≡ full).
        if (!self.needs_measure) {
            if (self.last_ctx) |lc| {
                if (self.last_avail.w == avail.w and self.last_avail.h == avail.h and std.meta.eql(lc, ctx)) {
                    return self.desired;
                }
            }
        }
        self.last_avail = avail;
        self.last_ctx = ctx;
        const before = self.desired;
        self.desired = self.vtable.measure(self, avail, ctx);
        // A real measure at a new avail can change this node's size without anyone having invalidated it (a
        // cache miss off the dirty spine). A parent that arranges it into the SAME rect would then hit the arrange
        // memo and leave it, and everything under it, at last frame's rects; so a changed size marks this node
        // and every ancestor arrange-dirty, as `invalidate(.measure)` does for a content change.
        if (!std.meta.eql(before, self.desired)) {
            self.needs_arrange = true;
            var p = self.parent;
            while (p) |par| : (p = par.parent) par.needs_arrange = true;
        }
        // Re-wire children→parent so a later `invalidate(.measure)` on a descendant can mark this
        // node (and the rest of the spine) measure-dirty. Re-established on every real measure, so a
        // structural change (a rebuilt/retemplated subtree) refreshes the links the next pass.
        for (self.vtable.children(self)) |child| child.parent = self;
        return self.desired;
    }
    pub fn arrange(self: *Control, final: Rect) void {
        // Incremental memo (the arrange twin of `measure` above): a clean node (not arrange-dirty)
        // re-arranged into the SAME `final` rect keeps its cached arrangement WITHOUT re-running the
        // vtable (which would re-arrange the whole subtree). measure-dirty IMPLIES arrange-dirty —
        // `invalidate(.measure)` sets `needs_arrange` on this node and up the spine — so a child whose
        // measured `desired` changed has already forced this node arrange-dirty; the cache skips only
        // when this node is arrange-clean AND its input rect is unchanged. A changed `final` (an
        // ancestor re-arranged into a shifted/resized slot) is caught right here — the analog of
        // measure's changed-`avail` case — so a clean node whose slot moved is still re-arranged.
        if (!self.needs_arrange and self.arranged and std.meta.eql(self.last_rect, final)) {
            return;
        }
        self.arranged = true;
        self.last_rect = final;
        self.rect = final;
        self.vtable.arrange(self, final);
        // Re-wire children→parent (idempotent with the measure walk) so a later `invalidate(.arrange)`
        // on a descendant can mark this node + the spine arrange-dirty. Refreshed on every real arrange,
        // so a rebuilt/retemplated subtree re-establishes the links the next pass.
        for (self.vtable.children(self)) |child| child.parent = self;
    }
    /// Draw this control. Its `style` becomes the effective theme for the call (`Style.themed` over the base
    /// theme, `s.styled_over orelse s.theme`) and is restored after, so nothing leaks into the content it
    /// renders (no cascade; design 2026-12-14 §1). A set `bg` then fills the rect's still-default cells.
    pub fn render(self: *const Control, s: *Surface) void {
        self.renderAs(s, .{});
    }
    /// `render` with `extra` laid over this control's own style (`Style.over`): the one way a style travels
    /// from a composite to a part it built itself.
    pub fn renderAs(self: *const Control, s: *Surface, extra: Style) void {
        const st = extra.over(self.style);
        const base = s.styled_over orelse s.theme;
        if (!st.hasColors()) {
            const saved = .{ s.theme, s.styled_over };
            defer {
                s.theme = saved[0];
                s.styled_over = saved[1];
            }
            s.theme = base;
            s.styled_over = null;
            self.vtable.render(self, s);
            return;
        }
        var themed = st.themed(base);
        const saved = .{ s.theme, s.styled_over };
        defer {
            s.theme = saved[0];
            s.styled_over = saved[1];
        }
        s.theme = &themed;
        s.styled_over = base;
        self.vtable.render(self, s);
        s.theme = saved[0];
        s.styled_over = saved[1];
        // A theme scope (`Themed`) is the palette: a `style` on it has no effect, so it fills nothing either.
        if (st.bg) |bg| if (self.vtable.scope_theme == null) s.fillDefaultBg(self.rect, bg);
    }
    /// The control's actions: the `actions` field if set, else what `vtable.derivedActions` derives (if anything).
    /// Every reader of a control's actions (the projection, `invokeAction`, `verbHeld`) goes through here.
    pub fn actionList(self: *const Control) []const Action {
        if (self.actions.len > 0) return self.actions;
        if (self.vtable.derivedActions) |f| return f(self);
        return self.actions;
    }
    /// May a pointer hook do what `verb` does? A control that offers `verb` in `actions` needs that
    /// action's cap held in `caps`; one that does not offer it has nothing to gate (`invokeAction` would say
    /// `ActionNotFound`), so the hook is public. The check a hook makes before it does what a verb does.
    pub fn verbHeld(self: *const Control, verb: Verb, caps: CapSet) bool {
        for (self.actionList()) |a| {
            if (a.verb == verb) return caps.has(a.cap);
        }
        return true;
    }
    /// Does this control implement the optional pixel-paint vtable (Projection 2)? The pixel backend
    /// dispatches on this: true ⇒ call `paint`; false ⇒ fall back to `CellAdapter` cell-rasterization.
    pub fn hasPaint(self: *const Control) bool {
        return self.vtable.paint != null;
    }
    /// Is this a CONTENT-OWNING paint leaf (the native `paint` body drew its whole subtree)? The pixel
    /// `paintNode` walk reads this: when a node `paintsNative` AND `paintsSubtree`, it paints the node but
    /// does NOT recurse into `children()` — the container already drew every row, so recursion would
    /// double-paint them (the metal "doubled-list" bug). Hit-test + semantics still walk `children()`.
    pub fn paintsSubtree(self: *const Control) bool {
        return self.vtable.paints_subtree;
    }
    /// The backend-select DECISION for rendering Projection 2: native pixel paint engages exactly when
    /// the active theme is pixel-capable (`Theme.pixel != null`). There is no per-control opt-in: a
    /// paint-capable node on a native surface always paints natively. A cell-only theme never engages
    /// (a terminal program keeps the cell look). Each control's `paintFn` reads this.
    pub fn paintEngages(self: *const Control, theme: *const Theme) bool {
        _ = self;
        return theme.pixel != null;
    }
    /// Invoke the optional pixel-paint vtable. PRECONDITION: `hasPaint()` is true (the dispatcher checks).
    /// `painter` is a `*render.pixel_surface.PixelPainter` erased to `*anyopaque` (the `core`↔`render`
    /// import break); the control's `paint` body restores it. `rect` is the arranged PIXEL rect.
    /// The vtable is handed the effective theme (`Style.themed(theme)`); content children are painted by the
    /// caller with the unstyled `theme`, so a style never cascades.
    pub fn paint(self: *const Control, painter: *anyopaque, rect: Rect, theme: *const Theme) void {
        self.paintAs(painter, rect, theme, .{});
    }
    /// `paint` with `extra` laid over this control's own style: for a composite's own parts.
    pub fn paintAs(self: *const Control, painter: *anyopaque, rect: Rect, theme: *const Theme, extra: Style) void {
        const st = extra.over(self.style);
        if (!st.hasColors()) return self.vtable.paint.?(self, painter, rect, theme);
        const themed = st.themed(theme);
        self.vtable.paint.?(self, painter, rect, &themed);
    }
    /// Hand the IME composition to this control to draw at its caret (`VTable.text_preedit`). False when the
    /// control draws none.
    pub fn setPreedit(c: *Control, text: []const u8, cursor: ?PreeditCursor) bool {
        const h = c.vtable.text_preedit orelse return false;
        h(c, text, cursor);
        return true;
    }
    /// Deliver one keystroke to `on_keystroke`. False when there is no handler or it declined.
    pub fn keystroke(self: *Control, ks: Keystroke) bool {
        if (self.on_keystroke) |h| return h(self, ks);
        return false;
    }
    /// The control's access key (ASCII-lowercased): null when `mnemonics` is off, it has no `label`, the label marks
    /// none, or it is disabled.
    pub fn mnemonicChar(self: *const Control) ?u8 {
        if (!self.mnemonics or self.sem_state.disabled) return null;
        const f = self.vtable.label orelse return null;
        return mnemonic.mnemonicOf(f(self));
    }
    /// The native widget descriptor, or null when this control has no native widget mapping (layout-only, or owner-draw).
    pub fn nativeWidget(self: *const Control) ?NativeWidget {
        return switch (self.vtable.native) {
            .widget => |f| f(self),
            .none, .owner_draw => null,
        };
    }
    /// True when this control maps to a native widget (`VTable.native == .widget`).
    pub fn hasNativeWidget(self: *const Control) bool {
        return self.vtable.native == .widget;
    }
    /// True when this control is a composite the backend paints into a pixel child window (`VTable.native == .owner_draw`).
    pub fn isOwnerDraw(self: *const Control) bool {
        return self.vtable.native == .owner_draw;
    }
    /// True when the control is interactive: it has a keystroke handler (`OverlayLayer.keyOwner` reads this).
    pub fn takesKeys(self: *const Control) bool {
        return self.on_keystroke != null;
    }
    /// Mark this control dirty at `level` (and the levels it cascades into). Called by `Signal.set`
    /// on every subscriber, which is how a data change reaches the frame loop. If `on_invalidate` is
    /// set (used by `Computed` stubs) it is called after the dirty bits are written.
    pub fn invalidate(self: *Control, level: Invalidation) void {
        switch (level) {
            .measure => {
                self.needs_measure = true;
                self.needs_arrange = true;
                self.needs_render = true;
                // Propagate UP the spine, UNCONDITIONALLY to the root: a node's size change can
                // resize every ancestor, so each ancestor must re-measure (and re-descend) too.
                // Walked all the way rather than short-circuiting at the first already-dirty
                // ancestor — see the note on `.visual` below for why "stop early, trust the rest of
                // the spine is already marked" is UNSOUND here: a real consumer (win32.zig) clears
                // dirty flags per-node on an uneven schedule (only realized/widget-mapped nodes get
                // `needs_render` cleared at all; `needs_measure`/`needs_arrange` are never cleared
                // anywhere in win32.zig), so an ancestor can read as already-dirty while a node
                // further up its own chain reads clean. Tree depth is small (~10), so walking
                // unconditionally is nil-cost.
                var p = self.parent;
                while (p) |par| : (p = par.parent) {
                    par.needs_measure = true;
                    par.needs_arrange = true;
                    par.needs_render = true;
                }
            },
            .arrange => {
                self.needs_arrange = true;
                self.needs_render = true;
                // Propagate UP the spine (mirrors `.measure`), UNCONDITIONALLY — see the note there.
                var p = self.parent;
                while (p) |par| : (p = par.parent) {
                    par.needs_arrange = true;
                    par.needs_render = true;
                }
            },
            .visual => {
                self.needs_render = true;
                self.damaged = true;
                // Propagate UP the spine (mirrors `.measure`/`.arrange`, 01KZZ6HWJ): a `children()`-hiding
                // composite (Repl's embedded Console — "not a separate tree node") has NO downward path from
                // its root to the dirtied child, so `subtreeNeedsRender`'s walk (win32.zig's owner-draw sync)
                // can never see a child-local `.visual` mark that isn't ALSO routed through the parent's own
                // wrapper methods. Bubbling here closes that gap generically — for ANY embedded child whose
                // `.parent` is wired to the composite root (see Repl.init), not just the keyboard path
                // win32.zig's `routeKey` already patches (its "focused-entry invalidate" comment).
                //
                // NOT short-circuited at the first already-dirty ancestor (Opus review finding, 2026-08-19,
                // fixing a first-click-panics-every-win32-app bug). The earlier version stopped there,
                // trusting `needs_render(x) ⇒ needs_render(parent(x))` to already hold transitively to the
                // root — sound only if every clear of a node's `needs_render` keeps the WHOLE tree's clears
                // in lockstep. It does not: `win32.zig`'s `realize()` only creates a `WidgetEntry` (and so
                // only ever clears `needs_render`) for a control with a native widget; a
                // LAYOUT-ONLY control (StackPanel, and any panel/decorator with no native mapping) is never
                // realized, so its `needs_render` is never cleared by the backend and simply stays at the
                // field default (`true`) forever. A tree shaped GroupBox(realized, cleared) →
                // StackPanel(layout-only, never cleared) → RadioButton(realized) is therefore ALREADY in a
                // violating state — a clean ancestor above a dirty one — the instant `present()` returns,
                // with no invalidate involved at all. The old short-circuit then stopped at StackPanel (read
                // dirty) and left GroupBox wrongly clean, so a click's `.visual` invalidate on the radio
                // never reached the GroupBox that needed to repaint (and asserted-panicked in Debug/
                // ReleaseSafe once the invariant was checked). Walking unconditionally sidesteps the whole
                // invariant instead of relying on it: every ancestor is force-set dirty regardless of what
                // it already reads, so a partially-cleared spine can no longer produce a stale-clean
                // ancestor. Tree depth is small (~10), so the extra writes past the first dirty ancestor
                // are nil cost.
                var p = self.parent;
                while (p) |par| : (p = par.parent) {
                    par.needs_render = true;
                }
            },
        }
        if (self.on_invalidate) |cb| cb(self);
    }
};

/// Shared `VTable.arrange` body for a leaf control (nothing to position — it has no children and its
/// own rect is already set by the caller). Point a leaf's vtable at this instead of hand-writing
/// `fn arrangeFn(_: *Control, _: Rect) void {}` per file (reuse-sweep 2026-08-03, Enix's prism-controls.md
/// finding 3 / Enix's followups-2026-08-11-user-prism.md item 9).
pub fn noopArrange(_: *Control, _: Rect) void {}

/// Shared `VTable.children` body for a leaf control (no children). Point a leaf's vtable at this
/// instead of hand-writing `fn childrenFn(_: *Control) []const *Control { return &.{}; }` per
/// file (reuse-sweep 2026-08-03, Enix's prism-controls.md finding 3 / Enix's followups-2026-08-11-user-prism.md item 9).
pub fn noopChildren(_: *Control) []const *Control {
    return &.{};
}

/// Shared `VTable.measure` body for a node that takes no space (a semantic stub, a hook-target Control).
pub fn noopMeasure(_: *Control, _: Size, _: LayoutContext) Size {
    return .{};
}

/// Shared `VTable.render` body for a node that draws nothing.
pub fn noopRender(_: *const Control, _: *Surface) void {}

/// Recover the concrete `T` embedding `c` as its `control` field, ONLY if `c` really is a `T`: keyed on
/// `T.vtable` identity, never on a `WidgetKind` (ScrollBar and Slider both project `.slider`). `*Control`
/// gives `?*T`, `*const Control` gives `?*const T`. Each control's `fromControl` forwards here.
pub fn downcast(comptime T: type, c: anytype) switch (@TypeOf(c)) {
    *Control => ?*T,
    *const Control => ?*const T,
    else => @compileError("downcast takes *Control or *const Control"),
} {
    if (c.vtable != &T.vtable) return null;
    return @fieldParentPtr("control", c);
}

/// The vtable of a semantic-stub Control (a leaf the projections only walk): no layout, no render, no children.
pub const semantic_stub_vtable = Control.VTable{
    .measure = noopMeasure,
    .arrange = noopArrange,
    .render = noopRender,
    .children = noopChildren,
};

/// Where `r`, a rect in `c`'s own space (as `c.rect` is), is SHOWN on the surface: walk `Control.parent`,
/// adding each ancestor's `content_view` offset and cutting to its clip. Null when nothing of `r` shows
/// (scrolled out or clipped away). A zero-area `r` (a caret) is kept while its origin lies inside every
/// clip. Needs the parent links `measure` wires. No caller reads `rect` to place something on screen.
pub fn shownRectOf(c: *const Control, r: Rect) ?Rect {
    var x0: i32 = r.x;
    var y0: i32 = r.y;
    var x1: i32 = @as(i32, r.x) + r.w;
    var y1: i32 = @as(i32, r.y) + r.h;
    const area = r.w != 0 and r.h != 0;
    var p = c.parent;
    while (p) |par| : (p = par.parent) {
        const cvf = par.vtable.content_view orelse continue;
        const cv = cvf(par);
        x0 += cv.dx;
        x1 += cv.dx;
        y0 += cv.dy;
        y1 += cv.dy;
        const cx0: i32 = cv.clip.x;
        const cy0: i32 = cv.clip.y;
        const cx1: i32 = cx0 + cv.clip.w;
        const cy1: i32 = cy0 + cv.clip.h;
        if (area) {
            x0 = @max(x0, cx0);
            y0 = @max(y0, cy0);
            x1 = @min(x1, cx1);
            y1 = @min(y1, cy1);
            if (x1 <= x0 or y1 <= y0) return null;
        } else if (x0 < cx0 or x0 >= cx1 or y0 < cy0 or y0 >= cy1) return null;
    }
    // Every clip is non-negative, but an unclipped chain can still carry a negative offset.
    if (x0 < 0 or y0 < 0) return null;
    return .{ .x = @intCast(x0), .y = @intCast(y0), .w = @intCast(x1 - x0), .h = @intCast(y1 - y0) };
}

/// Where `c` is shown on the surface; see `shownRectOf`.
pub fn shownRect(c: *const Control) ?Rect {
    return shownRectOf(c, c.rect);
}

// ── per-subtree incremental-measure: convergence-lock tests ───────────────────────────────────────
// These lock the memo's two contracts: (1) a CLEAN subtree is not re-measured (asserted via a
// per-control measure-call counter), while a dirtied node + its ancestor spine ARE; (2) the
// incremental result EQUALS a full from-scratch re-measure (the convergence discipline).
const testing = std.testing;
const cell = @import("layout.zig").cell;

/// A counting leaf: returns a fixed width × 1, tallying every real `measureFn` call.
const Probe = struct {
    control: Control,
    w: u16,
    calls: usize = 0,
    const vt = Control.VTable{ .measure = m, .arrange = arr, .render = ren, .children = ch };
    fn init(w: u16) Probe {
        return .{ .control = .{ .vtable = &vt }, .w = w };
    }
    fn m(c: *Control, _: Size, _: LayoutContext) Size {
        const self: *Probe = @fieldParentPtr("control", c);
        self.calls += 1;
        return .{ .w = self.w, .h = 1 };
    }
    fn arr(_: *Control, _: Rect) void {}
    fn ren(_: *const Control, _: *Surface) void {}
    fn ch(_: *Control) []const *Control {
        return &.{};
    }
};

/// A counting panel that hands EACH child the FULL avail (so siblings are layout-independent — a
/// crisp memo test: one child dirtying cannot shift another's constraint). Desired = max child size.
const Box = struct {
    control: Control,
    kids: []const *Control,
    calls: usize = 0,
    const vt = Control.VTable{ .measure = m, .arrange = arr, .render = ren, .children = ch };
    fn init(kids: []const *Control) Box {
        return .{ .control = .{ .vtable = &vt }, .kids = kids };
    }
    fn m(c: *Control, avail: Size, ctx: LayoutContext) Size {
        const self: *Box = @fieldParentPtr("control", c);
        self.calls += 1;
        var w: u16 = 0;
        var h: u16 = 0;
        for (self.kids) |kid| {
            const d = kid.measure(avail, ctx); // FULL avail to every child ⇒ decoupled siblings
            w = @max(w, d.w);
            h = @max(h, d.h);
        }
        return .{ .w = w, .h = h };
    }
    fn arr(_: *Control, _: Rect) void {}
    fn ren(_: *const Control, _: *Surface) void {}
    fn ch(c: *Control) []const *Control {
        const self: *const Box = @fieldParentPtr("control", c);
        return self.kids;
    }
};

// Clear measure-dirty across a subtree, mirroring what the scheduler's `clearDirty(.measure)` does
// after a pass — the memo's cache only engages once `needs_measure` is false.
fn clearMeasure(c: *Control) void {
    c.needs_measure = false;
    for (c.vtable.children(c)) |kid| clearMeasure(kid);
}

test "VTable.children takes *Control: a walk-time derivation writes through a mutable pointer, not @constCast" {
    comptime std.debug.assert(@FieldType(Control.VTable, "children") == *const fn (*Control) []const *Control);
}

test "acceptsText follows VTable.text_caret: a control that supplies it is text with no other opt-in" {
    const Fifth = struct {
        control: Control,
        fn caret(_: *const Control) Rect {
            return .{ .x = 0, .y = 0, .w = 1, .h = 1 };
        }
        const text_vt = Control.VTable{ .measure = Probe.m, .arrange = Probe.arr, .render = Probe.ren, .children = Probe.ch, .text_caret = caret };
        const plain_vt = Control.VTable{ .measure = Probe.m, .arrange = Probe.arr, .render = Probe.ren, .children = Probe.ch };
    };
    const text: Fifth = .{ .control = .{ .vtable = &Fifth.text_vt } };
    const plain: Fifth = .{ .control = .{ .vtable = &Fifth.plain_vt } };
    try testing.expect(text.control.acceptsText());
    try testing.expect(!plain.control.acceptsText());
}

test "VTable.native is exactly one of none / widget / owner_draw: a control cannot be both a widget and owner-draw" {
    const names = @typeInfo(Control.VTable.Native).@"union".field_names;
    comptime std.debug.assert(names.len == 3);
    comptime std.debug.assert(std.mem.eql(u8, names[0], "none"));
    comptime std.debug.assert(std.mem.eql(u8, names[1], "widget"));
    comptime std.debug.assert(std.mem.eql(u8, names[2], "owner_draw"));
    comptime std.debug.assert(!@hasField(Control.VTable, "widget") and !@hasField(Control.VTable, "owner_draw"));
    // every WidgetKind has a payload arm, and the kind of a descriptor is its payload tag
    const w = NativeWidget{ .payload = .{ .tree = .{} } };
    try testing.expectEqual(WidgetKind.tree, w.kind());
}

test "incremental measure: clean sibling is skipped; dirtied node + ancestor spine re-measure" {
    var a = Probe.init(3);
    var b = Probe.init(5);
    var root = Box.init(&.{ &a.control, &b.control });
    const avail = Size{ .w = 100, .h = 100 };

    // First pass: cache cold ⇒ everyone measured once; the pass wires child→parent links.
    _ = root.control.measure(avail, cell);
    try testing.expectEqual(@as(usize, 1), root.calls);
    try testing.expectEqual(@as(usize, 1), a.calls);
    try testing.expectEqual(@as(usize, 1), b.calls);
    try testing.expectEqual(@as(u16, 5), root.control.desired.w); // max(3,5)
    try testing.expect(a.control.parent == &root.control); // parent wired during the walk

    clearMeasure(&root.control); // simulate the scheduler clearing dirty flags after the pass

    // Idle pass: nothing dirty, same avail+ctx ⇒ all three cache-hit, no new measure calls.
    _ = root.control.measure(avail, cell);
    try testing.expectEqual(@as(usize, 1), root.calls);
    try testing.expectEqual(@as(usize, 1), a.calls);
    try testing.expectEqual(@as(usize, 1), b.calls);

    // Dirty b only. The spine cascade marks b AND root; the clean sibling a stays unmarked.
    b.w = 9;
    b.control.invalidate(.measure);
    try testing.expect(b.control.needs_measure);
    try testing.expect(root.control.needs_measure); // ancestor marked up the spine
    try testing.expect(!a.control.needs_measure); // clean sibling NOT marked

    _ = root.control.measure(avail, cell);
    try testing.expectEqual(@as(usize, 2), root.calls); // ancestor re-measured (spine)
    try testing.expectEqual(@as(usize, 2), b.calls); // dirtied node re-measured
    try testing.expectEqual(@as(usize, 1), a.calls); // CLEAN subtree skipped
    try testing.expectEqual(@as(u16, 9), root.control.desired.w); // new size flowed up
}

test "incremental measure == full re-measure (convergence)" {
    // Incremental tree: measure, dirty a node, re-measure incrementally.
    var ai = Probe.init(3);
    var bi = Probe.init(5);
    var rooti = Box.init(&.{ &ai.control, &bi.control });
    const avail = Size{ .w = 50, .h = 50 };
    _ = rooti.control.measure(avail, cell);
    clearMeasure(&rooti.control);
    ai.w = 11;
    ai.control.invalidate(.measure);
    const inc = rooti.control.measure(avail, cell);

    // Reference: a fresh tree at the FINAL widths, measured once from scratch.
    var af = Probe.init(11);
    var bf = Probe.init(5);
    var rootf = Box.init(&.{ &af.control, &bf.control });
    const full = rootf.control.measure(avail, cell);

    try testing.expectEqual(full.w, inc.w);
    try testing.expectEqual(full.h, inc.h);
    try testing.expectEqual(@as(u16, 11), inc.w); // max(11,5)
}

test "incremental measure: a changed avail re-measures even an unflagged-clean node" {
    var a = Probe.init(3);
    var root = Box.init(&.{&a.control});
    _ = root.control.measure(.{ .w = 10, .h = 10 }, cell);
    clearMeasure(&root.control);

    // Same avail ⇒ cache hit, no new call.
    _ = root.control.measure(.{ .w = 10, .h = 10 }, cell);
    try testing.expectEqual(@as(usize, 1), a.calls);

    // Different avail ⇒ the constraint changed, so re-measure despite no dirty flag.
    _ = root.control.measure(.{ .w = 20, .h = 10 }, cell);
    try testing.expectEqual(@as(usize, 2), a.calls);
}

// ── per-subtree incremental-arrange: convergence-lock tests ───────────────────────────────────────
// The symmetric twin of the measure tests above, locking the arrange memo's two contracts: (1) a CLEAN
// subtree is not re-arranged (asserted via a per-control arrange-call counter), while a dirtied node +
// its ancestor spine ARE; (2) incremental arrange EQUALS a full from-scratch re-arrange (byte-identical
// final rects). Plus (3) the crux: a clean node whose INPUT RECT shifted is re-arranged via the local
// changed-rect check, NOT a dirty flag — the arrange analog of measure's changed-`avail` case.

/// A counting leaf for the ARRANGE tests: measures to its fixed `w`×`h` and tallies every real
/// `arrangeFn` call (the arrange twin of `Probe`'s measure counter).
const ArrLeaf = struct {
    control: Control,
    w: u16,
    h: u16,
    arr_calls: usize = 0,
    const vt = Control.VTable{ .measure = m, .arrange = arr, .render = ren, .children = ch };
    fn init(w: u16, h: u16) ArrLeaf {
        return .{ .control = .{ .vtable = &vt }, .w = w, .h = h };
    }
    fn m(c: *Control, _: Size, _: LayoutContext) Size {
        const self: *ArrLeaf = @fieldParentPtr("control", c);
        return .{ .w = self.w, .h = self.h };
    }
    fn arr(c: *Control, _: Rect) void {
        const self: *ArrLeaf = @fieldParentPtr("control", c);
        self.arr_calls += 1;
    }
    fn ren(_: *const Control, _: *Surface) void {}
    fn ch(_: *Control) []const *Control {
        return &.{};
    }
};

/// A vertical-STACKING panel for the arrange tests: desired = Σ child heights × max width; arranges each
/// child at the running y-offset into a slot sized to the child's measured `desired`. Stacking COUPLES
/// siblings on the arrange axis — growing one child shifts every later child's slot — which is exactly
/// the case the local changed-rect check must catch (a clean sibling whose slot moved must re-arrange).
const ArrStack = struct {
    control: Control,
    kids: []const *Control,
    arr_calls: usize = 0,
    const vt = Control.VTable{ .measure = m, .arrange = arr, .render = ren, .children = ch };
    fn init(kids: []const *Control) ArrStack {
        return .{ .control = .{ .vtable = &vt }, .kids = kids };
    }
    fn m(c: *Control, avail: Size, ctx: LayoutContext) Size {
        const self: *ArrStack = @fieldParentPtr("control", c);
        var w: u16 = 0;
        var h: u16 = 0;
        for (self.kids) |kid| {
            const d = kid.measure(avail, ctx);
            w = @max(w, d.w);
            h += d.h;
        }
        return .{ .w = w, .h = h };
    }
    fn arr(c: *Control, final: Rect) void {
        const self: *ArrStack = @fieldParentPtr("control", c);
        self.arr_calls += 1;
        var y: u16 = final.y;
        for (self.kids) |kid| {
            kid.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = kid.desired.h });
            y += kid.desired.h;
        }
    }
    fn ren(_: *const Control, _: *Surface) void {}
    fn ch(c: *Control) []const *Control {
        const self: *const ArrStack = @fieldParentPtr("control", c);
        return self.kids;
    }
};

// Clear arrange-dirty across a subtree, mirroring the scheduler's `clearDirty(.arrange)` after a pass.
fn clearArrange(c: *Control) void {
    c.needs_arrange = false;
    for (c.vtable.children(c)) |kid| clearArrange(kid);
}

test "incremental arrange: clean sibling is skipped; dirtied node + ancestor spine re-arrange" {
    var a = ArrLeaf.init(3, 1);
    var b = ArrLeaf.init(5, 1);
    var root = ArrStack.init(&.{ &a.control, &b.control });
    const avail = Size{ .w = 100, .h = 100 };
    const area = Rect{ .x = 0, .y = 0, .w = 100, .h = 100 };

    // Measure first (wires child→parent links AND sets each child's `desired`, which arrange consumes).
    _ = root.control.measure(avail, cell);
    root.control.arrange(area);
    try testing.expectEqual(@as(usize, 1), root.arr_calls);
    try testing.expectEqual(@as(usize, 1), a.arr_calls);
    try testing.expectEqual(@as(usize, 1), b.arr_calls);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 100, .h = 1 }, a.control.rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 1, .w = 100, .h = 1 }, b.control.rect); // stacked below a
    try testing.expect(a.control.parent == &root.control); // parent wired during the walk

    clearArrange(&root.control); // scheduler clears arrange-dirty after the pass

    // Idle pass: nothing dirty, same area ⇒ all three cache-hit (root returns before descending).
    root.control.arrange(area);
    try testing.expectEqual(@as(usize, 1), root.arr_calls);
    try testing.expectEqual(@as(usize, 1), a.arr_calls);
    try testing.expectEqual(@as(usize, 1), b.arr_calls);

    // Dirty b's arrange only (a pure re-arrange — no size change ⇒ b's slot is unchanged). The spine
    // cascade marks b AND root; the clean sibling a stays unmarked and keeps its (unchanged) slot.
    b.control.invalidate(.arrange);
    try testing.expect(b.control.needs_arrange);
    try testing.expect(root.control.needs_arrange); // ancestor marked up the spine
    try testing.expect(!a.control.needs_arrange); // clean sibling NOT marked

    root.control.arrange(area);
    try testing.expectEqual(@as(usize, 2), root.arr_calls); // ancestor re-arranged (spine)
    try testing.expectEqual(@as(usize, 2), b.arr_calls); // dirtied node re-arranged
    try testing.expectEqual(@as(usize, 1), a.arr_calls); // CLEAN sibling skipped (same slot)
}

test "incremental arrange == full re-arrange (convergence: byte-identical final rects)" {
    // Incremental: measure+arrange, GROW the first child's height (a measure change ⇒ arrange-dirty up
    // the spine, the measure-implies-arrange invariant), then re-measure + re-arrange incrementally.
    var ai = ArrLeaf.init(3, 1);
    var bi = ArrLeaf.init(5, 1);
    var ci = ArrLeaf.init(4, 1);
    var rooti = ArrStack.init(&.{ &ai.control, &bi.control, &ci.control });
    const avail = Size{ .w = 50, .h = 50 };
    const area = Rect{ .x = 0, .y = 0, .w = 50, .h = 50 };
    _ = rooti.control.measure(avail, cell);
    rooti.control.arrange(area);
    clearMeasure(&rooti.control);
    clearArrange(&rooti.control);

    ai.h = 3; // grow the first child ⇒ shifts b and c down the stack
    ai.control.invalidate(.measure); // a MEASURE change — sets needs_arrange on a + the spine (root)
    try testing.expect(!bi.control.needs_arrange); // sibling b is NOT flagged (its measure didn't change)
    _ = rooti.control.measure(avail, cell);
    rooti.control.arrange(area);

    // Reference: a fresh tree at the FINAL heights, measured + arranged once from scratch.
    var af = ArrLeaf.init(3, 3);
    var bf = ArrLeaf.init(5, 1);
    var cf = ArrLeaf.init(4, 1);
    var rootf = ArrStack.init(&.{ &af.control, &bf.control, &cf.control });
    _ = rootf.control.measure(avail, cell);
    rootf.control.arrange(area);

    // Byte-identical final rects — including the unflagged-clean siblings b and c, which shifted down
    // because a grew and were re-arranged purely by the local changed-rect check.
    try testing.expectEqual(af.control.rect, ai.control.rect);
    try testing.expectEqual(bf.control.rect, bi.control.rect);
    try testing.expectEqual(cf.control.rect, ci.control.rect);
    try testing.expectEqual(Rect{ .x = 0, .y = 3, .w = 50, .h = 1 }, bi.control.rect); // b shifted 1→3
    try testing.expectEqual(Rect{ .x = 0, .y = 4, .w = 50, .h = 1 }, ci.control.rect); // c shifted 2→4
}

test "incremental arrange: a changed input rect re-arranges an unflagged-clean node" {
    var a = ArrLeaf.init(3, 1);
    var b = ArrLeaf.init(5, 1);
    var root = ArrStack.init(&.{ &a.control, &b.control });
    _ = root.control.measure(.{ .w = 50, .h = 50 }, cell);
    root.control.arrange(.{ .x = 0, .y = 0, .w = 50, .h = 50 });
    clearArrange(&root.control);

    // Same area ⇒ cache hit, no new arrange call on the clean leaves (root returns before descending).
    root.control.arrange(.{ .x = 0, .y = 0, .w = 50, .h = 50 });
    try testing.expectEqual(@as(usize, 1), a.arr_calls);
    try testing.expectEqual(@as(usize, 1), b.arr_calls);

    // Re-arrange the ROOT into a shifted origin: NOTHING is dirty, but every child's slot moved, so the
    // local changed-rect check must re-arrange the unflagged-clean leaves (the arrange analog of
    // measure's changed-`avail`). Without it the clean children would wrongly cache-hit the OLD slot.
    root.control.arrange(.{ .x = 10, .y = 0, .w = 50, .h = 50 });
    try testing.expectEqual(@as(usize, 2), a.arr_calls);
    try testing.expectEqual(@as(usize, 2), b.arr_calls);
    try testing.expectEqual(Rect{ .x = 10, .y = 0, .w = 50, .h = 1 }, a.control.rect);
    try testing.expectEqual(Rect{ .x = 10, .y = 1, .w = 50, .h = 1 }, b.control.rect);
}

// ── `.visual` invalidate: parent-spine bubbling (01KZZ6HWJ) ──────────────────────────────────────────
// `.measure`/`.arrange` already cascade UP the `parent` spine (the tests above); `.visual` did NOT — a
// child-local paint-only invalidate marked only `self.needs_render`, so a whole-composite consumer that
// can only see the ROOT's flag (win32.zig's owner-draw `subtreeNeedsRender`, gated behind `children()`
// for a composite that deliberately hides its internals — Repl's embedded Console) stayed blind to dirt
// on a child it cannot descend to. This locks the contract: bubble ALL THE WAY to the root, leaving a
// clean sibling untouched.

test "invalidate(.visual) propagates up the parent spine; a clean sibling is untouched" {
    var a = Probe.init(3);
    var b = Probe.init(5);
    var root = Box.init(&.{ &a.control, &b.control });
    const avail = Size{ .w = 100, .h = 100 };

    // Measure wires child→parent links (the same precondition `.measure`/`.arrange` bubbling relies on).
    _ = root.control.measure(avail, cell);
    root.control.needs_render = false;
    a.control.needs_render = false;
    b.control.needs_render = false;

    b.control.invalidate(.visual);
    try testing.expect(b.control.needs_render); // the dirtied node itself
    try testing.expect(root.control.needs_render); // bubbled to the ancestor spine
    try testing.expect(!a.control.needs_render); // clean sibling NOT marked
}

// Pins the exact partially-cleared-spine shape that panicked/dropped repaints on the FIRST click of
// any win32 app (Opus review finding, 2026-08-19): `win32.zig`'s `realize()` only creates a
// `WidgetEntry` — and so only ever clears `needs_render` — for a control with a non-null
// native widget. A layout-only panel (StackPanel: no native mapping) is never realized, so its
// `needs_render` is never cleared by the backend and stays at the field default (`true`) forever,
// while a realized ancestor further up the SAME spine (GroupBox: has a native `.group` mapping) DOES
// get cleared by `present()`. `grandparent` below stands in for that realized-and-cleared GroupBox,
// `root` for the never-cleared StackPanel sitting directly under it, `a` for the realized RadioButton
// leaf whose click fires the invalidate. The OLD short-circuit ("stop at the first already-dirty
// ancestor, trust the rest of the spine above it") stopped at `root` (read dirty) and left
// `grandparent` wrongly clean — exactly the violation `needs_render(x) ⇒ needs_render(parent(x))`
// forbids, and (with the invariant debug-asserted) the exact panic. The fix walks unconditionally, so
// `grandparent` MUST end up dirty too.
test "invalidate(.visual) walks past an already-dirty ancestor to reach a clean one further up (the GroupBox/StackPanel/RadioButton shape)" {
    var a = Probe.init(3);
    var root = Box.init(&.{&a.control});
    var grandparent = Box.init(&.{&root.control});
    const avail = Size{ .w = 100, .h = 100 };

    _ = grandparent.control.measure(avail, cell); // wires root.parent = grandparent, a.parent = root
    grandparent.control.needs_render = false; // GroupBox: realized, cleared by a prior present()
    root.control.needs_render = true; // StackPanel: layout-only, never cleared — "looks" already dirty
    a.control.needs_render = false; // RadioButton: realized, cleared by the prior present()

    a.control.invalidate(.visual);
    try testing.expect(a.control.needs_render); // the dirtied node itself
    try testing.expect(root.control.needs_render); // unchanged (was already true)
    // The walk does NOT stop at root just because it read dirty — it must still reach and dirty the
    // clean grandparent above it, or a whole-subtree consumer (win32.zig's `subtreeNeedsRender`/`sync`)
    // never repaints GroupBox and the click silently drops a frame (or, with the invariant asserted,
    // panics).
    try testing.expect(grandparent.control.needs_render);
}

// The `.measure` twin of the shape above (Finding 1b): the OLD break condition checked
// `par.needs_measure`, a flag `win32.zig` never clears anywhere — so under the win32 backend
// `needs_measure` reads `true` forever (the field default, never falsified), meaning the old
// short-circuit broke at the FIRST parent on every single `.measure` invalidate and never reached a
// grandparent, dropping `needs_render` propagation past one level. Reproduces that exact state
// (`root.needs_measure` already true, as it always is under win32) and asserts the walk still reaches
// and dirties a clean grandparent.
test "invalidate(.measure) walks past an already measure-dirty ancestor to reach a clean one further up" {
    var a = Probe.init(3);
    var root = Box.init(&.{&a.control});
    var grandparent = Box.init(&.{&root.control});
    const avail = Size{ .w = 100, .h = 100 };

    _ = grandparent.control.measure(avail, cell); // wires root.parent = grandparent, a.parent = root
    clearMeasure(&grandparent.control); // clean the whole spine, mirroring a completed layout pass
    root.control.needs_measure = true; // simulate win32's reality: never cleared, "looks" dirty forever
    root.control.needs_render = false;
    grandparent.control.needs_render = false;

    a.control.invalidate(.measure);
    try testing.expect(a.control.needs_measure);
    try testing.expect(root.control.needs_measure); // unchanged (was already true)
    // Must still reach the clean grandparent — not stop at root just because it read measure-dirty.
    try testing.expect(grandparent.control.needs_measure);
    try testing.expect(grandparent.control.needs_render);
}

test "Control.keystroke" {
    const S = struct {
        var seen: ?Keystroke = null;
        fn typed(_: *Control, ks: Keystroke) bool {
            seen = ks;
            return true;
        }
    };
    const controls = @import("../controls/controls.zig");
    var tb = controls.TextBlock.init("x");
    const c = &tb.control;
    try std.testing.expect(!c.takesKeys());
    try std.testing.expect(!c.keystroke(Keystroke.key(.arrow_down)));
    c.on_keystroke = S.typed;
    try std.testing.expect(c.takesKeys());
    try std.testing.expect(c.keystroke(Keystroke.char(0xF003)));
    try std.testing.expectEqual(@as(?Keystroke, Keystroke.char(0xF003)), S.seen);
}

test "incremental measure: an in-place metric change is re-measured only once the host bumps `generation` (01M970B8H)" {
    var a = Probe.init(3);
    var root = Box.init(&.{&a.control});
    var pm = @import("theme.zig").PixelMetrics{};
    var ctx: LayoutContext = .{ .textWidthFn = cell.textWidthFn, .line_height = 8, .pixel = &pm };
    _ = root.control.measure(.{ .w = 10, .h = 10 }, ctx);
    clearMeasure(&root.control);
    try testing.expectEqual(@as(usize, 1), a.calls);

    // The host rewrites the metrics behind the same pointer: nothing the memo can see changed.
    pm.control_pad = 9;
    _ = root.control.measure(.{ .w = 10, .h = 10 }, ctx);
    try testing.expectEqual(@as(usize, 1), a.calls);

    // The host announces the change: every node re-measures.
    ctx.generation += 1;
    _ = root.control.measure(.{ .w = 10, .h = 10 }, ctx);
    try testing.expectEqual(@as(usize, 2), a.calls);
}

test "Cap is a distinct type (not a bare integer) and PUBLIC is one of it" {
    try testing.expect(@TypeOf(PUBLIC) == Cap);
    try testing.expect(@typeInfo(Cap) == .@"enum");
    try testing.expectEqual(@as(u16, 0), @backingInt(PUBLIC));
}
