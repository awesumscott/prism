//! reactivity — explicit-deps signals (sub-barrel). Grows here: computed signals, effects, observable
//! collections.

pub const Signal = @import("signal.zig").Signal;

test {
    _ = @import("signal.zig");
}
