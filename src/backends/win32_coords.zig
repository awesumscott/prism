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

/// The two signed 16-bit halves of a mouse message's `lParam` (winuser.h: LOWORD = x, HIWORD = y): the one decode every
/// point read from an `lParam` builds on.
pub const Words = struct { x: i16, y: i16 };

pub fn wordsFromLParam(lparam: isize) Words {
    return .{ .x = @truncate(lparam & 0xFFFF), .y = @truncate((lparam >> 16) & 0xFFFF) };
}

/// Decode a mouse message's `lParam` (each half a signed 16-bit client
/// coordinate) as a point in the receiving HWND's client pixels. A point above or left of the client area
/// (a captured drag) clamps to 0. A mouse message carries pixels, never cells.
pub fn pointFromLParam(comptime space: Space, lparam: isize) Point(space) {
    comptime std.debug.assert(space != .island_cell);
    const w = wordsFromLParam(lparam);
    return .{ .x = @intCast(@max(0, w.x)), .y = @intCast(@max(0, w.y)) };
}

/// A point in `space` that may lie outside the client area: a captured drag's message coordinates are
/// signed and the pointer router wants them so (`pointFromLParam` clamps to 0, right for a click).
pub fn SPoint(comptime space: Space) type {
    return struct {
        pub const coord_space = space;
        x: i32,
        y: i32,
    };
}

/// Decode a mouse message's `lParam` keeping the sign of each 16-bit client coordinate.
pub fn signedFromLParam(comptime space: Space, lparam: isize) SPoint(space) {
    comptime std.debug.assert(space != .island_cell);
    const w = wordsFromLParam(lparam);
    return .{ .x = w.x, .y = w.y };
}

/// A client extent (a `GetClientRect` width/height) as a size in `space`, clamped into `u16`.
pub fn sizeFromExtent(comptime space: Space, w: i32, h: i32) Size(space) {
    return .{ .w = std.math.lossyCast(u16, w), .h = std.math.lossyCast(u16, h) };
}

/// The island grid a pixel client area holds: whole glyph cells, the partial edge dropped
/// (`framebuffer.cellGridFor`).
pub fn islandGrid(px: Size(.island_px), font: BitmapFont) IslandGrid {
    const g = prism.framebuffer.cellGridFor(px.w, px.h, font);
    return .{ .w = g.cols, .h = g.rows };
}

/// The island cell under an island pixel.
pub fn islandCellFromPx(p: IslandPx, font: BitmapFont) IslandCell {
    return .{ .x = p.x / @max(1, font.cellW()), .y = p.y / @max(1, font.cellH()) };
}

/// A pointer input in island pixels as the island's own unit, cells: the positions floor-divided by the
/// font's cell (a point left of or above the island is a negative cell). The one place island pixels become
/// cells for the pointer; the router never sees a pixel inside an island.
pub fn islandInput(in: prism.PointerInput, font: BitmapFont) prism.PointerInput {
    const cw: i32 = @max(1, font.cellW());
    const ch: i32 = @max(1, font.cellH());
    var out = in;
    switch (out) {
        .move, .down, .up, .context => |*s| {
            s.x = @divFloor(s.x, cw);
            s.y = @divFloor(s.y, ch);
        },
        .wheel => |*w| {
            w.x = @divFloor(w.x, cw);
            w.y = @divFloor(w.y, ch);
        },
        .leave, .cancel => {},
    }
    return out;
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
    return c.nativeWidget() == null and c.isOwnerDraw();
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

/// Run `body(ctx)` inside the island's layout scope: the composite's subtree in island cells (its `rect` the island bounds), which
/// is the space a control's own key handling pushes overlay entries in (a Repl's completion popup, anchored at its input row).
/// Outside the scope the composite's `rect` is its host slot in pixels, and a rect computed from it would be read as cells.
pub fn inIslandScope(composite: *Control, font: BitmapFont, ctx: anytype, comptime body: anytype) void {
    const isl = Island.enter(composite, islandGrid(islandPxSize(hostSlot(composite)), font));
    defer isl.leave();
    body(ctx);
}

/// The control an island click lands on: the deepest node whose island rect covers `p`, else the
/// composite itself. Lays the island out first, so it never depends on a paint having run since the
/// last host layout pass.
pub fn islandTarget(composite: *Control, grid: IslandGrid, p: IslandCell) *Control {
    const isl = Island.enter(composite, grid);
    defer isl.leave();
    return prism.hitTest(composite, p.x, p.y) orelse composite;
}

/// Route one pointer input (in island pixels) through an island's own router, inside the island's layout
/// scope so the router's hit tests and shown origins read cell rects. `ring` is the window's focus ring: a
/// press focuses the control it lands on, as in the host tree. Capture, hover and the click gesture live in
/// `router`, one per island.
pub fn routeIsland(
    composite: *Control,
    grid: IslandGrid,
    font: BitmapFont,
    router: *prism.PointerRouter,
    ring: ?*prism.FocusRing,
    in: prism.PointerInput,
) prism.PointerResult {
    const isl = Island.enter(composite, grid);
    defer isl.leave();
    return router.input(.{ .root = composite, .ring = ring }, islandInput(in, font));
}

/// What the host window's own router does with a pointer input whose point may lie in an owner-draw island's
/// slot (`Window.onPointer`): `.decline` hands the message back to `DefWindowProc`, `.route` is the input to
/// feed the router (possibly rewritten), `.forward_island` a wheel over an island's slot that belongs to the island's own HWND
/// (the wheel's point is a host point; the island's router reads cells).
pub const HostRoute = union(enum) { decline, route: prism.PointerInput, forward_island: *const Control };

/// Decide a button or move message for the host router. A host-tree router must never hit-test inside an island's slot
/// (the descendants are in cells), so with no capture a DOWN there is declined (the island's HWND takes its own) and a MOVE
/// there is a leave. An UP there is different: a press that began on the host area leaves the router holding a button
/// (and the top level holding the OS capture), so the up that lands over an island must still reach the router, as an up it
/// did not see happen (`missed`: it clears the buttons and the pending click without completing one, since the point is
/// not a host-space point to click at), or the buttons stay held and every island stays dead until a full host click.
/// `capture_held` is the router's capture, `buttons_held` its button mask. Anything off a slot, or while a control
/// holds capture (its drag follows the pointer anywhere), routes as it came. A wheel over a slot, capture or not, is the island's
/// (`.forward_island`): the host router would hit-test cell rects with a pixel point.
pub fn hostRoute(root: *Control, in: prism.PointerInput, capture_held: bool, buttons_held: bool) HostRoute {
    switch (in) {
        .move => |s| if (!capture_held and inIslandSlot(root, s.x, s.y)) return .{ .route = .leave },
        .down => |s| if (!capture_held and inIslandSlot(root, s.x, s.y)) return .decline,
        .wheel => |w| if (islandAt(root, w.x, w.y)) |isl| return .{ .forward_island = isl },
        .up => |s| if (!capture_held and inIslandSlot(root, s.x, s.y)) {
            if (!buttons_held) return .decline; // nothing was pressed on the host: not ours
            var missed = s;
            missed.missed = true;
            return .{ .route = .{ .up = missed } };
        },
        else => {},
    }
    return .{ .route = in };
}

/// Is the host point inside an island's slot? A host-tree router must not hit-test there: the island's
/// descendants are laid out in cells, which a host point must never be compared against (`windowClick`).
pub fn inIslandSlot(root: *Control, x: i32, y: i32) bool {
    return islandAt(root, x, y) != null;
}

/// The island whose slot holds the host point, or null (also for a point off the surface).
pub fn islandAt(root: *Control, x: i32, y: i32) ?*const Control {
    if (x < 0 or y < 0 or x > std.math.maxInt(u16) or y > std.math.maxInt(u16)) return null;
    const hit = prism.hitTest(root, @intCast(x), @intCast(y)) orelse return null;
    return islandOnPath(root, hit);
}

/// Take everything an island's router holds away (a synthetic `up` to a capture, a `leave` to the hover), inside
/// the island's layout scope: for focus loss, where the real ups will go elsewhere.
pub fn releaseIsland(composite: *Control, grid: IslandGrid, router: *prism.PointerRouter, ring: ?*prism.FocusRing) void {
    const isl = Island.enter(composite, grid);
    defer isl.leave();
    router.release(.{ .root = composite, .ring = ring });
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
    // Positions (abstract units, x8 / x16 here: A at px (8, 0), B at px (80, 48)) chosen so px/8 on B lands on A: the
    // spurious invoke the /8 mapping produced.
    const positions = [_]prism.CanvasPos{ .{ .x = 1, .y = 0 }, .{ .x = 10, .y = 3 } };
    var cv = prism.Canvas.init(&.{ &a.control, &b.control });
    cv.positions = &positions;
    layoutHost(&cv.control, 320, 200);
    try testing.expectEqual(prism.Rect{ .x = 80, .y = 48, .w = 40, .h = 16 }, b.control.rect);

    resetInvokes();
    _ = windowClick(&cv.control, pointFromLParam(.host_px, lparamAt(82, 49)), .{});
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

test "wordsFromLParam: each half is a signed 16-bit value, the high half's sign included" {
    try testing.expectEqual(Words{ .x = 7, .y = 5 }, wordsFromLParam((5 << 16) | 7));
    try testing.expectEqual(Words{ .x = -1, .y = 5 }, wordsFromLParam((5 << 16) | 0xFFFF));
    try testing.expectEqual(Words{ .x = 7, .y = -1 }, wordsFromLParam((0xFFFF << 16) | 7));
    try testing.expectEqual(Words{ .x = -32768, .y = 32767 }, wordsFromLParam((0x7FFF << 16) | 0x8000));
    // a negative isize (the sign-extended LPARAM a 64-bit message carries) decodes the same halves
    try testing.expectEqual(Words{ .x = -200, .y = -300 }, wordsFromLParam(@as(isize, -300) << 16 | (@as(isize, -200) & 0xFFFF)));
}

test "signedFromLParam keeps the sign pointFromLParam clamps; islandInput floors pixels into cells" {
    const neg: isize = (@as(isize, 0xFFF0) << 16) | 0xFFFB; // (-5, -16)
    const p = signedFromLParam(.island_px, neg);
    try testing.expectEqual(@as(i32, -5), p.x);
    try testing.expectEqual(@as(i32, -16), p.y);
    const c = pointFromLParam(.island_px, neg);
    try testing.expectEqual(@as(u16, 0), c.x);

    const in = islandInput(.{ .down = .{ .x = -5, .y = 17, .button = .secondary } }, font8);
    try testing.expectEqual(@as(i32, -1), in.down.x); // floor, not trunc
    try testing.expectEqual(@as(i32, 2), in.down.y);
    try testing.expectEqual(prism.MouseButton.secondary, in.down.button);
    const w = islandInput(.{ .wheel = .{ .x = 15, .y = 8, .dy = 360 } }, font8);
    try testing.expectEqual(@as(i32, 1), w.wheel.x);
    try testing.expectEqual(@as(i32, 360), w.wheel.dy);
    try testing.expect(islandInput(.leave, font8) == .leave);
}

test "routeIsland: a press and release inside an island click the cell under it, once, on release" {
    var f: Fixture = undefined;
    f.init();
    const slot = f.card.control.rect;
    var router = prism.PointerRouter{};
    const g = f.grid();
    // Y is island row 2; a pixel inside it (island px) is cell (3, 2).
    resetInvokes();
    _ = routeIsland(&f.card.control, g, font8, &router, null, .{ .move = .{ .x = 3 * 8 + 3, .y = 2 * 8 + 5 } });
    _ = routeIsland(&f.card.control, g, font8, &router, null, .{ .down = .{ .x = 3 * 8 + 3, .y = 2 * 8 + 5 } });
    try testing.expectEqual(@as(u32, 0), invoke_count); // a press activates nothing
    _ = routeIsland(&f.card.control, g, font8, &router, null, .{ .up = .{ .x = 3 * 8 + 3, .y = 2 * 8 + 5 } });
    try testing.expectEqual(@as(u32, 1), invoke_count);
    try testing.expectEqual(@as(?*Control, &f.y.control), last_invoked);
    try testing.expectEqual(slot, f.card.control.rect); // the host slot survived the scope
}

test "routeIsland: a release over a different cell than the press clicks nothing; cancel takes the press away" {
    var f: Fixture = undefined;
    f.init();
    const g = f.grid();
    var router = prism.PointerRouter{};
    resetInvokes();
    _ = routeIsland(&f.card.control, g, font8, &router, null, .{ .down = .{ .x = 3 * 8 + 3, .y = 2 * 8 + 5 } });
    _ = routeIsland(&f.card.control, g, font8, &router, null, .{ .up = .{ .x = 3 * 8 + 3, .y = 1 * 8 + 5 } }); // on X
    try testing.expectEqual(@as(u32, 0), invoke_count);
    _ = routeIsland(&f.card.control, g, font8, &router, null, .{ .down = .{ .x = 3 * 8 + 3, .y = 2 * 8 + 5 } });
    _ = routeIsland(&f.card.control, g, font8, &router, null, .cancel);
    _ = routeIsland(&f.card.control, g, font8, &router, null, .{ .up = .{ .x = 3 * 8 + 3, .y = 2 * 8 + 5 } });
    // A cancel is the gesture taken away: the late release completes no click.
    try testing.expectEqual(@as(u32, 0), invoke_count);
}

test "inIslandSlot: a host point inside the island's slot is flagged; one on a host control or off-surface is not" {
    var f: Fixture = undefined;
    f.init();
    const slot = f.card.control.rect;
    try testing.expect(inIslandSlot(&f.root.control, slot.x + 2, slot.y + 2));
    const br = f.below.control.rect;
    try testing.expect(!inIslandSlot(&f.root.control, br.x + 2, br.y + 2));
    try testing.expect(!inIslandSlot(&f.root.control, -3, 5));
    try testing.expect(!inIslandSlot(&f.root.control, 70000, 5));
}

test "releaseIsland: focus loss takes the island's hover away; a move hovers the cell under it" {
    var f: Fixture = undefined;
    f.init();
    const g = f.grid();
    var router = prism.PointerRouter{};
    _ = routeIsland(&f.card.control, g, font8, &router, null, .{ .move = .{ .x = 3 * 8 + 3, .y = 2 * 8 + 5 } });
    try testing.expect(f.y.control.sem_state.hovered);
    try testing.expect(!f.x.control.sem_state.hovered);
    releaseIsland(&f.card.control, g, &router, null);
    try testing.expect(!f.y.control.sem_state.hovered);
}

/// Feed the host router as `Window.onPointer` does: through `hostRoute`, then (when routed) `router.input`.
fn hostFeed(f: *Fixture, router: *prism.PointerRouter, in: prism.PointerInput) ?prism.PointerResult {
    return switch (hostRoute(&f.root.control, in, router.capture != null, router.buttons.any())) {
        .decline, .forward_island => null,
        .route => |r| router.input(.{ .root = &f.root.control }, r),
    };
}

test "hostRoute: a press on the host area released over an island slot ends the press (buttons and capture released), clicks nothing" {
    var f: Fixture = undefined;
    f.init();
    const slot = f.card.control.rect;
    const br = f.below.control.rect;
    var router = prism.PointerRouter{};
    resetInvokes();
    _ = hostFeed(&f, &router, .{ .down = .{ .x = br.x + 2, .y = br.y + 2 } }).?;
    try testing.expect(router.buttons.any()); // the host area holds a press: the window would SetCapture
    // The release lands over the island (the top level holds capture, so the message arrives here).
    const up = hostFeed(&f, &router, .{ .up = .{ .x = slot.x + 2, .y = slot.y + 2 } });
    try testing.expect(up != null); // routed, not declined
    try testing.expect(!router.buttons.any()); // so the window's settleCapture sees "not wanted" and releases
    try testing.expect(router.capture == null);
    try testing.expectEqual(@as(u32, 0), invoke_count); // missed: no click completes at a cell-space point
    // The router is usable again: a full host click now fires.
    _ = hostFeed(&f, &router, .{ .down = .{ .x = br.x + 2, .y = br.y + 2 } }).?;
    _ = hostFeed(&f, &router, .{ .up = .{ .x = br.x + 2, .y = br.y + 2 } }).?;
    try testing.expectEqual(@as(u32, 1), invoke_count);
}

test "hostRoute: with nothing held an up in a slot is declined; a down in a slot is declined; a move there is a leave; a captured drag routes anywhere" {
    var f: Fixture = undefined;
    f.init();
    const slot = f.card.control.rect;
    const here: prism.PointerSample = .{ .x = slot.x + 2, .y = slot.y + 2 };
    try testing.expect(hostRoute(&f.root.control, .{ .up = here }, false, false) == .decline);
    try testing.expect(hostRoute(&f.root.control, .{ .down = here }, false, false) == .decline);
    try testing.expect(hostRoute(&f.root.control, .{ .down = here }, false, true) == .decline); // a second button over a slot: no wrong-space hit-test
    try testing.expect(hostRoute(&f.root.control, .{ .move = here }, false, false).route == .leave);
    // A control holds capture: its drag, up and move follow the pointer over the slot unchanged.
    try testing.expect(hostRoute(&f.root.control, .{ .up = here }, true, true).route == .up);
    try testing.expect(!hostRoute(&f.root.control, .{ .up = here }, true, true).route.up.missed);
    try testing.expect(hostRoute(&f.root.control, .{ .move = here }, true, true).route == .move);
    // Off a slot, an up is as it came (not rewritten to missed).
    const br = f.below.control.rect;
    const r = hostRoute(&f.root.control, .{ .up = .{ .x = br.x + 1, .y = br.y + 1 } }, false, true).route;
    try testing.expect(!r.up.missed);
}

test "hostRoute: a wheel over an island slot is the island's, capture or not; off a slot it routes as it came" {
    var f: Fixture = undefined;
    f.init();
    const slot = f.card.control.rect;
    const over: prism.WheelSample = .{ .x = slot.x + 2, .y = slot.y + 2, .dy = 120 };
    try testing.expectEqual(@as(*const Control, &f.card.control), hostRoute(&f.root.control, .{ .wheel = over }, false, false).forward_island);
    try testing.expectEqual(@as(*const Control, &f.card.control), hostRoute(&f.root.control, .{ .wheel = over }, true, true).forward_island);
    const br = f.below.control.rect;
    const off = hostRoute(&f.root.control, .{ .wheel = .{ .x = br.x + 1, .y = br.y + 1, .dy = 120 } }, false, false);
    try testing.expect(off == .route);
}

/// A NumericUpDown float (range bound or value) as the updown's `i32` position: NaN is 0, out-of-range saturates. The range
/// bounds need it as much as the value: a valid range wider than `i32` (max = 1e20) must not trap `@intFromFloat`.
pub fn updownPos(v: f32) i32 {
    return prism.toI32Saturating(v);
}

test "updownPos: a NumericUpDown whose range is wider than i32 saturates its bounds and value instead of trapping" {
    var nud = try prism.NumericUpDown.init(.{ .min = -1e20, .max = 1e20, .step = 1, .value = 1e20 });
    const spec = nud.control.nativeWidget().?;
    try std.testing.expectEqual(@as(i32, std.math.minInt(i32)), updownPos(spec.payload.numericupdown.range_min));
    try std.testing.expectEqual(@as(i32, std.math.maxInt(i32)), updownPos(spec.payload.numericupdown.range_max));
    try std.testing.expectEqual(@as(i32, std.math.maxInt(i32)), updownPos(spec.payload.numericupdown.value));
    try std.testing.expectEqual(@as(i32, 0), updownPos(std.math.nan(f32)));
}
