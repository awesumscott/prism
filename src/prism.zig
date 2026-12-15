//! prism — a capability-shaped UI tree in Zig (one tree, three projections: cell/pixel render + a
//! semantic face). See Enix's `semantic-ui.md` for the design.
//!
//! THIS is the root BARREL: it re-exports the flat public API. The library is organized by subsystem,
//! one directory each (so it grows control-by-control without this file churning); dependencies point
//! inward — every subsystem imports `core/`, never this barrel back. Source map:
//!
//!   core/         geometry · Cell/Surface · Theme · the Control protocol + semantic face · time · FixedBuf
//!   reactivity/   Signal(T) — explicit-deps reactivity
//!   text/         grapheme segmentation + display width (the unicode seam)
//!   render/       paint (drawText) + present (the minimal ANSI diff) + the pixel projection (PixelSurface, PixelSession, fonts)
//!   controls/     the widgets — leaves here, panels/ (layout), decorators/ (single-child wrappers)
//!   input/        FocusRing, keystrokes, hit-testing and the pointer router
//!   scheduling/   the dirty-flag frame scheduler + the animation clock
//!   semantic/     semanticView · invokeAction · the text/wire/mirror sinks
//!   gallery/      the GalleryScene: every control on one tree, authored once
//!   backends/     the hosts — terminal, Enix, Win32, desktop (wgz), web (separate modules; demos live in examples/)
//!   cabi/         the C ABI (a separate library module, not part of this barrel)

// ── the no-prism-linked canary (Enix one-off-verb.md §"Making it testable, not merely asserted") ──
// Every build that creates this module supplies a `prism_canary` options module; only Enix's
// `-Dassert_no_prism` build arms it. Armed, analysing THIS root at all is a compile error — so a clean
// build of a claimed-headless program proves prism never entered its import graph (Zig's lazy
// analysis would have reached this block had any import path led here). Checked by
// scripts/no-prism-canary.sh in both directions: the headless program builds clean, a prism-linking
// one trips this line.
comptime {
    if (@import("prism_canary").assert_no_prism) @compileLog("prism root was analyzed");
}

// ── core substrate ────────────────────────────────────────────────────────────────────────────────
const core = @import("core/core.zig");
pub const Size = core.Size;
pub const Rect = core.Rect;
// ── layout polish (spacing / margins / alignment) — added slice 6 ─────────────────────────────────
pub const PreeditCursor = core.PreeditCursor; // a byte range into an IME composition
pub const Thickness = core.Thickness; // per-side margin in abstract layout units
pub const Alignment = core.Alignment; // cross-axis alignment enum for StackPanel children
pub const Color = core.Color;
pub const Cell = core.Cell;
pub const MAX_CLUSTER_BYTES = core.MAX_CLUSTER_BYTES;
pub const Surface = core.Surface;
pub const Style = core.Style; // per-control appearance override (`Control.style`); no cascade into content
pub const Instant = core.Instant; // opaque monotonic frame time (microseconds, unspecified origin); `fromMicros` is the one mint
pub const Duration = core.Duration; // `Instant.since` result; `us()`/`ms()`
pub const Tick = core.Tick; // what a host hands `on_tick`: `{ now: Instant }`
pub const Role = core.Role;
pub const State = core.State;
pub const Verb = core.Verb;
pub const VerbSet = core.VerbSet; // the verbs a viewer's caps leave a node, as the projection hands them to a sink
pub const Cap = core.Cap;
pub const PUBLIC = core.PUBLIC;
pub const Action = core.Action;
pub const CapSet = core.CapSet;
pub const ID_MAX = core.ID_MAX; // max automation-id bytes (Control.id — the act-wire address)
pub const Invalidation = core.Invalidation;
pub const Control = core.Control;
pub const ContextRequest = core.ContextRequest; // what `Control.on_context_request` receives: a root-space point, its source and the pointer's hit
pub const ContentView = core.ContentView; // `VTable.content_view`: where a control shows its children (scroll offset + clip)
pub const shownRect = core.shownRect; // where a control is SHOWN on the surface (null when scrolled/clipped out)
pub const shownRectOf = core.shownRectOf; // the same for a rect in the control's own space (a caret)
pub const WidgetKind = core.WidgetKind; // native-widget projection: the neutral widget kind…
pub const Sash = core.Sash; // a split container's draggable strip (`VTable.sash`)
pub const NativeWidget = core.NativeWidget; // …and its descriptor (caption + toggle state)
pub const TreeNodeDesc = core.TreeNodeDesc; // a `.tree` descriptor's flattened depth-tagged node
pub const ColumnDesc = core.ColumnDesc; // a `.table` descriptor's column (title + width)
pub const FixedBuf = core.FixedBuf;
pub const clipboard = core.clipboard; // the host's OS clipboard service: `prism.clipboard.setText(utf8)` -> ok / unsupported / failed
pub const glyphs = core.glyphs; // library-wide glyph-tier policy (e.g. prism.glyphs.force(.ascii7))
pub const layout = core.layout; // per-projection layout metrics (prism.layout.cell is the default)
pub const LayoutContext = core.LayoutContext;
pub const PixelMetrics = core.PixelMetrics; // native-widget pixel dimensions (bevel, pad, focus ring)
pub const BevelDepth = core.BevelDepth; // PixelMetrics.bevel_depth: .solid | .gradient
pub const DateTimeMin = core.DateTimeMin; // a native date / time picker's measured size (PixelMetrics.date_picker_min / time_picker_min)
pub const CalendarMin = core.CalendarMin; // a native month calendar's measured minimum size (PixelMetrics.calendar_min)
pub const TabDisplayInset = core.TabDisplayInset; // a native tab control's measured display-rect inset (PixelMetrics.tab_display_inset)

// ── theming (APPEND-ONLY block; the orchestrator may union-merge this file) ──────────────────────
pub const Theme = core.Theme; // appearance contract: semantic role/token → rendering tokens
pub const Palette = core.Palette; // the eight colour tokens a `Themed` scope replaces
pub const ColorToken = core.ColorToken; // the narrow color-token vocabulary (focus→accent, danger, border…)
pub const Density = core.Density; // pad/gap defaults a theme sets (minimal by default)
pub const Scheme = core.Scheme; // light | dark: what a host reports beside its colours
pub const SystemColors = core.SystemColors; // the host's own colours (`theme.system`'s `sys_*` roles resolve to them)
pub const default_theme = core.default_theme; // the ruled black/green hacker identity; Surface.theme's default
pub const ChromeGeometry = core.ChromeGeometry; // shared compositor bar geometry (bar_h + glyph pad)
pub const default_chrome_geometry = core.default_chrome_geometry; // bar_h=20, pad=2
// Chrome bar LAYOUT — the convergence: the ✕/tab/title regions computed once from ChromeGeometry,
// consumed by user/lib/theme.zig's renderBar/renderTabs (the compositor's SSD chrome) so the geometry
// decisions live in prism, not in raw cell-count math (the second consumer of the geometry contract).
pub const BarLayout = core.BarLayout; // single-window bar regions (close button + title origin)
pub const barLayout = core.barLayout; // (ChromeGeometry, width) → BarLayout
pub const TabBox = core.TabBox; // one tab's box within the strip
pub const TabStripLayout = core.TabStripLayout; // tab-strip regions (equal-width tabs + close button)
pub const tabStripLayout = core.tabStripLayout; // (ChromeGeometry, width, ntabs) → TabStripLayout
pub const chrome_glyph_inset = core.chrome_glyph_inset; // the ✕-glyph box inset inside the close button
/// The theme preset namespace: `prism.theme.default`, `.light`, `.high_contrast`, `.classic`, and the
/// `presetByName` resolver. A convenience re-export so backends that reference theme presets (e.g.
/// `win32.zig` owner-draw tests) don't need a separate import of the internal theme module.
pub const theme = @import("core/theme.zig");

// ── reactivity ──────────────────────────────────────────────────────────────────────────────────
pub const Signal = @import("reactivity/reactivity.zig").Signal;
pub const Bound = @import("reactivity/reactivity.zig").Bound;
pub const Computed = @import("reactivity/reactivity.zig").Computed;
pub const tryBindOptional = @import("reactivity/reactivity.zig").tryBindOptional;
pub const subscribeComputed = @import("reactivity/reactivity.zig").subscribeComputed;
pub const unsubscribeComputed = @import("reactivity/reactivity.zig").unsubscribeComputed;
pub const TwoWay = @import("reactivity/reactivity.zig").TwoWay;

// ── text: the unicode width/segmentation seam + CP437 encoding (for a VGA-text backend) ────────────
pub const unicode = @import("text/unicode.zig");
pub const wrap = @import("text/wrap.zig"); // `wrap.forEachLine`: the width-bounded line breaker a scrollable body can reuse
pub const cp437 = @import("text/cp437.zig");

// ── render (paint + present) ──────────────────────────────────────────────────────────────────────
const render = @import("render/render.zig");
pub const drawText = render.drawText;
pub const AnsiBuf = render.AnsiBuf;
pub const diffToAnsi = render.diffToAnsi;
pub const DiffCursor = render.DiffCursor;
pub const diffChunk = render.diffChunk;
pub const diffPresent = render.diffPresent;
pub const presentVgaText = render.presentVgaText; // VGA text-mode present (Enix / bare-metal console)
pub const enix_term = @import("backends/enix_term.zig"); // Enix in-place diff-present TUI driver (I/O-injected, platform-free) + arrow decoder
pub const framebuffer = render.framebuffer; // cell → pixel framebuffer present (prism.framebuffer.present)
pub const pixel_surface = render.pixel_surface; // pixel-native surface + CellAdapter + FontMetrics hook
pub const ttf = render.ttf; // TrueType runtime rasterizer (prism.ttf.TtfFont / .rasterizeGlyph)
pub const glyph_atlas = render.glyph_atlas; // per-codepoint glyph atlas: GlyphAtlas / fromTtf / drawTextPixelAtlas
pub const font = render.font; // embedded default proportional font (Lato, OFL 1.1) + AtlasCache (prism.font.defaultAtlas)
// The overlay/z-layer primitive: float a control subtree ABOVE the main tree, hit-tested first (popups, tooltips).
pub const PixelSession = render.PixelSession; // the stepped pixel host core: buffer, gate, both looks, the pointer gesture
pub const OverlayLayer = render.OverlayLayer;
pub const OverlayEntry = render.OverlayEntry; // { control: *Control, rect: Rect } — one floating entry
pub const MAX_SUBS = @import("reactivity/subscriber_list.zig").MAX_SUBS; // binds per signal / computed (the C ABI's PRISM_MAX_SUBS)
pub const MAX_OVERLAYS = render.MAX_OVERLAYS; // the fixed overlay-stack depth cap
pub const routeLoopKey = render.routeLoopKey; // the one run-loop key-routing rule (overlay owner → app hook → focus ring)
pub const keyboardContextRequest = render.keyboardContextRequest; // `Keystroke.isContextRequest` declined by the ring: the focused control's keyboard ContextRequest
pub const LoopKey = render.LoopKey;
pub const HostKeyHook = render.HostKeyHook;
pub const Keystroke = core.Keystroke; // the translated key stream's unit: `.text` (a scalar, never a command) or `.chord` (a key with its modifiers)
pub const Chord = core.Chord;
pub const isTextScalar = core.isTextScalar;

// ── controls (leaves + panels/ + decorators/) ─────────────────────────────────────────────────────
const controls = @import("controls/controls.zig");
pub const TextBlock = controls.TextBlock;
pub const Button = controls.Button;
pub const Checkbox = controls.Checkbox;
pub const List = controls.List;
pub const Copy = controls.Copy; // `List.copy` / `TableView.copy` / `TreeView.copy`: selection, off, or a custom writer
pub const OnCopied = controls.OnCopied;
// ── new controls (append-only; orchestrator may union-merge) ──────────────────────────────────────
pub const TextInput = controls.TextInput;
pub const TextInputTyped = controls.TextInputTyped;
pub const ProgressBar = controls.ProgressBar;
pub const RadioButton = controls.RadioButton;
pub const ComboBox = controls.ComboBox;
pub const Slider = controls.Slider;
pub const toI32Saturating = controls.toI32Saturating;
pub const ScrollBar = controls.ScrollBar;
pub const ScrollBarOrientation = controls.ScrollBarOrientation; // vertical / horizontal axis enum
pub const StackPanel = controls.StackPanel;
pub const Orientation = controls.Orientation;
pub const ChildAttrs = controls.ChildAttrs; // per-child spacing/alignment attrs for StackPanel
pub const Grid = controls.Grid;
pub const Track = controls.Track;
pub const GridPos = controls.GridPos;
pub const MAX_GRID_TRACKS = controls.MAX_GRID_TRACKS;
pub const GridChildAttrs = controls.GridChildAttrs; // per-child margin attrs for Grid
pub const Border = controls.Border;
pub const Themed = controls.Themed; // explicit theme scope for a subtree (replaces the whole theme under it)
// container controls: a titled frame, a tabbed page container, and a clipping scroll viewport
pub const Mount = controls.Mount; // stable one-child mount point — swap a subtree behind a captured pointer
pub const GroupBox = controls.GroupBox;
pub const TabControl = controls.TabControl;
pub const TabPage = controls.TabPage; // a TabControl page: { title, *Control }
pub const ScrollViewer = controls.ScrollViewer;
// data controls: a hierarchical tree, a columned data grid (composite — custom render, no native widget)
pub const TreeView = controls.TreeView;
pub const TreeNode = controls.TreeNode; // a TreeView node: { label, children, expanded }
pub const TableView = controls.TableView;
pub const Column = controls.Column; // a TableView column: { title, width }
pub const CellButton = controls.CellButton; // a TableView control/button column's per-row cell
pub const DisplayRow = controls.DisplayRow; // a TableView row position in display (sorted) order
pub const DataRow = controls.DataRow; // a TableView row index into the caller's `rows`
// ── new panels (append-only; orchestrator may union-merge) ───────────────────────────────────────
pub const Canvas = controls.Canvas;
pub const CanvasPos = controls.CanvasPos; // absolute (x,y) position for a Canvas child
pub const CanvasChildAttrs = controls.CanvasChildAttrs;
pub const DockPanel = controls.DockPanel;
pub const Dock = controls.Dock; // edge enum for DockPanel children (left/top/right/bottom)
pub const DockChildAttrs = controls.DockChildAttrs;
pub const WrapPanel = controls.WrapPanel;
pub const WrapChildAttrs = controls.WrapChildAttrs;
pub const UniformGrid = controls.UniformGrid;
pub const UniformGridChildAttrs = controls.UniformGridChildAttrs;
pub const TileBox = controls.TileBox; // the WM tiling tree's mutable N-ary proportional container
pub const TileOrientation = controls.TileOrientation; // TileBox axis (distinct from StackPanel Orientation)
pub const MAX_TILE_PEERS = controls.MAX_TILE_PEERS;

// ── long-tail controls (append-only; orchestrator may union-merge) ────────────────────────────────
pub const Separator = controls.Separator;
pub const NumericUpDown = controls.NumericUpDown;
pub const Image = controls.Image;
pub const Expander = controls.Expander;
pub const ToolBar = controls.ToolBar;
pub const MAX_TB_BUTTONS = controls.MAX_TB_BUTTONS; // the most buttons a ToolBar carries (a native toolbar realizes the same number)
pub const Rebar = controls.Rebar; // rebar container band hosting toolbars (→ win32 ReBarWindow32)
pub const MAX_REBAR_BANDS = controls.MAX_REBAR_BANDS; // the most toolbars a Rebar hosts as bands
pub const StatusBar = controls.StatusBar; // bottom-docked text-pane strip (→ win32 msctls_statusbar32)
// Modal-message + menu neutral MODELS (transient interaction / command structures, not retained controls).
pub const message_box = controls.message_box; // prism.message_box.Request / .Result / .messageBox-via-backend
pub const mnemonic = @import("core/mnemonic.zig"); // prism.mnemonic.display / .toNative / .Mnemonic
pub const menu = controls.menu; // prism.menu.MenuItem / .parseMnemonic
pub const SplitView = controls.SplitView; // two-pane layout with a draggable 1-cell divider
pub const SplitViewOrientation = controls.SplitViewOrientation; // .horizontal (side-by-side) / .vertical (stacked)
pub const Breadcrumb = controls.Breadcrumb;
pub const BreadcrumbSegment = controls.BreadcrumbSegment; // { label, action } — one step in the trail
pub const Pagination = controls.Pagination;
pub const Stepper = controls.Stepper;
// ── composite cell controls (append-only; orchestrator may union-merge) ───────────────────────────
pub const Accordion = controls.Accordion;
pub const AccordionSection = controls.AccordionSection; // a titled expandable section (title + *Control)
pub const AccordionMaxSections = controls.AccordionMaxSections; // comptime cap (16 sections)
pub const Card = controls.Card; // bordered container with optional title row + single child
pub const Badge = controls.Badge; // inline accent-colored count/status pill
pub const Tag = controls.Tag; // labeled chip with optional close affordance
pub const Avatar = controls.Avatar; // 1–2 char initials in an inverted accent-colored cell
pub const TextArea = controls.TextArea; // multi-line editor (native: WidgetKind.textarea; log stance via follow_tail/read_only)
pub const TextAreaTyped = controls.TextAreaTyped; // parameterised by byte capacity
pub const PropertyGrid = controls.PropertyGrid; // 2-column name/value read-only display grid
pub const PropertyRow = controls.PropertyRow; // a PropertyGrid row: { name, value: []const u8 }
pub const Spinner = controls.Spinner; // busy/activity indicator — caller drives tick()
// ── date/time/color composite cell controls (append-only) ────────────────────────────────────────
pub const Calendar = controls.Calendar; // month grid: year/month → 7-col week grid + day selection
pub const weekdayOf1st = controls.weekdayOf1st; // pure weekday of the 1st (Sakamoto)
pub const daysInMonth = controls.daysInMonth; // days in a given month (leap-aware)
pub const CAL_MIN_W = controls.CAL_MIN_W; // minimum calendar width (20 cols)
pub const CAL_ROWS = controls.CAL_ROWS; // calendar row count (8: 1 header + 6 week rows + 1 spare)
pub const DatePicker = controls.DatePicker; // YYYY-MM-DD field + embedded Calendar
pub const DATE_PICKER_H = controls.DATE_PICKER_H; // DatePicker total height (1 + CAL_ROWS)
pub const TimePicker = controls.TimePicker; // HH:MM spinner pair (24h, wraparound)
pub const TIME_PICKER_W = controls.TIME_PICKER_W; // minimum TimePicker width (8 cols)
pub const ColorPicker = controls.ColorPicker; // ANSI 8-color palette swatch grid
pub const COLOR_PICKER_W = controls.COLOR_PICKER_W; // total ColorPicker width (24 cols)
pub const COLOR_PICKER_H = controls.COLOR_PICKER_H; // total ColorPicker height (2 rows)
pub const PALETTE = controls.PALETTE; // the 8 named ANSI colors shown by ColorPicker
// ── overlay-layer controls (popups/flyouts/tooltips — float ABOVE the main tree via OverlayLayer) ─────
pub const Tooltip = controls.Tooltip; // hover-triggered transient bordered label (rectFor anchors it)
pub const Popup = controls.Popup; // generic anchored transient container wrapping one *Control child
pub const ContextMenu = controls.ContextMenu; // right-click popup over menu.MenuItem; cap-checked activate
pub const ContextMenuItem = controls.ContextMenuItem; // a ContextMenu entry: { menu_item, cap, sub_items }
pub const ctxAttenuateChildCap = controls.context_menu.attenuateChildCap; // submenu cap membrane: child vs parent
pub const ctxCapSubset = controls.context_menu.capSubset; // child ⊆ parent in the opaque cap lattice
pub const CTX_MAX_SUB_ITEMS = controls.context_menu.MAX_SUB_ITEMS; // cap on a branch's submenu children (a native
// backend wrapping the legacy `menu_item.children` path into cap-carrying `Item`s needs this scratch bound)
pub const CompletionPopup = controls.CompletionPopup; // floating candidate-list popup (Tab→overlay, Enter accepts)
pub const COMPLETION_POPUP_MAX_VISIBLE = controls.COMPLETION_POPUP_MAX_VISIBLE; // default visible-row cap (8)
pub const ModalState = controls.message_box.ModalState; // cell-backend non-terminal modal state machine
// ── styled-run inline text (append-only) ─────────────────────────────────────────────────────────
pub const RichText = controls.RichText; // inline styled-run text: each Run has its own fg/bg
pub const RichTextRun = controls.RichTextRun; // a single styled span: { text, fg, bg }
// ── terminal/REPL controls (append-only) ─────────────────────────────────────────────────────────
pub const Console = controls.Console; // scrollback ring + input line — the shared core for terminal/REPL panes
pub const ConsoleTyped = controls.ConsoleTyped; // parameterised by (max_lines, line_cap, input_cap)
pub const ConsoleConfig = controls.ConsoleConfig; // capacity documentation stub
pub const Repl = controls.Repl; // Console + command history + completion hook (suffix + popup seams)
pub const ReplTyped = controls.ReplTyped; // parameterised by (max_lines, line_cap, input_cap, hist_cap, hist_line_cap)

// ── embedded remote-projection control + its consumer core (Enix's semantic-embed.md S1) ──────────────────
pub const RemotePane = controls.RemotePane; // a Control that renders a remote window's reconstructed projection, clipped to its rect
pub const remote_pane = controls.remote_pane; // the prism-pure reconstruct→render core: ReconNode/reconstruct/renderInto/renderToSurface (semview's substrate)
pub const WindowLeaf = controls.WindowLeaf; // the opaque-pixel tiling leaf: carries a window handle + incarnation, receives an arranged rect the compositor blits into (Enix's tiling-as-prism.md)

// ── scenes: reusable, projection-agnostic multi-control compositions (views.md) ───────────────
// A whole gallery/app tree authored once, host-tested here, rendered by any backend (Enix DualMode,
// win32 native, headless cell). Lives under src/ (not examples/) so a user program can reach it through
// the `prism` module — a module can't import above its root's directory, and examples/ is not shipped.
pub const gallery = @import("gallery/gallery.zig"); // the 49-control, 8-page GalleryScene

// ── input / scheduling / semantic ─────────────────────────────────────────────────────────────────
const input = @import("input/input.zig");
const scheduling = @import("scheduling/scheduling.zig");
pub const FocusRing = input.FocusRing;
pub const mnemonic_router = input.mnemonic; // the access-key router: `chordChar`, `route`, `scopeRoot` (the core scanner is `prism.mnemonic`)
pub const Key = input.Key; // a physical key by US-layout legend (the W3C `code` set); ordinals append-only
pub const Mods = input.Mods;
pub const knownMask = input.knownMask; // the named-bit mask of a packed flag struct (`Mods.known_mask`)
pub const KeyAction = input.KeyAction; // down / repeat / up
pub const KeyEdge = input.KeyEdge; // { key, action, mods, synthetic }: `Control.on_key_edge`'s argument
pub const KeyEdges = input.KeyEdges; // the pairing table: every consumed down gets its up
pub const HostEdgeHook = input.HostEdgeHook;
pub const PointerRouter = input.PointerRouter; // hover, press, capture, wheel: one router every host composes
pub const PointerInput = input.PointerInput; // move | down | up | wheel | context | leave | cancel
pub const PointerEvent = input.PointerEvent; // `Control.on_pointer_event`'s argument, relative to the shown origin
pub const PointerPhase = input.PointerPhase;
pub const PointerResult = input.PointerResult; // { hit, hover_changed, consumed, captured }
pub const PointerScene = input.PointerScene;
pub const PointerSample = input.PointerSample;
pub const WheelSample = input.WheelSample;
pub const WheelEvent = input.WheelEvent; // `Control.on_wheel`'s argument; line/page in 120ths, unit kept
pub const WheelUnit = input.WheelUnit;
pub const WheelScale = input.WheelScale;
pub const WheelAccum = input.WheelAccum; // wheel delta to whole consumer units, remainder kept
pub const PointerKind = input.PointerKind; // move | down | up | leave | cancel | context: what a reporting host sends
pub const PointerFlags = input.PointerFlags; // PointerResult as the bits a page / the C ABI answers
pub const pointer_coord_limit = input.pointer_coord_limit;
pub const MouseButton = input.MouseButton;
pub const MouseButtons = input.MouseButtons;
pub const hitTest = input.hitTest; // pointer → topmost control under (x,y), or null
pub const pointerDown = input.pointerDown; // hit-test + cap-checked .invoke route (click)
pub const pointerMove = input.pointerMove; // hit-test + hover transition (returns hovered)
pub const Scheduler = scheduling.Scheduler;
pub const Damage = scheduling.Damage; // the rect a frame's passes found changed (a clipped pixel repaint reads it)
pub const FrameGate = scheduling.FrameGate; // the frame half every run loop shares (publish bounds, fold overlay/force into invalidateAll, dirty passes)
// ── frame clock (animation ticks for hover/press/focus transitions) ────────────────────────────
pub const FrameClock = scheduling.FrameClock; // tick-driven animation clock; quiesces when idle
pub const Transition = scheduling.Transition; // one in-flight affordance transition (t ∈ [0,1])
pub const MAX_TRANSITIONS = scheduling.MAX_TRANSITIONS; // max concurrent transitions (16)
pub const EaseFn = scheduling.EaseFn; // fn(f32) f32 — normalized easing function
pub const easeLinear = scheduling.easeLinear; // identity (useful for tests)
pub const easeOutQuad = scheduling.easeOutQuad; // fast-in / decelerate (hover-in)
pub const easeInOutCubic = scheduling.easeInOutCubic; // symmetric S-curve (focus-ring fade)
const semantic = @import("semantic/semantic.zig");
pub const semanticView = semantic.semanticView;
pub const ViewCtx = semantic.ViewCtx; // caps + host_focused + overlay — semanticView's per-call view context (focus-model.md)
pub const SemanticText = semantic.SemanticText;
pub const SemanticWire = semantic.SemanticWire; // structured-wire encoder sink (M2: cap-gated tree over IPC)
pub const SemEvent = semantic.SemEvent; // one typed projection event (open/tomb/close/layer)
pub const SemEventKind = semantic.SemEventKind;
pub const SemWireReader = semantic.SemWireReader; // decode a serialized event stream (the agent/reader side)
pub const A11yReader = semantic.A11yReader; // AT-style flat transcript consumer (screen-reader / agent overlay)
pub const A11yEntry = semantic.A11yEntry; // one reading-order transcript entry (role + name + state + verbs)
pub const invokeAction = semantic.invokeAction;
pub const InvokeError = semantic.InvokeError;
pub const Ordinal = semantic.Ordinal;
pub const MirrorKey = semantic.MirrorKey;
pub const resolveProjected = semantic.resolveProjected; // ordinal (projection-stable node id) → *Control
pub const resolveById = semantic.resolveById; // automation id → *Control (the act-wire address)
pub const resolveByKey = semantic.resolveByKey; // mirror key (a control's address) → *Control, under caps
pub const SemanticMirror = semantic.SemanticMirror; // allocator-backed unbounded sink: the browser host's accessibility mirror stream
pub const mirror_sink = semantic.mirror_sink; // its stream constants and Reader
pub const SemanticNodeTable = semantic.SemanticNodeTable; // platform-free snapshot of the projection, with `diff` (UI Automation, design U1)
pub const node_table = semantic.node_table; // its `Node`, `Change`, `diff`
pub const streamIdsUnique = semantic.streamIdsUnique; // consumer-side duplicate-id stream reject (fail-closed)
pub const streamWellFormed = semantic.streamWellFormed; // consumer-side structural validity: a stream serialize could have produced (fail-closed)
pub const MAX_EVENTS = semantic.MAX_EVENTS; // max events (nodes) per wire projection (the C ABI's PRISM_SEMANTIC_MAX_EVENTS)
pub const MAX_VERBS = semantic.MAX_VERBS; // max verbs per wire node (bounds the SemanticWire verb_buf)

// Pull every subsystem's tests into `zig build test` (each subsystem's tests live beside its code).
test {
    _ = core;
    _ = @import("reactivity/reactivity.zig");
    _ = @import("text/text.zig");
    _ = render;
    _ = controls;
    _ = @import("input/input.zig");
    _ = @import("scheduling/scheduling.zig");
    _ = semantic;
    _ = gallery; // the GalleryScene host tests
    _ = enix_term; // the decoder + present host tests (they were never run before this line)
}

test "wrap is exported: a consumer breaks a body to a width through prism.wrap.forEachLine" {
    const Count = struct {
        n: usize = 0,
        pub fn line(self: *@This(), _: wrap.Line) bool {
            self.n += 1;
            return true;
        }
    };
    var c: Count = .{};
    wrap.forEachLine(&[_][]const u8{"alpha beta gamma"}, 6, wrap.Columns{}, &c);
    try @import("std").testing.expectEqual(@as(usize, 3), c.n);
}
