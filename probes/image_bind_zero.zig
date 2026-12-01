//! Compile-fail probe (build step `probe-image-bind`, which EXPECTS this to fail): a zero extent.
const prism = @import("prism");

export fn probe() void {
    var img = prism.Image.init("fb");
    var buf: [0]u32 = undefined;
    img.bindPixels(0, 240, &buf);
}
