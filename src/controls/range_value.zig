//! `RangeValue` — the value model Slider, NumericUpDown and ProgressBar share: a bounded `f32` that
//! is either the control's own (`b.local`) or read through a bound `Signal(f32)` (`b.sig`).
//!
//! **Validity**: `init` / `setRange` refuse a range that is not `min <= max` or whose `min`, `max` or
//! `step` is not finite (`error.InvalidRange`), so `std.math.clamp`'s `min <= max` assertion can never
//! be reached from a caller's (or the C ABI's) numbers.
//!
//! **Clamp at read**: `get` clamps whatever is stored or bound to `[min, max]` (NaN reads as `min`,
//! +-inf as the nearer bound), so a signal written out of range from outside never reaches a reader,
//! a cast or a painter. An external `sig.set` does not run `on_change` (only `set` / `adjust` do).
//!
//! `on_change` stays on each control (its public field, and what the C ABI's callback export points
//! at); `setNotify` takes it so the invalidate-and-notify tail exists once.

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const reactivity = @import("../reactivity/reactivity.zig");
const Signal = reactivity.Signal;
const Bound = reactivity.Bound;
const Keystroke = core.Keystroke;

/// The `f32` change callback every range control carries.
pub const OnChange = ?*const fn (*Control, value: f32, ctx: ?*anyopaque) void;

pub const RangeValue = struct {
    min: f32,
    max: f32,
    step: f32,
    b: Bound(f32),

    pub const Error = error{InvalidRange};

    /// `min <= max`, all of `min`, `max`, `step` finite. `value` is clamped (NaN becomes `min`).
    pub fn init(min: f32, max: f32, step: f32, value: f32) Error!RangeValue {
        try validate(min, max, step);
        var rv: RangeValue = .{ .min = min, .max = max, .step = step, .b = Bound(f32).init(min) };
        rv.b.local = rv.clamp(value);
        return rv;
    }

    fn validate(min: f32, max: f32, step: f32) Error!void {
        if (!(min <= max)) return error.InvalidRange; // also NaN
        if (!std.math.isFinite(min) or !std.math.isFinite(max) or !std.math.isFinite(step)) return error.InvalidRange;
    }

    /// `v` inside `[min, max]`; NaN reads as `min`.
    pub fn clamp(self: *const RangeValue, v: f32) f32 {
        if (std.math.isNan(v)) return self.min;
        return std.math.clamp(v, self.min, self.max);
    }

    /// The effective value, always inside `[min, max]`.
    pub fn get(self: *const RangeValue) f32 {
        return self.clamp(self.b.get(null));
    }

    /// `get` as a fraction of the range in `[0, 1]` (0 for a zero-width range).
    pub fn normalized(self: *const RangeValue) f32 {
        const range = self.max - self.min;
        if (!(range > 0) or !std.math.isFinite(range)) return 0;
        const n = (self.get() - self.min) / range;
        return if (std.math.isFinite(n)) std.math.clamp(n, 0.0, 1.0) else 0;
    }

    /// Store `v` clamped (locally and, when bound, through the signal). Returns the new value when it
    /// differs from the one `get` returned before, else null.
    pub fn set(self: *RangeValue, v: f32) ?f32 {
        const old = self.get();
        const nv = self.clamp(v);
        self.b.set(nv);
        return if (nv != old) nv else null;
    }

    /// `set`, then on a real change invalidate `c` visually and run `on_change`.
    pub fn setNotify(self: *RangeValue, c: *Control, on_change: OnChange, v: f32) void {
        const nv = self.set(v) orelse return;
        c.invalidate(.visual);
        if (on_change) |h| h(c, nv, c.ctx);
    }

    /// `setNotify` of the value `delta` away from the current one (NaN `delta` is a no-op).
    pub fn adjust(self: *RangeValue, c: *Control, on_change: OnChange, delta: f32) void {
        if (std.math.isNan(delta)) return;
        self.setNotify(c, on_change, self.get() + delta);
    }

    /// The shared keyboard arm table of Slider and NumericUpDown: Left/Down = -step, Right/Up = +step,
    /// Home = min, End = max, PgUp/PgDn = +-10 steps (any modifiers). Setting the value is what
    /// `set_value` does, so a control that offers it needs its cap held in `caps` (`Control.verbHeld`,
    /// the same gate as a pointer press); without it nothing changes, and the key is still consumed (as a
    /// denied Button press is), so a denied arrow does not move focus. Text and every other chord are not
    /// consumed.
    pub fn stepKey(self: *RangeValue, c: *Control, on_change: OnChange, caps: core.CapSet, ks: Keystroke) bool {
        const key = switch (ks) {
            .text => return false,
            .chord => |ch| ch.key,
        };
        switch (key) {
            .arrow_left, .arrow_down, .arrow_right, .arrow_up, .home, .end, .page_up, .page_down => {},
            else => return false,
        }
        if (!c.verbHeld(.set_value, caps)) return true; // offered, cap denied: swallowed, no change
        switch (key) {
            .arrow_left, .arrow_down => self.adjust(c, on_change, -self.step),
            .arrow_right, .arrow_up => self.adjust(c, on_change, self.step),
            .page_up => self.adjust(c, on_change, 10 * self.step),
            .page_down => self.adjust(c, on_change, -10 * self.step),
            .home => self.setNotify(c, on_change, self.min),
            .end => self.setNotify(c, on_change, self.max),
            else => unreachable,
        }
        return true;
    }

    /// Replace the range (validated like `init`); the stored value is clamped into it. Nothing fires.
    pub fn setRange(self: *RangeValue, min: f32, max: f32) Error!void {
        try validate(min, max, self.step);
        self.min = min;
        self.max = max;
        self.b.local = self.clamp(self.b.local);
    }

    pub fn bind(self: *RangeValue, c: *Control, sig: *Signal(f32)) error{TooManySubscribers}!void {
        return self.b.bind(c, sig, .visual);
    }

    pub fn unbind(self: *RangeValue, c: *Control) void {
        self.b.unbind(c);
        self.b.local = self.clamp(self.b.local);
    }
};

/// `v` as an `i32` for a backend that holds an integer (win32's updown): NaN is 0, out-of-range
/// values saturate, the rest round to nearest.
pub fn toI32Saturating(v: f32) i32 {
    if (std.math.isNan(v)) return 0;
    const lo: f32 = @floatFromInt(std.math.minInt(i32));
    const hi: f32 = 2147483648.0; // 2^31, one past maxInt(i32), exactly representable
    const r = @round(v);
    if (r <= lo) return std.math.minInt(i32);
    if (r >= hi) return std.math.maxInt(i32);
    return @intFromFloat(r);
}

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "RangeValue.init refuses an inverted, NaN or infinite range" {
    try testing.expectError(error.InvalidRange, RangeValue.init(10, 0, 1, 5));
    try testing.expectError(error.InvalidRange, RangeValue.init(std.math.nan(f32), 1, 1, 0));
    try testing.expectError(error.InvalidRange, RangeValue.init(0, std.math.nan(f32), 1, 0));
    try testing.expectError(error.InvalidRange, RangeValue.init(0, std.math.inf(f32), 1, 0));
    try testing.expectError(error.InvalidRange, RangeValue.init(-std.math.inf(f32), 1, 1, 0));
    try testing.expectError(error.InvalidRange, RangeValue.init(0, 1, std.math.nan(f32), 0));
    try testing.expectError(error.InvalidRange, RangeValue.init(0, 1, std.math.inf(f32), 0));
    _ = try RangeValue.init(3, 3, 1, 3); // a zero-width range is fine
}

test "RangeValue: a bound signal written NaN / -1 / 1e20 / inf reads clamped" {
    var rv = try RangeValue.init(0, 10, 1, 5);
    var c = Control{ .vtable = &nop_vt };
    var sig = Signal(f32).init(5);
    try rv.bind(&c, &sig);
    sig.set(std.math.nan(f32));
    try testing.expectEqual(@as(f32, 0), rv.get());
    sig.set(-1);
    try testing.expectEqual(@as(f32, 0), rv.get());
    sig.set(1e20);
    try testing.expectEqual(@as(f32, 10), rv.get());
    sig.set(-std.math.inf(f32));
    try testing.expectEqual(@as(f32, 0), rv.get());
    sig.set(std.math.inf(f32));
    try testing.expectEqual(@as(f32, 10), rv.get());
    try testing.expectEqual(@as(f32, 1), rv.normalized());
    rv.unbind(&c); // the unbound value is the clamped one
    try testing.expectEqual(@as(f32, 10), rv.get());
}

test "RangeValue: set clamps, reports a change once, and writes through the signal" {
    var rv = try RangeValue.init(0, 10, 1, 5);
    var c = Control{ .vtable = &nop_vt };
    var sig = Signal(f32).init(5);
    try rv.bind(&c, &sig);
    try testing.expectEqual(@as(?f32, 8), rv.set(8));
    try testing.expectEqual(@as(f32, 8), sig.get());
    try testing.expectEqual(@as(?f32, null), rv.set(8));
    try testing.expectEqual(@as(?f32, 10), rv.set(99));
    try testing.expectEqual(@as(?f32, 0), rv.set(std.math.nan(f32)));
}

test "RangeValue: adjust and setNotify run on_change once per real change" {
    const S = struct {
        var n: u32 = 0;
        var last: f32 = -1;
        fn cb(_: *Control, v: f32, _: ?*anyopaque) void {
            n += 1;
            last = v;
        }
    };
    S.n = 0;
    var rv = try RangeValue.init(0, 10, 2, 5);
    var c = Control{ .vtable = &nop_vt };
    rv.adjust(&c, S.cb, 2);
    try testing.expectEqual(@as(f32, 7), S.last);
    rv.adjust(&c, S.cb, 100);
    rv.adjust(&c, S.cb, 100); // already at max: silent
    try testing.expectEqual(@as(u32, 2), S.n);
    rv.adjust(&c, S.cb, std.math.nan(f32));
    try testing.expectEqual(@as(u32, 2), S.n);
}

test "RangeValue.setRange validates and re-clamps the stored value" {
    var rv = try RangeValue.init(0, 10, 1, 8);
    try testing.expectError(error.InvalidRange, rv.setRange(5, 1));
    try testing.expectEqual(@as(f32, 10), rv.max); // untouched by the refusal
    try rv.setRange(0, 4);
    try testing.expectEqual(@as(f32, 4), rv.get());
}

test "toI32Saturating: NaN is 0; out-of-range saturates; the rest rounds" {
    try testing.expectEqual(@as(i32, 0), toI32Saturating(std.math.nan(f32)));
    try testing.expectEqual(@as(i32, std.math.maxInt(i32)), toI32Saturating(1e20));
    try testing.expectEqual(@as(i32, std.math.maxInt(i32)), toI32Saturating(std.math.inf(f32)));
    try testing.expectEqual(@as(i32, std.math.minInt(i32)), toI32Saturating(-1e20));
    try testing.expectEqual(@as(i32, 3), toI32Saturating(2.6));
    try testing.expectEqual(@as(i32, -3), toI32Saturating(-2.6));
}

const nop_vt = Control.VTable{
    .measure = nopMeasure,
    .arrange = core.noopArrange,
    .render = nopRender,
    .children = core.noopChildren,
};
fn nopMeasure(_: *Control, _: core.Size, _: core.LayoutContext) core.Size {
    return .{};
}
fn nopRender(_: *const Control, _: *core.Surface) void {}
