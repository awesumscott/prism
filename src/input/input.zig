//! input — focus + routed input (sub-barrel). Grows here: mouse hit-testing, keyboard maps, gestures.

pub const FocusRing = @import("focus.zig").FocusRing;

// Physical key edges: the vocabulary and the pairing table that gives every consumed down its up.
pub const Key = @import("key.zig").Key;
pub const Mods = @import("key.zig").Mods;
pub const KeyAction = @import("key.zig").KeyAction;
pub const KeyEdge = @import("key.zig").KeyEdge;
pub const KeyEdges = @import("key_edges.zig").KeyEdges;
pub const HostEdgeHook = @import("key_edges.zig").HostEdgeHook;

// Pointer hit-testing + routing (mouse → semantic action). Pure functions over the arranged tree.
const hit_test = @import("hit_test.zig");
pub const hitTest = hit_test.hitTest; // topmost control under (x,y), or null
pub const pointerDown = hit_test.pointerDown; // hit-test + cap-checked .invoke route
pub const pointerMove = hit_test.pointerMove; // hit-test + hover transition (returns new hovered)

test {
    _ = @import("focus.zig");
    _ = @import("key.zig");
    _ = @import("key_edges.zig");
    _ = hit_test;
}
