//! prism — a capability-shaped UI tree (one tree, three projections: cell/pixel render + a semantic
//! face). See `docs/design/semantic-ui.md` for the design. THIS is slice 1: the layout keystone —
//! the Measure/Arrange protocol + a cell `Surface` + `StackPanel`/`TextBlock` + render-to-cells. The
//! reactivity (`Signal` + explicit-deps binding + invalidation), grapheme/East-Asian-width text
//! measurement, the live ANSI-diff compositor, and the semantic projection are slice 2+.

const std = @import("std");

pub const Size = struct { w: u16 = 0, h: u16 = 0 };
pub const Rect = struct { x: u16 = 0, y: u16 = 0, w: u16 = 0, h: u16 = 0 };

/// A 4-bit palette for slice 1 (truecolor + the theme system are later). `default` = the terminal's.
pub const Color = enum(u8) { default, black, red, green, yellow, blue, magenta, cyan, white };

pub const Cell = struct { rune: u21 = ' ', fg: Color = .default, bg: Color = .default };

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
    /// Deterministic ASCII dump (the verifiable slice-1 output; the live ANSI emit is slice 2). Each
    /// row is bracketed so the laid-out width is visible.
    pub fn dumpPlain(self: *const Surface) void {
        var y: u16 = 0;
        while (y < self.h) : (y += 1) {
            var buf: [512]u8 = undefined;
            var n: usize = 0;
            var x: u16 = 0;
            while (x < self.w and n < buf.len) : (x += 1) {
                const r = self.at(x, y).rune;
                buf[n] = if (r >= 0x20 and r < 0x7f) @intCast(r) else ' ';
                n += 1;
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
/// (not by synthesizing keystrokes). A holder sees the action only if it holds `cap`.
pub const Action = struct { verb: Verb, cap: Cap = PUBLIC };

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

/// A single line of text. Slice 1 measures width as the byte length clipped to the available width
/// (ASCII); the grapheme-cluster + East-Asian-width measure (the real correctness floor) is slice 2.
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
        const w: u16 = @intCast(@min(currentText(self).len, avail.w));
        return .{ .w = w, .h = if (avail.h == 0) 0 else 1 };
    }
    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final; // a leaf has nothing to place inside it
    }
    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const TextBlock = @fieldParentPtr("control", c);
        const r = c.rect;
        const text = currentText(self);
        var i: u16 = 0;
        while (i < r.w and i < text.len) : (i += 1) {
            s.set(r.x + i, r.y, .{ .rune = text[i], .fg = self.fg });
        }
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
            var ub: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(nc.rune, &ub) catch blk: {
                ub[0] = '?';
                break :blk @as(u3, 1);
            };
            out.put(ub[0..n]);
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
    try testing.expectEqual(@as(u21, 'h'), s.at(0, 0).rune);
    try testing.expectEqual(@as(u21, 'i'), s.at(1, 0).rune);
    try testing.expectEqual(@as(u21, 'y'), s.at(0, 1).rune);
    try testing.expectEqual(@as(u21, 'o'), s.at(1, 1).rune);
    try testing.expectEqual(@as(u21, ' '), s.at(2, 0).rune); // past the text ⇒ blank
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
    b.set(2, 0, .{ .rune = 'Z', .fg = .red });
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
