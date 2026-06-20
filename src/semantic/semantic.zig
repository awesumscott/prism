//! semantic — the capability-shaped projection (sub-barrel): walk the tree per cap-set, drive it by
//! verb, and the text sink. Grows here: an automation/AT bridge, a structured-wire encoder.

const projection = @import("projection.zig");
pub const semanticView = projection.semanticView;
pub const invokeAction = projection.invokeAction;
pub const InvokeError = projection.InvokeError;

pub const SemanticText = @import("text_sink.zig").SemanticText;

const wire_sink = @import("wire_sink.zig");
pub const SemanticWire = wire_sink.SemanticWire;
pub const SemEvent = wire_sink.Event;
pub const SemEventKind = wire_sink.EventKind;
pub const SemWireReader = wire_sink.Reader;

pub const A11yReader = @import("a11y_reader.zig").A11yReader;

test {
    _ = projection;
    _ = @import("text_sink.zig");
    _ = wire_sink;
    _ = @import("a11y_reader.zig");
}
