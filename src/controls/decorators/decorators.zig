//! decorators — single-child wrappers (sub-barrel). Grows here: ScrollViewer, Viewbox, Padding, …

pub const Border = @import("border.zig").Border;

test {
    _ = @import("border.zig");
}
