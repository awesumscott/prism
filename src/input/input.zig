//! input — focus + routed input (sub-barrel).

pub const FocusRing = @import("focus.zig").FocusRing;

// Physical key edges: the vocabulary and the pairing table that gives every consumed down its up.
pub const Key = @import("key.zig").Key;
pub const Mods = @import("key.zig").Mods;
pub const knownMask = @import("key.zig").knownMask;
pub const Keystroke = @import("key.zig").Keystroke;
pub const Chord = @import("key.zig").Chord;
pub const isTextScalar = @import("key.zig").isTextScalar;
pub const KeyAction = @import("key.zig").KeyAction;
pub const KeyEdge = @import("key.zig").KeyEdge;
pub const KeyEdges = @import("key_edges.zig").KeyEdges;
pub const HostEdgeHook = @import("key_edges.zig").HostEdgeHook;

// The access-key router.
pub const mnemonic = @import("mnemonic.zig");

// Pointer events to a control: vocabulary, the wheel's unit-keeping remainder, and the router with
// capture and the same pairing contract as key edges.
const pointer = @import("pointer.zig");
pub const PointerRouter = pointer.PointerRouter;
pub const PointerInput = pointer.PointerInput;
pub const PointerEvent = pointer.PointerEvent;
pub const PointerPhase = pointer.Phase;
pub const PointerResult = pointer.Result;
pub const PointerScene = pointer.Scene;
pub const PointerSample = pointer.Sample;
pub const WheelSample = pointer.WheelSample;
pub const WheelEvent = pointer.WheelEvent;
pub const WheelUnit = pointer.WheelUnit;
pub const WheelScale = pointer.WheelScale;
pub const WheelAccum = pointer.WheelAccum;
pub const PointerKind = pointer.Kind;
pub const PointerFlags = pointer.Flags;
pub const pointer_coord_limit = pointer.coord_limit;
pub const MouseButton = pointer.Button;
pub const MouseButtons = pointer.Buttons;

// Pointer hit-testing + routing (mouse → semantic action). Pure functions over the arranged tree.
const hit_test = @import("hit_test.zig");
pub const hitTest = hit_test.hitTest; // topmost control under (x,y), or null
pub const pointerDown = hit_test.pointerDown; // hit-test + cap-checked .invoke route
pub const pointerMove = hit_test.pointerMove; // hit-test + hover transition (returns new hovered)

test {
    _ = @import("focus.zig");
    _ = @import("mnemonic.zig");
    _ = @import("key.zig");
    _ = @import("key_edges.zig");
    _ = pointer;
    _ = hit_test;
}
