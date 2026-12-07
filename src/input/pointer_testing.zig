//! Test-only fixtures for `pointer.zig`'s router tests: referenced from `test` blocks only, so nothing here is
//! compiled into a non-test build.

const core = @import("../core/core.zig");
const pointer = @import("pointer.zig");

const Control = core.Control;
const CapSet = core.CapSet;
const PointerEvent = pointer.PointerEvent;
const WheelEvent = pointer.WheelEvent;
const Phase = pointer.Phase;

/// A control that records the pointer events it is handed, for the tests of this router and of the hosts
/// that compose it. It stacks its children vertically (each at its own wanted height, inset on both
/// sides) and shows them displaced by `scroll` (a `content_view`), so one type is a leaf, a container and
/// a scroller. `want` sizes it (0 = fill), `take_down` is whether a `down` takes capture, `room` how many
/// wheel notches it can still move.
pub const Recorder = struct {
    control: Control,
    kids: []const *Control = &.{},
    want: core.Size = .{},
    inset: u16 = 0,
    scroll: i32 = 0,
    take_down: bool = true,
    room: u32 = 0,
    step: i32 = 0,
    wheel_calls: u32 = 0,
    log: [48]PointerEvent = undefined,
    n: usize = 0,

    const vt = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn, .content_view = viewFn };

    pub fn init() Recorder {
        return .{ .control = .{ .vtable = &vt, .on_pointer_event = onPointer, .on_wheel = onWheel } };
    }

    fn of(c: *const Control) *const Recorder {
        return @fieldParentPtr("control", @constCast(c));
    }

    fn measureFn(c: *Control, avail: core.Size, ctx: core.LayoutContext) core.Size {
        const self: *Recorder = @fieldParentPtr("control", c);
        for (self.kids) |k| _ = k.measure(avail, ctx);
        return .{ .w = if (self.want.w == 0) avail.w else @min(self.want.w, avail.w), .h = if (self.want.h == 0) avail.h else @min(self.want.h, avail.h) };
    }

    fn arrangeFn(c: *Control, r: core.Rect) void {
        const self: *Recorder = @fieldParentPtr("control", c);
        var y = r.y;
        for (self.kids) |k| {
            const h = k.desired.h;
            k.arrange(.{ .x = r.x +| self.inset, .y = y, .w = r.w -| 2 *| self.inset, .h = h });
            y +|= h;
        }
    }

    fn renderFn(_: *const Control, _: *core.Surface) void {}

    fn childrenFn(c: *Control) []const *Control {
        return of(c).kids;
    }

    fn viewFn(c: *const Control) core.ContentView {
        return .{ .dx = 0, .dy = -of(c).scroll, .clip = c.rect };
    }

    pub fn onPointer(c: *Control, ev: PointerEvent, _: CapSet) bool {
        const self: *Recorder = @fieldParentPtr("control", c);
        if (self.n < self.log.len) {
            self.log[self.n] = ev;
            self.n += 1;
        }
        return ev.phase == .down and self.take_down;
    }

    fn onWheel(c: *Control, _: WheelEvent) bool {
        const self: *Recorder = @fieldParentPtr("control", c);
        self.wheel_calls += 1;
        if (self.room == 0) return false;
        self.room -= 1;
        self.scroll += self.step;
        c.invalidate(.visual);
        return true;
    }

    pub fn count(self: *const Recorder, phase: Phase) usize {
        var k: usize = 0;
        for (self.log[0..self.n]) |e| {
            if (e.phase == phase) k += 1;
        }
        return k;
    }

    /// The first event of `phase` at or after index `from`.
    pub fn find(self: *const Recorder, phase: Phase, from: usize) ?usize {
        var i = from;
        while (i < self.n) : (i += 1) if (self.log[i].phase == phase) return i;
        return null;
    }
};
