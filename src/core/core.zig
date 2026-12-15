//! core — the substrate every control builds on (sub-barrel). Geometry, the cell `Surface`, the
//! Measure/Arrange/render `Control` protocol (with the cap-shaped semantic face), and `FixedBuf`. No
//! control depends on another; controls depend on this. See Enix's `semantic-ui.md`.

const geometry = @import("geometry.zig");
pub const Size = geometry.Size;
pub const Rect = geometry.Rect;
pub const Thickness = geometry.Thickness;
pub const Alignment = geometry.Alignment;

const cell = @import("cell.zig");
pub const Color = cell.Color;
pub const Cell = cell.Cell;
pub const MAX_CLUSTER_BYTES = cell.MAX_CLUSTER_BYTES;

pub const Surface = @import("surface.zig").Surface;
pub const Style = @import("style.zig").Style;

const time = @import("time.zig");
pub const Instant = time.Instant;
pub const Duration = time.Duration;
pub const Tick = time.Tick;

pub const theme = @import("theme.zig");
pub const Theme = theme.Theme;
pub const Palette = theme.Palette;
pub const ColorToken = theme.ColorToken;
pub const Density = theme.Density;
pub const Scheme = theme.Scheme;
pub const SystemColors = theme.SystemColors;
pub const Elevation = theme.Elevation;
pub const Bevel = theme.Bevel;
pub const PixelMetrics = theme.PixelMetrics;
pub const BevelDepth = theme.BevelDepth;
pub const TabDisplayInset = theme.TabDisplayInset;
pub const CalendarMin = theme.CalendarMin;
pub const DateTimeMin = theme.DateTimeMin;
/// The built-in default theme (the ruled black/green hacker identity); `Surface.theme` defaults to it.
pub const default_theme = &theme.default;
/// Chrome geometry — the authoritative pixel dimensions of a compositor title bar (bar_h + glyph pad).
pub const ChromeGeometry = theme.ChromeGeometry;
pub const default_chrome_geometry = theme.default_chrome_geometry;
// The chrome bar LAYOUT calculators — the convergence point: where the ✕/tab/title regions are,
// computed once from ChromeGeometry and shared by user/lib/theme.zig's renderers + the compositor.
pub const BarLayout = theme.BarLayout;
pub const barLayout = theme.barLayout;
pub const TabBox = theme.TabBox;
pub const TabStripLayout = theme.TabStripLayout;
pub const tabStripLayout = theme.tabStripLayout;
pub const chrome_glyph_inset = theme.chrome_glyph_inset;

const control = @import("control.zig");
pub const Role = control.Role;
pub const Keystroke = control.Keystroke;
pub const PreeditCursor = control.PreeditCursor;
pub const Chord = @import("../input/key.zig").Chord;
pub const isTextScalar = @import("../input/key.zig").isTextScalar;
pub const State = control.State;
pub const TreeState = control.TreeState;
pub const Verb = control.Verb;
pub const VerbSet = control.VerbSet;
pub const Cap = control.Cap;
pub const PUBLIC = control.PUBLIC;
pub const ID_MAX = control.ID_MAX; // max automation-id bytes (Control.id — the act-wire address)
pub const Action = control.Action;
pub const SemanticValue = control.SemanticValue;
pub const SemanticCaret = control.SemanticCaret;
pub const TypedStyle = control.TypedStyle;
pub const formatTyped = control.formatTyped;
pub const CapSet = control.CapSet;
pub const Invalidation = control.Invalidation;
pub const Control = control.Control;
pub const ContentView = control.ContentView;
pub const RowCue = control.RowCue;
pub const ContextRequest = control.ContextRequest;
pub const shownRect = control.shownRect;
pub const shownRectOf = control.shownRectOf;
pub const noopArrange = control.noopArrange;
pub const noopChildren = control.noopChildren;
pub const noopMeasure = control.noopMeasure;
pub const downcast = control.downcast;
pub const noopRender = control.noopRender;
pub const semantic_stub_vtable = control.semantic_stub_vtable;
pub const WidgetKind = control.WidgetKind;
pub const NativeWidget = control.NativeWidget;
pub const Sash = control.Sash;
pub const TreeNodeDesc = control.TreeNodeDesc;
pub const ColumnDesc = control.ColumnDesc;

pub const FixedBuf = @import("buf.zig").FixedBuf;
pub const SliceBuf = @import("buf.zig").SliceBuf;
pub const decimalPadded = @import("buf.zig").decimalPadded;
pub const DEC_MAX = @import("buf.zig").DEC_MAX;

/// Library-wide glyph policy (Unicode vs ASCII fallback); see `glyphs.zig`.
pub const glyphs = @import("glyphs.zig");

/// The host's OS clipboard as a service (`setText`, with an explicit `.unsupported`); see `clipboard.zig`.
pub const clipboard = @import("clipboard.zig");

/// Per-projection layout metrics, threaded through `measure`; see `layout.zig`.
pub const layout = @import("layout.zig");
pub const LayoutContext = layout.LayoutContext;

test {
    _ = @import("mnemonic.zig");
    _ = @import("surface.zig");
    _ = geometry;
    _ = time;
    _ = @import("control.zig");
    _ = @import("buf.zig");
    _ = @import("theme.zig");
    _ = @import("style.zig");
    _ = glyphs;
    _ = clipboard;
    _ = layout;
}
