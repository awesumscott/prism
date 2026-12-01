//! Positive probe (build step `probe-image-bind`): the right-sized buffer compiles.
const prism = @import("prism");

export fn probe() void {
    var img = prism.Image.init("fb");
    var fb: [320 * 240]u32 = undefined;
    img.bindPixels(320, 240, &fb);
}
