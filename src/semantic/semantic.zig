//! semantic — the capability-shaped projection (sub-barrel): walk the tree per cap-set, drive it by
//! verb, and the text sink.

const projection = @import("projection.zig");
pub const semanticView = projection.semanticView;
pub const ViewCtx = projection.ViewCtx; // the caps+host_focused+overlay context semanticView takes (focus-model.md)
pub const invokeAction = projection.invokeAction;
pub const InvokeError = projection.InvokeError;
pub const Ordinal = projection.Ordinal; // a projection ordinal, distinct from a MirrorKey
pub const MirrorKey = projection.MirrorKey; // a mirror node key (a control's address)
pub const resolveProjected = projection.resolveProjected;
pub const resolveById = projection.resolveById; // automation id → *Control (the act-wire address)
pub const resolveByKey = projection.resolveByKey; // mirror key (a control's address) → *Control, under caps

pub const SemanticText = @import("text_sink.zig").SemanticText;

const wire_sink = @import("wire_sink.zig");
pub const SemanticWire = wire_sink.SemanticWire;
pub const SemEvent = wire_sink.Event;
pub const SemEventKind = wire_sink.EventKind;
pub const SemWireReader = wire_sink.Reader;
pub const MAX_EVENTS = wire_sink.MAX_EVENTS; // max events (nodes) per wire projection
pub const MAX_VERBS = wire_sink.MAX_VERBS; // max attenuated verbs per wire node (bounds the verb_buf)
pub const streamIdsUnique = wire_sink.streamIdsUnique; // consumer-side duplicate-id reject (fail-closed)
pub const streamWellFormed = wire_sink.streamWellFormed; // consumer-side structural validity (decodes whole + nests)

pub const SemanticMirror = @import("mirror_sink.zig").SemanticMirror;
pub const mirror_sink = @import("mirror_sink.zig"); // the mirror stream's Reader and constants

pub const node_table = @import("node_table.zig"); // the platform-free snapshot sink and its diff (UI Automation, design U1)
pub const SemanticNodeTable = node_table.SemanticNodeTable;

const a11y = @import("a11y_reader.zig");
pub const A11yReader = a11y.A11yReader;
pub const A11yEntry = a11y.Entry;

test {
    _ = projection;
    _ = @import("text_sink.zig");
    _ = wire_sink;
    _ = a11y;
    _ = mirror_sink;
    _ = node_table;
}
