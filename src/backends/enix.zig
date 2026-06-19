//! Enix backend — the seam, NOT a terminal (so it's not in `terminal.zig`'s dispatcher). On Enix a
//! prism program presents one of two ways, both needing Enix syscalls / the display server that don't
//! exist yet (the DM4 adoption arc):
//!   (a) display-server client — hand the cell `Surface` (or the cap-shaped semantic tree) to the
//!       compositor over IPC;
//!   (b) VGA text-mode console — write the cells straight to text-mode video memory; or
//!   (c) pixel framebuffer console (GOP/VESA) — rasterize the cells with a bitmap font.
//!
//! The reusable, host-tested CORES of (b) and (c) already exist — `prism.presentVgaText`
//! (`render/vga_text.zig`, `Surface` → CP437 char+attribute words) and `prism.framebuffer.present`
//! (`render/framebuffer.zig`, `Surface` → linear pixels via a bitmap font). The Enix-specific part is
//! only mapping the hardware and copying — a few lines that can't be exercised off-Enix:
//!
//!     // (b) VGA text-mode: pair the glyph tier with the console, then each frame:
//!     prism.glyphs.force(.cp437);
//!     const vram: []u16 = @as([*]u16, @ptrFromInt(0xB8000))[0 .. 80 * 25]; // Enix maps this
//!     prism.presentVgaText(&surface, vram);
//!
//!     // (c) pixel framebuffer: point it at the mapped GOP/VESA framebuffer + a console font:
//!     const fb = prism.framebuffer.Framebuffer{ .pixels = mapped, .width = w, .height = h, .pitch = w };
//!     prism.framebuffer.present(&surface, fb, console_font, &prism.framebuffer.default_palette);
//!
//! This file stays a thin marker re-exporting the cores until those syscalls land.

const prism = @import("prism");

/// VGA text-mode present core (Surface → CP437 char+attribute words).
pub const presentVgaText = prism.presentVgaText;
/// Pixel-framebuffer present core (Surface → linear pixels via a bitmap font).
pub const framebuffer = prism.framebuffer;
