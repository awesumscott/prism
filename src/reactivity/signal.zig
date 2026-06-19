//! `Signal(T)` with EXPLICIT bind-time dependencies (the ruled model: deterministic, allocation-light,
//! no auto-tracking magic). A binding registers its sources via `subscribe`; a `set` that actually
//! changes the value invalidates every subscriber at the level the binding chose. Grows here: computed
//! signals, effects, observable collections.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Invalidation = core.Invalidation;

pub fn Signal(comptime T: type) type {
    return struct {
        const Self = @This();
        const MAX_SUBS = 8; // UI signals have a handful of bindings; fixed set ⇒ no allocation.

        value: T,
        subs: [MAX_SUBS]struct { control: *Control, level: Invalidation } = undefined,
        n_subs: usize = 0,

        pub fn init(v: T) Self {
            return .{ .value = v };
        }
        pub fn get(self: *const Self) T {
            return self.value;
        }
        /// Register an explicit dependency: when this signal changes, invalidate `c` at `level`.
        pub fn subscribe(self: *Self, c: *Control, level: Invalidation) void {
            if (self.n_subs < MAX_SUBS) {
                self.subs[self.n_subs] = .{ .control = c, .level = level };
                self.n_subs += 1;
            }
        }
        /// Write a new value; if it actually changed, invalidate every subscriber (a no-op write does
        /// NOT invalidate — the fine-grained "one field → one node" property).
        pub fn set(self: *Self, v: T) void {
            if (eql(self.value, v)) return;
            self.value = v;
            for (self.subs[0..self.n_subs]) |s| s.control.invalidate(s.level);
        }

        fn eql(a: T, b: T) bool {
            return switch (@typeInfo(T)) {
                // slices ([]const u8 etc.): compare contents so a same-text rebuild doesn't invalidate
                .pointer => |p| if (p.size == .slice) std.mem.eql(p.child, a, b) else a == b,
                else => std.meta.eql(a, b),
            };
        }
    };
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Signal: a real change notifies subscribers; a no-op set is silent; get returns the value" {
    // a bare control to receive invalidations (no concrete control needed to test the Signal itself)
    const Stub = struct {
        fn measure(_: *Control, _: core.Size, _: core.LayoutContext) core.Size {
            return .{};
        }
        fn arrange(_: *Control, _: core.Rect) void {}
        fn render(_: *const Control, _: *core.Surface) void {}
        fn children(_: *const Control) []const *Control {
            return &.{};
        }
        const vt = Control.VTable{ .measure = measure, .arrange = arrange, .render = render, .children = children };
    };
    var c = Control{ .vtable = &Stub.vt };
    var sig = Signal(u32).init(1);
    sig.subscribe(&c, .visual);
    c.needs_render = false;
    sig.set(1); // unchanged ⇒ no invalidation
    try testing.expect(!c.needs_render);
    sig.set(2); // changed ⇒ subscriber invalidated
    try testing.expect(c.needs_render);
    try testing.expectEqual(@as(u32, 2), sig.get());
}
