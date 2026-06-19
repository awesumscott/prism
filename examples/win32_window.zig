//! Example (Windows only): the win32 native-widget projection. Build a prism `Control` tree — a
//! `StackPanel` (layout-only: no widget, just positions its children) holding a `TextBlock`, a `Button`,
//! and a `Checkbox` — then `present` it into a native window: each leaf control becomes a real USER32
//! widget (STATIC / BUTTON / auto-checkbox), laid out by the prism tree. Commands aren't wired to the
//! tree yet (the native checkbox still self-toggles); that's a later slice.
//! Build/run on Windows: `zig build run-win32_window` (cross-compile: `zig build -Dtarget=…-windows-gnu`).

const prism = @import("prism");
const win32 = @import("prism_win32");

pub fn main() !void {
    var title = prism.TextBlock.init("prism · native widgets");
    var caption = prism.TextBlock.init("A STATIC label, a BUTTON, and an auto-checkbox below:");
    var btn = prism.Button.init("Click me", &.{});
    var cb = prism.Checkbox.init("Enable the thing", true);
    var stack = prism.StackPanel.init(&.{ &title.control, &caption.control, &btn.control, &cb.control });

    var w = try win32.Window.open("the enix annex · prism — win32 native widgets", 540, 320);
    try w.present(&stack.control);
    w.pumpUntilClosed();
}
