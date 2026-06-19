//! prism core — the substrate every control builds on: geometry, the cell `Surface`, the
//! Measure/Arrange/render `Control` protocol (with the cap-shaped semantic face), and the shared
//! `drawText` cluster-render primitive. No control depends on another; controls depend on this, and the
//! `prism.zig` barrel re-exports it all. See `docs/design/semantic-ui.md`.

const std = @import("std");
const unicode = @import("unicode.zig"); // the width/segmentation seam (slice 5)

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

/// A cell buffer — the render target. Controls render into it; the compositor diffs two of these into
/// the minimal ANSI delta. (For a pixel backend, the same controls render into a pixel Surface instead —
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
    /// output; the live ANSI emit is the compositor). Emits each cell's actual cluster bytes — a UTF-8
    /// terminal renders wide glyphs at their two columns — and skips continuation cells (their glyph
    /// belongs to the wide cell on their left). Control bytes are shown as '?'.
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
// SEMANTIC FACE — the capability-shaped projection's data (the distinctive bit; see semantic-ui.md).
// Every Control carries a semantic role/state + a set of `{verb, cap}` ACTIONS. The projection +
// invocation FUNCTIONS that consume these live in `semantic.zig`.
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

// =================================================================================================
// The layout/render protocol. `Control` is a vtable + the fields the base owns (desired/arranged
// geometry + the semantic face); concrete controls EMBED a `Control` and recover themselves via
// `@fieldParentPtr`. This is the doc's fn-pointer model (Zig has no capturing closures) — extensible
// (a DataTemplate can produce any Control subtree), unlike a closed tagged union.
// =================================================================================================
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
