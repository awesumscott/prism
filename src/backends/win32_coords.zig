//! The native (USER32) projection's coordinate spaces, named in the types (rendering-projections.md §3a).
//!
//! A native run holds three spaces at once, and `prism.Rect` is unit-free by design (the cell
//! projections have one space). So the win32 backend names the space at every boundary where a point or
//! rect crosses between them: a `Point(.host_px)` and a `Point(.island_cell)` are distinct types, and no
//! function here converts host pixels to island cells. Hit-testing the main tree with a cell point, or an
//! island with an undivided pixel point, is a compile error instead of a wrong click.
//!
//! The owner-draw island is the one place a single control holds two spaces: its own `rect` is its slot
//! in the host tree, while its subtree lays out and renders in the island's cell grid. The island layout
//! is scoped: `renderIsland`, `islandTarget` and `settleIsland` lay the subtree out in island cells and
//! put the composite's host-side layout back before they return. So, outside those three calls, a
//! composite's `rect` and `desired` are host pixels and its descendants' rects are island cells.
//!
//! Pure (no externs, no `@compileError` guard), so `build.zig` runs these tests on any host, like
//! `win32_theme.zig`. `win32.zig` owns the Win32 calls and hands this module plain integers.

const std = @import("std");
const prism = @import("prism");
const Control = prism.Control;
const BitmapFont = prism.framebuffer.BitmapFont;

pub const Space = enum {
    /// Client pixels of the HWND a realized tree is laid out in: the main window (`layoutTree`) or a
    /// popup shell (`showEntryShell`). `layoutPx` is its unit. Every control outside an island is here.
    host_px,
    /// Client pixels of one owner-draw island's HWND, origin at its top-left. The HWND is sized to the
    /// composite's host slot.
    island_px,
    /// One owner-draw island's cell grid, origin (0,0): the unit the composite's subtree lays out and
    /// renders in (`prism.layout.cell`, one cell = one island-font glyph).
    island_cell,
};

pub fn Point(comptime space: Space) type {
    return struct {
        pub const coord_space = space;
        x: u16,
        y: u16,
    };
}

pub fn Size(comptime space: Space) type {
    return struct {
        pub const coord_space = space;
        w: u16,
        h: u16,
    };
}

pub fn Rect(comptime space: Space) type {
    return struct {
        pub const coord_space = space;
        raw: prism.Rect,

        pub fn size(self: @This()) Size(space) {
            return .{ .w = self.raw.w, .h = self.raw.h };
        }
    };
}

pub const HostPx = Point(.host_px);
pub const IslandPx = Point(.island_px);
pub const IslandCell = Point(.island_cell);
pub const HostRect = Rect(.host_px);
pub const IslandGrid = Size(.island_cell);

/// Decode a mouse message's `lParam` (winuser.h: LOWORD = x, HIWORD = y, each a signed 16-bit client
/// coordinate) as a point in the receiving HWND's client pixels. A point above or left of the client area
/// (a captured drag) clamps to 0. A mouse message carries pixels, never cells.
pub fn pointFromLParam(comptime space: Space, lparam: isize) Point(space) {
    comptime std.debug.assert(space != .island_cell);
    const x: i16 = @truncate(lparam & 0xFFFF);
    const y: i16 = @truncate((lparam >> 16) & 0xFFFF);
    return .{ .x = @intCast(@max(0, x)), .y = @intCast(@max(0, y)) };
}

/// A client extent (a `GetClientRect` width/height) as a size in `space`, clamped into `u16`.
pub fn sizeFromExtent(comptime space: Space, w: i32, h: i32) Size(space) {
    const max = std.math.maxInt(u16);
    return .{ .w = @intCast(std.math.clamp(w, 0, max)), .h = @intCast(std.math.clamp(h, 0, max)) };
}

/// The island grid a pixel client area holds: whole glyph cells, the partial edge dropped
/// (`framebuffer.cellGridFor`).
pub fn islandGrid(px: Size(.island_px), font: BitmapFont) IslandGrid {
    const g = prism.framebuffer.cellGridFor(px.w, px.h, font);
    return .{ .w = g.cols, .h = g.rows };
}

/// The island cell under an island pixel.
pub fn islandCellFromPx(p: IslandPx, font: BitmapFont) IslandCell {
    return .{ .x = p.x / @max(1, font.cell_w), .y = p.y / @max(1, font.cell_h) };
}

/// A realized composite's slot in its host tree. Outside the scoped island calls below, a composite's
/// `rect` is always this.
pub fn hostSlot(composite: *const Control) HostRect {
    return .{ .raw = composite.rect };
}

/// An island HWND's client size: `realizeOwnerDraw` creates it at its slot and `relayout` moves it there,
/// with no non-client area.
pub fn islandPxSize(slot: HostRect) Size(.island_px) {
    const s = slot.size();
    return .{ .w = s.w, .h = s.h };
}

/// Does `c` project as an owner-draw island? A composite with no native widget (the `realize` rule).
pub fn isIsland(c: *const Control) bool {
    return c.vtable.widget == null and c.vtable.owner_draw;
}

/// The island containing `c`, walking up to and including `root`, or null if `c` is in host space.
fn islandOnPath(root: *const Control, c: *const Control) ?*const Control {
    var n: ?*const Control = c;
    while (n) |k| : (n = k.parent) {
        if (isIsland(k)) return k;
        if (k == root) return null;
    }
    return null;
}

/// Route a click on a host tree's client area, in that tree's own unit. A point inside an island's slot
/// is refused (null): the island's HWND takes its own clicks (`islandTarget`), and its subtree is laid
/// out in island cells, which a host point must never be compared against.
pub fn windowClick(root: *Control, p: HostPx, caps: prism.CapSet) ?*Control {
    const hit = prism.hitTest(root, p.x, p.y) orelse return null;
    if (islandOnPath(root, hit) != null) return null;
    return prism.pointerDown(root, p.x, p.y, caps);
}

/// One island layout scope. `enter` lays the composite's subtree out at (0,0) in island cells, making
/// the composite's `rect` the island bounds; `leave` gives the host its slot and measured size back.
/// Private so no scope outlives the call that opened it.
const Island = struct {
    root: *Control,
    slot: HostRect,
    host_desired: prism.Size,

    fn enter(root: *Control, grid: IslandGrid) Island {
        const self = Island{ .root = root, .slot = hostSlot(root), .host_desired = root.desired };
        _ = root.measure(.{ .w = grid.w, .h = grid.h }, prism.layout.cell);
        root.arrange(.{ .x = 0, .y = 0, .w = grid.w, .h = grid.h });
        return self;
    }

    /// The composite's layout memo stays keyed on the island pass (the cell context, the island bounds),
    /// which no host pass matches, so the next host pass re-measures and re-arranges it in host units.
    fn leave(self: Island) void {
        self.root.rect = self.slot.raw;
        self.root.desired = self.host_desired;
    }
};

/// Render the composite's subtree into `surface` (sized to `grid`) in island cells.
pub fn renderIsland(composite: *Control, grid: IslandGrid, surface: *prism.Surface) void {
    const isl = Island.enter(composite, grid);
    defer isl.leave();
    composite.render(surface);
}

/// The control an island click lands on: the deepest node whose island rect covers `p`, else the
/// composite itself. Lays the island out first, so it never depends on a paint having run since the
/// last host layout pass.
pub fn islandTarget(composite: *Control, grid: IslandGrid, p: IslandCell) *Control {
    const isl = Island.enter(composite, grid);
    defer isl.leave();
    return prism.hitTest(composite, p.x, p.y) orelse composite;
}

/// Put a composite's subtree back in island cells after a host layout pass re-laid it in host pixels,
/// using the grid its slot holds.
pub fn settleIsland(composite: *Control, font: BitmapFont) void {
    Island.enter(composite, islandGrid(islandPxSize(hostSlot(composite)), font)).leave();
}

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const font8 = prism.framebuffer.font8x8;

/// An 8×16 pixel font: the host layout unit of these tests, so host rects are genuinely pixels.
const px_ctx: prism.LayoutContext = .{
    .textWidthFn = struct {
        fn f(_: ?*const anyopaque, s: []const u8) u16 {
            const n = std.unicode.utf8CountCodepoints(s) catch s.len;
            return @as(u16, @intCast(n)) *| 8;
        }
    }.f,
    .line_height = 16,
    .unit_w = 8,
    .unit_h = 16,
};

var last_invoked: ?*Control = null;
var invoke_count: u32 = 0;
fn recordInvoke(c: *Control, _: ?*anyopaque) void {
    last_invoked = c;
    invoke_count += 1;
}
fn resetInvokes() void {
    last_invoked = null;
    invoke_count = 0;
}
const invoke = [_]prism.Action{.{ .verb = .invoke, .handler = recordInvoke }};

/// The lParam a WM_LBUTTONDOWN at client pixel (x, y) carries.
fn lparamAt(x: u16, y: u16) isize {
    return @as(isize, y) << 16 | @as(isize, x);
}

fn layoutHost(root: *Control, w: u16, h: u16) void {
    _ = root.measure(.{ .w = w, .h = h }, px_ctx);
    root.arrange(.{ .x = 0, .y = 0, .w = w, .h = h });
}

fn within(r: prism.Rect, g: IslandGrid) bool {
    return r.w > 0 and r.h > 0 and r.x +| r.w <= g.w and r.y +| r.h <= g.h;
}

/// A host tree with an owner-draw island: a header row, a Card composite holding two buttons, and a
/// host button below it.
const Fixture = struct {
    header: prism.TextBlock,
    x: prism.Button,
    y: prism.Button,
    inner_kids: [2]*Control,
    inner: prism.StackPanel,
    card: prism.Card,
    below: prism.Button,
    root_kids: [3]*Control,
    root: prism.StackPanel,

    fn init(self: *Fixture) void {
        self.header = prism.TextBlock.init("header");
        self.x = prism.Button.init("X", &invoke);
        self.y = prism.Button.init("Y", &invoke);
        self.inner_kids = .{ &self.x.control, &self.y.control };
        self.inner = prism.StackPanel.init(&self.inner_kids);
        self.card = prism.Card.init("", &self.inner.control);
        self.below = prism.Button.init("Below", &invoke);
        self.root_kids = .{ &self.header.control, &self.card.control, &self.below.control };
        self.root = prism.StackPanel.init(&self.root_kids);
        layoutHost(&self.root.control, 320, 200);
    }

    fn grid(self: *const Fixture) IslandGrid {
        return islandGrid(islandPxSize(hostSlot(&self.card.control)), font8);
    }
};

test "windowClick: a main-window click hit-tests host pixels, never pixels divided into cells" {
    var a = prism.Button.init("A", &invoke);
    var b = prism.Button.init("B", &invoke);
    // Pixel positions chosen so px/8 on B lands on A: the spurious invoke the /8 mapping produced.
    const positions = [_]prism.CanvasPos{ .{ .x = 10, .y = 5 }, .{ .x = 80, .y = 40 } };
    var cv = prism.Canvas.init(&.{ &a.control, &b.control });
    cv.positions = &positions;
    layoutHost(&cv.control, 320, 200);
    try testing.expectEqual(prism.Rect{ .x = 80, .y = 40, .w = 40, .h = 16 }, b.control.rect);

    resetInvokes();
    _ = windowClick(&cv.control, pointFromLParam(.host_px, lparamAt(82, 41)), .{});
    try testing.expectEqual(@as(?*Control, &b.control), last_invoked);
    try testing.expectEqual(@as(u32, 1), invoke_count);

    resetInvokes();
    _ = windowClick(&cv.control, pointFromLParam(.host_px, lparamAt(12, 6)), .{});
    try testing.expectEqual(@as(?*Control, &a.control), last_invoked);

    // Bare canvas between the two: nothing fires.
    resetInvokes();
    try testing.expectEqual(@as(?*Control, &cv.control), windowClick(&cv.control, pointFromLParam(.host_px, lparamAt(60, 30)), .{}));
    try testing.expectEqual(@as(u32, 0), invoke_count);
}

test "renderIsland: the paint lays the island out in cells and leaves the composite's host slot intact" {
    var f: Fixture = undefined;
    f.init();
    const slot = f.card.control.rect;
    const desired = f.card.control.desired;
    try testing.expect(slot.y >= 16); // below the header, in host pixels

    const g = f.grid();
    var surface = try prism.Surface.init(testing.allocator, g.w, g.h);
    defer surface.deinit(testing.allocator);
    renderIsland(&f.card.control, g, &surface);

    try testing.expectEqual(slot, f.card.control.rect);
    try testing.expectEqual(desired, f.card.control.desired);
    // The subtree is in island cells: inside the grid, inset one cell by the frame, and rendered there.
    try testing.expect(within(f.x.control.rect, g));
    try testing.expect(within(f.y.control.rect, g));
    try testing.expectEqual(@as(u16, 1), f.x.control.rect.x);
    try testing.expectEqual(@as(u8, '['), surface.at(f.x.control.rect.x, f.x.control.rect.y).bytes[0]);
    try testing.expectEqual(@as(u8, '['), surface.at(f.y.control.rect.x, f.y.control.rect.y).bytes[0]);

    // A host pass after the paint re-derives the same slot.
    layoutHost(&f.root.control, 320, 200);
    try testing.expectEqual(slot, f.card.control.rect);
}

test "windowClick: after an island paint, a host click never lands in the island's cell-space subtree" {
    var f: Fixture = undefined;
    f.init();
    const g = f.grid();
    var surface = try prism.Surface.init(testing.allocator, g.w, g.h);
    defer surface.deinit(testing.allocator);
    renderIsland(&f.card.control, g, &surface);

    // Host pixels 8x the island cells of button X: in the header or the card's slot, never on X.
    const xr = f.x.control.rect;
    resetInvokes();
    _ = windowClick(&f.root.control, .{ .x = xr.x * 8, .y = xr.y * 8 }, .{});
    try testing.expectEqual(@as(u32, 0), invoke_count);
    // Host pixels equal to X's island cells: the header row, not X.
    _ = windowClick(&f.root.control, .{ .x = xr.x, .y = xr.y }, .{});
    try testing.expectEqual(@as(u32, 0), invoke_count);

    // A host button outside the island still takes its click, at its own host pixels.
    const br = f.below.control.rect;
    _ = windowClick(&f.root.control, pointFromLParam(.host_px, lparamAt(br.x + 2, br.y + 2)), .{});
    try testing.expectEqual(@as(?*Control, &f.below.control), last_invoked);
    try testing.expectEqual(@as(u32, 1), invoke_count);
}

test "windowClick: a host click inside an island's slot is refused, whatever the host-space hit" {
    var f: Fixture = undefined;
    f.init();
    // Freshly host-laid-out, so the island's buttons sit at host pixels; the click is on button Y's.
    const yr = f.y.control.rect;
    try testing.expect(yr.y >= f.card.control.rect.y);
    resetInvokes();
    try testing.expectEqual(@as(?*Control, null), windowClick(&f.root.control, .{ .x = yr.x + 2, .y = yr.y + 2 }, .{}));
    try testing.expectEqual(@as(u32, 0), invoke_count);
}

test "islandTarget: an island click hit-tests island cells even when a host layout pass ran last" {
    var f: Fixture = undefined;
    f.init();
    const slot = f.card.control.rect;
    const g = f.grid();
    // The host pass ran last (a relayout with no paint since), so the subtree sits at host pixels.
    try testing.expect(f.y.control.rect.y > slot.y);
    // A 320x64 slot holds a 40x8 island; inside Card's one-cell frame, X is row 1 and Y is row 2.
    try testing.expectEqual(IslandGrid{ .w = 40, .h = 8 }, g);

    const click = islandCellFromPx(pointFromLParam(.island_px, lparamAt(3 * 8 + 3, 2 * 8 + 5)), font8);
    try testing.expectEqual(IslandCell{ .x = 3, .y = 2 }, click);
    try testing.expectEqual(&f.y.control, islandTarget(&f.card.control, g, click));
    try testing.expectEqual(&f.x.control, islandTarget(&f.card.control, g, .{ .x = 3, .y = 1 }));
    try testing.expectEqual(slot, f.card.control.rect);
}

test "settleIsland: after a host layout pass, the subtree is back in island cells and the slot is intact" {
    var f: Fixture = undefined;
    f.init();
    const slot = f.card.control.rect;
    const desired = f.card.control.desired;
    const g = f.grid();
    try testing.expect(f.y.control.rect.y > slot.y); // host pixels: inside the card's slot

    settleIsland(&f.card.control, font8);
    try testing.expectEqual(slot, f.card.control.rect);
    try testing.expectEqual(desired, f.card.control.desired);
    try testing.expect(within(f.x.control.rect, g));
    try testing.expect(within(f.y.control.rect, g));
    try testing.expect(f.y.control.rect.y < slot.y);
}
