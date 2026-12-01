//! Compile-fail probe (build step `probe-image-bind`, which EXPECTS this to fail): a 100-word buffer
//! is not a 320x240 source.
const prism = @import("prism");

export fn probe() void {
    var img = prism.Image.init("fb");
    var small: [100]u32 = undefined;
    img.bindPixels(320, 240, &small);
}
