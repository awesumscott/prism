//! prism — a capability-shaped UI tree (one tree, three projections: cell/pixel render + a semantic
//! face). See `docs/design/semantic-ui.md` for the design. The platform-free, host-tested library:
//! the Measure/Arrange layout protocol + a cell `Surface`, `StackPanel`/`TextBlock`, reactivity
//! (`Signal` + explicit-deps binding + invalidation), the minimal ANSI-diff compositor, the
//! capability-shaped semantic projection, and (slice 5) grapheme-cluster + display-width text via the
//! `unicode` seam (cells hold whole clusters). The POSIX-coupled interactive loop lives in `term.zig`.

const std = @import("std");
pub const unicode = @import("unicode.zig"); // the width/segmentation seam (slice 5)

pub const Size = struct { w: u16 = 0, h: u16 = 0 };
pub const Rect = struct { x: u16 = 0, y: u16 = 0, w: u16 = 0, h: u16 = 0 };

/// A 4-bit palette for slice 1 (truecolor + the theme system are later). `default` = the terminal's.
pub const Color = enum(u8) { default, black, red, green, yellow, blue, magenta, cyan, white };

/// The longest grapheme cluster a cell stores inline (base + a few combining marks / a short ZWJ
/// sequence). Longer clusters (e.g. a multi-person emoji) clamp — the documented v1 tail. Inline (not a
/// slice into source text) so a cell outlives the text it was rendered from — the diff compares two
/// frames whose source buffers may already have been reused.
pub const MAX_CLUSTER_BYTES = 16;

/// One screen column. Holds a whole grapheme CLUSTER as UTF-8 (slice-5 ruling: the cell is the cluster,
/// not a single `u21`, so combining marks + emoji render correctly on a terminal). A width-2 cluster
/// occupies this cell plus a `cont` cell to its right (which paints nothing and the diff skips). The
/// default `.{}` is a single space, so `@memset(cells, .{})` clears to blanks as before.
pub const Cell = struct {
    bytes: [MAX_CLUSTER_BYTES]u8 = [_]u8{' '} ++ [_]u8{0} ** (MAX_CLUSTER_BYTES - 1),
    len: u8 = 1, // UTF-8 byte length of the cluster in `bytes` (0 for a continuation cell)
    width: u8 = 1, // display columns: 0 (continuation/combining) / 1 / 2
    cont: bool = false, // the right half of a wide cluster — owned by the cell to its left
    fg: Color = .default,
    bg: Color = .default,

    /// The cluster's UTF-8 bytes (the glyph). Empty for a continuation cell.
    pub fn glyph(self: *const Cell) []const u8 {
        return self.bytes[0..self.len];
    }
};

/// A cell buffer — the render target. Slice 1 renders into it; slice 2 diffs two of these into the
/// minimal ANSI delta. (For a pixel backend, the same controls render into a pixel Surface instead —
/// the layout protocol is render-target-agnostic.)
pub const Surface = struct {
    cells: []Cell,
    w: u16,
    h: u16,

    pub fn init(alloc: std.mem.Allocator, w: u16, h: u16) !Surface {
        const cells = try alloc.alloc(Cell, @as(usize, w) * @as(usize, h));
        @memset(cells, .{});
        return .{ .cells = cells, .w = w, .h = h };
    }
    pub fn deinit(self: *Surface, alloc: std.mem.Allocator) void {
        alloc.free(self.cells);
    }
    pub fn set(self: *Surface, x: u16, y: u16, c: Cell) void {
        if (x >= self.w or y >= self.h) return; // clip to bounds (the universal clip floor)
        self.cells[@as(usize, y) * self.w + x] = c;
    }
    pub fn at(self: *const Surface, x: u16, y: u16) Cell {
        if (x >= self.w or y >= self.h) return .{};
        return self.cells[@as(usize, y) * self.w + x];
    }
    /// Write a grapheme cluster at (x, y), copying its bytes inline. A width-2 cluster also writes a
    /// continuation cell at x+1 (so nothing else paints into it and the diff skips it). The cluster's
    /// byte tail is zeroed so two equal glyphs compare equal (`std.meta.eql` over the whole cell).
    pub fn putCluster(self: *Surface, x: u16, y: u16, glyph: []const u8, width: u8, fg: Color, bg: Color) void {
        var c = Cell{ .len = @intCast(@min(glyph.len, MAX_CLUSTER_BYTES)), .width = width, .fg = fg, .bg = bg };
        @memset(&c.bytes, 0);
        @memcpy(c.bytes[0..c.len], glyph[0..c.len]);
        self.set(x, y, c);
        if (width == 2) self.set(x + 1, y, .{ .bytes = [_]u8{0} ** MAX_CLUSTER_BYTES, .len = 0, .width = 0, .cont = true, .fg = fg, .bg = bg });
    }
    /// Dump the surface row-by-row, bracketed so the laid-out width is visible (the verifiable demo
    /// output; the live ANSI emit is slice 2). Emits each cell's actual cluster bytes — a UTF-8 terminal
    /// renders wide glyphs at their two columns — and skips continuation cells (their glyph belongs to
    /// the wide cell on their left). Control bytes are shown as '?'.
    pub fn dumpPlain(self: *const Surface) void {
        var y: u16 = 0;
        while (y < self.h) : (y += 1) {
            var buf: [2048]u8 = undefined;
            var n: usize = 0;
            var x: u16 = 0;
            while (x < self.w) : (x += 1) {
                const c = self.at(x, y);
                if (c.cont) continue; // covered by the wide glyph to the left
                const g = c.glyph();
                if (g.len == 1 and (g[0] < 0x20 or g[0] == 0x7f)) {
                    if (n < buf.len) buf[n] = '?';
                    n += 1;
                } else if (n + g.len <= buf.len) {
                    @memcpy(buf[n..][0..g.len], g);
                    n += g.len;
                }
            }
            std.debug.print("|{s}|\n", .{buf[0..n]});
        }
    }
};

// =================================================================================================
// The layout/render protocol. `Control` is a vtable + the fields the base owns (desired/arranged
// geometry); concrete controls EMBED a `Control` and recover themselves via `@fieldParentPtr`. This
// is the doc's fn-pointer model (Zig has no capturing closures) — extensible (a DataTemplate can
// produce any Control subtree), unlike a closed tagged union.
// =================================================================================================
// =================================================================================================
// SEMANTIC FACE — the capability-shaped projection (the distinctive bit; see semantic-ui.md). Every
// Control carries a semantic role/state + a set of `{verb, cap}` ACTIONS. `semanticView(caps)` emits
// only what a cap-set may observe + act on: redaction-default (unheld ⇒ omitted), opt-in tombstones
// (unheld-but-sealed ⇒ an acknowledged existence), and per-action attenuation (a readable node whose
// verbs are individually gated). Native vocabulary (DERIVEd from ARIA, not an interop interface).
// =================================================================================================
pub const Role = enum { group, region, label, button, field, toggle, list, listitem };
pub const State = packed struct {
    focused: bool = false,
    disabled: bool = false,
    checked: bool = false,
    selected: bool = false,
};
pub const Verb = enum { invoke, toggle, set_value, focus, scroll };

/// A capability id. `0` = public (no cap required — structural nodes, labels). Real caps are opaque
/// tokens a grantor hands an agent membrane; here they're small ids for the standalone lib.
pub const Cap = u16;
pub const PUBLIC: Cap = 0;

/// An action the node offers, gated by `cap`. Invoking it is how an agent/AT drives the UI by VERB
/// (not by synthesizing keystrokes). A holder sees the action only if it holds `cap` (the projection),
/// AND `invokeAction` re-checks `cap` before calling `handler` (the enforcement). `handler` runs the
/// effect — typically writing a `Signal`, which invalidates the bound view.
pub const Action = struct { verb: Verb, cap: Cap = PUBLIC, handler: ?*const fn (*Control) void = null };

/// The set of caps a viewer holds. `PUBLIC` is always held. (A `[]const Cap` for the lib; a real
/// holder's set rides the kernel cap-table.)
pub const CapSet = struct {
    held: []const Cap = &.{},
    pub fn has(self: CapSet, c: Cap) bool {
        if (c == PUBLIC) return true;
        for (self.held) |h| if (h == c) return true;
        return false;
    }
};

/// The three invalidation levels (WPF's InvalidateMeasure/Arrange/Visual). A measure change cascades
/// to arrange + render (size moved ⇒ position + paint stale); arrange cascades to render; visual is
/// paint-only. Most data changes are `visual` → re-paint one node's cells.
pub const Invalidation = enum { measure, arrange, visual };

pub const Control = struct {
    vtable: *const VTable,
    desired: Size = .{},
    rect: Rect = .{},
    // Dirty flags consumed by the frame loop (start dirty so the first frame lays out + paints).
    needs_measure: bool = true,
    needs_arrange: bool = true,
    needs_render: bool = true,
    // Semantic face (the control tree IS the semantic tree — WPF's UIElement==AutomationPeer, but
    // cap-shaped). Defaults make a plain structural node: a public `group` with no actions.
    role: Role = .group,
    name: []const u8 = "",
    sem_state: State = .{},
    actions: []const Action = &.{},
    observe_cap: Cap = PUBLIC, // a viewer needs this cap to see the node at all (PUBLIC = always)
    tombstone: bool = false, // if unobservable, emit an opaque seal instead of omitting
    // Routed input (slice 5b): a focusable control sets `on_key`; the FocusRing dispatches a keypress
    // to the focused control's handler (returns true if it consumed the key). null ⇒ not interactive.
    on_key: ?*const fn (*Control, key: u21) bool = null,

    pub const VTable = struct {
        /// Return the size the control wants within `avail` (WPF's MeasureOverride). Pure-ish; the
        /// base caches the result in `desired` for Arrange.
        measure: *const fn (*Control, avail: Size) Size,
        /// Place the control (and lay out any children) within `final` (WPF's ArrangeOverride).
        arrange: *const fn (*Control, final: Rect) void,
        /// Paint the control's cells into `s`, clipped to its arranged `rect`.
        render: *const fn (*const Control, s: *Surface) void,
        /// The child controls, for tree walks (semantic projection, hit-testing). Leaves return `&.{}`.
        children: *const fn (*const Control) []const *Control,
    };

    pub fn measure(self: *Control, avail: Size) Size {
        self.desired = self.vtable.measure(self, avail);
        return self.desired;
    }
    pub fn arrange(self: *Control, final: Rect) void {
        self.rect = final;
        self.vtable.arrange(self, final);
    }
    pub fn render(self: *const Control, s: *Surface) void {
        self.vtable.render(self, s);
    }
    /// Mark this control dirty at `level` (and the levels it cascades into). Called by `Signal.set`
    /// on every subscriber, which is how a data change reaches the frame loop.
    pub fn invalidate(self: *Control, level: Invalidation) void {
        switch (level) {
            .measure => {
                self.needs_measure = true;
                self.needs_arrange = true;
                self.needs_render = true;
            },
            .arrange => {
                self.needs_arrange = true;
                self.needs_render = true;
            },
            .visual => self.needs_render = true,
        }
    }
};

// =================================================================================================
// REACTIVITY — `Signal(T)` with EXPLICIT bind-time dependencies (the ruled model: deterministic,
// allocation-light, no auto-tracking magic). A binding registers its sources via `subscribe`; a
// `set` that actually changes the value invalidates every subscriber at the level the binding chose.
// =================================================================================================
pub fn Signal(comptime T: type) type {
    return struct {
        const Self = @This();
        const MAX_SUBS = 8; // UI signals have a handful of bindings; fixed set ⇒ no allocation.

        value: T,
        subs: [MAX_SUBS]struct { control: *Control, level: Invalidation } = undefined,
        n_subs: usize = 0,

        pub fn init(v: T) Self {
            return .{ .value = v };
        }
        pub fn get(self: *const Self) T {
            return self.value;
        }
        /// Register an explicit dependency: when this signal changes, invalidate `c` at `level`.
        pub fn subscribe(self: *Self, c: *Control, level: Invalidation) void {
            if (self.n_subs < MAX_SUBS) {
                self.subs[self.n_subs] = .{ .control = c, .level = level };
                self.n_subs += 1;
            }
        }
        /// Write a new value; if it actually changed, invalidate every subscriber (a no-op write does
        /// NOT invalidate — the fine-grained "one field → one node" property).
        pub fn set(self: *Self, v: T) void {
            if (eql(self.value, v)) return;
            self.value = v;
            for (self.subs[0..self.n_subs]) |s| s.control.invalidate(s.level);
        }

        fn eql(a: T, b: T) bool {
            return switch (@typeInfo(T)) {
                // slices ([]const u8 etc.): compare contents so a same-text rebuild doesn't invalidate
                .pointer => |p| if (p.size == .slice) std.mem.eql(p.child, a, b) else a == b,
                else => std.meta.eql(a, b),
            };
        }
    };
}

/// Lay `str`'s grapheme clusters into row `y` starting at `x0`, clipped at column `end` (never
/// half-drawing a wide glyph). Returns the next free column. The shared text-render primitive used by
/// `TextBlock` and `Button`.
pub fn drawText(s: *Surface, x0: u16, y: u16, end: u16, str: []const u8, fg: Color) u16 {
    var it = unicode.GraphemeIterator.init(str);
    var x = x0;
    while (it.next()) |cl| {
        if (x + cl.width > end) break;
        s.putCluster(x, y, cl.bytes, cl.width, fg, .default);
        x +|= cl.width;
    }
    return x;
}

/// A single line of text. Measures + renders by grapheme CLUSTER and display COLUMN (slice 5, via the
/// `unicode` seam): the width is `displayWidth(text)` clipped to the available width, and render lays
/// each cluster into its column (a wide glyph taking two), never splitting a multi-byte code point.
pub const TextBlock = struct {
    control: Control,
    text: []const u8,
    text_sig: ?*Signal([]const u8) = null, // bound source (explicit-deps); read through when set
    fg: Color = .default,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(text: []const u8) TextBlock {
        return .{ .control = .{ .vtable = &vtable }, .text = text };
    }
    /// Bind the text to a signal: register the dependency (text width affects layout ⇒ `.measure`)
    /// and read through it from then on. A `sig.set("...")` invalidates this control's measure.
    pub fn bindText(self: *TextBlock, sig: *Signal([]const u8)) void {
        self.text_sig = sig;
        sig.subscribe(&self.control, .measure);
    }
    fn currentText(self: anytype) []const u8 {
        return if (self.text_sig) |s| s.get() else self.text;
    }

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *TextBlock = @fieldParentPtr("control", c);
        const w: u16 = @min(unicode.displayWidth(currentText(self)), avail.w);
        return .{ .w = w, .h = if (avail.h == 0) 0 else 1 };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // a leaf has nothing to place inside it
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        const r = c.rect;
        _ = drawText(s, r.x, r.y, r.x +| r.w, currentText(self), self.fg);
    }
    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{}; // a leaf
    }
};

/// Stacks its children top-to-bottom, each at its desired height across the panel's width — the
/// canonical vertical `StackPanel`. (Orientation, spacing, and the other panels — Grid star-sizing,
/// Dock, Wrap — follow the same MeasureOverride/ArrangeOverride shape.)
pub const StackPanel = struct {
    control: Control,
    children: []const *Control,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(children: []const *Control) StackPanel {
        return .{ .control = .{ .vtable = &vtable }, .children = children };
    }

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *StackPanel = @fieldParentPtr("control", c);
        var w: u16 = 0;
        var h: u16 = 0;
        for (self.children) |child| {
            const remaining = Size{ .w = avail.w, .h = if (avail.h > h) avail.h - h else 0 };
            const d = child.measure(remaining);
            w = @max(w, d.w);
            h +|= d.h; // saturating: a child wanting more than fits is clamped by Arrange, not here
        }
        return .{ .w = w, .h = h };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *StackPanel = @fieldParentPtr("control", c);
        var y = final.y;
        const bottom = final.y +| final.h;
        for (self.children) |child| {
            if (y >= bottom) break; // out of vertical room — remaining children get a zero-height slot
            const ch = @min(child.desired.h, bottom - y);
            child.arrange(.{ .x = final.x, .y = y, .w = final.w, .h = ch });
            y +|= ch;
        }
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const StackPanel = @fieldParentPtr("control", c);
        for (self.children) |child| child.render(s);
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const StackPanel = @fieldParentPtr("control", c);
        return self.children;
    }
};

// =================================================================================================
// Grid — track-sized layout (the WPF `Grid`). Each axis is a list of tracks: `.fixed` (a column count),
// `.auto` (the max desired size of the children in that track), or `.star` (a weighted share of the
// space left after fixed+auto). Children are placed by (row, col); `placement` is parallel to
// `children` (so the tree walk / semantic projection still gets a plain `[]const *Control`).
// =================================================================================================
pub const Track = union(enum) { fixed: u16, auto, star: u16 };
pub const GridPos = struct { row: u16 = 0, col: u16 = 0 };
pub const MAX_GRID_TRACKS = 16;

pub const Grid = struct {
    control: Control,
    cols: []const Track,
    rows: []const Track,
    children: []const *Control,
    placement: []const GridPos, // placement[i] = the cell of children[i]
    col_px: [MAX_GRID_TRACKS]u16 = [_]u16{0} ** MAX_GRID_TRACKS, // resolved track sizes (measure→arrange)
    row_px: [MAX_GRID_TRACKS]u16 = [_]u16{0} ** MAX_GRID_TRACKS,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(cols: []const Track, rows: []const Track, children: []const *Control, placement: []const GridPos) Grid {
        return .{ .control = .{ .vtable = &vtable }, .cols = cols, .rows = rows, .children = children, .placement = placement };
    }

    /// The max desired extent of the children in track `t` along one axis (for `.auto` resolution).
    fn autoExtent(self: *const Grid, axis_is_col: bool, t: u16) u16 {
        var m: u16 = 0;
        for (self.children, self.placement) |child, p| {
            const in_track = if (axis_is_col) p.col == t else p.row == t;
            if (in_track) m = @max(m, if (axis_is_col) child.desired.w else child.desired.h);
        }
        return m;
    }

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *Grid = @fieldParentPtr("control", c);
        for (self.children) |child| _ = child.measure(avail); // cache each child's desired for auto/render
        var w: u16 = 0;
        for (self.cols, 0..) |t, i| {
            self.col_px[i] = switch (t) {
                .fixed => |v| v,
                .auto => self.autoExtent(true, @intCast(i)),
                .star => 0, // resolved against the final width in arrange
            };
            w +|= self.col_px[i];
        }
        var h: u16 = 0;
        for (self.rows, 0..) |t, i| {
            self.row_px[i] = switch (t) {
                .fixed => |v| v,
                .auto => self.autoExtent(false, @intCast(i)),
                .star => 0,
            };
            h +|= self.row_px[i];
        }
        return .{ .w = @min(w, avail.w), .h = @min(h, avail.h) };
    }

    /// Distribute `space` left over after fixed+auto among the `.star` tracks by weight, writing the
    /// resolved sizes back into `px`. (Equal split of any rounding remainder to the first star tracks.)
    fn resolveStars(tracks: []const Track, px: []u16, total: u16) void {
        var used: u16 = 0;
        var weight: u32 = 0;
        for (tracks, 0..) |t, i| {
            used +|= px[i];
            if (t == .star) weight += t.star;
        }
        if (weight == 0) return;
        const leftover: u16 = if (total > used) total - used else 0;
        for (tracks, 0..) |t, i| {
            if (t != .star) continue;
            const share: u16 = @intCast(@as(u32, leftover) * t.star / weight);
            px[i] = share;
        }
        // hand any rounding remainder to the first star track so the tracks fill `total` exactly
        var assigned: u16 = 0;
        for (tracks, 0..) |t, i| {
            if (t == .star) assigned +|= px[i];
        }
        if (total > used and assigned < (total - used)) {
            for (tracks, 0..) |t, i| {
                if (t == .star) {
                    px[i] +|= (total - used) - assigned;
                    break;
                }
            }
        }
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Grid = @fieldParentPtr("control", c);
        resolveStars(self.cols, self.col_px[0..self.cols.len], final.w);
        resolveStars(self.rows, self.row_px[0..self.rows.len], final.h);
        for (self.children, self.placement) |child, p| {
            if (p.col >= self.cols.len or p.row >= self.rows.len) continue;
            var x = final.x;
            var ci: u16 = 0;
            while (ci < p.col) : (ci += 1) x +|= self.col_px[ci];
            var y = final.y;
            var ri: u16 = 0;
            while (ri < p.row) : (ri += 1) y +|= self.row_px[ri];
            child.arrange(.{ .x = x, .y = y, .w = self.col_px[p.col], .h = self.row_px[p.row] });
        }
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Grid = @fieldParentPtr("control", c);
        for (self.children) |child| child.render(s);
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Grid = @fieldParentPtr("control", c);
        return self.children;
    }
};

// =================================================================================================
// Border — a single-child decorator: a one-cell box-drawing frame (+ a one-cell interior inset). Its
// desired size is the child's plus 2 on each axis; it arranges the child inset by one and paints the
// frame around the child's rect. (Unicode box-drawing glyphs — width 1 — exercise the cluster cells.)
// =================================================================================================
pub const Border = struct {
    control: Control,
    child: *Control,
    fg: Color = .default,

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(child: *Control) Border {
        return .{ .control = .{ .vtable = &vtable }, .child = child };
    }

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *Border = @fieldParentPtr("control", c);
        const inner = Size{ .w = if (avail.w > 2) avail.w - 2 else 0, .h = if (avail.h > 2) avail.h - 2 else 0 };
        const d = self.child.measure(inner);
        return .{ .w = d.w +| 2, .h = d.h +| 2 };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *Border = @fieldParentPtr("control", c);
        const inner = Rect{
            .x = final.x +| 1,
            .y = final.y +| 1,
            .w = if (final.w > 2) final.w - 2 else 0,
            .h = if (final.h > 2) final.h - 2 else 0,
        };
        self.child.arrange(inner);
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Border = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w < 2 or r.h < 2) {
            self.child.render(s);
            return;
        }
        const right = r.x + r.w - 1;
        const bottom = r.y + r.h - 1;
        s.putCluster(r.x, r.y, "┌", 1, self.fg, .default);
        s.putCluster(right, r.y, "┐", 1, self.fg, .default);
        s.putCluster(r.x, bottom, "└", 1, self.fg, .default);
        s.putCluster(right, bottom, "┘", 1, self.fg, .default);
        var x = r.x + 1;
        while (x < right) : (x += 1) {
            s.putCluster(x, r.y, "─", 1, self.fg, .default);
            s.putCluster(x, bottom, "─", 1, self.fg, .default);
        }
        var y = r.y + 1;
        while (y < bottom) : (y += 1) {
            s.putCluster(r.x, y, "│", 1, self.fg, .default);
            s.putCluster(right, y, "│", 1, self.fg, .default);
        }
        self.child.render(s);
    }
    fn childrenFn(c: *const Control) []const *Control {
        const self: *const Border = @fieldParentPtr("control", c);
        return (&self.child)[0..1];
    }
};

// =================================================================================================
// Button — an interactive leaf that ties together focus + routed input + the semantic action path. It
// renders `[ label ]` (highlighted while focused), is focusable, and on Enter/Space invokes its own
// `.invoke` action (cap-checked through `invokeAction`). Pass the action(s) at construction — typically
// a static `&.{ .{ .verb = .invoke, .handler = ... } }` — so the slice stays valid (no self-pointer).
// =================================================================================================
pub const Button = struct {
    control: Control,
    label: []const u8,
    fg: Color = .default,
    invoke_caps: CapSet = .{}, // caps the button presents when the user activates it (PUBLIC by default)

    const vtable = Control.VTable{ .measure = measureFn, .arrange = arrangeFn, .render = renderFn, .children = childrenFn };

    pub fn init(label: []const u8, actions: []const Action) Button {
        return .{
            .control = .{ .vtable = &vtable, .role = .button, .name = label, .actions = actions, .on_key = onKey },
            .label = label,
        };
    }

    fn onKey(c: *Control, key: u21) bool {
        if (key == '\r' or key == '\n' or key == ' ') { // Enter / Space activate
            const self: *Button = @fieldParentPtr("control", c);
            invokeAction(c, .invoke, self.invoke_caps) catch {}; // denied ⇒ no effect (cap-gated)
            return true;
        }
        return false;
    }

    fn measureFn(c: *Control, avail: Size) Size {
        const self: *Button = @fieldParentPtr("control", c);
        const w: u16 = @min(unicode.displayWidth(self.label) +| 4, avail.w); // "[ " + label + " ]"
        return .{ .w = w, .h = if (avail.h == 0) 0 else 1 };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Button = @fieldParentPtr("control", c);
        const r = c.rect;
        const end = r.x +| r.w;
        const col: Color = if (c.sem_state.focused) .yellow else self.fg; // focus cue (fg, diff-visible)
        var x = drawText(s, r.x, r.y, end, "[ ", col);
        x = drawText(s, x, r.y, end, self.label, col);
        _ = drawText(s, x, r.y, end, " ]", col);
    }
    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }
};

// =================================================================================================
// Focus + routed input — an explicit tab-order ring (the app declares the order, matching prism's
// explicit-deps grain). The ring owns the `focused` semantic state (so the visual + the projection
// agree) and routes a keypress to the focused control's `on_key` handler.
// =================================================================================================
pub const FocusRing = struct {
    items: []const *Control,
    idx: usize = 0,

    pub fn init(items: []const *Control) FocusRing {
        if (items.len > 0) {
            items[0].sem_state.focused = true;
            items[0].invalidate(.visual);
        }
        return .{ .items = items };
    }
    pub fn focused(self: *const FocusRing) ?*Control {
        return if (self.items.len == 0) null else self.items[self.idx];
    }
    /// Move focus by `delta` (+1 next, -1 prev), wrapping; repaint the controls losing/gaining focus.
    pub fn move(self: *FocusRing, delta: isize) void {
        if (self.items.len == 0) return;
        self.items[self.idx].sem_state.focused = false;
        self.items[self.idx].invalidate(.visual);
        const n: isize = @intCast(self.items.len);
        var ni: isize = @as(isize, @intCast(self.idx)) + delta;
        ni = @mod(ni, n);
        self.idx = @intCast(ni);
        self.items[self.idx].sem_state.focused = true;
        self.items[self.idx].invalidate(.visual);
    }
    /// Route a keypress: Tab / Shift-Tab (encoded as the back-tab 0x19) cycle focus; anything else goes
    /// to the focused control's handler. Returns true if the key was consumed.
    pub fn handleKey(self: *FocusRing, key: u21) bool {
        if (key == '\t') {
            self.move(1);
            return true;
        }
        if (key == 0x19) { // shift-tab (our back-tab code)
            self.move(-1);
            return true;
        }
        if (self.focused()) |f| {
            if (f.on_key) |h| return h(f, key);
        }
        return false;
    }
};

// =================================================================================================
// The dirty-flag frame scheduler (slice 5c). The frame loop should not re-measure / re-arrange /
// repaint when nothing changed — `Signal.set` already marks the dirty level (and a no-op set marks
// nothing). The scheduler reads those flags and runs ONLY the passes that are dirty, skipping a fully
// idle frame entirely. v1 runs each pass over the whole tree from the root (a dirty node triggers a
// full pass); per-subtree incremental measure is a later optimization behind this same entry point.
// Invariant (from `Control.invalidate`'s cascade): render-dirty ⊇ arrange-dirty ⊇ measure-dirty.
// =================================================================================================
fn anyDirty(c: *const Control, level: Invalidation) bool {
    const here = switch (level) {
        .measure => c.needs_measure,
        .arrange => c.needs_arrange,
        .visual => c.needs_render,
    };
    if (here) return true;
    for (c.vtable.children(c)) |child| if (anyDirty(child, level)) return true;
    return false;
}
fn clearDirty(c: *Control, level: Invalidation) void {
    switch (level) {
        .measure => c.needs_measure = false,
        .arrange => c.needs_arrange = false,
        .visual => c.needs_render = false,
    }
    for (c.vtable.children(c)) |child| clearDirty(child, level);
}

pub const Scheduler = struct {
    root: *Control,

    pub fn init(root: *Control) Scheduler {
        return .{ .root = root };
    }

    /// Run the dirty passes and, if anything visual changed, render the tree into `dst`. Returns true
    /// if `dst` was painted (the caller should diff + present it), false if the frame was idle (skip —
    /// no layout, no paint, no present). `area` is the root's arranged rectangle.
    pub fn frame(self: *Scheduler, dst: *Surface, area: Rect) bool {
        if (!anyDirty(self.root, .visual)) return false; // fully idle ⇒ no work, no present
        if (anyDirty(self.root, .measure)) {
            _ = self.root.measure(.{ .w = area.w, .h = area.h });
            clearDirty(self.root, .measure);
        }
        if (anyDirty(self.root, .arrange)) {
            self.root.arrange(area);
            clearDirty(self.root, .arrange);
        }
        @memset(dst.cells, .{});
        self.root.render(dst);
        clearDirty(self.root, .visual);
        return true;
    }

    /// Force a full relayout + repaint next frame (e.g. after a terminal resize). Marking the root
    /// measure-dirty is enough: a measure pass re-measures the whole tree from the root.
    pub fn invalidateAll(self: *Scheduler) void {
        self.root.invalidate(.measure);
    }
};

// =================================================================================================
// The ANSI-diff compositor — diff a freshly-rendered Surface against the previously-presented one and
// emit ONLY the changed cells (cursor-move + SGR-on-change + rune): the "minimal delta" half of the
// render loop. Writer-API-free (a fixed appender) to stay robust across std churn. A run-length /
// adjacency optimization (drop the cursor-move when the prior emitted cell was adjacent) is later.
// =================================================================================================
const ESC = "\x1b";

fn sgrCode(c: Color) u16 {
    return switch (c) {
        .default => 9, // SGR 39 = default foreground
        .black => 0,
        .red => 1,
        .green => 2,
        .yellow => 3,
        .blue => 4,
        .magenta => 5,
        .cyan => 6,
        .white => 7,
    };
}

/// A fixed-capacity ANSI delta buffer (one screen's changed-cell escapes fit easily). `changed` is
/// the count of cells the diff emitted — 0 means the frames were identical (nothing written).
pub const AnsiBuf = struct {
    bytes: [8192]u8 = undefined,
    len: usize = 0,
    changed: usize = 0,

    fn put(self: *AnsiBuf, s: []const u8) void {
        const n = @min(s.len, self.bytes.len - self.len);
        @memcpy(self.bytes[self.len..][0..n], s[0..n]);
        self.len += n;
    }
    fn num(self: *AnsiBuf, v: u16) void {
        var t: [6]u8 = undefined;
        self.put(std.fmt.bufPrint(&t, "{d}", .{v}) catch return);
    }
    pub fn slice(self: *const AnsiBuf) []const u8 {
        return self.bytes[0..self.len];
    }
};

/// Append the minimal ANSI delta turning `old` into `new` (same dimensions) into `out`. Cursor moves
/// are `ESC[row;colH` (1-based); a foreground SGR is emitted only when it changes within the pass.
pub fn diffToAnsi(old: *const Surface, new: *const Surface, out: *AnsiBuf) void {
    var cur_fg: ?Color = null;
    var y: u16 = 0;
    while (y < new.h) : (y += 1) {
        var x: u16 = 0;
        while (x < new.w) : (x += 1) {
            const nc = new.at(x, y);
            if (std.meta.eql(old.at(x, y), nc)) continue;
            if (nc.cont) continue; // a wide glyph's right half — emitted with the cell to its left
            out.put(ESC ++ "[");
            out.num(y + 1);
            out.put(";");
            out.num(x + 1);
            out.put("H");
            if (cur_fg == null or cur_fg.? != nc.fg) {
                out.put(ESC ++ "[3");
                out.num(sgrCode(nc.fg));
                out.put("m");
                cur_fg = nc.fg;
            }
            out.put(nc.glyph()); // the cluster's UTF-8 (the terminal advances the cursor by its width)
            out.changed += 1;
        }
    }
}

// =================================================================================================
// The SEMANTIC PROJECTION — walk the control tree, emitting to `sink` only what `caps` may observe +
// act on. The capability-shaped payoff: the same tree yields a different view per holder, safely.
// =================================================================================================

/// Project `node` under `caps` into `sink`:
///   sink.open(role, name, state, actions, caps) — an observable node (actions still cap-attenuated)
///   sink.tomb(role)                              — an unobservable-but-tombstoned node (a sealed marker)
///   sink.close(role)                             — end of an opened node's children
/// Observable iff the viewer holds `observe_cap` (PUBLIC = always). Unobservable + untombstoned ⇒
/// omitted entirely (silence), and its whole subtree with it.
pub fn semanticView(node: *const Control, caps: CapSet, sink: anytype) void {
    if (!caps.has(node.observe_cap)) {
        if (node.tombstone) sink.tomb(node.role);
        return; // redaction-default: silence (the subtree is not walked)
    }
    sink.open(node.role, node.name, node.sem_state, node.actions, caps);
    for (node.vtable.children(node)) |child| semanticView(child, caps, sink);
    sink.close(node.role);
}

/// Drive the UI by VERB, cap-checked (slice 5d) — how an agent/AT acts on the tree instead of
/// synthesizing keystrokes. Find `node`'s action for `verb`; require `caps` to hold its cap; then call
/// its handler. The cap check here is the **enforcement** — the same cap the semantic projection uses
/// to *hide* the action (discovery). So an agent that guesses a hidden verb is still `Denied`: the
/// projection is the boundary, and the invoke path re-checks it (never trusts that hiding alone gates).
pub const InvokeError = error{ ActionNotFound, Denied };
pub fn invokeAction(node: *Control, verb: Verb, caps: CapSet) InvokeError!void {
    for (node.actions) |a| {
        if (a.verb != verb) continue;
        if (!caps.has(a.cap)) return error.Denied; // holds for a hidden action AND a guessed one
        if (a.handler) |h| h(node);
        return;
    }
    return error.ActionNotFound;
}

/// A sink that renders the semantic projection as an indented tree (the verifiable demo output). An
/// action shows only if the viewer holds its cap.
pub const SemanticText = struct {
    buf: AnsiBuf = .{},
    depth: usize = 0,

    fn indent(self: *SemanticText) void {
        var i: usize = 0;
        while (i < self.depth) : (i += 1) self.buf.put("  ");
    }
    pub fn open(self: *SemanticText, role: Role, name: []const u8, state: State, actions: []const Action, caps: CapSet) void {
        self.indent();
        self.buf.put(@tagName(role));
        if (name.len > 0) {
            self.buf.put(" \"");
            self.buf.put(name);
            self.buf.put("\"");
        }
        if (state.focused) self.buf.put(" *focused");
        if (state.checked) self.buf.put(" *checked");
        for (actions) |a| if (caps.has(a.cap)) {
            self.buf.put(" {");
            self.buf.put(@tagName(a.verb));
            self.buf.put("}");
        };
        self.buf.put("\n");
        self.depth += 1;
    }
    pub fn tomb(self: *SemanticText, role: Role) void {
        self.indent();
        self.buf.put("<sealed: ");
        self.buf.put(@tagName(role));
        self.buf.put(">\n");
    }
    pub fn close(self: *SemanticText, role: Role) void {
        _ = role;
        self.depth -= 1;
    }
    pub fn slice(self: *const SemanticText) []const u8 {
        return self.buf.slice();
    }
};

// =================================================================================================
// HOST UNIT TESTS — layout (slice 1) + reactivity & the diff compositor (slice 2) + the semantic
// projection (slice 3). `zig build test`.
// =================================================================================================
const testing = std.testing;

test {
    _ = @import("unicode.zig"); // pull in the width/segmentation seam's tests
}

test "TextBlock: measures its text width, clipped to available; one row" {
    var t = TextBlock.init("hello");
    const d = t.control.measure(.{ .w = 80, .h = 24 });
    try testing.expectEqual(@as(u16, 5), d.w);
    try testing.expectEqual(@as(u16, 1), d.h);
    // clipped to available width
    var t2 = TextBlock.init("a very long line");
    try testing.expectEqual(@as(u16, 6), t2.control.measure(.{ .w = 6, .h = 1 }).w);
    // zero available height ⇒ wants no rows
    try testing.expectEqual(@as(u16, 0), t.control.measure(.{ .w = 80, .h = 0 }).h);
}

test "StackPanel: measure sums child heights + takes the max width" {
    var a = TextBlock.init("hello"); // 5 wide
    var b = TextBlock.init("worldwide"); // 9 wide
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    const d = panel.control.measure(.{ .w = 80, .h = 24 });
    try testing.expectEqual(@as(u16, 9), d.w);
    try testing.expectEqual(@as(u16, 2), d.h);
}

test "StackPanel: arrange stacks children top-to-bottom at their origins" {
    var a = TextBlock.init("one");
    var b = TextBlock.init("two");
    var c = TextBlock.init("three");
    var panel = StackPanel.init(&.{ &a.control, &b.control, &c.control });
    _ = panel.control.measure(.{ .w = 40, .h = 10 });
    panel.control.arrange(.{ .x = 2, .y = 1, .w = 40, .h = 10 });
    try testing.expectEqual(@as(u16, 1), a.control.rect.y);
    try testing.expectEqual(@as(u16, 2), b.control.rect.y);
    try testing.expectEqual(@as(u16, 3), c.control.rect.y);
    try testing.expectEqual(@as(u16, 2), a.control.rect.x); // panel x flows to children
}

test "render: a laid-out tree paints text into the surface at its arranged rects" {
    var a = TextBlock.init("hi");
    var b = TextBlock.init("yo");
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    _ = panel.control.measure(.{ .w = 10, .h = 4 });
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 4 });
    var s = try Surface.init(testing.allocator, 10, 4);
    defer s.deinit(testing.allocator);
    panel.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "h"));
    try testing.expect(std.mem.eql(u8, s.at(1, 0).glyph(), "i"));
    try testing.expect(std.mem.eql(u8, s.at(0, 1).glyph(), "y"));
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "o"));
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), " ")); // past the text ⇒ blank
}

test "render: a wide glyph occupies two columns (cluster cell + continuation)" {
    var t = TextBlock.init("日本"); // two width-2 CJK glyphs
    var panel = StackPanel.init(&.{&t.control});
    _ = panel.control.measure(.{ .w = 10, .h = 1 });
    try testing.expectEqual(@as(u16, 4), t.control.desired.w); // 2 glyphs × 2 columns
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 10, .h = 1 });
    var s = try Surface.init(testing.allocator, 10, 1);
    defer s.deinit(testing.allocator);
    panel.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "日"));
    try testing.expect(s.at(1, 0).cont); // 日's right half
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), "本"));
    try testing.expect(s.at(3, 0).cont);
    // a 3-column box can't fit the second glyph's two columns ⇒ only the first renders
    var narrow = TextBlock.init("日本");
    _ = narrow.control.measure(.{ .w = 3, .h = 1 });
    narrow.control.arrange(.{ .x = 0, .y = 0, .w = 3, .h = 1 });
    var s2 = try Surface.init(testing.allocator, 3, 1);
    defer s2.deinit(testing.allocator);
    narrow.control.render(&s2);
    try testing.expect(std.mem.eql(u8, s2.at(0, 0).glyph(), "日"));
    try testing.expect(std.mem.eql(u8, s2.at(2, 0).glyph(), " ")); // 本 didn't fit, left blank
}

test "StackPanel: arrange clamps children that overflow the vertical room" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    var c = TextBlock.init("c");
    var panel = StackPanel.init(&.{ &a.control, &b.control, &c.control });
    _ = panel.control.measure(.{ .w = 8, .h = 2 });
    panel.control.arrange(.{ .x = 0, .y = 0, .w = 8, .h = 2 }); // only 2 rows for 3 lines
    try testing.expectEqual(@as(u16, 1), a.control.rect.h);
    try testing.expectEqual(@as(u16, 1), b.control.rect.h);
    try testing.expectEqual(@as(u16, 0), c.control.rect.h); // no room left
}

test "Signal: a changing set invalidates subscribers (cascading); a no-op set does not" {
    var t = TextBlock.init("x");
    var sig = Signal([]const u8).init("hello");
    t.bindText(&sig); // subscribes at .measure
    // clear the dirty flags so we observe set()'s effect in isolation
    t.control.needs_measure = false;
    t.control.needs_arrange = false;
    t.control.needs_render = false;
    sig.set("hello"); // same content ⇒ no invalidation
    try testing.expect(!t.control.needs_measure);
    try testing.expect(!t.control.needs_render);
    sig.set("hi there"); // changed ⇒ .measure invalidation cascades to arrange + render
    try testing.expect(t.control.needs_measure);
    try testing.expect(t.control.needs_arrange);
    try testing.expect(t.control.needs_render);
}

test "TextBlock: bound text is read through the signal in measure + render" {
    var sig = Signal([]const u8).init("ab");
    var t = TextBlock.init("UNUSED-FALLBACK");
    t.bindText(&sig);
    try testing.expectEqual(@as(u16, 2), t.control.measure(.{ .w = 40, .h = 1 }).w);
    sig.set("abcd"); // a data change widens the measured size
    try testing.expectEqual(@as(u16, 4), t.control.measure(.{ .w = 40, .h = 1 }).w);
}

test "Invalidation: visual is paint-only; arrange cascades to render but not measure" {
    var t = TextBlock.init("x");
    t.control.needs_measure = false;
    t.control.needs_arrange = false;
    t.control.needs_render = false;
    t.control.invalidate(.visual);
    try testing.expect(t.control.needs_render and !t.control.needs_arrange and !t.control.needs_measure);
    t.control.needs_render = false;
    t.control.invalidate(.arrange);
    try testing.expect(t.control.needs_arrange and t.control.needs_render and !t.control.needs_measure);
}

test "diffToAnsi: emits only the changed cells; identical frames emit nothing" {
    var a = try Surface.init(testing.allocator, 4, 1);
    defer a.deinit(testing.allocator);
    var b = try Surface.init(testing.allocator, 4, 1);
    defer b.deinit(testing.allocator);
    var out = AnsiBuf{};
    diffToAnsi(&a, &b, &out); // identical ⇒ nothing
    try testing.expectEqual(@as(usize, 0), out.changed);
    try testing.expectEqual(@as(usize, 0), out.len);
    // change one cell
    b.putCluster(2, 0, "Z", 1, .red, .default);
    out = AnsiBuf{};
    diffToAnsi(&a, &b, &out);
    try testing.expectEqual(@as(usize, 1), out.changed);
    // cursor move to row1/col3 (1-based), red foreground (SGR 31), the rune
    try testing.expect(std.mem.indexOf(u8, out.slice(), ESC ++ "[1;3H") != null);
    try testing.expect(std.mem.indexOf(u8, out.slice(), ESC ++ "[31m") != null);
    try testing.expect(std.mem.indexOf(u8, out.slice(), "Z") != null);
}

test "semanticView: redaction-default + opt-in tombstone + per-action attenuation" {
    const ADMIN: Cap = 1;
    const SECRET: Cap = 2;
    var save = TextBlock.init("Save");
    save.control.role = .button;
    save.control.name = "Save";
    save.control.actions = &.{.{ .verb = .invoke }}; // public action
    var del = TextBlock.init("Delete");
    del.control.role = .button;
    del.control.name = "Delete";
    del.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN }}; // gated action
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "API key";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // sealed, not omitted
    var form = StackPanel.init(&.{ &save.control, &del.control, &pw.control });

    // Viewer with no caps: Save{invoke} shown; Delete visible but its invoke attenuated; field SEALED.
    var v1 = SemanticText{};
    semanticView(&form.control, .{}, &v1);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "button \"Save\" {invoke}") != null);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "button \"Delete\"") != null);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "Delete\" {invoke}") == null); // attenuated away
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "<sealed: field>") != null);
    try testing.expect(std.mem.indexOf(u8, v1.slice(), "API key") == null); // sealed ⇒ name hidden

    // Viewer holding both caps: Delete's invoke appears; the field is fully visible (no seal).
    var v2 = SemanticText{};
    semanticView(&form.control, .{ .held = &.{ ADMIN, SECRET } }, &v2);
    try testing.expect(std.mem.indexOf(u8, v2.slice(), "Delete\" {invoke}") != null);
    try testing.expect(std.mem.indexOf(u8, v2.slice(), "field \"API key\"") != null);
    try testing.expect(std.mem.indexOf(u8, v2.slice(), "sealed") == null);
}

test "semanticView: a redacted (non-tombstoned) node is omitted with its whole subtree" {
    const SECRET: Cap = 9;
    var inner = TextBlock.init("x");
    inner.control.role = .label;
    inner.control.name = "inner-secret";
    var hidden = StackPanel.init(&.{&inner.control});
    hidden.control.observe_cap = SECRET; // NOT tombstoned ⇒ silence
    var shown = TextBlock.init("x");
    shown.control.role = .label;
    shown.control.name = "shown";
    var root = StackPanel.init(&.{ &shown.control, &hidden.control });

    var v = SemanticText{};
    semanticView(&root.control, .{}, &v);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "shown") != null);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "inner-secret") == null); // subtree gone, not walked
    try testing.expect(std.mem.indexOf(u8, v.slice(), "sealed") == null); // not tombstoned ⇒ silent
}

// ── slice 5b: Grid / Border / focus + routed input ────────────────────────────────────────────────
var test_key_hits: u32 = 0;
fn testKeyHandler(c: *Control, k: u21) bool {
    _ = c;
    _ = k;
    test_key_hits += 1;
    return true;
}

test "Grid: fixed + star columns resolve; children land in their cells" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{ .{ .fixed = 10 }, .{ .star = 1 } };
    const rows = [_]Track{.auto};
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    _ = g.control.measure(.{ .w = 40, .h = 5 });
    g.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    try testing.expectEqual(@as(u16, 0), a.control.rect.x); // col0 at x=0
    try testing.expectEqual(@as(u16, 10), a.control.rect.w); // fixed 10
    try testing.expectEqual(@as(u16, 10), b.control.rect.x); // col1 starts after the fixed col
    try testing.expectEqual(@as(u16, 30), b.control.rect.w); // the star column takes the remaining 30
}

test "Grid: two star columns split the space by weight" {
    var a = TextBlock.init("A");
    var b = TextBlock.init("B");
    const cols = [_]Track{ .{ .star = 1 }, .{ .star = 3 } };
    const rows = [_]Track{.auto};
    const kids = [_]*Control{ &a.control, &b.control };
    const place = [_]GridPos{ .{ .col = 0 }, .{ .col = 1 } };
    var g = Grid.init(&cols, &rows, &kids, &place);
    _ = g.control.measure(.{ .w = 40, .h = 2 });
    g.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 2 });
    try testing.expectEqual(@as(u16, 10), a.control.rect.w); // 1/4 of 40
    try testing.expectEqual(@as(u16, 30), b.control.rect.w); // 3/4 of 40
}

test "Border: adds a one-cell frame; child is inset; corners + content drawn" {
    var t = TextBlock.init("hi");
    var bd = Border.init(&t.control);
    const d = bd.control.measure(.{ .w = 20, .h = 5 });
    try testing.expectEqual(@as(u16, 4), d.w); // "hi" (2) + 2
    try testing.expectEqual(@as(u16, 3), d.h); // 1 + 2
    bd.control.arrange(.{ .x = 0, .y = 0, .w = 4, .h = 3 });
    try testing.expectEqual(@as(u16, 1), t.control.rect.x); // child inset by one cell
    try testing.expectEqual(@as(u16, 1), t.control.rect.y);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    bd.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "┌"));
    try testing.expect(std.mem.eql(u8, s.at(3, 0).glyph(), "┐"));
    try testing.expect(std.mem.eql(u8, s.at(0, 2).glyph(), "└"));
    try testing.expect(std.mem.eql(u8, s.at(3, 2).glyph(), "┘"));
    try testing.expect(std.mem.eql(u8, s.at(1, 1).glyph(), "h")); // child content inside the frame
}

test "FocusRing: tab cycles focus + routes other keys to the focused control" {
    var a = TextBlock.init("a");
    var b = TextBlock.init("b");
    a.control.on_key = testKeyHandler;
    b.control.on_key = testKeyHandler;
    const items = [_]*Control{ &a.control, &b.control };
    var ring = FocusRing.init(&items);
    try testing.expect(a.control.sem_state.focused);
    try testing.expect(!b.control.sem_state.focused);
    test_key_hits = 0;
    try testing.expect(ring.handleKey('x')); // routed to the focused control (a)
    try testing.expectEqual(@as(u32, 1), test_key_hits);
    try testing.expect(ring.handleKey('\t')); // Tab → focus moves to b
    try testing.expect(!a.control.sem_state.focused);
    try testing.expect(b.control.sem_state.focused);
    try testing.expect(ring.handleKey(0x19)); // Shift-Tab → back to a (wraps)
    try testing.expect(a.control.sem_state.focused);
}

test "Scheduler: paints when dirty, skips an idle frame, repaints on a real change" {
    var status = Signal([]const u8).init("idle");
    var line = TextBlock.init("");
    line.bindText(&status);
    var panel = StackPanel.init(&.{&line.control});
    var s = try Surface.init(testing.allocator, 20, 1);
    defer s.deinit(testing.allocator);
    var sched = Scheduler.init(&panel.control);
    const area = Rect{ .x = 0, .y = 0, .w = 20, .h = 1 };

    try testing.expect(sched.frame(&s, area)); // first frame: starts dirty ⇒ paints
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "i")); // "idle"
    try testing.expect(!sched.frame(&s, area)); // nothing changed ⇒ idle ⇒ skipped
    status.set("idle"); // a no-op set ⇒ still idle
    try testing.expect(!sched.frame(&s, area));
    status.set("busy"); // a real change ⇒ dirty ⇒ repaints
    try testing.expect(sched.frame(&s, area));
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "b"));
    try testing.expect(!sched.frame(&s, area)); // and idle again afterwards
}

// ── slice 5d: invocable cap-checked semantic actions ──────────────────────────────────────────────
var test_invoke_count: u32 = 0;
fn testInvokeHandler(c: *Control) void {
    _ = c;
    test_invoke_count += 1;
}

test "invokeAction: held cap invokes the handler, unheld is Denied, unknown verb errors" {
    const ADMIN: Cap = 1;
    var btn = TextBlock.init("Delete");
    btn.control.role = .button;
    btn.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN, .handler = testInvokeHandler }};
    test_invoke_count = 0;
    try testing.expectError(error.Denied, invokeAction(&btn.control, .invoke, .{})); // no caps
    try testing.expectEqual(@as(u32, 0), test_invoke_count); // denied ⇒ handler NOT run
    try invokeAction(&btn.control, .invoke, .{ .held = &.{ADMIN} }); // holds ADMIN ⇒ invoked
    try testing.expectEqual(@as(u32, 1), test_invoke_count);
    try testing.expectError(error.ActionNotFound, invokeAction(&btn.control, .toggle, .{ .held = &.{ADMIN} }));
}

test "invokeAction enforces the cap the projection hides: a guessed hidden verb is still Denied" {
    const ADMIN: Cap = 7;
    var btn = TextBlock.init("Delete");
    btn.control.role = .button;
    btn.control.name = "Delete";
    btn.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN, .handler = testInvokeHandler }};
    // a capless viewer's projection hides the action entirely (discovery)…
    var v = SemanticText{};
    semanticView(&btn.control, .{}, &v);
    try testing.expect(std.mem.indexOf(u8, v.slice(), "{invoke}") == null);
    // …and even if the agent guesses the verb anyway, the invoke is Denied (enforcement, not just hiding)
    test_invoke_count = 0;
    try testing.expectError(error.Denied, invokeAction(&btn.control, .invoke, .{}));
    try testing.expectEqual(@as(u32, 0), test_invoke_count);
}

test "invokeAction handler can write a Signal, invalidating the bound view (verb → reactive update)" {
    var sig = Signal([]const u8).init("before");
    var label = TextBlock.init("");
    label.bindText(&sig); // subscribes at .measure
    // a button whose handler flips the signal; share the signal via a file-scope pointer (no closures)
    invoke_sig = &sig;
    var btn = TextBlock.init("Go");
    btn.control.role = .button;
    btn.control.actions = &.{.{ .verb = .invoke, .handler = flipSignalHandler }}; // public action
    label.control.needs_measure = false; // clear to observe the invalidation
    try invokeAction(&btn.control, .invoke, .{});
    try testing.expect(std.mem.eql(u8, sig.get(), "after"));
    try testing.expect(label.control.needs_measure); // the bound label was invalidated by the verb
}
var invoke_sig: ?*Signal([]const u8) = null;
fn flipSignalHandler(c: *Control) void {
    _ = c;
    if (invoke_sig) |s| s.set("after");
}

test "Button: focusable, renders [ label ], Enter invokes its action (cap-checked)" {
    test_invoke_count = 0;
    var b = Button.init("Go", &.{.{ .verb = .invoke, .handler = testInvokeHandler }});
    _ = b.control.measure(.{ .w = 40, .h = 1 });
    try testing.expectEqual(@as(u16, 6), b.control.desired.w); // "[ Go ]" = "[ " + Go + " ]"
    b.control.arrange(.{ .x = 0, .y = 0, .w = 6, .h = 1 });
    var s = try Surface.init(testing.allocator, 6, 1);
    defer s.deinit(testing.allocator);
    b.control.render(&s);
    try testing.expect(std.mem.eql(u8, s.at(0, 0).glyph(), "[")); // chrome
    try testing.expect(std.mem.eql(u8, s.at(2, 0).glyph(), "G")); // label
    // Enter routes through on_key → invokeAction (public action) → handler runs
    try testing.expect(b.control.on_key.?(&b.control, '\r'));
    try testing.expectEqual(@as(u32, 1), test_invoke_count);
    try testing.expect(!b.control.on_key.?(&b.control, 'x')); // a non-activating key isn't consumed
}
