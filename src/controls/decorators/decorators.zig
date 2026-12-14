//! decorators — single-child wrappers (sub-barrel): Border, Themed. (ScrollViewer, Card and GroupBox are leaves of `controls/`.)

const std = @import("std");

pub const Border = @import("border.zig").Border;
pub const Themed = @import("themed.zig").Themed;

test {
    std.testing.refAllDecls(@This()); // every exported decl, so a file the list below forgets still runs its tests
    _ = @import("border.zig");
    _ = @import("themed.zig");
}
