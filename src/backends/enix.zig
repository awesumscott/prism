//! Enix backend — the seam, NOT a terminal (so it's not in `terminal.zig`'s dispatcher). On Enix a
//! prism program presents one of two ways, both needing Enix syscalls / the display server that don't
//! exist yet (the DM4 adoption arc):
//!   (a) display-server client — hand the cell `Surface` (or the cap-shaped semantic tree) to the
//!       compositor over IPC;
//!   (b) VGA text-mode console — write the cells straight to text-mode video memory.
//!
//! The reusable, host-tested CORE of (b) already exists: `prism.presentVgaText` (see
//! `render/vga_text.zig`) encodes a `Surface` into CP437 char+attribute words. The Enix-specific part is
//! only mapping video memory and copying — a few lines that can't be exercised off-Enix:
//!
//!     // pair the glyph tier with the console once, at startup:
//!     prism.glyphs.force(.cp437);
//!     // then each frame, after the scheduler renders into `surface`:
//!     const vram: []u16 = @as([*]u16, @ptrFromInt(0xB8000))[0 .. 80 * 25]; // Enix maps this
//!     prism.presentVgaText(&surface, vram);
//!
//! This file stays a thin marker re-exporting the core until those syscalls land.

const prism = @import("prism");

/// The VGA text-mode present core a future Enix console backend writes to video memory.
pub const presentVgaText = prism.presentVgaText;
