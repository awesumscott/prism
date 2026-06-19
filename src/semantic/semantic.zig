//! semantic — the capability-shaped projection (sub-barrel): walk the tree per cap-set, drive it by
//! verb, and the text sink. Grows here: an automation/AT bridge, a structured-wire encoder.

const projection = @import("projection.zig");
pub const semanticView = projection.semanticView;
pub const invokeAction = projection.invokeAction;
pub const InvokeError = projection.InvokeError;

pub const SemanticText = @import("text_sink.zig").SemanticText;

test {
    _ = projection;
    _ = @import("text_sink.zig");
}
