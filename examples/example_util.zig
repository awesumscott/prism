//! Helpers the examples share by relative import (`build.zig` lets an example `@import` a sibling file).

const std = @import("std");
const prism = @import("prism");

/// Prints a surface's plain dump to stderr (the examples' verifiable output).
pub fn dump(s: *const prism.Surface) void {
    var buf: [256]u8 = undefined;
    const stderr = std.debug.lockStderr(&buf);
    defer std.debug.unlockStderr();
    const w = &stderr.file_writer.interface;
    s.dumpPlain(w) catch return;
    w.flush() catch return;
}

/// Fills a `w` x `h` 0RGB buffer with a moving plasma, a function of frame time alone.
pub fn plasma(pixels: []u32, w: u32, h: u32, now: prism.Instant) void {
    const t: u32 = @truncate(now.since(prism.Instant.fromMicros(0)).ms() / 16);
    var y: u32 = 0;
    while (y < h) : (y += 1) {
        var x: u32 = 0;
        while (x < w) : (x += 1) {
            const r: u32 = (x +% t) & 0xFF;
            const g: u32 = (y +% t *% 2) & 0xFF;
            const b: u32 = ((x ^ y) +% t *% 3) & 0xFF;
            pixels[y * w + x] = (r << 16) | (g << 8) | b;
        }
    }
}
