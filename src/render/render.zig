//! render — turning the tree/surface into output (sub-barrel): `drawText` paints into a Surface;
//! the compositor presents one as a minimal ANSI delta. Grows here: damage tracking, more backends'
//! present paths.

pub const drawText = @import("draw.zig").drawText;
pub const tintSpan = @import("draw.zig").tintSpan;

const compositor = @import("compositor.zig");
pub const AnsiBuf = compositor.AnsiBuf;
pub const diffToAnsi = compositor.diffToAnsi;
pub const DiffCursor = compositor.DiffCursor;
pub const diffChunk = compositor.diffChunk;
pub const diffPresent = compositor.diffPresent;

// VGA text-mode present (for a bare-metal / Enix console), the sibling of the ANSI compositor.
pub const presentVgaText = @import("vga_text.zig").presentVgaText;

// Cell → pixel framebuffer present (bitmap font) — the cheap Enix graphical-console path.
pub const framebuffer = @import("framebuffer.zig");

// Pixel-native surface + CellAdapter — controls draw directly into a pixel buffer (full fidelity).
pub const pixel_surface = @import("pixel_surface.zig");

// Glyph-atlas font backend — pre-baked variable-advance bitmap sheet plugging into FontMetrics.
pub const glyph_atlas = @import("glyph_atlas.zig");

// The stepped pixel host core every pixel presenter drives (the C ABI's host-embed seam, a browser, a window).
const pixel_session = @import("pixel_session.zig");
pub const PixelSession = pixel_session.PixelSession;

// The overlay/z-layer primitive: composite a control subtree ABOVE the main tree, hit-tested first.
const overlay = @import("overlay.zig");
pub const OverlayLayer = overlay.OverlayLayer;
pub const OverlayEntry = overlay.Entry;
pub const MAX_OVERLAYS = overlay.MAX_OVERLAYS;
pub const routeLoopKey = overlay.routeLoopKey;
pub const keyboardContextRequest = overlay.keyboardContextRequest;
pub const LoopKey = overlay.LoopKey;
pub const HostKeyHook = overlay.HostKeyHook;
pub const LoopKeys = overlay.LoopKeys;

// TrueType (.ttf) runtime rasterizer: parse a real font + rasterize glyphs to grayscale coverage; bridges
// down to the fixed-cell `framebuffer.BitmapFont` for the existing pixel-present path (prism.ttf.*).
pub const ttf = @import("ttf.zig");

// The embedded default proportional font (Lato, OFL 1.1) + a size-keyed glyph-atlas cache — the drop-in
// asset half of the TTF convergence: turns `prism.ttf` into a `GlyphAtlas` the pixel path draws through.
pub const font = @import("font.zig");

test {
    _ = @import("draw.zig");
    _ = compositor;
    _ = @import("vga_text.zig");
    _ = framebuffer;
    _ = pixel_surface;
    _ = overlay;
    _ = pixel_session;
    _ = glyph_atlas;
    _ = ttf;
    _ = font;
}
