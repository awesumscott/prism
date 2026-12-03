//! Frame time. A host hands every tick an opaque monotonic `Instant`; a program subtracts two to get a
//! `Duration`. The origin is unspecified and differs per host (the OS clock, a browser's frame
//! timestamp, a caller-supplied clock), so an `Instant` is only meaningful against another from the same
//! host. Both types are non-exhaustive enums over `u64` microseconds: no arithmetic, no implicit
//! conversion to or from an integer, and `fromMicros` is the one mint.

const std = @import("std");

pub const Duration = enum(u64) {
    _,

    pub fn us(self: Duration) u64 {
        return @backingInt(self);
    }

    pub fn ms(self: Duration) u64 {
        return @backingInt(self) / 1000;
    }
};

pub const Instant = enum(u64) {
    _,

    /// The one mint: a host that owns a clock turns its microsecond count into an `Instant` here.
    pub fn fromMicros(micros: u64) Instant {
        return @fromBackingInt(@intCast(micros));
    }

    /// Time elapsed from `earlier` to `self`, saturating at zero when `earlier` is later.
    pub fn since(self: Instant, earlier: Instant) Duration {
        const a = @backingInt(self);
        const b = @backingInt(earlier);
        return @fromBackingInt(@intCast(if (a > b) a - b else 0));
    }
};

/// What a host passes `on_tick`: the frame's time.
pub const Tick = struct { now: Instant };

test "since: a real difference is the difference" {
    const a = Instant.fromMicros(100);
    const b = Instant.fromMicros(2600);
    try std.testing.expectEqual(@as(u64, 2500), b.since(a).us());
    try std.testing.expectEqual(@as(u64, 2), b.since(a).ms());
}

test "since saturates: an earlier later than self is zero, not a wrapped value" {
    const a = Instant.fromMicros(100);
    const b = Instant.fromMicros(250);
    try std.testing.expectEqual(@as(u64, 0), a.since(b).us());
    try std.testing.expectEqual(@as(u64, 0), a.since(a).us());
}
