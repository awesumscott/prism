//! reactivity — explicit-deps signals (sub-barrel). Grows here: computed signals, effects, observable
//! collections.

pub const Signal = @import("signal.zig").Signal;
pub const bindOptional = @import("signal.zig").bindOptional;
pub const tryBindOptional = @import("signal.zig").tryBindOptional;
pub const unbindOptional = @import("signal.zig").unbindOptional;
pub const Bound = @import("signal.zig").Bound;
pub const Computed = @import("computed.zig").Computed;
pub const subscribeComputed = @import("computed.zig").subscribeComputed;
pub const unsubscribeComputed = @import("computed.zig").unsubscribeComputed;
pub const TwoWay = @import("two_way.zig").TwoWay;

test {
    _ = @import("subscriber_list.zig");
    _ = @import("nop_control.zig");
    _ = @import("signal.zig");
    _ = @import("computed.zig");
    _ = @import("two_way.zig");
}
