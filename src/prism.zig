//! prism — a capability-shaped UI tree (one tree, three projections: cell/pixel render + a semantic
//! face). See `docs/design/semantic-ui.md` for the design. The platform-free, host-tested library: the
//! Measure/Arrange layout protocol + a cell `Surface`, the controls (`TextBlock`/`StackPanel`/`Grid`/
//! `Border`/`Button`), reactivity (`Signal` + explicit-deps binding + invalidation), the dirty-flag
//! `Scheduler`, the minimal ANSI-diff compositor, the capability-shaped semantic projection +
//! `invokeAction`, and grapheme-cluster + display-width text via the `unicode` seam. The POSIX-coupled
//! interactive loop lives in `term.zig`.
//!
//! THIS is the BARREL: each piece lives in its own file (so the library can grow control-by-control);
//! this root re-exports the flat public API. Dependencies point inward — controls import `core.zig`
//! (and a sibling or two), never this barrel back.

// ── core substrate (geometry, Cell/Surface, the Control protocol + semantic face, drawText) ─────────
const core = @import("core.zig");
pub const Size = core.Size;
pub const Rect = core.Rect;
pub const Color = core.Color;
pub const Cell = core.Cell;
pub const MAX_CLUSTER_BYTES = core.MAX_CLUSTER_BYTES;
pub const Surface = core.Surface;
pub const Role = core.Role;
pub const State = core.State;
pub const Verb = core.Verb;
pub const Cap = core.Cap;
pub const PUBLIC = core.PUBLIC;
pub const Action = core.Action;
pub const CapSet = core.CapSet;
pub const Invalidation = core.Invalidation;
pub const Control = core.Control;
pub const drawText = core.drawText;

// ── reactivity ──────────────────────────────────────────────────────────────────────────────────
pub const Signal = @import("signal.zig").Signal;

// ── controls ────────────────────────────────────────────────────────────────────────────────────
pub const TextBlock = @import("text_block.zig").TextBlock;
pub const StackPanel = @import("stack_panel.zig").StackPanel;
const grid = @import("grid.zig");
pub const Grid = grid.Grid;
pub const Track = grid.Track;
pub const GridPos = grid.GridPos;
pub const MAX_GRID_TRACKS = grid.MAX_GRID_TRACKS;
pub const Border = @import("border.zig").Border;
pub const Button = @import("button.zig").Button;

// ── focus / scheduling / compositing ────────────────────────────────────────────────────────────
pub const FocusRing = @import("focus.zig").FocusRing;
pub const Scheduler = @import("scheduler.zig").Scheduler;
const compositor = @import("compositor.zig");
pub const AnsiBuf = compositor.AnsiBuf;
pub const diffToAnsi = compositor.diffToAnsi;

// ── the capability-shaped semantic projection ─────────────────────────────────────────────────────
const semantic = @import("semantic.zig");
pub const semanticView = semantic.semanticView;
pub const SemanticText = semantic.SemanticText;
pub const invokeAction = semantic.invokeAction;
pub const InvokeError = semantic.InvokeError;

// ── the Unicode width/segmentation seam ─────────────────────────────────────────────────────────
pub const unicode = @import("unicode.zig");

// Pull every module's tests into `zig build test` (each control's tests live beside its code).
test {
    _ = core;
    _ = @import("signal.zig");
    _ = @import("text_block.zig");
    _ = @import("stack_panel.zig");
    _ = grid;
    _ = @import("border.zig");
    _ = @import("button.zig");
    _ = @import("focus.zig");
    _ = @import("scheduler.zig");
    _ = compositor;
    _ = semantic;
    _ = unicode;
}
